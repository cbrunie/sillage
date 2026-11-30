import Foundation

/// Mode démonstration : il remplace les vrais appareils par des appareils fictifs (états, batterie et synchro simulés),
/// pour voir à quoi ressemblent les marques et les sports qu'on n'a pas sous la main. Leurs activités sont de vrais fichiers (FIT, plongée JSON) générés dans Documents/Démo : elles passent par
/// exactement le même chemin que les vraies (liste, filtres, cartes, graphiques, suppression).
@Observable
final class Demo {
    static let shared = Demo()
    private static let key = "demo.enabled"
    private(set) var devices: [DemoDevice] = []

    /// Captures App Store : la démo sans ses signes (pastille, « Quitter la démo »). Lancement avec `-sillageScreenshots`.
    #if DEBUG
    static let isScreenshotMode = ProcessInfo.processInfo.arguments.contains("-sillageScreenshots")
    #else
    static let isScreenshotMode = false
    #endif
    /// Faut-il montrer que la démo est active ?
    var showsBadge: Bool { isOn && !Self.isScreenshotMode }

    var isOn: Bool {
        get { !devices.isEmpty }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.key)
            devices = newValue ? DemoDevice.all() : []
            PlanStore.shared.reload()
        }
    }

    private init() {
        if UserDefaults.standard.bool(forKey: Self.key) { devices = DemoDevice.all() }
    }
}

@Observable
final class DemoDevice: Device, BikeComputer, PlanReceiver {
    enum Kind { case igpsport, shearwater, garminWatch, garminEdge }

    let identifier: UUID
    let kind: Kind
    let name: String
    private(set) var status = "Connecté"
    let isReady = true
    let batteryLevel: Int?
    private(set) var progress: Double?
    private let model: String, firmware: String, serial: String
    private(set) var files: [URL]

    var details: KeyValuePairs<String, String?> { ["Modèle": model, "Firmware": firmware, "N° de série": serial] }

    /// Synchro simulée : une barre qui avance, puis rien de nouveau.
    func sync() {
        guard progress == nil else { return }
        Task {
            status = "Téléchargement…"
            for step in 0...20 {
                progress = Double(step) / 20
                try? await Task.sleep(for: .milliseconds(60))
            }
            progress = nil
            status = "Connecté"
        }
    }
    func forget(file: URL) { files.removeAll { $0 == file } }

    // MARK: - Parcours et entraînements simulés

    var acceptsCourses: Bool { kind != .shearwater }
    var acceptsWorkouts: Bool { kind == .garminWatch }
    func send(course: Course) async throws { try await simulateSending() }
    func send(workout: Workout) async throws { try await simulateSending() }

    private func simulateSending() async throws {
        status = "Envoi…"
        defer { status = "Connecté" }
        try await Task.sleep(for: .seconds(1.5))
    }

    // MARK: - Compteur fictif (BSC300T, Edge) : réglages et capteurs en mémoire

    typealias Setting = IGPSportPacket.Setting
    var hasBikeFeatures: Bool { kind == .igpsport || kind == .garminEdge }
    private(set) var settings: [Setting: [Protobuf.Value]] = DemoDevice.sampleSettings
    private(set) var sensors: [Protobuf.Value] = [
        DemoDevice.sensor(type: 1, radio: 2, status: 1, key: "820584", battery: 100),
        DemoDevice.sensor(type: 5, radio: 2, status: 1, key: "47856", battery: 80),
        DemoDevice.sensor(type: 6, radio: 2, status: 0, key: "63732", battery: 65, wheel: 2105),
    ]
    private(set) var foundSensors: [Protobuf.Value] = []
    private(set) var isSearchingSensors = false
    private(set) var connectingSensors: Set<String> = []
    let sensorError: String? = nil

    func loadSettings() {}
    func save(_ setting: Setting, _ values: [Protobuf.Value]) { settings[setting] = values }
    func loadSensors() {}
    func refreshSensorSummary() {}

    /// La recherche « trouve » un capteur de puissance et un radar au bout de deux secondes.
    func searchSensors(_ start: Bool) {
        isSearchingSensors = start
        foundSensors = []
        guard start else { return }
        Task {
            try? await Task.sleep(for: .seconds(2))
            guard isSearchingSensors else { return }
            foundSensors = [DemoDevice.sensor(type: 3, radio: 1, status: 2, key: "cb:36:3a:a6:74:f3", name: "Assioma DUO", battery: 90),
                            DemoDevice.sensor(type: 12, radio: 1, status: 2, key: "d6:75:ba:43:53:3f", name: "Varia RTL515", battery: 70)]
                .filter { new in !sensors.contains { $0.fields[4]?.first?.string == new.fields[4]?.first?.string } }
        }
    }

    func connect(sensor: Protobuf.Value) {
        let key = sensor.fields[4]?.first?.string ?? ""
        connectingSensors.insert(key)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            var fields = sensor.fields
            fields[3] = [.varint(1)]
            sensors.append(.bytes(Protobuf(fields: fields).bytes))
            foundSensors.removeAll { $0.fields[4]?.first?.string == key }
            connectingSensors.remove(key)
        }
    }

    func delete(sensor: Protobuf.Value) { sensors.removeAll { $0.data == sensor.data } }

    func setWheel(of sensor: Protobuf.Value, circumference: Int, automatic: Bool) {
        guard let index = sensors.firstIndex(where: { $0.data == sensor.data }) else { return }
        var fields = sensor.fields
        fields[8] = [.varint(UInt64(circumference))]
        fields[11] = [.varint(automatic ? 1 : 0)]
        sensors[index] = .bytes(Protobuf(fields: fields).bytes)
    }

    /// `sensor_data_message` : 1 type, 2 radio (1 Bluetooth, 2 ANT+), 3 état, 4 identifiant, 5 nom, 7 batterie, 8 roue.
    private static func sensor(type: Int, radio: Int, status: Int, key: String, name: String = "", battery: Int, wheel: Int? = nil) -> Protobuf.Value {
        var m = Protobuf([(1, type), (2, radio), (3, status)])
        m.lengthDelimited(4, Array(key.utf8))
        if !name.isEmpty { m.lengthDelimited(5, Array(name.utf8)) }
        m.varint(7, UInt64(battery))
        if let wheel { m.varint(8, UInt64(wheel)) }
        return .bytes(m.bytes)
    }

    /// Réglages plausibles, dans le format des messages iGPSport (voir IGPSportSettingsView).
    private static var sampleSettings: [Setting: [Protobuf.Value]] {
        func msg(_ fields: [(Int, Int)]) -> Protobuf.Value { .bytes(Protobuf(fields).bytes) }
        var alarms = Protobuf([(2, 600)])
        alarms.message(1, Protobuf([(1, 3), (2, 175), (3, 100), (4, 1)]))
        alarms.message(1, Protobuf([(1, 8), (2, 1800), (3, 0), (4, 1)]))
        alarms.message(1, Protobuf([(1, 7), (2, 60), (3, 15), (4, 0)]))
        return [
            .user: [msg([(1, 1), (2, 720), (3, 34), (4, 178)])],
            .unit: [msg([(1, 1), (2, 1)]), msg([(1, 2), (2, 1)]), msg([(1, 3), (2, 1)]), msg([(1, 4), (2, 1)])],
            .language: [msg([(1, 3)])],
            .backlight: [msg([(1, 1), (2, 30), (3, 1), (4, 80), (5, 40)])],
            .auto: [msg([(1, 1), (2, 1)]), msg([(1, 2), (2, 1)]), msg([(1, 4), (2, 1)]), msg([(1, 7), (2, 2)]), msg([(1, 8), (2, 0)])],
            .lap: [msg([(1, 3), (2, 5000), (3, 1)]), msg([(1, 2), (2, 600), (3, 0)])],
            .alarm: [.bytes(alarms.bytes)],
            .sound: [msg([(1, 0b1_1111_1101_1111), (2, 1), (3, 1)]), msg([(1, 32), (2, 1), (3, 0)])],
            .altitude: [.varint(214)],
        ]
    }

    private init(id: String, kind: Kind, name: String, model: String, firmware: String, battery: Int, files: [URL]) {
        identifier = UUID(uuidString: id)!
        self.kind = kind
        self.name = name
        self.model = model
        self.firmware = firmware
        serial = String(id.suffix(8))
        batteryLevel = battery
        self.files = files.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    /// Crée les trois appareils et, s'ils manquent, leurs fichiers.
    static func all() -> [DemoDevice] {
        let calendar = Calendar.current
        func day(_ daysAgo: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: calendar.date(byAdding: .day, value: -daysAgo, to: .now)!)!
        }
        return [
            DemoDevice(id: "5A11A6E0-0000-4000-8000-000000000004", kind: .igpsport, name: "BSC300T", model: "iGPSport BSC300T",
                       firmware: "3.12", battery: 64, files: [DemoFiles.fit(.ride, start: day(4, 14, 10), device: "BSC300T", seed: 2)]),
            DemoDevice(id: "5A11A6E0-0000-4000-8000-000000000001", kind: .shearwater, name: "Peregrine", model: "Shearwater Peregrine",
                       firmware: "v94", battery: 76, files: [DemoFiles.dive(start: day(9, 10, 20), device: "Peregrine")]),
            DemoDevice(id: "5A11A6E0-0000-4000-8000-000000000002", kind: .garminWatch, name: "Forerunner 265", model: "Garmin Forerunner 265",
                       firmware: "21.18", battery: 58, files: [
                           DemoFiles.fit(.run, start: day(1, 7, 15), device: "Forerunner 265"),
                           DemoFiles.fit(.walk, start: day(3, 18, 30), device: "Forerunner 265"),
                           DemoFiles.fit(.hike, start: day(6, 8, 45), device: "Forerunner 265"),
                       ]),
            DemoDevice(id: "5A11A6E0-0000-4000-8000-000000000003", kind: .garminEdge, name: "Edge Explore 2", model: "Garmin Edge Explore 2",
                       firmware: "17.30", battery: 91, files: [DemoFiles.fit(.ride, start: day(2, 9, 30), device: "Edge Explore 2")]),
        ]
    }
}

/// Génère les fichiers de démonstration autour de Grenoble : un parcours, une altitude, un cardio plausibles.
nonisolated enum DemoFiles {
    enum Sport {
        case run, walk, hike, ride

        /// Sport FIT, durée (s), et le point du parcours à la fraction `f` (0 → 1).
        var spec: (sport: UInt8, seconds: Int) {
            switch self {
            case .run: (1, 2700)
            case .walk: (11, 3300)
            case .hike: (17, 15000)
            case .ride: (2, 7800)
            }
        }

        func point(_ f: Double) -> DemoFIT.Point {
            let loop = 2 * Double.pi * f
            switch self {
            case .run:   // Boucle sur les quais de l'Isère.
                return .init(lat: 45.195 + 0.010 * sin(loop), lon: 5.725 + 0.017 * (1 - cos(loop)), alt: 212 + 6 * sin(loop * 3),
                             speed: 3.25 + 0.25 * sin(f * 41), hr: 152 + Int(9 * sin(loop)), cadence: 86, power: nil)
            case .walk:  // Tour du parc Paul-Mistral.
                return .init(lat: 45.183 + 0.004 * sin(loop), lon: 5.734 + 0.006 * (1 - cos(loop)), alt: 214,
                             speed: 1.35 + 0.1 * sin(f * 23), hr: 98 + Int(6 * sin(f * 11)), cadence: 56, power: nil)
            case .hike:  // Aller-retour vers le Moucherotte : 1 200 m de dénivelé.
                let out = f < 0.5 ? f * 2 : (1 - f) * 2
                return .init(lat: 45.150 + 0.030 * out + 0.002 * sin(f * 60), lon: 5.640 - 0.022 * out + 0.002 * cos(f * 50),
                             alt: 700 + 1200 * pow(out, 1.2), speed: f < 0.5 ? 0.75 : 1.15, hr: f < 0.5 ? 138 : 112, cadence: 52, power: nil)
            case .ride:  // Boucle du Vercors par Saint-Nizier.
                return .init(lat: 45.170 + 0.06 * sin(loop), lon: 5.690 - 0.09 * (1 - cos(loop)), alt: 400 + 700 * pow(sin(loop / 2), 2),
                             speed: 8.6 - 3.5 * sin(loop / 2) * cos(loop / 2) + 0.6 * sin(f * 70), hr: 138 + Int(22 * pow(sin(loop / 2), 2)),
                             cadence: 86 + Int(5 * sin(f * 30)), power: 185 + Int(90 * pow(sin(loop / 2), 2)))
            }
        }
    }

    static func fit(_ sport: Sport, start: Date, device: String, seed: Int = 1) -> URL {
        let url = folder(device).appending(path: name(start) + ".fit")
        if !FileManager.default.fileExists(atPath: url.path) {
            // Une autre boucle pour le second appareil : parcours décalé et un peu plus court.
            let scale = seed == 1 ? 1.0 : 0.7
            try? DemoFIT.activity(sport: sport.spec.sport, start: start, seconds: Int(Double(sport.spec.seconds) * scale)) { f in
                var p = sport.point(f)
                if seed != 1 { p.lat += 0.05; p.lon += 0.12; p.alt *= 0.6 }
                return p
            }.write(to: url)
        }
        return url
    }

    static func dive(start: Date, device: String) -> URL {
        let url = folder(device).appending(path: name(start) + ".json")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        // Plongée de 48 min : descente à 27 m, remontée par paliers, palier de sécurité à 5 m.
        var samples: [Shearwater.Dive.Sample] = []
        for t in stride(from: 0, through: 2880, by: 10) {
            let time = Double(t)
            let depth: Double = switch time {
            case ..<150: time / 150 * 24
            case ..<900: 24 + 3 * sin((time - 150) / 750 * .pi)
            case ..<2100: 24 - 12 * (time - 900) / 1200 + 1.2 * sin(time / 80)
            case ..<2400: 12 - 7 * (time - 2100) / 300
            case ..<2700: 5
            default: 5 * (1 - (time - 2700) / 180)
            }
            samples.append(.init(time: time, depth: max(depth, 0), temperature: 19 - 5 * min(depth, 25) / 25, ppo2: nil))
        }
        let dive = Shearwater.Dive(start: start, duration: 2880, maxDepth: samples.map(\.depth).max() ?? 0,
                                   avgDepth: samples.map(\.depth).reduce(0, +) / Double(samples.count),
                                   minTemperature: samples.compactMap(\.temperature).min(), mode: "Nitrox",
                                   gases: [.init(oxygen: 32, helium: 0, diluent: false)], samples: samples)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(dive).write(to: url)
        return url
    }

    private static func folder(_ device: String) -> URL {
        let url = deviceFolder(brand: "Démo", name: device)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private static func name(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)
            .dateTimeSeparator(.space).timeSeparator(.omitted))
    }
}

/// Écrit un fichier FIT d'activité minimal mais valide : file_id, un point toutes les 5 s, une session.
nonisolated enum DemoFIT {
    struct Point {
        var lat, lon, alt, speed: Double
        var hr: Int
        var cadence: Int?
        var power: Int?
    }

    static func activity(sport: UInt8, start: Date, seconds: Int, point: (Double) -> Point) -> Data {
        var body: [UInt8] = []
        func u8(_ v: Int) { body.append(UInt8(truncatingIfNeeded: v)) }
        func u16(_ v: Int) { body += [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF)] }
        func u32(_ v: Int) { for shift in stride(from: 0, to: 32, by: 8) { body.append(UInt8(truncatingIfNeeded: v >> shift)) } }
        func define(_ local: Int, _ global: Int, _ fields: [(Int, Int, Int)]) {
            u8(0x40 | local); u8(0); u8(0); u16(global); u8(fields.count)
            for (number, size, type) in fields { u8(number); u8(size); u8(type) }
        }
        let t0 = Int(start.timeIntervalSince1970) - 631_065_600

        define(0, 0, [(0, 1, 0x00), (1, 2, 0x84), (4, 4, 0x86)])
        u8(0); u8(4); u16(1); u32(t0)

        define(1, 20, [(253, 4, 0x86), (0, 4, 0x85), (1, 4, 0x85), (5, 4, 0x86), (73, 4, 0x86), (78, 4, 0x86), (3, 1, 0x02), (4, 1, 0x02), (7, 2, 0x84)])
        var distance = 0.0, ascent = 0.0, lastAlt: Double?, hrs: [Int] = [], powers: [Int] = []
        let step = 5
        for t in stride(from: 0, through: seconds, by: step) {
            let p = point(Double(t) / Double(seconds))
            if t > 0 { distance += p.speed * Double(step) }
            if let lastAlt, p.alt > lastAlt { ascent += p.alt - lastAlt }
            lastAlt = p.alt
            hrs.append(p.hr)
            if let power = p.power { powers.append(power) }
            u8(1); u32(t0 + t)
            u32(Int(p.lat * 2_147_483_648 / 180)); u32(Int(p.lon * 2_147_483_648 / 180))
            u32(Int(distance * 100)); u32(Int(p.speed * 1000)); u32(Int((p.alt + 500) * 5))
            u8(p.hr); u8(p.cadence ?? 0xFF); u16(p.power ?? 0xFFFF)
        }

        define(2, 18, [(253, 4, 0x86), (2, 4, 0x86), (5, 1, 0x00), (7, 4, 0x86), (8, 4, 0x86), (9, 4, 0x86),
                       (22, 2, 0x84), (16, 1, 0x02), (17, 1, 0x02), (20, 2, 0x84), (11, 2, 0x84)])
        u8(2); u32(t0 + seconds); u32(t0); u8(Int(sport)); u32(seconds * 1000); u32(seconds * 1000); u32(Int(distance * 100))
        u16(Int(ascent)); u8(hrs.reduce(0, +) / max(hrs.count, 1)); u8(hrs.max() ?? 0)
        u16(powers.isEmpty ? 0xFFFF : powers.reduce(0, +) / powers.count); u16(seconds / 60 * (sport == 2 ? 11 : 9))

        var header: [UInt8] = [12, 0x20, 0x54, 0x08]
        header += withUnsafeBytes(of: UInt32(body.count).littleEndian, Array.init) + Array(".FIT".utf8)
        let file = header + body
        let crc = crc16(file)
        return Data(file + [UInt8(crc & 0xFF), UInt8(crc >> 8)])
    }

    /// CRC du format FIT (celui du SDK Garmin).
    private static func crc16(_ bytes: [UInt8]) -> UInt16 {
        let table: [UInt16] = [0x0000, 0xCC01, 0xD801, 0x1400, 0xF001, 0x3C00, 0x2800, 0xE401,
                               0xA001, 0x6C00, 0x7800, 0xB401, 0x5000, 0x9C01, 0x8801, 0x4400]
        var crc: UInt16 = 0
        for byte in bytes {
            var tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc ^= tmp ^ table[Int(byte & 0xF)]
            tmp = table[Int(crc & 0xF)]
            crc = (crc >> 4) & 0x0FFF
            crc ^= tmp ^ table[Int(byte >> 4 & 0xF)]
        }
        return crc
    }
}
