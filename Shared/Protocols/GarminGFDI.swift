import Foundation

/// Protocole GFDI de Garmin, porté de Gadgetbridge (service/devices/garmin) : messages
/// `[taille u16][type u16][corps][CRC u16]` en petit-boutiste, encadrés en COBS, transportés sur BLE
/// par le « multi-link » (ML, un octet de canal devant chaque paquet) ou directement (GFDI v0/v1).
nonisolated enum GFDI {
    // Types de message (GFDIMessage.GarminMessage).
    static let response = 5000, downloadRequest = 5002, uploadRequest = 5003, fileTransferData = 5004, createFile = 5005, filter = 5007,
               setFileFlag = 5008, fileAvailable = 5009, fitDefinition = 5011, fitData = 5012, weatherRequest = 5014,
               batteryStatus = 5023, deviceInformation = 5024, deviceSettings = 5026, systemEvent = 5030,
               supportedFileTypes = 5031, notificationControl = 5034, notificationSubscription = 5036,
               synchronization = 5037, findMyPhone = 5039, findMyPhoneCancel = 5040, musicControl = 5041,
               musicControlCapabilities = 5042, protobufRequest = 5043, protobufResponse = 5044,
               musicControlEntityUpdate = 5049, configuration = 5050, currentTimeRequest = 5052, authNegotiation = 5101

    // Statuts (GFDIMessage.Status).
    static let ack: UInt8 = 0, unsupported: UInt8 = 2

    // Événements système (SystemEventMessage.GarminSystemEventType).
    static let syncComplete: UInt8 = 0, pairComplete: UInt8 = 4, syncReady: UInt8 = 8,
               setupWizardComplete: UInt8 = 14, timeUpdated: UInt8 = 16

    // MARK: - Octets

    /// Entier petit-boutiste sur `size` octets (les négatifs en complément à deux, comme Java).
    static func le(_ value: Int, _ size: Int) -> [UInt8] {
        (0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    static func string(_ s: String) -> [UInt8] {
        let bytes = Array(s.utf8.prefix(255))
        return [UInt8(bytes.count)] + bytes
    }

    nonisolated struct Reader {
        let bytes: [UInt8]
        var i = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        mutating func int(_ size: Int) -> Int {
            defer { i += size }
            guard i + size <= bytes.count else { return 0 }
            return (0..<size).reduce(0) { $0 | Int(bytes[i + $1]) << (8 * $1) }
        }

        mutating func string() -> String {
            let n = int(1)
            defer { i += n }
            guard i + n <= bytes.count else { return "" }
            return String(decoding: bytes[i..<i + n], as: UTF8.self)
        }

        var rest: [UInt8] { i < bytes.count ? Array(bytes[i...]) : [] }
    }

    // MARK: - CRC et COBS

    /// CRC-16 de Garmin (ChecksumCalculator), traité par quartets.
    static func crc(_ bytes: some Sequence<UInt8>, seed: UInt16 = 0) -> UInt16 {
        let table: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
                               0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]
        var crc = seed
        for b in bytes {
            crc = (crc >> 4 & 0x0FFF) ^ table[Int(crc & 15)] ^ table[Int(b & 15)]
            crc = (crc >> 4 & 0x0FFF) ^ table[Int(crc & 15)] ^ table[Int(b >> 4)]
        }
        return crc
    }

    /// COBS façon Garmin (CobsCoDec.encode) : un 0 devant, un 0 derrière.
    static func cobsEncode(_ data: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0]
        var pos = 0, lastWasZero = false
        while pos < data.count {
            var start = pos, zeroIndex = pos
            while pos < data.count {
                pos += 1
                if data[pos - 1] == 0 { break }
                zeroIndex += 1
            }
            lastWasZero = pos > zeroIndex
            var size = zeroIndex - start
            while size >= 0xFE {
                out.append(0xFF)
                out += data[start..<start + 0xFE]
                size -= 0xFE
                start += 0xFE
            }
            out.append(UInt8(size + 1))
            out += data[start..<start + size]
        }
        if lastWasZero { out.append(1) }
        out.append(0)
        return out
    }

    /// Décode le contenu d'une trame COBS (sans les 0 de début et de fin).
    static func cobsDecode(_ frame: [UInt8]) -> [UInt8]? {
        var out: [UInt8] = [], i = 0
        while i < frame.count {
            let code = Int(frame[i])
            i += 1
            if code == 0 { break }
            guard i + code - 1 <= frame.count else { return nil }
            out += frame[i..<i + code - 1]
            i += code - 1
            if code != 0xFF, i < frame.count { out.append(0) }
        }
        return out
    }

    /// Réassemble les trames COBS reçues par morceaux.
    nonisolated struct CobsDecoder {
        var buffer: [UInt8] = []

        mutating func feed(_ bytes: some Sequence<UInt8>) -> [[UInt8]] {
            buffer += bytes
            var messages: [[UInt8]] = []
            while let start = buffer.firstIndex(of: 0) {
                buffer.removeFirst(start)
                guard let end = buffer.dropFirst().firstIndex(of: 0) else { return messages }
                if end == 1 { buffer.removeFirst(); continue }
                if let message = cobsDecode(Array(buffer[1..<end])) { messages.append(message) }
                buffer.removeFirst(end + 1)
            }
            buffer = []
            return messages
        }
    }

    // MARK: - Messages

    /// Ajoute la taille et le CRC : `[taille][type][corps][CRC]`.
    static func message(_ type: Int, _ body: [UInt8] = []) -> [UInt8] {
        let packet = le(body.count + 6, 2) + le(type, 2) + body
        return packet + le(Int(crc(packet)), 2)
    }

    /// Vérifie taille et CRC, renvoie le type et le corps. Les types « compacts » (bit 15) deviennent 5000 + n.
    static func parse(_ packet: [UInt8]) -> (type: Int, body: [UInt8])? {
        guard packet.count >= 6, Int(packet[0]) | Int(packet[1]) << 8 == packet.count,
              crc(packet.dropLast(2)) == UInt16(packet[packet.count - 2]) | UInt16(packet[packet.count - 1]) << 8
        else { return nil }
        var type = Int(packet[2]) | Int(packet[3]) << 8
        if type & 0x8000 != 0 { type = (type & 0xFF) + 5000 }
        return (type, Array(packet[4..<packet.count - 2]))
    }

    /// Réponse `RESPONSE` à un message reçu : type d'origine, statut, puis le reste propre à chaque message.
    static func status(_ original: Int, _ status: UInt8 = ack, _ extra: [UInt8] = []) -> [UInt8] {
        message(response, le(original, 2) + [status] + extra)
    }

    nonisolated struct DeviceInfo {
        var protocolVersion = 0, productNumber = 0, unitNumber = 0, softwareVersion = 0, maxPacketSize = 0
        var bluetoothName = "", deviceName = "", deviceModel = ""

        init(_ body: [UInt8]) {
            var r = Reader(body)
            protocolVersion = r.int(2)
            productNumber = r.int(2)
            unitNumber = r.int(4)
            softwareVersion = r.int(2)
            maxPacketSize = r.int(2)
            bluetoothName = r.string()
            deviceName = r.string()
            deviceModel = r.string()
            // ponytail: suivent l'adresse Bluetooth classique (pour RFCOMM, inaccessible sur iOS) et un octet inconnu.
        }

        var firmware: String { String(format: "%d.%02d", softwareVersion / 100, softwareVersion % 100) }
    }

    /// Réponse à DEVICE_INFORMATION : ce que l'on dit de nous à la montre.
    static func deviceInformationReply(incomingProtocol: Int, softwareVersion: Int = 7791, hostName: String = "Sillage",
                                       manufacturer: String = "Apple", model: String = "iPhone") -> [UInt8] {
        status(deviceInformation, ack, le(150, 2) + le(-1, 2) + le(-1, 4) + le(softwareVersion, 2) + le(-1, 2)
            + string(hostName) + string(manufacturer) + string(model) + [incomingProtocol / 100 == 1 ? 1 : 0])
    }

    /// Nos capacités (GarminCapability.OUR_CAPABILITIES), 129 bits.
    /// Gadgetbridge annonce tout sauf l'éphéméride GPS (28), LiveTrack (22, 23) et CAPABILITY_104…111, 114…119.
    // ponytail: on retire aussi GNCS (6), SMS (51), contrôles musique (7, 52) et météo (26, 27) : sur iPhone
    // la montre passe par ANCS/AMS, et on ne sert pas la météo. À vérifier sur une vraie montre ;
    // si elle boude, remettre ces bits.
    static let capabilities: [UInt8] = {
        let removed: Set<Int> = [6, 7, 22, 23, 26, 27, 28, 51, 52, 104, 105, 106, 107, 108, 109, 110, 111,
                                 114, 115, 116, 117, 118, 119]
        var bytes = [UInt8](repeating: 0, count: 17)
        for bit in 0..<129 where !removed.contains(bit) { bytes[bit / 8] |= 1 << (bit % 8) }
        return bytes
    }()

    static func configurationMessage() -> [UInt8] { message(configuration, [UInt8(capabilities.count)] + capabilities) }

    /// Réponse à CURRENT_TIME_REQUEST : heure Garmin, décalage, prochains changements d'heure.
    static func currentTimeReply(referenceID: Int, now: Date = .now, timeZone: TimeZone = .current) -> [UInt8] {
        let next = timeZone.nextDaylightSavingTimeTransition(after: now)
        let after = next.flatMap { timeZone.nextDaylightSavingTimeTransition(after: $0) }
        return status(currentTimeRequest, ack, le(referenceID, 4) + le(garminTime(now), 4)
            + le(timeZone.secondsFromGMT(for: now), 4) + le(after.map(garminTime) ?? 0, 4) + le(next.map(garminTime) ?? 0, 4))
    }

    static func systemEventMessage(_ event: UInt8) -> [UInt8] { message(systemEvent, [event, 0]) }

    /// Réglages envoyés à l'init (sendDeviceSettings) : envoi auto activé, météo et alertes désactivées.
    // ponytail: Gadgetbridge active la météo ; on ne la sert pas.
    static func deviceSettingsMessage() -> [UInt8] { message(deviceSettings, [3, 6, 1, 1, 7, 1, 0, 8, 1, 0]) }

    /// Demande de téléchargement : index, offset 0, type NEW, graine CRC 0, taille 0, drapeaux 0.
    static func downloadRequestMessage(index: Int) -> [UInt8] {
        message(downloadRequest, le(index, 2) + le(0, 4) + [1] + le(0, 2) + le(0, 4) + [0])
    }

    static func fileTransferAck(offset: Int) -> [UInt8] { status(fileTransferData, ack, [0] + le(offset, 4)) }

    /// CREATE_FILE (CreateFileMessage) : taille, type FIT 128 / sous-type, index 0, masque de numéro FFFF,
    /// chemin vide, identifiant aléatoire. La montre répond avec l'index attribué.
    static func createFileMessage(size: Int, subType: Int) -> [UInt8] {
        message(createFile, le(size, 4) + [128, UInt8(subType)] + le(0, 2) + [0, 0] + le(0xFFFF, 2) + le(0, 2)
            + le(Int.random(in: .min ... .max), 8))
    }

    /// UPLOAD_REQUEST : index, taille, offset 0, graine CRC 0.
    static func uploadRequestMessage(index: Int, size: Int) -> [UInt8] {
        message(uploadRequest, le(index, 2) + le(size, 4) + le(0, 4) + le(0, 2))
    }

    /// FILE_TRANSFER_DATA sortant : drapeaux, CRC cumulé jusqu'à la fin du morceau, offset, données.
    static func fileTransferDataMessage(_ chunk: [UInt8], offset: Int, crc: UInt16) -> [UInt8] {
        message(fileTransferData, [0] + le(Int(crc), 2) + le(offset, 4) + chunk)
    }

    /// Marque un fichier comme archivé (= déjà envoyé) sur la montre.
    static func archiveMessage(index: Int) -> [UInt8] { message(setFileFlag, le(index, 2) + [0x10]) }

    /// FILTER « seulement les nouveaux » (ONLY_NEW_3), réponse à une demande de synchro de la montre.
    static func filterMessage() -> [UInt8] { message(filter, [3]) }

    /// Requête protobuf non découpée (les nôtres sont minuscules).
    static func protobufMessage(requestID: Int, _ payload: [UInt8]) -> [UInt8] {
        message(protobufRequest, le(requestID, 2) + le(0, 4) + le(payload.count, 4) + le(payload.count, 4) + payload)
    }

    /// Statut d'un message protobuf reçu : `kept` = gardé et compris, sinon rejeté (UNKNOWN_REQUEST_ID).
    static func protobufStatus(_ type: Int, requestID: Int, offset: Int, kept: Bool) -> [UInt8] {
        status(type, ack, le(requestID, 2) + le(offset, 4) + (kept ? [0, 0] : [1, 100]))
    }

    /// Smart { device_status_service (8) { remote_device_battery_status_request (2) {} } }
    static let batteryRequest: [UInt8] = [0x42, 0x02, 0x12, 0x00]

    /// Niveau de batterie dans Smart.device_status_service.remote_device_battery_status_response.current_battery_level.
    static func batteryLevel(smart: [Int: [Protobuf.Value]]) -> Int? {
        guard let service = smart[8]?.first.flatMap({ Protobuf.decode($0.data) }),
              let response = service[3]?.first.flatMap({ Protobuf.decode($0.data) }) else { return nil }
        return response[2]?.first?.int
    }

    // MARK: - Fichiers

    nonisolated struct DirectoryEntry {
        var index = 0, dataType = 0, subType = 0, number = 0, specificFlags = 0, flags = 0, size = 0, timestamp = 0

        init(index: Int = 0) { self.index = index }

        init(_ r: inout Reader) {
            index = r.int(2)
            dataType = r.int(1)
            subType = r.int(1)
            number = r.int(2)
            specificFlags = r.int(1)
            flags = r.int(1)
            size = r.int(4)
            timestamp = r.int(4)
        }

        var isFit: Bool { dataType == 128 }
        /// Ce que Gadgetbridge télécharge par défaut (`FILETYPE.pull`), limité aux fichiers FIT.
        var isPulled: Bool { isFit && GFDI.fitTypes[subType] != nil && !(index == 0 && number == 0 && size == 0 && timestamp == 0) }
        var isActivity: Bool { isFit && subType == 4 }
        var typeName: String { GFDI.fitTypes[subType] ?? "FIT_\(subType)" }
        /// Identifiant stable, comme le chemin de sortie de Gadgetbridge (type, date, index).
        var key: String { "\(dataType)/\(subType)/\(index)/\(timestamp)" }
    }

    /// Répertoire de la montre : entrées de 16 octets.
    static func directory(_ data: [UInt8]) -> [DirectoryEntry] {
        var r = Reader(data)
        return (0..<data.count / 16).map { _ in DirectoryEntry(&r) }
    }

    /// Sous-types FIT (128/x) que Gadgetbridge récupère (`pull = true` dans FileType).
    // ponytail: les fichiers non FIT tirés par Gadgetbridge (255/244…248 : rapports d'erreur, KPI…) sont ignorés.
    static let fitTypes: [Int: String] = [
        4: "ACTIVITY", 9: "WEIGHT", 15: "MONITOR_A", 28: "MONITOR_DAILY", 32: "MONITOR", 35: "SEGMENT_LIST",
        38: "SCORE", 41: "CHANGELOG", 44: "METRICS", 49: "SLEEP", 52: "USER_BEHAVIOR_LOG", 57: "SPORTS_BACKUP",
        58: "DEVICE_58", 61: "ECG", 66: "FIT_TYPE_66", 68: "HRV_STATUS", 70: "HSA", 71: "COM_ACT", 72: "FBT_BACKUP",
        73: "SKIN_TEMP", 74: "FBT_PTD_BACKUP", 77: "SCHEDULE", 79: "SLP_DISR", 82: "AREA_COURSES",
    ]

    /// Demande de synchro de la montre : y donner suite si elle concerne entraînements (3), activités (5),
    /// résumés (21), sommeil (26), ou si elle est manuelle (type 0).
    static func syncShouldProceed(_ body: [UInt8]) -> Bool {
        var r = Reader(body)
        let type = r.int(1), size = r.int(1)
        guard size == 4 || size == 8 else { return false }
        let mask = r.int(size)
        return type == 0 || [3, 5, 21, 26].contains { mask & 1 << $0 != 0 }
    }

    // MARK: - Multi-link (canal 0 = gestion des canaux)

    static let clientID = 2  // GADGETBRIDGE_CLIENT_ID
    static let gfdiService = 1

    // Tampon de 13 octets dont le dernier reste à 0, comme Gadgetbridge.
    static func closeAllServices() -> [UInt8] { [0, 5] + le(clientID, 8) + [0, 0, 0] }

    // ponytail: on enregistre GFDI sans le mode fiable « MLR » (Gadgetbridge le demande par défaut, avec une
    // option pour le couper). Le lien BLE est déjà fiable ; porter MlrCommunicator si des transferts décrochent.
    static func registerService(_ service: Int = gfdiService) -> [UInt8] { [0, 0] + le(clientID, 8) + le(service, 2) + [0] }

    // MARK: - Temps

    static let epochOffset = 631_065_600  // 31/12/1989 UTC
    static func garminTime(_ date: Date) -> Int { Int(date.timeIntervalSince1970) - epochOffset }
    static func date(garminTime: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(garminTime + epochOffset)) }

    #if DEBUG
    static func selfCheck() {
        func hex(_ s: String) -> [UInt8] {
            stride(from: 0, to: s.count, by: 2).map { UInt8(s.dropFirst($0).prefix(2), radix: 16)! }
        }
        // CobsCoDecTest : DEVICE_INFORMATION d'une Instinct 2S, reçue en trois morceaux.
        let encoded = hex("00022C04A0139623310F684C1BCA840508020B496E7374696E637420325308496E7374696E6374023253010304B800")
        let decoded = hex("2C00A0139600310F684C1BCA840508020B496E7374696E637420325308496E7374696E6374023253000004B8")
        var cobs = CobsDecoder()
        assert(cobs.feed(encoded[0..<19]).isEmpty && cobs.feed(encoded[19..<38]).isEmpty, "COBS partiel")
        assert(cobs.feed(encoded[38...]) == [decoded], "COBS décodage")
        assert(cobsEncode(decoded) == encoded, "COBS encodage")
        assert(cobsEncode([1, 2, 0, 3]) == [0, 3, 1, 2, 2, 3, 0], "COBS zéro")

        // Même message : taille, CRC et contenu.
        guard let (type, body) = parse(decoded) else { return assertionFailure("CRC GFDI") }
        let info = DeviceInfo(body)
        assert(type == deviceInformation && info.protocolVersion == 150 && info.productNumber == 3889
               && info.unitNumber == 3_390_786_664 && info.firmware == "14.12" && info.maxPacketSize == 520
               && info.bluetoothName == "Instinct 2S" && info.deviceName == "Instinct" && info.deviceModel == "2S",
               "DEVICE_INFORMATION")

        // CobsCoDecTest : la réponse de Gadgetbridge à DEVICE_INFORMATION (hôte « larj », SW 81.03).
        let reply = hex("2b008813a013009600ffffffffffffa71fffff046c61726a07756e6b6e6f776e0758512d4343373201f9cf")
        assert(deviceInformationReply(incomingProtocol: 150, softwareVersion: 8103, hostName: "larj",
                                      manufacturer: "unknown", model: "XQ-CC72") == reply, "réponse DEVICE_INFORMATION")

        // CommunicatorV2Test : fermeture des canaux, et réponse d'enregistrement GFDI (canal 2) d'un Forerunner 235.
        assert(closeAllServices() == hex("00050200000000000000000000"), "CLOSE_ALL")
        assert(registerService() == hex("00000200000000000000010000"), "REGISTER GFDI")
        let registered = hex("0001020000000000000001000002")
        assert(registered[1] == 1 && registered[10] == 1 && registered[12] == 0 && registered[13] == 2, "REGISTER_ML_RESP")

        // Protobuf de la demande de batterie, et répertoire d'une entrée (activité n° 5).
        assert(Protobuf.decode(batteryRequest)?[8]?.first.flatMap { Protobuf.decode($0.data) }?[2] != nil, "protobuf batterie")
        let entry = directory(le(5, 2) + [128, 4] + le(1, 2) + [0, 0] + le(1234, 4) + le(1_000_000_000, 4))
        assert(entry.count == 1 && entry[0].isActivity && entry[0].isPulled && entry[0].size == 1234, "répertoire")
        assert(date(garminTime: 0) == ISO8601DateFormatter().date(from: "1989-12-31T00:00:00Z"), "époque Garmin")
    }
    #endif
}
