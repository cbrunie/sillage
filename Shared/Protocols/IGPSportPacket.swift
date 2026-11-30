import Foundation

/// Format des trames iGPSport, porté de Gadgetbridge (service/devices/igpsport).
/// En-tête de 20 octets puis un message protobuf :
/// `[0] type · [1] service · [2] sous-service · [3] FF normal / 55 fichier · [4] commande · [5] sous-commande ·
///  [7-8] taille du message · [9] CRC8 du message · [10] 01 · [19] CRC8 de l'en-tête`
nonisolated enum IGPSportPacket {
    static let headerSize = 20

    // Valeurs de `service_type_index` (Common.proto).
    enum Service: UInt8 { case firmware = 4, cyclingData = 6, ble = 10, factory = 11, config = 12, sensor = 14 }

    /// Capteurs (Sensor.proto) : `sensor_message` = 1 service, 2 opération, 3 liste de `sensor_data_message`
    /// (1 type, 2 radio BLE/ANT+, 3 état, 4 identifiant, 5 nom, 6 signal, 7 batterie, 8 roue, 9 manivelle).
    // ponytail: le déroulé (QUERY lance la recherche, SEND renvoie les trouvailles, CONNECT enregistre) est déduit
    // des noms des opérations, aucune trame réelle ne le confirme. Le journal dira si le compteur suit.
    enum SensorOperation: UInt8 { case get = 1, set = 2, delete = 3, connect = 4, send = 5, exit = 6, sync = 8, query = 9 }

    static func sensor(_ operation: SensorOperation, sensors: [Protobuf.Value] = []) -> [UInt8] {
        var message = Protobuf([(1, Int(Service.sensor.rawValue)), (2, Int(operation.rawValue))])
        for sensor in sensors { message.append(3, sensor) }
        return frame(service: Service.sensor.rawValue, command: operation.rawValue, payload: message.bytes)
    }

    /// Groupes de réglages (`CONFIG_SERVICE_TYPE`) et le champ de `config_msg` qui porte leurs valeurs.
    /// Schéma repris des classes protobuf de l'app iGPSport embarquées dans Gadgetbridge (proto/igpsport/Config.java).
    enum Setting: Int, CaseIterable {
        case user = 1, bike = 3, unit = 4, language = 5, sound = 17, backlight = 20, alarm = 48, lap = 49, auto = 50, altitude = 52

        var field: Int {
            switch self {
            case .user: 4
            case .bike: 6
            case .unit: 7
            case .language: 12
            case .backlight: 13
            case .alarm: 21
            case .lap: 22
            case .auto: 23
            case .sound: 25
            case .altitude: 9
            }
        }
    }

    static let configSet: UInt8 = 1, configGet: UInt8 = 2

    /// `config_msg` : 1 service, 2 groupe, 3 opération, puis les valeurs du groupe dans son champ.
    static func config(_ setting: Setting, _ operation: UInt8, values: [Protobuf.Value] = []) -> [UInt8] {
        var message = Protobuf([(1, Int(Service.config.rawValue)), (2, setting.rawValue), (3, Int(operation))])
        for value in values { message.append(setting.field, value) }
        return frame(service: Service.config.rawValue, subService: UInt8(setting.rawValue), command: operation, payload: message.bytes)
    }

    // Opérations, propres à chaque service.
    static let bleBondInfo: UInt8 = 1
    static let firmwareGetVersion: UInt8 = 1
    static let factorySerialGet: UInt8 = 1, factoryBatteryGet: UInt8 = 6
    static let cyclingListGet: UInt8 = 1, cyclingListSend: UInt8 = 2, cyclingFileGet: UInt8 = 3, cyclingFileSend: UInt8 = 4

    /// Tous les messages iGPSport commencent par `1: service_type, 2: operate_type`.
    static func request(_ service: Service, _ operation: UInt8, file: Bool = false,
                        extra: (inout Protobuf) -> Void = { _ in }) -> [UInt8] {
        var message = Protobuf([(1, Int(service.rawValue)), (2, Int(operation))])
        extra(&message)
        return frame(service: service.rawValue, command: operation, payload: message.bytes, file: file)
    }

    static func frame(service: UInt8, subService: UInt8 = 0xFF, command: UInt8, payload: [UInt8], file: Bool = false) -> [UInt8] {
        var header = [UInt8](repeating: 0xFF, count: headerSize)
        header[0] = 0x01
        header[1] = service
        header[2] = subService
        header[3] = file ? 0x55 : 0xFF
        header[4] = command
        header[7] = UInt8(payload.count >> 8 & 0xFF)
        header[8] = UInt8(payload.count & 0xFF)
        header[9] = crc8(payload)
        header[10] = 0x01
        header[19] = crc8(header[0..<19])
        return header + payload
    }

    /// CRC-8/MAXIM (polynôme réfléchi 0x8C), comme `CheckSums.getCRC8` de Gadgetbridge.
    static func crc8(_ bytes: some Sequence<UInt8>) -> UInt8 {
        var crc: UInt8 = 0
        for var byte in bytes {
            for _ in 0..<8 {
                let mix = (crc ^ byte) & 1
                crc >>= 1
                if mix != 0 { crc ^= 0x8C }
                byte >>= 1
            }
        }
        return crc
    }

    /// Envoi d'un itinéraire (IGPSportRoutesManager.uploadRoute + craftFileData) : `general_file_operation`
    /// {1 service FILE_OPERATION (21), 2 ADD (3), 3 ROUTE_PLAN (2), 4 taille, 5 identifiant, 6 nom, 7 extension}.
    /// En-tête marqué AA, sans taille ni CRC de message, puis la taille du protobuf (4 octets gros-boutistes),
    /// le protobuf et le fichier. Le compteur répond `02 15 … 03 …` avec le statut à l'octet 7 (0 = accepté).
    static let fileOperation: UInt8 = 21, fileAdd: UInt8 = 3

    static func routeUpload(name: String, extension ext: String, file: [UInt8], id: Int) -> [UInt8] {
        var message = Protobuf([(1, Int(fileOperation)), (2, Int(fileAdd)), (3, 2), (4, file.count), (5, id)])
        message.lengthDelimited(6, Array(name.utf8))
        message.lengthDelimited(7, Array(ext.utf8))
        var header = [UInt8](repeating: 0xFF, count: headerSize)
        header[0] = 0x01
        header[1] = fileOperation
        header[3] = 0xAA
        header[4] = fileAdd
        header[7] = 0; header[8] = 0; header[9] = 0
        header[10] = 0x01
        header[19] = crc8(header[0..<19])
        let size = message.bytes.count
        return header + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: size >> $0) } + message.bytes + file
    }

    /// Taille du message annoncée par l'en-tête (octets 7-8, gros-boutiste).
    static func payloadSize(_ frame: [UInt8]) -> Int { Int(frame[7]) << 8 | Int(frame[8]) }

    /// Les horodatages iGPSport sont ceux de Garmin/FIT : secondes depuis le 31/12/1989 UTC.
    static func date(garminTimestamp: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(garminTimestamp + 631_065_600)) }

    #if DEBUG
    static func selfCheck() {
        // Trame relevée par Gadgetbridge (commentaire de craftData) : 010C14FF02FFFF00064A01FFFFFFFFFFFFFFFFF0 080C10141802
        let sample = frame(service: 0x0C, subService: 0x14, command: 0x02, payload: [0x08, 0x0C, 0x10, 0x14, 0x18, 0x02])
        let expected: [UInt8] = [0x01, 0x0C, 0x14, 0xFF, 0x02, 0xFF, 0xFF, 0x00, 0x06, 0x4A, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                 0xFF, 0xFF, 0xFF, 0xF0, 0x08, 0x0C, 0x10, 0x14, 0x18, 0x02]
        assert(sample == expected, "trame iGPSport")
        // C'est une lecture du rétroéclairage (config 12, groupe 20, GET).
        assert(config(.backlight, configGet) == expected, "lecture de réglage")
        var user = Protobuf([(1, 1), (2, 725)])
        user.lengthDelimited(8, Array("abc".utf8))
        let edited = Protobuf(fields: Protobuf.decode(user.bytes)!.merging([2: [.varint(700)]]) { $1 })
        assert(Protobuf.decode(edited.bytes)?[2]?.first?.int == 700 && Protobuf.decode(edited.bytes)?[8]?.first?.string == "abc",
               "réécriture d'un champ sans perdre les autres")
        assert(Protobuf([(1, 12), (2, 20), (3, 2)]).bytes == [0x08, 0x0C, 0x10, 0x14, 0x18, 0x02], "protobuf varint")

        var list = Protobuf([(1, 6), (2, 2)])
        list.message(3, Protobuf([(1, 1_092_299_406), (2, 300)]))
        let fields = Protobuf.decode(list.bytes)
        let file = fields?[3]?.first.flatMap { Protobuf.decode($0.data) }
        assert(file?[1]?.first?.int == 1_092_299_406 && file?[2]?.first?.int == 300, "protobuf sous-message")
        assert(date(garminTimestamp: 0) == ISO8601DateFormatter().date(from: "1989-12-31T00:00:00Z"), "époque Garmin")

        // Trame relevée par Gadgetbridge (commentaire de craftFileData) : itinéraire « test akadem », 2887 octets.
        let route = routeUpload(name: "test akadem", extension: "cnx", file: [UInt8](repeating: 0, count: 2887), id: 1_127_782)
        let routeHead: [UInt8] = [0x01, 0x15, 0xFF, 0xAA, 0x03, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
                                  0xFF, 0xFF, 0xFF, 0x57, 0x00, 0x00, 0x00, 0x1F, 0x08, 0x15, 0x10, 0x03, 0x18, 0x02, 0x20, 0xC7,
                                  0x16, 0x28, 0xE6, 0xEA, 0x44, 0x32, 0x0B] + Array("test akadem".utf8) + [0x3A, 0x03] + Array("cnx".utf8)
        assert(Array(route.prefix(routeHead.count)) == routeHead && route.count == routeHead.count + 2887, "envoi d'itinéraire")
    }
    #endif
}
