import CoreBluetooth
import Foundation

/// Un compteur iGPSport connecté : infos, puis téléchargement des sorties en fichiers FIT.
/// Porté de Gadgetbridge : IGPSportDeviceSupport + IGPSportDownloadManager.
@Observable
final class IGPSportDevice: NSObject, BluetoothDevice, BikeComputer, PlanReceiver, CBPeripheralDelegate {
    var hasBikeFeatures: Bool { true }
    /// Modèles gérés par Gadgetbridge : BSC 100Max, BSC200(S), BSC300(T), BSC500, iGS630(S), iGS800, BiNavi (Air).
    static func supports(name: String) -> Bool {
        ["BSC", "iGS", "BiNavi", "iGPSPORT"].contains { name.localizedCaseInsensitiveContains($0) }
    }

    // Quatre services de type UART Nordic, qui ne diffèrent que par l'avant-dernier octet.
    private static func uuid(_ n: Int, _ variant: String) -> CBUUID { CBUUID(string: "6e40000\(n)-b5a3-f393-e0a9-e50e24dcca\(variant)") }
    private static let variants = ["9e", "8e", "7e", "6e"]
    static let services = variants.map { uuid(1, $0) } + [CBUUID(string: "180A"), CBUUID(string: "180F")]
    private static let mainTX = uuid(2, "9e"), controlTX = uuid(2, "8e"), fileTX = uuid(2, "7e"), fileRX = uuid(3, "7e")
    private static let timeTX = uuid(2, "6e")
    private static let receivers = Set(variants.map { uuid(3, $0) })
    private static let battery = CBUUID(string: "2A19"), firmware = CBUUID(string: "2A26"), hardware = CBUUID(string: "2A27")

    let peripheral: CBPeripheral
    var name: String { peripheral.name ?? "iGPSport" }
    private(set) var status = "Déconnecté"
    private(set) var batteryLevel: Int?
    private(set) var firmwareVersion: String?
    private(set) var hardwareVersion: String?
    private(set) var serialNumber: String?
    private(set) var progress: Double?
    private(set) var files: [URL] = []

    private var characteristics: [CBUUID: CBCharacteristic] = [:]
    private var pendingNotifications = 0
    private var partial: [UInt8]?
    private var pendingFiles: [(timestamp: Int, size: Int)] = []
    private var download: [UInt8]?
    private var downloadTimestamp = 0
    private var expectedSize = 0
    private var timeout: Task<Void, Never>?
    private var lastTimeReply: Date?
    private var downloadedCount = 0

    private func log(_ message: String) { DebugLog.shared.add(name, message) }

    init(peripheral: CBPeripheral) {
        self.peripheral = peripheral
        super.init()
        peripheral.delegate = self
        files = listFiles(in: folder, extension: "fit")
    }

    var folder: URL { deviceFolder(brand: "iGPSport", name: name) }
    var isReady: Bool { status == "Connecté" }
    var details: KeyValuePairs<String, String?> {
        ["Firmware": firmwareVersion, "Matériel": hardwareVersion, "N° de série": serialNumber]
    }

    // ponytail: dernière synchro par identifiant iOS du compteur. Le passer au numéro de série
    // si iOS change l'identifiant après un réappairage (Gadgetbridge a ce souci avec la MAC).
    private var lastSyncKey: String { "igpsport.lastSync.\(peripheral.identifier)" }
    private var lastSync: Int {
        get { UserDefaults.standard.integer(forKey: lastSyncKey) }
        set { UserDefaults.standard.set(max(newValue, lastSync), forKey: lastSyncKey) }
    }

    // MARK: - Connexion

    func didConnect() {
        status = "Connexion…"
        log("Connecté, découverte des services")
        peripheral.discoverServices(Self.services)
    }

    func forget(file: URL) { files.removeAll { $0 == file } }

    func didDisconnect() {
        log("Déconnecté")
        if isSyncing { lastSyncResult = "Déconnecté pendant la synchronisation" }
        finishRoute("Le compteur s'est déconnecté pendant l'envoi du parcours.")
        timeout?.cancel()
        sensorPolling?.cancel()
        isSearchingSensors = false
        lastTimeReply = nil
        status = "Déconnecté"
        characteristics = [:]
        outbox = []
        partial = nil
        download = nil
        pendingFiles = []
        progress = nil
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        log("Services : \((peripheral.services ?? []).map(\.uuid.uuidString).joined(separator: ", "))\(error.map { " — \($0)" } ?? "")")
        for service in peripheral.services ?? [] { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for characteristic in service.characteristics ?? [] {
            log("Caractéristique \(characteristic.uuid.uuidString) propriétés \(characteristic.properties.rawValue)")
            characteristics[characteristic.uuid] = characteristic
            if Self.receivers.contains(characteristic.uuid) {
                pendingNotifications += 1
                peripheral.setNotifyValue(true, for: characteristic)
            } else if [Self.battery, Self.firmware, Self.hardware].contains(characteristic.uuid) {
                peripheral.readValue(for: characteristic)
                if characteristic.uuid == Self.battery { peripheral.setNotifyValue(true, for: characteristic) }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard Self.receivers.contains(characteristic.uuid) else { return }
        if let error { log("Notifications refusées sur \(characteristic.uuid.uuidString) : \(error.localizedDescription)") }
        pendingNotifications -= 1
        guard pendingNotifications == 0 else { return }
        // Même séquence d'initialisation que Gadgetbridge. La première écriture chiffrée déclenche l'appairage iOS.
        send(IGPSportPacket.request(.ble, IGPSportPacket.bleBondInfo))
        send(IGPSportPacket.request(.firmware, IGPSportPacket.firmwareGetVersion))
        send(IGPSportPacket.request(.factory, IGPSportPacket.factoryBatteryGet))
        send(IGPSportPacket.request(.factory, IGPSportPacket.factorySerialGet))
        status = "Connecté"
        #if DEBUG
        // Test sans les mains : `xcrun devicectl device process launch … fr.cbrunie.sillage -sillageAutotest`
        // lit réglages et capteurs, puis synchronise, dès la connexion. Le journal dit le reste.
        if ProcessInfo.processInfo.arguments.contains("-sillageAutotest") {
            log("Autotest : réglages, capteurs, puis synchro")
            Task {
                loadSettings()
                try? await Task.sleep(for: .seconds(4))
                loadSensors()
                try? await Task.sleep(for: .seconds(4))
                log("Autotest : réglages lus = \(settings.keys.map { "\($0)" }.sorted()), capteurs = \(sensors.count)")
                sync()
            }
        }
        // Recherche de capteurs : 30 s en envoi fusionné, puis 30 s en envoi séparé (génération 2/3), capteurs réveillés.
        if ProcessInfo.processInfo.arguments.contains("-sillageSensorScan") {
            Task {
                for split in [false, true] {
                    splitSensorFraming = split
                    log("Scan capteurs, envoi \(split ? "séparé (9e + 8e)" : "fusionné")")
                    searchSensors(true)
                    try? await Task.sleep(for: .seconds(30))
                    log("Scan : \(sensors.count) enregistré(s), \(foundSensors.count) détecté(s)")
                    searchSensors(false)
                    try? await Task.sleep(for: .seconds(2))
                }
                splitSensorFraming = false
            }
        }
        #endif
    }

    private func send(_ bytes: [UInt8], to uuid: CBUUID = mainTX) {
        // Certains modèles n'ont peut-être pas le 3e service (fichiers) : on se rabat sur le principal.
        guard let characteristic = characteristics[uuid] ?? characteristics[Self.mainTX] else {
            log("Pas de caractéristique d'écriture \(uuid.uuidString)")
            return
        }
        log("→ \(characteristic.uuid.uuidString.prefix(8)) \(bytes.hex())")
        // Comme Android (donc Gadgetbridge) : sans réponse dès que la caractéristique le permet.
        // Le BSC100S refuse les écritures avec réponse (« Unknown ATT error ») alors qu'il annonce les deux.
        guard characteristic.properties.contains(.writeWithoutResponse) else {
            peripheral.writeValue(Data(bytes), for: characteristic, type: .withResponse)
            return
        }
        let chunk = peripheral.maximumWriteValueLength(for: .withoutResponse)
        for start in stride(from: 0, to: bytes.count, by: chunk) {
            outbox.append((Data(bytes[start..<min(start + chunk, bytes.count)]), characteristic))
        }
        flush()
    }

    /// File d'attente des écritures sans réponse : iOS les rejette en silence si on va plus vite que la radio.
    private var outbox: [(Data, CBCharacteristic)] = []

    private func flush() {
        while !outbox.isEmpty, peripheral.canSendWriteWithoutResponse {
            let (data, characteristic) = outbox.removeFirst()
            peripheral.writeValue(data, for: characteristic, type: .withoutResponse)
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) { flush() }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error { log("Écriture refusée sur \(characteristic.uuid.uuidString) : \(error.localizedDescription)") }
    }

    /// Relancé à chaque trame reçue pendant une synchro : si le compteur se tait 15 s, on abandonne proprement.
    private func armTimeout() {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.isSyncing else { return }
            self.log("Délai dépassé")
            self.finishSync("Le compteur ne répond plus. Réessaie, et envoie le journal si ça recommence.")
        }
    }

    private func finishSync(_ message: String) {
        timeout?.cancel()
        progress = nil
        download = nil
        pendingFiles = []
        status = isConnected ? "Connecté" : "Déconnecté"
        lastSyncResult = message
        log(message)
    }

    // MARK: - Synchronisation

    var isSyncing: Bool { progress != nil }
    private var isConnected: Bool { peripheral.state == .connected }
    /// Résultat de la dernière synchro, affiché sous le bouton.
    private(set) var lastSyncResult: String?

    func sync() {
        guard isReady, !isSyncing else { return }
        status = "Recherche des sorties…"
        progress = 0
        downloadedCount = 0
        lastSyncResult = nil
        armTimeout()
        send(IGPSportPacket.request(.cyclingData, IGPSportPacket.cyclingListGet, file: true), to: Self.fileTX)
    }

    private func receivedFileList(_ payload: [UInt8]) {
        let entries = Protobuf.decode(payload)?[3] ?? []
        pendingFiles = entries.compactMap { entry in
            guard let fields = Protobuf.decode(entry.data), let timestamp = fields[1]?.first?.int else { return nil }
            return (timestamp, fields[2]?.first?.int ?? 0)
        }.filter { $0.timestamp > lastSync }.sorted { $0.timestamp < $1.timestamp }
        armTimeout()
        log("Liste : \(entries.count) sortie(s) sur le compteur, \(pendingFiles.count) nouvelle(s)")
        requestNextFile()
    }

    private func requestNextFile() {
        guard !pendingFiles.isEmpty else {
            finishSync(downloadedCount == 0 ? "Aucune nouvelle sortie" :
                "\(downloadedCount) sortie\(downloadedCount > 1 ? "s" : "") téléchargée\(downloadedCount > 1 ? "s" : "")")
            return
        }
        let file = pendingFiles.removeFirst()
        downloadTimestamp = file.timestamp
        status = "Téléchargement (\(pendingFiles.count + 1) restante\(pendingFiles.isEmpty ? "" : "s"))…"
        progress = 0
        send(IGPSportPacket.request(.cyclingData, IGPSportPacket.cyclingFileGet, file: true) {
            $0.message(3, Protobuf([(1, file.timestamp)]))
        }, to: Self.fileTX)
    }

    /// Fichier reçu : en-tête de 20 octets, taille du protobuf sur 4 octets, protobuf `file_download`, puis le FIT.
    private func receivedFileChunk(_ bytes: [UInt8]) {
        armTimeout()
        download? += bytes
        guard let data = download else { return }
        if expectedSize == 0, data.count >= 24 {
            let pbSize = data[20..<24].reduce(0) { $0 << 8 | Int($1) }
            guard data.count >= 24 + pbSize else { return }
            let fileSize = Protobuf.decode(data[24..<24 + pbSize])?[1]?.first?.int ?? 0
            expectedSize = 24 + pbSize + fileSize
        }
        guard expectedSize > 0 else { return }
        progress = min(1, Double(data.count) / Double(expectedSize))
        guard data.count >= expectedSize else { return }

        let pbSize = data[20..<24].reduce(0) { $0 << 8 | Int($1) }
        save(Data(data[(24 + pbSize)..<expectedSize]))
        download = nil
        requestNextFile()
    }

    private func save(_ fit: Data) {
        let date = IGPSportPacket.date(garminTimestamp: downloadTimestamp)
        // Heure locale dans le nom : c'est celle que le cycliste a vue sur son compteur.
        var style = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
        style = style.dateTimeSeparator(.space).timeSeparator(.omitted)
        let url = folder.appending(path: date.formatted(style) + ".fit")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try fit.write(to: url, options: .atomic)
            files.insert(url, at: 0)
            lastSync = downloadTimestamp
            downloadedCount += 1
        } catch {
            // On ne marque pas la sortie comme synchronisée : elle sera retéléchargée la prochaine fois.
            status = "Échec de l'enregistrement : \(error.localizedDescription)"
            log(status)
        }
    }

    // MARK: - Réglages

    typealias Setting = IGPSportPacket.Setting
    /// Réglages lus sur le compteur : pour chaque groupe, les valeurs brutes de son champ dans `config_msg`.
    /// On les garde brutes pour réécrire un réglage sans perdre les champs qu'on ne connaît pas.
    private(set) var settings: [Setting: [Protobuf.Value]] = [:]

    func loadSettings() {
        guard isReady else { return }
        for setting in Setting.allCases { send(IGPSportPacket.config(setting, IGPSportPacket.configGet)) }
    }

    func save(_ setting: Setting, _ values: [Protobuf.Value]) {
        settings[setting] = values
        send(IGPSportPacket.config(setting, IGPSportPacket.configSet, values: values))
    }

    // MARK: - Capteurs

    /// Capteurs du compteur (`sensor_data_message` bruts) : enregistrés (statut 0/1) et détectés pendant une recherche (2).
    /// Comme l'app iGPSport : pas de commande « rechercher », on relit la liste (GET) toutes les 3 s tant que
    /// l'écran est ouvert, et le compteur y ajoute ce qu'il capte. EXIT en sortant de l'écran.
    private(set) var sensors: [Protobuf.Value] = []
    private(set) var foundSensors: [Protobuf.Value] = []
    private(set) var isSearchingSensors = false
    private var sensorPolling: Task<Void, Never>?
    /// Identifiants des capteurs en cours d'enregistrement, pour afficher un indicateur.
    private(set) var connectingSensors: Set<String> = []
    private(set) var sensorError: String?
    /// Envoi « génération 2/3 » de l'app iGPSport : le protobuf sur le canal 1 (9e), l'en-tête ensuite sur le canal 2 (8e).
    /// À confirmer pour le BSC100S ; le reste du protocole marche avec l'envoi fusionné.
    var splitSensorFraming = false

    func loadSensors() {
        guard isReady else { return }
        sendSensor(IGPSportPacket.sensor(.get))
    }

    /// Lit la liste une fois puis quitte l'écran capteurs du compteur (comme l'app iGPSport en sortant de la page).
    func refreshSensorSummary() {
        guard isReady, !isSearchingSensors else { return }
        loadSensors()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard let self, !self.isSearchingSensors else { return }
            self.sendSensor(IGPSportPacket.sensor(.exit))
        }
    }

    /// `false` quitte toujours l'écran capteurs du compteur (EXIT), recherche en cours ou non, comme l'app iGPSport.
    func searchSensors(_ start: Bool) {
        guard isReady, !(start && isSearchingSensors) else { return }
        isSearchingSensors = start
        sensorPolling?.cancel()
        if start {
            foundSensors = []
            sensorPolling = Task { [weak self] in
                while !Task.isCancelled, let self {
                    self.loadSensors()
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        } else {
            sendSensor(IGPSportPacket.sensor(.exit))
        }
    }

    /// Comme l'app : on renvoie type (1), radio (2) et identifiant (4) du capteur détecté, puis on relit la liste.
    func connect(sensor: Protobuf.Value) {
        let f = sensor.fields
        let key = f[4]?.first?.string ?? ""
        guard !connectingSensors.contains(key) else { return }
        connectingSensors.insert(key)
        sensorError = nil
        // Si le compteur ne l'a pas enregistré au bout de 10 s, on le dit.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.connectingSensors.remove(key) != nil else { return }
            self.sensorError = "Le compteur n'a pas enregistré \(f[5]?.first?.string.nilIfEmpty ?? key). Réveille le capteur et réessaie."
        }
        var message = Protobuf()
        for field in [1, 2, 4] { for value in f[field] ?? [] { message.append(field, value) } }
        sendSensor(IGPSportPacket.sensor(.connect, sensors: [.bytes(message.bytes)]))
        Task { try? await Task.sleep(for: .seconds(2)); loadSensors() }
    }

    /// Taille de roue d'un capteur de vitesse, comme l'app iGPSport : SET avec type, radio, identifiant,
    /// 11 = roue automatique (calibrée au GPS) et 8 = circonférence en mm.
    func setWheel(of sensor: Protobuf.Value, circumference: Int, automatic: Bool) {
        let f = sensor.fields
        var message = Protobuf()
        for field in [1, 2, 4] { for value in f[field] ?? [] { message.append(field, value) } }
        message.varint(8, UInt64(circumference))
        message.varint(11, automatic ? 1 : 0)
        // Mise à jour immédiate de la liste affichée, le compteur confirmera à la relecture.
        var updated = f
        updated[8] = [.varint(UInt64(circumference))]
        updated[11] = [.varint(automatic ? 1 : 0)]
        if let index = sensors.firstIndex(where: { $0.data == sensor.data }) { sensors[index] = .bytes(Protobuf(fields: updated).bytes) }
        sendSensor(IGPSportPacket.sensor(.set, sensors: [.bytes(message.bytes)]))
        Task { try? await Task.sleep(for: .seconds(2)); loadSensors() }
    }

    func delete(sensor: Protobuf.Value) {
        sensors.removeAll { $0.data == sensor.data }
        sendSensor(IGPSportPacket.sensor(.delete, sensors: [sensor]))
        Task { try? await Task.sleep(for: .seconds(2)); loadSensors() }
    }

    private func sendSensor(_ frame: [UInt8]) {
        guard splitSensorFraming else { return send(frame) }
        send(Array(frame[IGPSportPacket.headerSize...]))
        send(Array(frame[..<IGPSportPacket.headerSize]), to: Self.controlTX)
    }

    private func receivedSensors(_ fields: [Int: [Protobuf.Value]]) {
        let list = fields[3] ?? []
        sensors = list.filter { ($0.fields[3]?.first?.int ?? 0) != 2 }
        let savedKeys = sensors.compactMap { $0.fields[4]?.first?.string.nilIfEmpty }
        for key in savedKeys { connectingSensors.remove(key) }
        // Un capteur double radio apparaît deux fois : en ANT+ (« 47856 ») et en Bluetooth (« 47856-10 »).
        // On cache la version détectée d'un capteur déjà enregistré.
        foundSensors = list.filter { sensor in
            let f = sensor.fields
            guard (f[3]?.first?.int ?? 0) == 2 else { return false }
            let names = [f[4]?.first?.string, f[5]?.first?.string].compactMap(\.self)
            return !savedKeys.contains { key in names.contains { $0 == key || $0.hasPrefix(key + "-") } }
        }
    }

    // MARK: - Heure

    /// Le compteur réclame l'heure (trame 03 03 06) toutes les 5 s. Réponse de l'app iGPSport (OtherDelegate.timeCalibration),
    /// sur le canal 4 (6e) : back_msg{1: 3, 2: 6 (heure), 3: 2 (envoi), 9: {1: secondes Unix, 2: décalage UTC en s, 3: ms}}.
    private func sendTime() {
        let now = Date.now
        var time = Protobuf()
        time.varint(1, UInt64(now.timeIntervalSince1970))
        time.varint(2, UInt64(bitPattern: Int64(TimeZone.current.secondsFromGMT(for: now))))
        time.varint(3, UInt64(now.timeIntervalSince1970 * 1000))
        var message = Protobuf([(1, 3), (2, 6), (3, 2)])
        message.message(9, time)
        send(IGPSportPacket.frame(service: 3, subService: 6, command: 2, payload: message.bytes), to: Self.timeTX)
    }

    // MARK: - Réception

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value.map(Array.init), !value.isEmpty else { return }
        switch characteristic.uuid {
        case Self.battery: batteryLevel = Int(value[0])
        case Self.firmware: firmwareVersion = String(decoding: value, as: UTF8.self)
        case Self.hardware: hardwareVersion = String(decoding: value, as: UTF8.self)
        default: received(value, from: characteristic.uuid)
        }
    }

    private func received(_ value: [UInt8], from uuid: CBUUID) {
        if download != nil, expectedSize == 0 || download!.count < expectedSize {
            if uuid == Self.fileRX { receivedFileChunk(value) }
            return
        }
        if var buffer = partial {
            buffer += value
            partial = buffer
            if buffer.count >= IGPSportPacket.headerSize, buffer.count >= IGPSportPacket.headerSize + IGPSportPacket.payloadSize(buffer) {
                partial = nil
                handle(buffer)
            }
            return
        }
        // Le compteur réclame l'heure (03 03 06) et l'éphéméride GPS (03 03 05) toutes les 5 s : inutile de les journaliser.
        if value.count > 2, value[0] == 0x03, value[1] == 0x03 {
            if value[2] == 0x06, lastTimeReply.map({ Date.now.timeIntervalSince($0) > 60 }) ?? true {
                lastTimeReply = .now
                log("Le compteur demande l'heure : envoi")
                sendTime()
            }
            return
        }
        log("← \(uuid.uuidString.prefix(8)) \(value.hex())")
        guard value.count >= IGPSportPacket.headerSize else { return }
        if value[0] == 0x02, value[1] == IGPSportPacket.fileOperation, value[4] == IGPSportPacket.fileAdd {
            return finishRoute(value[7] == 0 ? nil : "Le compteur a refusé le parcours (code \(value[7])). "
                + "Les modèles sans carte, comme le BSC100S, n'acceptent peut-être pas d'itinéraire.")
        }
        let service = value[1], command = value[4]
        let isFileList = service == IGPSportPacket.Service.cyclingData.rawValue && command == IGPSportPacket.cyclingListSend
        // La liste peut revenir marquée « fichier » (55) comme la demande : on l'accepte dans les deux cas.
        // Le compteur envoie aussi ses réglages de lui-même (trames 03).
        let isConfig = value[0] == 0x03 && [IGPSportPacket.Service.config.rawValue, IGPSportPacket.Service.sensor.rawValue].contains(service)
        if value[0] == 0x01 || isConfig, value[3] == 0xFF || isFileList {
            if IGPSportPacket.headerSize + IGPSportPacket.payloadSize(value) > value.count {
                partial = value
            } else {
                handle(value)
            }
        } else if value[3] == 0x55, service == IGPSportPacket.Service.cyclingData.rawValue, command == IGPSportPacket.cyclingFileSend {
            download = []
            expectedSize = 0
            receivedFileChunk(value)
        }
        // ponytail: les trames 02 (accusés) et 03 autres que l'heure (éphéméride, météo, musique…) sont ignorées.
        // L'éphéméride GPS demande un fichier des serveurs iGPSport : le compteur s'en passe, il met juste plus de temps à capter.
        // À brancher avec la météo et les itinéraires.
    }

    private func handle(_ frame: [UInt8]) {
        let payload = Array(frame[IGPSportPacket.headerSize..<(IGPSportPacket.headerSize + IGPSportPacket.payloadSize(frame))])
        guard let fields = Protobuf.decode(payload) else { return }
        if [IGPSportPacket.Service.config.rawValue, IGPSportPacket.Service.sensor.rawValue].contains(frame[1]) {
            log("Message complet \(frame[1])/\(frame[2]) : \(payload.hex(limit: 1000))")
        }
        switch IGPSportPacket.Service(rawValue: frame[1]) {
        case .factory:
            // factory_msg : 3 = numéros de série, 6 = batterie (2 = pourcentage).
            if let battery = fields[6]?.first.flatMap({ Protobuf.decode($0.data) })?[2]?.first { batteryLevel = battery.int }
            if let serial = fields[3]?.first.flatMap({ Protobuf.decode($0.data) })?[1]?.first { serialNumber = serial.string }
        case .firmware:
            // firmware_msg : 3 = firmware_data_message, 1 = version MCU.
            // Sert seulement si le service standard « Device Information » n'a rien donné.
            if firmwareVersion == nil, let version = fields[3]?.first.flatMap({ Protobuf.decode($0.data) })?[1]?.first {
                firmwareVersion = String(version.int)
            }
        case .sensor:
            receivedSensors(fields)
        case .config:
            if let group = fields[2]?.first.flatMap({ Setting(rawValue: $0.int) }), let values = fields[group.field] {
                settings[group] = values
            }
        case .cyclingData where frame[4] == IGPSportPacket.cyclingListSend:
            receivedFileList(payload)
        default:
            break
        }
    }

    // MARK: - Parcours

    var acceptsCourses: Bool { true }
    var acceptsWorkouts: Bool { false }
    private var routeDone: CheckedContinuation<Void, Error>?
    private var routeTimeout: Task<Void, Never>?

    /// Envoie le GPX tel quel, comme Gadgetbridge pour un fichier .gpx, sur le canal 4 (6e).
    // ponytail: l'app iGPSport envoie son format maison CNX. Si le compteur refuse le GPX,
    // essayer `FitWriter.course` avec l'extension « fit » (aussi acceptée par Gadgetbridge).
    func send(course: Course) async throws {
        guard isReady else { throw PlanError("Le compteur n'est pas connecté.") }
        guard routeDone == nil, !isSyncing else { throw PlanError("Le compteur est occupé. Réessaie dans un instant.") }
        let gpx: [UInt8]
        do { gpx = try [UInt8](Data(contentsOf: course.url)) } catch { throw PlanError("Impossible de lire le fichier GPX : \(error.localizedDescription)") }
        log("Envoi du parcours « \(course.name) » : \(gpx.count) octets de GPX")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            routeDone = continuation
            send(IGPSportPacket.routeUpload(name: course.name, extension: "gpx", file: gpx, id: Int.random(in: 0...Int(Int32.max))),
                 to: Self.timeTX)
            // Une fois tout parti, le compteur a 30 s pour répondre.
            routeTimeout = Task { [weak self] in
                while let self, !self.outbox.isEmpty, !Task.isCancelled { try? await Task.sleep(for: .seconds(1)) }
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }
                self?.finishRoute("Le compteur n'a pas confirmé la réception du parcours.")
            }
        }
    }

    func send(workout: Workout) async throws { throw PlanError("Ce compteur ne reçoit pas d'entraînements.") }

    private func finishRoute(_ error: String?) {
        guard let done = routeDone else { return }
        routeTimeout?.cancel()
        routeDone = nil
        log(error ?? "Parcours reçu par le compteur")
        if let error { done.resume(throwing: PlanError(error)) } else { done.resume() }
    }
}
