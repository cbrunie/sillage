import CoreBluetooth
import Foundation

/// Un ordinateur de plongée Shearwater connecté : infos, puis téléchargement des nouvelles plongées (.bin brut + .json lu).
/// Porté de libdivecomputer (shearwater_common.c, shearwater_petrel.c), transport BLE comme Subsurface (qt-ble.cpp).
///
/// Appairage : la première connexion active les notifications d'une caractéristique chiffrée, iOS lance l'appairage.
/// L'ordinateur affiche un code à 6 chiffres à saisir dans l'alerte iOS (sur l'ordinateur : menu « Bluetooth » ouvert).
@Observable
final class ShearwaterDevice: NSObject, BluetoothDevice, CBPeripheralDelegate {
    static func supports(name: String) -> Bool {
        Shearwater.names.contains { name.lowercased().hasPrefix($0.lowercased()) }
    }

    // Service série Shearwater (une caractéristique en écriture + notification), et celui du Perdix 3 (protocole V2).
    private static let service = CBUUID(string: "FE25C237-0ECE-443C-B0AA-E02033E7029D")
    private static let serviceV2 = CBUUID(string: "1AA44039-1667-4B29-87CC-DFECAAF31D97")
    private static let battery = CBUUID(string: "2A19")

    let peripheral: CBPeripheral
    var name: String { peripheral.name ?? "Shearwater" }
    private(set) var status = "Déconnecté"
    private(set) var batteryLevel: Int?
    private(set) var progress: Double?
    private(set) var files: [URL] = []
    private var serialNumber: String?
    private var firmwareVersion: String?
    private var hardwareVersion: String?
    private var model: String?

    private var writer: CBCharacteristic?
    private var v2 = false
    private var reader = Shearwater.SlipReader()
    private var pending: CheckedContinuation<[UInt8], Error>?
    private var timeout: Task<Void, Error>?

    init(peripheral: CBPeripheral) {
        self.peripheral = peripheral
        super.init()
        peripheral.delegate = self
        files = listFiles(in: folder, extension: "json")
    }

    var folder: URL { deviceFolder(brand: "Shearwater", name: name) }
    var isReady: Bool { status == "Connecté" }
    var details: KeyValuePairs<String, String?> {
        ["Modèle": model, "Firmware": firmwareVersion, "Matériel": hardwareVersion, "N° de série": serialNumber]
    }

    // ponytail: empreinte (horodatage de la dernière plongée enregistrée) par identifiant iOS. Passer au n° de série
    // si iOS change l'identifiant après un réappairage.
    private var fingerprintKey: String { "shearwater.fingerprint.\(peripheral.identifier)" }
    private var fingerprint: [UInt8] {
        get { UserDefaults.standard.data(forKey: fingerprintKey).map(Array.init) ?? [0, 0, 0, 0] }
        set { UserDefaults.standard.set(Data(newValue), forKey: fingerprintKey) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // MARK: - Connexion

    func didConnect() {
        status = "Connexion…"
        peripheral.discoverServices([Self.service, Self.serviceV2, CBUUID(string: "180F")])
    }

    func forget(file: URL) { files.removeAll { $0 == file } }

    func didDisconnect() {
        status = "Déconnecté"
        writer = nil
        progress = nil
        finish(.failure(Failure("Déconnecté")))
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == Self.battery {
                peripheral.readValue(for: characteristic)
                peripheral.setNotifyValue(true, for: characteristic)
                continue
            }
            guard [Self.service, Self.serviceV2].contains(service.uuid) else { continue }
            v2 = service.uuid == Self.serviceV2
            reader = .init(bleHeader: !v2)
            if !characteristic.properties.isDisjoint(with: [.write, .writeWithoutResponse]) { writer = characteristic }
            // Caractéristique chiffrée : c'est ici qu'iOS déclenche l'appairage.
            if !characteristic.properties.isDisjoint(with: [.notify, .indicate]) { peripheral.setNotifyValue(true, for: characteristic) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid != Self.battery else { return }
        if let error {
            status = "Appairage refusé : \(error.localizedDescription)"
            return
        }
        Task { await readInfo() }
    }

    /// Mêmes lectures que libdivecomputer avant le téléchargement : n° de série, firmware, modèle (et matériel).
    private func readInfo() async {
        do {
            serialNumber = String(decoding: try await rdbi(Shearwater.idSerial), as: UTF8.self)
            firmwareVersion = String(decoding: try await rdbi(Shearwater.idFirmware), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
            model = try await rdbi(Shearwater.idModel).first.map { Shearwater.models[$0] ?? "Modèle \($0)" }
            hardwareVersion = try? await rdbi(Shearwater.idHardware).map { String(format: "%02X", $0) }.joined()
            status = "Connecté"
        } catch {
            status = "Erreur : \(error.localizedDescription)"
        }
    }

    // MARK: - Échanges

    private func transfer(_ message: [UInt8]) async throws -> [UInt8] {
        guard let writer, pending == nil else { throw Failure("Déconnecté") }
        // Comme Subsurface : sans réponse si la caractéristique le permet.
        let type: CBCharacteristicWriteType = writer.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        reader = .init(bleHeader: !v2)
        // ponytail: les requêtes tiennent en une trame de 20 octets, on n'attend donc pas `canSendWriteWithoutResponse`.
        for frame in Shearwater.frames(message, v2: v2, size: min(20, peripheral.maximumWriteValueLength(for: type))) {
            peripheral.writeValue(Data(frame), for: writer, type: type)
        }
        let packet = try await withCheckedThrowingContinuation { continuation in
            pending = continuation
            // libdivecomputer attend 3 s ; un peu de marge pour le BLE iOS.
            timeout = Task { [weak self] in
                try await Task.sleep(for: .seconds(5))
                self?.finish(.failure(Failure("Pas de réponse de l'ordinateur")))
            }
        }
        guard let payload = Shearwater.payload(packet, v2: v2) else { throw Failure("Réponse invalide") }
        return payload
    }

    private func finish(_ result: Result<[UInt8], Error>) {
        timeout?.cancel()
        timeout = nil
        let continuation = pending
        pending = nil
        continuation?.resume(with: result)
    }

    private func rdbi(_ id: UInt16) async throws -> [UInt8] {
        guard let data = Shearwater.rdbiResponse(try await transfer(Shearwater.rdbi(id)), id: id) else {
            throw Failure(String(format: "Lecture %04X refusée", id))
        }
        return data
    }

    /// Lecture mémoire par blocs (shearwater_common_download). Les plongées sont compressées (LRE puis XOR).
    private func download(address: UInt32, size: Int, compressed: Bool) async throws -> [UInt8] {
        guard Shearwater.uploadInitOK(try await transfer(Shearwater.uploadInit(address: address, size: size, compressed: compressed)), v2: v2)
        else { throw Failure("Téléchargement refusé") }
        var data: [UInt8] = [], received = 0, block: UInt8 = 1, done = false
        while received < size, !done {
            let response = try await transfer(Shearwater.uploadBlock(block, v2: v2))
            guard response.count >= 2, response[0] == 0x76, response[1] == block, received + response.count - 2 <= size
            else { throw Failure("Bloc \(block) invalide") }
            let chunk = Array(response[2...])
            received += chunk.count
            if compressed {
                guard let final = Shearwater.decompressLRE(chunk, into: &data) else { throw Failure("Décompression impossible") }
                done = final
            } else {
                data += chunk
            }
            block &+= 1
        }
        if compressed { Shearwater.decompressXOR(&data) }
        guard try await transfer(Shearwater.uploadExit) == Shearwater.uploadExitOK else { throw Failure("Fin de téléchargement refusée") }
        return data
    }

    // MARK: - Synchronisation

    var isSyncing: Bool { progress != nil }

    func sync() {
        guard isReady, !isSyncing else { return }
        progress = 0
        Task {
            do {
                try await downloadDives()
                status = "Connecté"
            } catch {
                status = "Échec : \(error.localizedDescription)"
            }
            progress = nil
        }
    }

    /// shearwater_petrel_device_foreach : manifeste (pages de 32 plongées, de la plus récente à la plus ancienne)
    /// jusqu'à l'empreinte, puis chaque plongée. On télécharge de la plus ancienne à la plus récente pour avancer
    /// l'empreinte après chaque enregistrement réussi.
    private func downloadDives() async throws {
        status = "Lecture du carnet…"
        guard let base = Shearwater.logBase(try await rdbi(Shearwater.idLogUpload)) else { throw Failure("Format de carnet inconnu") }
        var addresses: [UInt32] = []
        while true {
            let page = try await download(address: Shearwater.manifestAddress, size: Shearwater.manifestSize, compressed: false)
            let manifest = Shearwater.manifest(page, fingerprint: fingerprint)
            addresses += manifest.addresses
            if !manifest.more { break }
        }
        // ponytail: progression par plongée (taille compressée inconnue d'avance). Affiner avec le nombre d'octets reçus.
        for (i, address) in addresses.reversed().enumerated() {
            let left = addresses.count - i
            status = "Téléchargement (\(left) restante\(left > 1 ? "s" : ""))…"
            progress = Double(i) / Double(addresses.count)
            let dive = try await download(address: base &+ address, size: Shearwater.diveSize, compressed: true)
            guard let mark = Shearwater.fingerprint(dive) else { throw Failure("Plongée vide") }
            try save(dive)
            fingerprint = mark
        }
    }

    /// Enregistre le .bin (toujours) puis le .json si la plongée se lit. Une erreur d'écriture interrompt la synchro
    /// avant d'avancer l'empreinte : la plongée sera retéléchargée la prochaine fois.
    private func save(_ dive: [UInt8]) throws {
        guard let fileName = Shearwater.fileName(dive) else { throw Failure("Plongée sans date") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(dive).write(to: folder.appending(path: fileName + ".bin"), options: .atomic)
        guard let parsed = Shearwater.parse(dive) else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let url = folder.appending(path: fileName + ".json")
        try encoder.encode(parsed).write(to: url, options: .atomic)
        if !files.contains(url) { files.insert(url, at: 0) }
    }

    // MARK: - Réception

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value.map(Array.init), !value.isEmpty else { return }
        if characteristic.uuid == Self.battery {
            batteryLevel = Int(value[0])
        } else if pending != nil, let packet = reader.feed(value) {
            finish(.success(packet))
        }
    }
}
