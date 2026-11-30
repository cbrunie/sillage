import Foundation

/// Activité lue dans un fichier FIT (Garmin, iGPSport…). Décodeur minimal d'après le « FIT Protocol » du FIT SDK :
/// seuls file_id (0), sport (12), session (18) et record (20) sont lus, le reste est sauté.
/// ponytail: pas de vérification des CRC, pas de champs composants/accumulés (ex. compressed_speed_distance),
/// pas de tours (lap) ; une seule session (la première) en multisport. Ajouter au besoin dans `decode`.
nonisolated struct FitActivity: Sendable {
    nonisolated struct Record: Sendable {
        var timestamp: Date?
        var latitude: Double? // degrés
        var longitude: Double?
        var altitude: Double? // m
        var distance: Double? // m, cumulée
        var speed: Double? // m/s
        var heartRate: Int? // bpm
        var power: Int? // W
        var cadence: Int? // tr/min ou pas/min
        var temperature: Double? // °C
    }

    var sport: Int? // énumération FIT `sport`
    var subSport: Int?
    var start: Date?
    var elapsedTime: Double? // s
    var timerTime: Double? // s, hors pauses
    var distance: Double? // m
    var ascent: Double?, descent: Double? // m
    var avgSpeed: Double?, maxSpeed: Double? // m/s
    var avgHeartRate: Int?, maxHeartRate: Int?
    var avgPower: Int?, maxPower: Int?
    var avgCadence: Int?
    var calories: Int? // kcal
    var records: [Record] = []

    nonisolated struct FitError: LocalizedError {
        var errorDescription: String?
    }

    static func load(_ url: URL) throws -> FitActivity { try decode([UInt8](Data(contentsOf: url))) }

    /// Secondes entre 1970 et l'époque FIT (31/12/1989 00:00 UTC).
    static let epoch: TimeInterval = 631_065_600

    // MARK: - Décodage

    private struct Definition {
        var global: UInt16
        var bigEndian: Bool
        var fields: [(num: UInt8, size: Int, type: UInt8)]
        var size: Int // champs + champs développeur
    }

    static func decode(_ b: [UInt8]) throws -> FitActivity {
        var activity = FitActivity()
        var session: [UInt8: Double]?
        var start = 0
        // Plusieurs fichiers FIT peuvent être enchaînés : un en-tête par fichier.
        while start == 0 || start + 12 <= b.count {
            let headerSize = start + 12 <= b.count ? Int(b[start]) : 0
            guard headerSize >= 12, start + headerSize <= b.count, b[start + 8..<start + 12].elementsEqual(Array(".FIT".utf8)) else {
                if start == 0 { throw FitError(errorDescription: "Ce n'est pas un fichier FIT.") }
                break
            }
            let dataSize = Int(b[start + 4]) | Int(b[start + 5]) << 8 | Int(b[start + 6]) << 16 | Int(b[start + 7]) << 24
            let end = min(start + headerSize + dataSize, b.count)
            var i = start + headerSize
            var definitions: [UInt8: Definition] = [:]
            var lastTimestamp: UInt32 = 0
            while i < end {
                let header = b[i]
                i += 1
                if header & 0x80 == 0, header & 0x40 != 0 { // définition
                    guard i + 5 <= end else { break }
                    let bigEndian = b[i + 1] == 1
                    let global = bigEndian ? UInt16(b[i + 2]) << 8 | UInt16(b[i + 3]) : UInt16(b[i + 3]) << 8 | UInt16(b[i + 2])
                    let count = Int(b[i + 4])
                    i += 5
                    guard i + count * 3 <= end else { break }
                    let fields = (0..<count).map { (num: b[i + $0 * 3], size: Int(b[i + $0 * 3 + 1]), type: b[i + $0 * 3 + 2]) }
                    i += count * 3
                    var size = fields.reduce(0) { $0 + $1.size }
                    if header & 0x20 != 0 { // champs développeur : on ne garde que leur taille
                        guard i < end else { break }
                        let devCount = Int(b[i])
                        i += 1
                        guard i + devCount * 3 <= end else { break }
                        size += (0..<devCount).reduce(0) { $0 + Int(b[i + $1 * 3 + 1]) }
                        i += devCount * 3
                    }
                    definitions[header & 0x0F] = Definition(global: global, bigEndian: bigEndian, fields: fields, size: size)
                    continue
                }
                // Message de données, en-tête normal ou à horodatage compressé.
                let compressed = header & 0x80 != 0
                guard let def = definitions[compressed ? header >> 5 & 0x03 : header & 0x0F] else {
                    throw FitError(errorDescription: "Fichier FIT corrompu (message sans définition).")
                }
                guard i + def.size <= end else { break }
                if compressed {
                    let offset = UInt32(header & 0x1F)
                    lastTimestamp = (lastTimestamp & ~0x1F) + offset + (offset >= lastTimestamp & 0x1F ? 0 : 0x20)
                }
                var values: [UInt8: Double] = [:]
                var o = i
                for f in def.fields {
                    if let v = value(b, o, f.size, f.type, def.bigEndian) { values[f.num] = v }
                    o += f.size
                }
                i += def.size
                if let t = values[253] { lastTimestamp = UInt32(t) } else if compressed { values[253] = Double(lastTimestamp) }

                switch def.global {
                case 0:
                    if activity.start == nil, let t = values[4] { activity.start = date(t) }
                case 12:
                    activity.sport = activity.sport ?? values[0].map(Int.init)
                    activity.subSport = activity.subSport ?? values[1].map(Int.init)
                case 18:
                    if session == nil { session = values }
                case 20:
                    activity.records.append(Record(
                        timestamp: values[253].map(date),
                        latitude: values[0].map { $0 * 180 / 2_147_483_648 },
                        longitude: values[1].map { $0 * 180 / 2_147_483_648 },
                        altitude: (values[78] ?? values[2]).map { $0 / 5 - 500 },
                        distance: values[5].map { $0 / 100 },
                        speed: (values[73] ?? values[6]).map { $0 / 1000 },
                        heartRate: values[3].map(Int.init),
                        power: values[7].map(Int.init),
                        cadence: values[4].map(Int.init),
                        temperature: values[13]))
                default: break
                }
            }
            start = end + 2 // CRC du fichier
        }

        // Totaux calculés depuis les points, remplacés par ceux de la session quand elle les donne.
        let r = activity.records
        let times = r.compactMap(\.timestamp)
        if let first = times.first, let last = times.last { activity.elapsedTime = last.timeIntervalSince(first) }
        activity.timerTime = activity.elapsedTime // ponytail: pauses ignorées sans session
        activity.distance = r.last(where: { $0.distance != nil })?.distance
        let altitudes = r.compactMap(\.altitude)
        if altitudes.count > 1 {
            // ponytail: dénivelé brut point à point (bruité) ; lisser si les montres sans session gonflent trop le D+.
            let deltas = zip(altitudes, altitudes.dropFirst()).map { $1 - $0 }
            activity.ascent = deltas.filter { $0 > 0 }.reduce(0, +)
            activity.descent = -deltas.filter { $0 < 0 }.reduce(0, +)
        }
        let speeds = r.compactMap(\.speed), hr = r.compactMap(\.heartRate), power = r.compactMap(\.power), cadence = r.compactMap(\.cadence)
        if let d = activity.distance, let t = activity.elapsedTime, t > 0 { activity.avgSpeed = d / t } else { activity.avgSpeed = mean(speeds) }
        activity.maxSpeed = speeds.max()
        activity.avgHeartRate = mean(hr.map(Double.init)).map { Int($0.rounded()) }
        activity.maxHeartRate = hr.max()
        activity.avgPower = mean(power.map(Double.init)).map { Int($0.rounded()) }
        activity.maxPower = power.max()
        activity.avgCadence = mean(cadence.map(Double.init)).map { Int($0.rounded()) }

        if let s = session {
            activity.start = s[2].map(date) ?? activity.start
            activity.sport = s[5].map(Int.init) ?? activity.sport
            activity.subSport = s[6].map(Int.init) ?? activity.subSport
            activity.elapsedTime = s[7].map { $0 / 1000 } ?? activity.elapsedTime
            activity.timerTime = s[8].map { $0 / 1000 } ?? activity.timerTime
            activity.distance = s[9].map { $0 / 100 } ?? activity.distance
            activity.calories = s[11].map(Int.init)
            activity.avgSpeed = (s[124] ?? s[14]).map { $0 / 1000 } ?? activity.avgSpeed
            activity.maxSpeed = (s[125] ?? s[15]).map { $0 / 1000 } ?? activity.maxSpeed
            activity.avgHeartRate = s[16].map(Int.init) ?? activity.avgHeartRate
            activity.maxHeartRate = s[17].map(Int.init) ?? activity.maxHeartRate
            activity.avgCadence = s[18].map(Int.init) ?? activity.avgCadence
            activity.avgPower = s[20].map(Int.init) ?? activity.avgPower
            activity.maxPower = s[21].map(Int.init) ?? activity.maxPower
            activity.ascent = s[22] ?? activity.ascent
            activity.descent = s[23] ?? activity.descent
        }
        activity.start = activity.start ?? times.first
        return activity
    }

    private static func date(_ fit: Double) -> Date { Date(timeIntervalSince1970: epoch + fit) }

    private static func mean(_ x: [Double]) -> Double? { x.isEmpty ? nil : x.reduce(0, +) / Double(x.count) }

    /// Valeur numérique d'un champ, `nil` si c'est la valeur invalide de son type de base, un tableau ou du texte.
    private static func value(_ b: [UInt8], _ o: Int, _ size: Int, _ type: UInt8, _ bigEndian: Bool) -> Double? {
        let sizes: [UInt8: Int] = [0x00: 1, 0x01: 1, 0x02: 1, 0x0A: 1, 0x0D: 1, 0x03: 2, 0x04: 2, 0x0B: 2,
                                   0x05: 4, 0x06: 4, 0x08: 4, 0x0C: 4, 0x09: 8, 0x0E: 8, 0x0F: 8, 0x10: 8]
        let base = type & 0x1F
        guard let n = sizes[base], n == size else { return nil }
        var raw: UInt64 = 0
        for k in 0..<n { raw |= UInt64(b[o + k]) << (8 * (bigEndian ? n - 1 - k : k)) }
        let ones: UInt64 = n == 8 ? .max : (1 << (8 * n)) - 1
        switch base {
        case 0x0A, 0x0B, 0x0C, 0x10: return raw == 0 ? nil : Double(raw) // uintNz
        case 0x01, 0x03, 0x05, 0x0E: // sintN : invalide = valeur max positive
            guard raw != ones >> 1 else { return nil }
            let shift = 64 - 8 * n
            return Double(Int64(bitPattern: raw << shift) >> shift)
        case 0x08: return raw == ones ? nil : Double(Float(bitPattern: UInt32(raw)))
        case 0x09: return raw == ones ? nil : Float64(bitPattern: raw)
        default: return raw == ones ? nil : Double(raw) // enum, uintN, byte
        }
    }

    // MARK: - Présentation

    /// Nom français et symbole SF du sport.
    var sportName: String {
        switch (sport, subSport) {
        case (2, 6): "Home trainer"
        case (2, 8): "VTT"
        case (2, _), (21, _): "Vélo"
        case (1, 1): "Tapis de course"
        case (1, 3): "Trail"
        case (1, _): "Course à pied"
        case (5, 17): "Natation en piscine"
        case (5, 18): "Natation en eau libre"
        case (5, _): "Natation"
        case (11, _): "Marche"
        case (17, _): "Randonnée"
        case (10, _), (4, _): "Entraînement"
        case (15, _): "Aviron"
        case (12, _), (13, _): "Ski"
        default: "Activité"
        }
    }

    var sportSymbol: String {
        switch sport {
        case 2, 21: "figure.outdoor.cycle"
        case 1: "figure.run"
        case 5: "figure.pool.swim"
        case 11: "figure.walk"
        case 17, 16: "figure.hiking"
        case 10, 4: "figure.strengthtraining.traditional"
        case 15: "figure.rower"
        case 12, 13: "figure.skiing.downhill"
        default: "figure.mixed.cardio"
        }
    }

    #if DEBUG
    static func selfCheck() {
        // Exemple du FIT SDK (via les tests de Gadgetbridge) : records en big endian avec un champ développeur.
        let sdk: [UInt8] = [
            0x0e, 0x20, 0x68, 0x06, 0xa2, 0x00, 0x00, 0x00, 0x2e, 0x46, 0x49, 0x54, 0xbe, 0xd0, 0x40, 0x00,
            0x01, 0x00, 0x00, 0x04, 0x01, 0x02, 0x84, 0x00, 0x01, 0x00, 0x02, 0x02, 0x84, 0x03, 0x04, 0x8c,
            0x00, 0x00, 0x0f, 0x04, 0x23, 0x29, 0x00, 0x00, 0x06, 0xa5, 0x40, 0x00, 0x01, 0x00, 0xcf, 0x02,
            0x01, 0x10, 0x0d, 0x03, 0x01, 0x02, 0x00, 0x01, 0x01, 0x02, 0x03, 0x05, 0x08, 0x0d, 0x15, 0x22,
            0x37, 0x59, 0x90, 0xe9, 0x79, 0x62, 0xdb, 0x00, 0x40, 0x00, 0x01, 0x00, 0xce, 0x05, 0x00, 0x01,
            0x02, 0x01, 0x01, 0x02, 0x02, 0x01, 0x02, 0x03, 0x11, 0x07, 0x08, 0x0a, 0x07, 0x00, 0x00, 0x00,
            0x01, 0x64, 0x6f, 0x75, 0x67, 0x68, 0x6e, 0x75, 0x74, 0x73, 0x5f, 0x65, 0x61, 0x72, 0x6e, 0x65,
            0x64, 0x00, 0x64, 0x6f, 0x75, 0x67, 0x68, 0x6e, 0x75, 0x74, 0x73, 0x00, 0x60, 0x00, 0x01, 0x00,
            0x14, 0x04, 0x03, 0x01, 0x02, 0x04, 0x01, 0x02, 0x05, 0x04, 0x86, 0x06, 0x02, 0x84, 0x01, 0x00,
            0x01, 0x00, 0x00, 0x8c, 0x58, 0x00, 0x00, 0xc7, 0x38, 0xb9, 0x80, 0x01, 0x00, 0x8f, 0x5a, 0x00,
            0x03, 0x2c, 0x80, 0x8e, 0x40, 0x02, 0x00, 0x90, 0x5c, 0x00, 0x05, 0xa9, 0x38, 0x8a, 0x10, 0x03,
            0xd3, 0x9e,
        ]
        let a = try! decode(sdk)
        assert(a.records.count == 3)
        assert(a.records.map(\.heartRate) == [140, 143, 144])
        assert(a.records.map(\.cadence) == [88, 90, 92])
        assert(a.records.map(\.distance) == [510, 2080, 3710])
        assert(a.records.map(\.speed) == [47.488, 36.416, 35.344])
        assert(a.records[0].timestamp == nil && a.start == nil && a.distance == 3710 && a.maxHeartRate == 144)

        // Fichier construit à la main : horodatages compressés (avec retour à zéro), session, valeurs invalides.
        func le(_ v: UInt32) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 24)] }
        let t0: UInt32 = 1_000_000_010 // 2021-09-08 01:46:50 UTC, 5 bits bas = 10
        let lat = le(536_870_912), lon = le(UInt32(bitPattern: -71_582_788)) // 45°, -6°
        let recordFields: [UInt8] = [0x00, 0x04, 0x85, 0x01, 0x04, 0x85, 0x03, 0x01, 0x02, 0x4e, 0x04, 0x86, 0x06, 0x02, 0x84]
        var body: [UInt8] = [0x40, 0, 0, 0, 0, 2, 0x00, 0x01, 0x00, 0x04, 0x04, 0x86] // file_id : type, time_created
        body += [0x00, 0x04] + le(t0)
        body += [0x41, 0, 0, 0x14, 0, 6, 0xfd, 0x04, 0x86] + recordFields // record avec timestamp
        body += [0x42, 0, 0, 0x14, 0, 5] + recordFields // record sans timestamp
        body += [0x01] + le(t0) + lat + lon + [120] + le(3000) + [0x10, 0x27] // 100 m, 10 m/s
        body += [0xc0 | 15] + lat + lon + [0xff] + le(3050) + [0x20, 0x4e] // t0 + 5, FC invalide, 110 m, 20 m/s
        body += [0xc0 | 8] + lat + lon + [130] + le(2950) + [0xff, 0xff] // t0 + 30 (retour à zéro), 90 m
        body += [0x43, 0, 0, 0x12, 0, 8, 0xfd, 0x04, 0x86, 0x02, 0x04, 0x86, 0x05, 0x01, 0x00, 0x07, 0x04, 0x86,
                 0x09, 0x04, 0x86, 0x10, 0x01, 0x02, 0x11, 0x01, 0x02, 0x14, 0x02, 0x84]
        body += [0x03] + le(t0 + 30) + le(t0) + [2] + le(30_000) + le(12_345) + [125, 130, 0xff, 0xff]
        let fit = [14, 0x20, 0x34, 0x08] + le(UInt32(body.count)) + Array(".FIT".utf8) + [0, 0] + body + [0, 0]
        let b = try! decode(fit)
        assert(b.records.map(\.timestamp) == [0, 5, 30].map { date(Double(t0 + $0)) })
        assert(b.records.map(\.heartRate) == [120, nil, 130])
        assert(b.records.map(\.altitude) == [100, 110, 90] && b.records.map(\.speed) == [10, 20, nil])
        assert(abs(b.records[0].latitude! - 45) < 1e-9 && abs(b.records[0].longitude! + 6) < 1e-7)
        assert(b.start == date(Double(t0)) && b.sport == 2 && b.sportName == "Vélo")
        assert(b.elapsedTime == 30 && b.distance == 123.45 && b.avgHeartRate == 125 && b.maxHeartRate == 130)
        assert(b.avgPower == nil && b.ascent == 10 && b.descent == 20 && b.maxSpeed == 20)
        assert((try? decode([0, 1, 2])) == nil && (try? decode(Array(fit.prefix(40)))) != nil) // tronqué : pas de plantage
    }
    #endif
}
