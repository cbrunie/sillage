import CoreBluetooth
import Foundation

/// Une montre ou un compteur Garmin : poignée de main GFDI, batterie, puis téléchargement des fichiers FIT.
/// Porté de Gadgetbridge : GarminSupport, CommunicatorV1/V2, FileTransferHandler, ProtocolBufferHandler.
@Observable
final class GarminDevice: NSObject, BluetoothDevice, PlanReceiver, CBPeripheralDelegate {
    /// Débuts des noms annoncés par les 197 modèles de Gadgetbridge (devices/garmin/…Coordinator.getSupportedDeviceName).
    // ponytail: Gadgetbridge reconnaît aussi le numéro de produit dans les données constructeur (0x0087) ;
    // Bluetooth.swift ne nous passe que le nom.
    static let namePrefixes = [
        "Forerunner ", "Garmin Forerunner ", "Edge ", "fenix ", "epix", "EPIX", "Enduro", "Venu", "vívoactive",
        "vívomove", "vívosmart", "vívosport", "Instinct", "D2 ", "Descent ", "Lily", "Swim 2", "quatix ", "tactix ",
        "GPSMAP ", "Montana 700", "eTrex SE", "inReach Mini 2", "CIRQA Smart Band", "UAT-4315", "UAT-4261",
        "HRM 200", "HRM600:", "HRMPro+:",
    ]
    static func supports(name: String) -> Bool { namePrefixes.contains { name.hasPrefix($0) } }

    // Multi-link (v2) : lecture 2810…2814, écriture 2820…2824. GFDI v1 / v0 pour les modèles anciens.
    private static func ml(_ n: Int) -> CBUUID { CBUUID(string: "6a4e28\(n)-667b-11e3-949a-0800200c9a66") }
    private static let mlService = ml(0)
    private static let v1Service = CBUUID(string: "6a4e2401-667b-11e3-949a-0800200c9a66")
    private static let v0Service = CBUUID(string: "9b012401-bc30-ce9a-e111-0f67e491abde")
    private static let v1Pairs = [
        (send: CBUUID(string: "6a4e4c80-667b-11e3-949a-0800200c9a66"), receive: CBUUID(string: "6a4ecd28-667b-11e3-949a-0800200c9a66")),
        (send: CBUUID(string: "df334c80-e6a7-d082-274d-78fc66f85e16"), receive: CBUUID(string: "4acbcd28-7425-868e-f447-915c8f00d0cb")),
    ]

    let peripheral: CBPeripheral
    var name: String { peripheral.name ?? "Garmin" }
    private(set) var status = "Déconnecté"
    private(set) var batteryLevel: Int?
    private(set) var info: GFDI.DeviceInfo?
    private(set) var progress: Double?
    private(set) var files: [URL] = []
    private(set) var isReady = false

    private var sendCharacteristic: CBCharacteristic?
    private var receiveCharacteristic: CBCharacteristic?
    private var multiLink = true
    private var gfdiHandle: UInt8?
    /// Les fermetures de canal qui précèdent la réponse à « tout fermer » ne doivent pas rouvrir GFDI.
    private var closingAll = false
    private var cobs = GFDI.CobsDecoder()
    private var outbox: [Data] = []
    private var protobufRequestID = 0
    private var protobufChunks: [Int: [UInt8]] = [:]

    // Téléchargement : `current` d'index 0 = le répertoire.
    private var queue: [GFDI.DirectoryEntry] = []
    private var current: GFDI.DirectoryEntry?
    private var buffer: [UInt8] = []
    private var expectedSize = 0
    private var runningCrc: UInt16 = 0
    private var totalBytes = 0
    private var doneBytes = 0

    // Envoi d'un fichier : contenu, octets déjà partis, CRC cumulé, et l'appel qui attend la fin.
    private var upload: (data: [UInt8], offset: Int, crc: UInt16)?
    private var uploadDone: CheckedContinuation<Void, Error>?
    private var uploadWatchdog: Task<Void, Never>?

    init(peripheral: CBPeripheral) {
        self.peripheral = peripheral
        super.init()
        peripheral.delegate = self
        files = listFiles(in: folder, extension: "fit")
    }

    var folder: URL { deviceFolder(brand: "Garmin", name: name) }
    var isSyncing: Bool { progress != nil }
    var details: KeyValuePairs<String, String?> {
        ["Modèle": info.map { "\($0.deviceName) \($0.deviceModel)" }, "Firmware": info?.firmware,
         "N° de série": info.map { String($0.unitNumber) }, "N° de produit": info.map { String($0.productNumber) }]
    }

    // ponytail: mémoire par identifiant iOS, comme iGPSport. Passer au n° de série si iOS le change au réappairage.
    private var downloadedKey: String { "garmin.downloaded.\(peripheral.identifier)" }
    private var downloaded: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: downloadedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: downloadedKey) }
    }
    private var pairedKey: String { "garmin.paired.\(peripheral.identifier)" }

    // MARK: - Connexion

    func didConnect() {
        status = "Connexion…"
        peripheral.discoverServices([Self.mlService, Self.v1Service, Self.v0Service])
    }

    func forget(file: URL) { files.removeAll { $0 == file } }

    func didDisconnect() {
        isReady = false
        finishUpload("La montre s'est déconnectée pendant l'envoi.")
        status = "Déconnecté"
        sendCharacteristic = nil
        receiveCharacteristic = nil
        gfdiHandle = nil
        closingAll = false
        cobs = GFDI.CobsDecoder()
        outbox = []
        protobufChunks = [:]
        queue = []
        current = nil
        progress = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services, !services.isEmpty else {
            status = "Service Garmin introuvable"
            return
        }
        for service in services { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // On attend tous les services : le ML est prioritaire sur v1/v0.
        guard sendCharacteristic == nil, peripheral.services?.allSatisfy({ $0.characteristics != nil }) == true else { return }
        func find(_ uuid: CBUUID, in service: CBUUID) -> CBCharacteristic? {
            peripheral.services?.first { $0.uuid == service }?.characteristics?.first { $0.uuid == uuid }
        }
        // Paire 281x / 282x, sinon un seul 281x en écriture + notification (Forerunner 235).
        let pair = (0..<5).lazy.compactMap { i in
            find(Self.ml(10 + i), in: Self.mlService).flatMap { rx in find(Self.ml(20 + i), in: Self.mlService).map { (rx, $0) } }
        }.first
        let single = (0..<5).lazy.compactMap { find(Self.ml(10 + $0), in: Self.mlService) }
            .first { $0.properties.contains(.notify) && !$0.properties.isDisjoint(with: [.write, .writeWithoutResponse]) }
        if let found = pair ?? single.map({ ($0, $0) }) {
            multiLink = true
            (receiveCharacteristic, sendCharacteristic) = found
        } else if let found = Self.v1Pairs.lazy.compactMap({ p in
            (find(p.receive, in: Self.v1Service) ?? find(p.receive, in: Self.v0Service)).flatMap { rx in
                (find(p.send, in: Self.v1Service) ?? find(p.send, in: Self.v0Service)).map { (rx, $0) }
            }
        }).first {
            multiLink = false
            (receiveCharacteristic, sendCharacteristic) = found
        } else {
            status = "Service Garmin introuvable"
            return
        }
        // S'abonner déclenche l'appairage iOS si la montre l'exige.
        peripheral.setNotifyValue(true, for: receiveCharacteristic!)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == receiveCharacteristic else { return }
        if let error {
            status = "Échec de l'abonnement : \(error.localizedDescription)"
            return
        }
        // v1 : la montre envoie d'elle-même DEVICE_INFORMATION. ML : on repart de zéro, puis on ouvre GFDI.
        if multiLink {
            closingAll = true
            write(GFDI.closeAllServices())
        }
    }

    // MARK: - Envoi

    private var writeType: CBCharacteristicWriteType {
        sendCharacteristic?.properties.contains(.writeWithoutResponse) == true ? .withoutResponse : .withResponse
    }

    /// Paquet brut (gestion des canaux ML).
    private func write(_ bytes: [UInt8]) {
        outbox.append(Data(bytes))
        flush()
    }

    /// Message GFDI : COBS, découpé à la taille d'écriture, précédé du canal en ML.
    private func send(_ message: [UInt8]) {
        guard !multiLink || gfdiHandle != nil else { return }
        let payload = GFDI.cobsEncode(message)
        let chunk = max(1, peripheral.maximumWriteValueLength(for: .withoutResponse) - 1)
        for start in stride(from: 0, to: payload.count, by: chunk) {
            outbox.append(Data((gfdiHandle.map { [$0] } ?? []) + payload[start..<min(start + chunk, payload.count)]))
        }
        flush()
    }

    private func flush() {
        guard let characteristic = sendCharacteristic else { return }
        while !outbox.isEmpty {
            if writeType == .withoutResponse, !peripheral.canSendWriteWithoutResponse { return }
            peripheral.writeValue(outbox.removeFirst(), for: characteristic, type: writeType)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { flush() }

    // MARK: - Réception

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic == receiveCharacteristic, let value = characteristic.value.map(Array.init), !value.isEmpty else { return }
        if !multiLink {
            cobs.feed(value).forEach(received)
        } else if value[0] == 0 {
            handleManagement(value)
        } else if value[0] == gfdiHandle {
            cobs.feed(value.dropFirst()).forEach(received)
        }
        // ponytail: les autres canaux (temps réel, transferts MLR) ne sont jamais ouverts.
    }

    /// Canal 0 : `[0][type][client u64][…]`. 1 = enregistrement, 3 = fermeture d'un canal, 6 = tout fermé.
    private func handleManagement(_ value: [UInt8]) {
        var r = GFDI.Reader(value)
        _ = r.int(1)
        let type = r.int(1)
        guard r.int(8) == GFDI.clientID else { return }
        switch type {
        case 1:
            let service = r.int(2), result = r.int(1), handle = r.int(1)
            guard service == GFDI.gfdiService else { return }
            guard result == 0 else {
                status = "Refus de la montre (\(result))"
                return
            }
            gfdiHandle = UInt8(handle)
            cobs = GFDI.CobsDecoder()
        case 3 where r.int(2) == GFDI.gfdiService:
            gfdiHandle = nil
            if !closingAll { write(GFDI.registerService()) }
        case 6:
            closingAll = false
            gfdiHandle = nil
            write(GFDI.registerService())
        default:
            break
        }
    }

    /// Un message GFDI complet. Même réponses que GarminSupport.onMessage : accusé, réponse, puis suite.
    private func received(_ packet: [UInt8]) {
        guard let (type, body) = GFDI.parse(packet) else { return }
        var r = GFDI.Reader(body)
        switch type {
        case GFDI.response:
            handleStatus(body)
        case GFDI.deviceInformation:
            let info = GFDI.DeviceInfo(body)
            self.info = info
            send(GFDI.status(type))
            send(GFDI.deviceInformationReply(incomingProtocol: info.protocolVersion))
        case GFDI.configuration:
            send(GFDI.status(type))
            send(GFDI.configurationMessage())
            completeInitialization()
        case GFDI.currentTimeRequest:
            send(GFDI.currentTimeReply(referenceID: r.int(4)))
        case GFDI.fileTransferData:
            receivedChunk(body)
        case GFDI.synchronization:
            send(GFDI.status(type))
            // ponytail: Gadgetbridge diffère la réponse jusqu'à la fin d'un envoi ; on l'ignore, la montre redemandera.
            if GFDI.syncShouldProceed(body), isReady, !isSyncing, upload == nil {
                progress = 0
                send(GFDI.filterMessage())
            }
        case GFDI.fileAvailable:
            send(GFDI.status(type))
            let entry = GFDI.DirectoryEntry(&r)
            // La montre annonce un nouveau fichier : on le prend à la volée.
            if entry.isPulled, isReady {
                if !isSyncing { progress = 0; doneBytes = 0; totalBytes = 0 }
                queue.append(entry)
                totalBytes += entry.size
                if current == nil { nextFile() }
            }
        case GFDI.batteryStatus:
            send(GFDI.status(type))
            if body.count > 2 { batteryLevel = Int(body[2]) }
        case GFDI.protobufRequest, GFDI.protobufResponse:
            receivedProtobuf(type, body)
        case GFDI.authNegotiation:
            // Statut GUESS_OK (0), en renvoyant l'octet inconnu et les drapeaux reçus.
            send(GFDI.status(type, GFDI.ack, [0] + Array(body.prefix(5))))
        case GFDI.fitDefinition, GFDI.fitData:
            send(GFDI.status(type, GFDI.ack, [0]))  // APPLIED
        case GFDI.weatherRequest, GFDI.findMyPhone, GFDI.findMyPhoneCancel, GFDI.musicControl, GFDI.createFile:
            // ponytail: Gadgetbridge les traite (météo, sonnerie, musique…) ; on se contente de l'accusé.
            send(GFDI.status(type))
        case GFDI.musicControlCapabilities, GFDI.notificationSubscription, GFDI.notificationControl, GFDI.musicControlEntityUpdate:
            send(GFDI.status(type, GFDI.unsupported))
        default:
            break  // Gadgetbridge ne répond rien aux messages inconnus.
        }
    }

    /// Réponses de la montre à nos messages (pas d'accusé en retour).
    private func handleStatus(_ body: [UInt8]) {
        var r = GFDI.Reader(body)
        let original = r.int(2), result = r.int(1)
        switch original {
        case GFDI.downloadRequest where current != nil:
            let downloadStatus = r.int(1), size = r.int(4)
            guard result == 0, downloadStatus == 0 else {
                // Fichier refusé : on passe au suivant.
                doneBytes += current!.size
                current = nil
                return nextFile()
            }
            expectedSize = size
            buffer = []
            runningCrc = 0
            if size == 0 { finishFile() }
        case GFDI.filter where current == nil:
            if result == 0 { downloadDirectory() } else { progress = nil }
        case GFDI.createFile where upload != nil:
            let createStatus = r.int(1), index = r.int(2)
            guard result == 0, createStatus == 0 else {
                let reasons = [1: "fichier en double", 2: "mémoire pleine", 3: "type de fichier non pris en charge",
                               4: "plus d'emplacement libre", 5: "plus de place pour ce type de fichier"]
                return finishUpload("La montre refuse le fichier : \(reasons[createStatus] ?? "erreur \(result)/\(createStatus)").")
            }
            send(GFDI.uploadRequestMessage(index: index, size: upload!.data.count))
        case GFDI.uploadRequest where upload != nil:
            let uploadStatus = r.int(1), offset = r.int(4)
            guard result == 0, uploadStatus == 0, offset == 0 else {
                return finishUpload("La montre refuse l'envoi (erreur \(result)/\(uploadStatus)).")
            }
            sendNextChunk()
        case GFDI.fileTransferData where upload != nil:
            let transferStatus = r.int(1), offset = r.int(4)
            if offset >= upload!.data.count {
                send(GFDI.systemEventMessage(GFDI.syncComplete))
                finishUpload(nil)
            } else if result == 0, transferStatus == 0, offset == upload!.offset {
                sendNextChunk()
            } else {
                finishUpload("Transfert interrompu par la montre (erreur \(result)/\(transferStatus)).")
            }
        default:
            break
        }
    }

    private func completeInitialization() {
        guard !isReady else { return }
        send(GFDI.message(GFDI.supportedFileTypes))
        send(GFDI.deviceSettingsMessage())
        send(GFDI.systemEventMessage(GFDI.timeUpdated))
        send(GFDI.systemEventMessage(GFDI.syncReady))
        requestBattery()
        if !UserDefaults.standard.bool(forKey: pairedKey) {
            send(GFDI.systemEventMessage(GFDI.pairComplete))
            send(GFDI.systemEventMessage(GFDI.syncComplete))
            send(GFDI.systemEventMessage(GFDI.setupWizardComplete))
            UserDefaults.standard.set(true, forKey: pairedKey)
        }
        isReady = true
        if !isSyncing { status = "Connecté" }
    }

    private func requestBattery() {
        protobufRequestID = (protobufRequestID + 1) % 65536
        send(GFDI.protobufMessage(requestID: protobufRequestID, GFDI.batteryRequest))
    }

    /// Protobuf `Smart` éventuellement découpé. On ne comprend que device_status_service (batterie).
    private func receivedProtobuf(_ type: Int, _ body: [UInt8]) {
        var r = GFDI.Reader(body)
        let id = r.int(2), offset = r.int(4), total = r.int(4), length = r.int(4)
        let data = (offset == 0 ? [] : protobufChunks[id] ?? []) + r.rest.prefix(length)
        guard data.count >= total else {
            protobufChunks[id] = data
            return send(GFDI.protobufStatus(type, requestID: id, offset: offset, kept: true))
        }
        protobufChunks[id] = nil
        let smart = Protobuf.decode(data)
        if let level = smart.flatMap(GFDI.batteryLevel) { batteryLevel = level }
        // ponytail: core, agenda, HTTP Connect IQ, nouvelle synchro… sont rejetés (UNKNOWN_REQUEST_ID),
        // comme le fait Gadgetbridge pour ce qu'il ne connaît pas.
        send(GFDI.protobufStatus(type, requestID: id, offset: offset, kept: smart?[8] != nil))
    }

    // MARK: - Synchronisation

    func sync() {
        guard isReady, !isSyncing else { return }
        requestBattery()
        downloadDirectory()
    }

    private func downloadDirectory() {
        progress = 0
        status = "Lecture du répertoire…"
        queue = []
        current = GFDI.DirectoryEntry()
        expectedSize = 0
        send(GFDI.downloadRequestMessage(index: 0))
    }

    private func receivedChunk(_ body: [UInt8]) {
        var r = GFDI.Reader(body)
        _ = r.int(1)
        let crc = UInt16(r.int(2)), offset = r.int(4), data = r.rest
        guard current != nil, offset == buffer.count, GFDI.crc(data, seed: runningCrc) == crc else {
            // ponytail: Gadgetbridge lève une exception ici ; on abandonne la synchro, la suivante reprendra.
            status = "Transfert interrompu"
            current = nil
            queue = []
            progress = nil
            return
        }
        runningCrc = crc
        buffer += data
        send(GFDI.fileTransferAck(offset: buffer.count))
        if current!.index != 0, totalBytes > 0 { progress = min(1, Double(doneBytes + buffer.count) / Double(totalBytes)) }
        if buffer.count >= expectedSize { finishFile() }
    }

    private func finishFile() {
        guard let entry = current else { return }
        current = nil
        if entry.index == 0 {
            let entries = GFDI.directory(buffer)
            queue = entries.filter(\.isPulled)
            totalBytes = queue.map(\.size).reduce(0, +)
            doneBytes = 0
            if !entries.contains(where: \.isFit) {
                // ponytail: certains modèles ne listent leurs FIT qu'en Bluetooth classique (RFCOMM), impossible sur iOS.
                status = "Aucun fichier FIT listé"
                progress = nil
                return
            }
        } else {
            save(entry, Data(buffer))
            doneBytes += entry.size
        }
        nextFile()
    }

    private func nextFile() {
        let done = downloaded
        while let entry = queue.first {
            queue.removeFirst()
            if done.contains(entry.key) {
                // Déjà récupéré : on l'archive sur la montre, comme Gadgetbridge.
                send(GFDI.archiveMessage(index: entry.index))
                doneBytes += entry.size
                continue
            }
            current = entry
            expectedSize = 0
            status = "Téléchargement (\(queue.count + 1) restant\(queue.isEmpty ? "" : "s"))…"
            send(GFDI.downloadRequestMessage(index: entry.index))
            return
        }
        send(GFDI.systemEventMessage(GFDI.syncComplete))
        progress = nil
        if status.hasPrefix("Téléchargement") || status.hasPrefix("Lecture") { status = "Connecté" }
    }

    /// Activités à la racine (`files`), le reste (sommeil, suivi quotidien…) dans un sous-dossier par type.
    private func save(_ entry: GFDI.DirectoryEntry, _ fit: Data) {
        let directory = entry.isActivity ? folder : folder.appending(path: entry.typeName, directoryHint: .isDirectory)
        let date = GFDI.date(garminTime: entry.timestamp).formatted(.iso8601.year().month().day()
            .time(includingFractionalSeconds: false).dateTimeSeparator(.space).timeSeparator(.omitted))
        let base = entry.timestamp == 0 ? "\(entry.typeName) \(entry.index)" : entry.isActivity ? date : "\(date) \(entry.index)"
        let url = directory.appending(path: base + ".fit")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try fit.write(to: url, options: .atomic)
            if entry.isActivity, !files.contains(url) { files.insert(url, at: 0) }
            downloaded.insert(entry.key)
            send(GFDI.archiveMessage(index: entry.index))
        } catch {
            // Ni archivé ni retenu : il sera retéléchargé la prochaine fois.
            status = "Échec de l'enregistrement : \(error.localizedDescription)"
        }
    }

    // MARK: - Parcours et entraînements

    /// Tout sauf les capteurs cardio et les bracelets, qui n'ont ni parcours ni entraînements.
    var acceptsCourses: Bool { !["HRM", "CIRQA", "UAT-", "Lily", "vívosmart", "vívomove", "Swim 2"].contains { name.hasPrefix($0) } }
    var acceptsWorkouts: Bool { acceptsCourses }

    func send(course: Course) async throws { try await upload(FitWriter.course(course), subType: 6) }  // FIT COURSES
    func send(workout: Workout) async throws { try await upload(FitWriter.workout(workout), subType: 5) }  // FIT WORKOUTS

    /// Comme FileTransferHandler.Upload : CREATE_FILE, UPLOAD_REQUEST, puis FILE_TRANSFER_DATA morceau par morceau,
    /// chaque morceau acquitté par la montre avec l'offset suivant.
    private func upload(_ file: [UInt8], subType: Int) async throws {
        guard isReady else { throw PlanError("La montre n'est pas connectée.") }
        guard upload == nil, !isSyncing else { throw PlanError("La montre est occupée (synchronisation ou envoi en cours). Réessaie dans un instant.") }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            uploadDone = continuation
            upload = (file, 0, 0)
            status = "Envoi…"
            armUploadWatchdog()
            send(GFDI.createFileMessage(size: file.count, subType: subType))
        }
    }

    private func sendNextChunk() {
        guard var u = upload else { return }
        // Taille d'un message annoncée par la montre, moins l'en-tête de FILE_TRANSFER_DATA (Gadgetbridge : 375 par défaut).
        let size = max(1, (info.map(\.maxPacketSize).flatMap { $0 > 0 ? $0 : nil } ?? 375) - 13)
        let chunk = Array(u.data[u.offset..<min(u.offset + size, u.data.count)])
        u.crc = GFDI.crc(chunk, seed: u.crc)
        send(GFDI.fileTransferDataMessage(chunk, offset: u.offset, crc: u.crc))
        u.offset += chunk.count
        upload = u
        status = "Envoi… \(100 * u.offset / max(u.data.count, 1)) %"
        armUploadWatchdog()
    }

    /// Relancé à chaque échange : si la montre se tait 20 s, l'envoi échoue.
    private func armUploadWatchdog() {
        uploadWatchdog?.cancel()
        uploadWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.finishUpload("La montre ne répond plus.")
        }
    }

    private func finishUpload(_ error: String?) {
        guard let done = uploadDone else { return }
        uploadWatchdog?.cancel()
        upload = nil
        uploadDone = nil
        if status.hasPrefix("Envoi") { status = "Connecté" }
        if let error { done.resume(throwing: PlanError(error)) } else { done.resume() }
    }
}
