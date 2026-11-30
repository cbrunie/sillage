import Foundation

/// Protocole Shearwater (famille « Petrel » : tous les modèles BLE), porté de libdivecomputer :
/// shearwater_common.c (trames, SLIP, RDBI, téléchargement compressé), shearwater_petrel.c (manifeste, empreintes)
/// et shearwater_predator_parser.c (lecture des plongées).
///
/// Requête : `FF 01 [taille+1] 00 <message>` (V2, Perdix 3 : `FF 01 00 [taille sur 2 octets]`), encodée en SLIP,
/// découpée en trames BLE de 20 octets précédées de `[nombre de trames, n° de trame]` (pas d'en-tête en V2).
/// Réponse : `01 FF [taille+1] 00 <message>`, chaque notification commence par le même en-tête de 2 octets.
nonisolated enum Shearwater {
    /// Noms Bluetooth (préfixes, comme Subsurface) : Petrel 2/3, NERD 2, Perdix (AI, 2, 3), Teric, Peregrine (TX), Tern (TX).
    /// Le Predator, le Petrel 1 et le NERD 1 sont en Bluetooth classique, invisible pour iOS.
    static let names = ["Petrel", "NERD", "Perdix", "Teric", "Peregrine", "Tern"]
    static let models: [UInt8: String] = [2: "Predator", 3: "Petrel 2", 4: "NERD", 5: "Perdix", 6: "Perdix AI", 7: "NERD 2",
                                          8: "Teric", 9: "Peregrine", 10: "Petrel 3", 11: "Perdix 2", 12: "Tern",
                                          13: "Peregrine TX", 14: "Perdix 3"]

    // Identifiants RDBI (« read data by identifier »).
    static let idSerial: UInt16 = 0x8010, idFirmware: UInt16 = 0x8011, idLogUpload: UInt16 = 0x8021
    static let idHardware: UInt16 = 0x8050, idModel: UInt16 = 0x8060

    static let manifestAddress: UInt32 = 0xE000_0000, manifestSize = 0x600, diveSize = 0xFF_FFFF
    static let recordSize = 0x20, recordCount = 0x600 / 0x20

    private static let end: UInt8 = 0xC0, esc: UInt8 = 0xDB, escEnd: UInt8 = 0xDC, escEsc: UInt8 = 0xDD

    // MARK: - Trames

    /// Trames BLE à écrire pour un message. `size` : 20 octets comme libdivecomputer (BLE_MTU_MIN).
    static func frames(_ message: [UInt8], v2: Bool, size: Int = 20) -> [[UInt8]] {
        let header: [UInt8] = v2 ? [0xFF, 0x01, 0x00, UInt8(message.count >> 8), UInt8(message.count & 0xFF)]
                                 : [0xFF, 0x01, UInt8(message.count + 1), 0x00]
        var slip: [UInt8] = []
        for c in header + message {
            switch c {
            case end: slip += [esc, escEnd]
            case esc: slip += [esc, escEsc]
            default: slip.append(c)
            }
        }
        slip.append(end)
        if v2 { return chunks(slip, size) }
        // Nombre de trames calculé comme libdivecomputer (sur 20 et non 18 octets utiles) : c'est ce que l'appareil accepte.
        let count = UInt8((slip.count + size - 1) / size)
        return chunks(slip, size - 2).enumerated().map { [count, UInt8($0.offset)] + $0.element }
    }

    private static func chunks(_ bytes: [UInt8], _ n: Int) -> [[UInt8]] {
        stride(from: 0, to: bytes.count, by: n).map { Array(bytes[$0..<min($0 + n, bytes.count)]) }
    }

    /// Réassemble les notifications en paquet SLIP.
    struct SlipReader {
        var bleHeader = true
        private var packet: [UInt8] = []
        private var escaped = false

        init(bleHeader: Bool = true) { self.bleHeader = bleHeader }

        /// Renvoie le paquet dès qu'il est complet (le reste de la notification est ignoré, comme libdivecomputer).
        mutating func feed(_ value: [UInt8]) -> [UInt8]? {
            for c in value.dropFirst(bleHeader ? 2 : 0) {
                if c == end {
                    guard !packet.isEmpty else { continue }
                    defer { packet = [] }
                    return packet
                }
                if c == esc { escaped = true; continue }
                packet.append(!escaped ? c : c == escEnd ? end : c == escEsc ? esc : c)
                escaped = false
            }
            return nil
        }
    }

    /// Message d'une réponse, `nil` si l'en-tête est invalide.
    static func payload(_ packet: [UInt8], v2: Bool) -> [UInt8]? {
        let headerSize = v2 ? 5 : 4
        guard packet.count >= headerSize, packet[0] == 0x01, packet[1] == 0xFF, packet[v2 ? 2 : 3] == 0 else { return nil }
        let length = v2 ? Int(packet[3]) << 8 | Int(packet[4]) : Int(packet[2]) - 1
        guard length >= 0, length + headerSize == packet.count else { return nil }
        return Array(packet[headerSize...])
    }

    // MARK: - Messages

    static func rdbi(_ id: UInt16) -> [UInt8] { [0x22, UInt8(id >> 8), UInt8(id & 0xFF)] }

    /// Données d'une réponse RDBI (`62 id id <données>`), `nil` si refus (`7F 22 code`) ou réponse inattendue.
    static func rdbiResponse(_ response: [UInt8], id: UInt16) -> [UInt8]? {
        guard response.count >= 3, response[0] == 0x62, response[1] == UInt8(id >> 8), response[2] == UInt8(id & 0xFF) else { return nil }
        return Array(response[3...])
    }

    static func uploadInit(address: UInt32, size: Int, compressed: Bool) -> [UInt8] {
        [0x35, compressed ? 0x10 : 0x00, 0x34,
         UInt8(address >> 24), UInt8(address >> 16 & 0xFF), UInt8(address >> 8 & 0xFF), UInt8(address & 0xFF),
         UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
    }

    /// `75 [nb d'octets << 4] <taille max des blocs>`.
    static func uploadInitOK(_ response: [UInt8], v2: Bool) -> Bool {
        guard response.count >= 2, response[0] == 0x75 else { return false }
        let n = Int(response[1] >> 4)
        guard n <= 4, response.count >= n + 2 else { return false }
        return response[2..<2 + n].reduce(0) { $0 << 8 | Int($1) } <= (v2 ? 4096 : 254)
    }

    static func uploadBlock(_ block: UInt8, v2: Bool) -> [UInt8] { v2 ? [0x36, block, 0x00] : [0x36, block] }
    static let uploadExit: [UInt8] = [0x37], uploadExitOK: [UInt8] = [0x77, 0x00]

    /// Adresse de base des plongées d'après la réponse RDBI `idLogUpload`, `nil` si format inconnu.
    static func logBase(_ response: [UInt8]) -> UInt32? {
        guard response.count >= 5 else { return nil }
        switch u32(response, 1) {
        case 0xDD00_0000, 0xC000_0000, 0x9000_0000: return 0xC000_0000 // format « Predator-like »
        case 0x8000_0000: return 0x8000_0000 // Petrel Native Format
        default: return nil
        }
    }

    // MARK: - Décompression

    /// Phase 1 : flux de valeurs sur 9 bits. Bit 8 à 1 = octet littéral, sinon nombre d'octets nuls, 0 = fin.
    /// Renvoie `true` à la fin du flux, `nil` si la taille n'est pas un multiple de 9 bits.
    static func decompressLRE(_ data: [UInt8], into out: inout [UInt8]) -> Bool? {
        let bits = data.count * 8
        guard bits % 9 == 0 else { return nil }
        for offset in stride(from: 0, to: bits, by: 9) {
            let byte = offset / 8
            let pair = Int(data[byte]) << 8 | Int(byte + 1 < data.count ? data[byte + 1] : 0)
            let value = pair >> (16 - (offset % 8 + 9)) & 0x1FF
            if value & 0x100 != 0 {
                out.append(UInt8(value & 0xFF))
            } else if value == 0 {
                return true
            } else {
                out += repeatElement(0, count: value)
            }
        }
        return false
    }

    /// Phase 2 : chaque bloc de 32 octets est XOR avec le précédent.
    static func decompressXOR(_ data: inout [UInt8]) {
        for i in data.indices.dropFirst(32) { data[i] ^= data[i - 32] }
    }

    // MARK: - Manifeste

    /// Plongées d'une page du manifeste, de la plus récente à la plus ancienne, jusqu'à l'empreinte de la dernière synchro.
    /// `more` : page pleine, il faut en lire une autre.
    static func manifest(_ page: [UInt8], fingerprint: [UInt8]) -> (addresses: [UInt32], more: Bool) {
        var addresses: [UInt32] = [], count = 0
        for offset in stride(from: 0, to: page.count - recordSize + 1, by: recordSize) {
            let header = u16(page, offset)
            if header == 0x5A23 { count += 1; continue } // plongée supprimée
            guard header == 0xA5C4, Array(page[offset + 4..<offset + 8]) != fingerprint else { break }
            addresses.append(u32(page, offset + 20))
            count += 1
        }
        return (addresses, count == recordCount)
    }

    /// Empreinte d'une plongée (son horodatage de début), comparée aux octets 4-7 des entrées du manifeste.
    static func fingerprint(_ dive: [UInt8]) -> [UInt8]? { dive.count >= 16 ? Array(dive[12..<16]) : nil }

    /// Nom de fichier `yyyy-MM-dd HHmmss` d'après l'heure locale de l'ordinateur au début de la plongée.
    static func fileName(_ dive: [UInt8]) -> String? {
        guard dive.count >= 16 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(u32(dive, 12))).formatted(.iso8601.year().month().day()
            .time(includingFractionalSeconds: false).dateTimeSeparator(.space).timeSeparator(.omitted))
    }

    // MARK: - Plongée

    nonisolated struct Dive: Codable, Equatable {
        nonisolated struct Gas: Codable, Equatable {
            var oxygen: Int // %
            var helium: Int // %
            var diluent: Bool
        }
        nonisolated struct Sample: Codable, Equatable {
            var time: Double // s
            var depth: Double // m
            var temperature: Double? // °C
            var ppo2: Double? // bar, en recycleur
        }
        var start: Date
        var duration: Int // s
        var maxDepth: Double
        var avgDepth: Double
        var minTemperature: Double?
        var mode: String
        var gases: [Gas]
        var samples: [Sample]
    }

    /// Lit une plongée (format PNF ou « Predator-like », échantillons de 32 octets). `nil` si le format est invalide.
    /// ponytail: pas de pression des blocs (AI), déco/NDL, CNS, cellules O2 individuelles, GPS ni événements.
    /// Tout est dans le .bin : compléter ici d'après samples_foreach de libdivecomputer au besoin.
    static func parse(_ d: [UInt8], timeZone: TimeZone = .current) -> Dive? {
        guard d.count >= 2 else { return nil }
        let pnf = u16(d, 0) != 0xFFFF, p = pnf ? 1 : 0
        let header = pnf ? 0 : 128, footer = pnf ? 0 : 256
        guard d.count >= header + footer else { return nil }

        var records: [(type: UInt8, at: Int)] = []
        for at in stride(from: header, to: d.count - footer - 31, by: 32) where d[at..<at + 32].contains(where: { $0 != 0 }) {
            records.append((pnf ? d[at] : 0x01, at))
        }
        var opening = [Int?](repeating: nil, count: 10), closing = opening
        var final = pnf ? nil : d.count - 128
        if !pnf { for i in 0...4 { opening[i] = 0; closing[i] = d.count - footer } }
        for r in records {
            switch r.type {
            case 0x10...0x19: opening[Int(r.type - 0x10)] = r.at
            case 0x20...0x29: closing[Int(r.type - 0x20)] = r.at
            case 0xFF: final = r.at
            default: break
            }
        }
        guard let o0 = opening[0], let o1 = opening[1], let o3 = opening[3], let o4 = opening[4], let c0 = closing[0],
              (1...4).allSatisfy({ closing[$0] != nil }), opening[2] != nil else { return nil }

        let logversion = Int(pnf ? d[o4 + 16] : d[127])
        let imperial = d[o0 + 8] == 1
        let interval = pnf && logversion >= 9 ? opening[5].map { u16(d, $0 + 23) } ?? 10000 : 10000 // ms
        let atmospheric = Double(u16(d, o1 + (pnf ? 16 : 47))), density = Double(u16(d, o3 + (pnf ? 3 : 83)))

        // Mélanges : 5 gaz + 5 diluants fixes, puis ceux rencontrés dans les échantillons.
        var gases = (0..<10).map { i in
            (gas: Dive.Gas(oxygen: Int(d[o0 + 20 + i]), helium: 0, diluent: i >= 5), enabled: !pnf, active: false)
        }
        for i in 0..<10 { gases[i].gas.helium = Int(!pnf || i < 2 ? d[o0 + 30 + i] : d[o1 + 1 + i - 2]) }
        if pnf { for i in 0..<10 { gases[i].enabled = u16(d, o4 + 17) & 1 << i != 0 } }

        var mode = 1 // circuit ouvert tech
        var samples: [Dive.Sample] = [], time = 0
        for r in records {
            let o = r.at
            switch r.type {
            case 0x01, 0x03: // plongée, Avelo
                let status = r.type == 0x03 ? 0 : d[o + p + 11]
                let ccr = r.type != 0x03 && status & 0x10 == 0
                if ccr { mode = status & 0x08 != 0 ? 4 : 0 }
                let o2 = Int(d[o + p + 7]), he = Int(d[o + p + 8])
                if o2 != 0 || he != 0 {
                    let gas = Dive.Gas(oxygen: o2, helium: he, diluent: ccr)
                    if let i = gases.firstIndex(where: { $0.gas == gas }) { gases[i].active = true }
                    else { gases.append((gas, false, true)) }
                }
                var temperature = Int(Int8(bitPattern: d[o + p + 13]))
                if temperature < 0 { temperature = min(0, temperature + 102) } // correction des températures négatives
                time += interval
                let depth = Double(u16(d, o + p)) / 10
                samples.append(Dive.Sample(time: Double(time) / 1000, depth: imperial ? depth * 0.3048 : depth,
                                           temperature: imperial ? (Double(temperature) - 32) * 5 / 9 : Double(temperature),
                                           ppo2: ccr && status & 0x02 == 0 ? Double(d[o + p + 6]) / 100 : nil))
            case 0x02: // apnée : 4 échantillons de 8 octets, profondeur en pression absolue (mbar)
                mode = 7
                for i in 0..<4 {
                    let s = o + i * 8
                    guard d[s..<s + 8].contains(where: { $0 != 0 }) else { break }
                    time += interval
                    samples.append(Dive.Sample(time: Double(time) / 1000,
                                               depth: (Double(u16(d, s + 1)) - atmospheric) * 100 / (density * 9.80665),
                                               temperature: Double(Int16(bitPattern: UInt16(u16(d, s + 3)))) / 10, ppo2: nil))
                }
            default: break
            }
        }
        if logversion >= 8 { mode = Int(d[o4 + (pnf ? 1 : 112)]) }
        let isCCR = [0, 4, 5].contains(mode)

        // Heure locale de l'ordinateur ; le Teric (log ≥ 9) enregistre son fuseau, sinon on suppose celui de l'iPhone.
        let ticks = TimeInterval(u32(d, o0 + 12))
        let start: Date
        if let final, d[final + 13] == 8, logversion >= 9, let o5 = opening[5] {
            start = Date(timeIntervalSince1970: ticks - Double(Int32(bitPattern: UInt32(u32(d, o5 + 26)))) * 60 - Double(d[o5 + 30]) * 3600)
        } else {
            let wall = Date(timeIntervalSince1970: ticks)
            start = wall.addingTimeInterval(-Double(timeZone.secondsFromGMT(for: wall)))
        }
        let maxDepth = Double(u16(d, c0 + 4)) / (pnf ? 10 : 1) * (imperial ? 0.3048 : 1)
        let modes = [0: "Recycleur (CCR)", 5: "Recycleur (CCR)", 4: "Semi-fermé (SCR)", 1: "Circuit ouvert", 6: "Circuit ouvert",
                     12: "Circuit ouvert", 2: "Profondimètre", 3: "Profondimètre", 7: "Apnée"]
        return Dive(start: start,
                    duration: pnf ? u24(d, c0 + 6) : u16(d, c0 + 6) * 60,
                    maxDepth: maxDepth,
                    avgDepth: samples.isEmpty ? 0 : samples.map(\.depth).reduce(0, +) / Double(samples.count),
                    minTemperature: samples.compactMap(\.temperature).min(),
                    mode: modes[mode] ?? "Inconnu (\(mode))",
                    gases: mode == 7 ? [] : gases.filter { ($0.gas.oxygen != 0 || $0.gas.helium != 0) && ($0.enabled || $0.active)
                        && (!$0.gas.diluent || isCCR) }.map(\.gas),
                    samples: samples)
    }

    static func u16(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i + 1]) }
    static func u24(_ d: [UInt8], _ i: Int) -> Int { Int(d[i]) << 16 | u16(d, i + 1) }
    static func u32(_ d: [UInt8], _ i: Int) -> UInt32 { UInt32(d[i]) << 24 | UInt32(u24(d, i + 1)) }

    #if DEBUG
    static func selfCheck() {
        // RDBI du numéro de série : FF 01 04 00 22 80 10, une seule trame BLE [1 trame, n° 0].
        assert(frames(rdbi(idSerial), v2: false) == [[0x01, 0x00, 0xFF, 0x01, 0x04, 0x00, 0x22, 0x80, 0x10, 0xC0]], "trame RDBI")
        assert(frames(rdbi(idSerial), v2: true) == [[0xFF, 0x01, 0x00, 0x00, 0x03, 0x22, 0x80, 0x10, 0xC0]], "trame V2")
        // Échappement SLIP et découpage : 21 octets échappés → 18 + 3 octets utiles.
        let escaped = frames([0xC0, 0xDB] + [UInt8](repeating: 0x11, count: 12), v2: false)
        assert(escaped.count == 2 && escaped[0].count == 20 && escaped[1] == [0x02, 0x01, 0x11, 0x11, 0xC0], "découpage BLE")
        assert(Array(escaped[0][2..<10]) == [0xFF, 0x01, 0x0F, 0x00, 0xDB, 0xDC, 0xDB, 0xDD], "échappement SLIP")

        // Réponse RDBI du n° de série en deux notifications, avec un octet échappé.
        var reader = SlipReader()
        assert(reader.feed([0x02, 0x00, 0xC0, 0x01, 0xFF, 0x0C, 0x00, 0x62, 0x80, 0x10]) == nil, "début de paquet")
        let packet = reader.feed([0x02, 0x01] + Array("1A2B3C4".utf8) + [0xDB, 0xDC, 0xC0])
        assert(packet.flatMap { payload($0, v2: false) }.flatMap { rdbiResponse($0, id: idSerial) } == Array("1A2B3C4".utf8) + [0xC0],
               "réponse RDBI")
        assert(rdbiResponse([0x7F, 0x22, 0x31], id: idSerial) == nil, "refus RDBI")

        // LRE : 1 AB (littéral), 0 03 (3 zéros), 0 00 (fin), sur 9 octets = 8 valeurs de 9 bits.
        var out: [UInt8] = []
        assert(decompressLRE([0xD5, 0x80, 0xC0, 0, 0, 0, 0, 0, 0], into: &out) == true && out == [0xAB, 0, 0, 0], "LRE")
        assert(decompressLRE([0xD5], into: &out) == nil, "LRE taille invalide")
        var xored = [UInt8](repeating: 0, count: 32) + [UInt8](repeating: 5, count: 32) + [3]
        xored[0] = 1
        decompressXOR(&xored)
        assert(xored[0] == 1 && xored[32] == 4 && xored[33] == 5 && xored[64] == 7, "XOR")

        assert(uploadInit(address: manifestAddress, size: manifestSize, compressed: false)
               == [0x35, 0x00, 0x34, 0xE0, 0, 0, 0, 0x00, 0x06, 0x00], "requête de téléchargement")
        assert(uploadInitOK([0x75, 0x10, 0xFE], v2: false) && !uploadInitOK([0x75, 0x20, 0x10, 0x00], v2: false), "réponse init")
        assert(logBase([0x00, 0x80, 0, 0, 0, 0, 0, 0, 0]) == 0x8000_0000 && logBase([0, 0x90, 0, 0, 0]) == 0xC000_0000, "base")

        // Manifeste : une plongée, une supprimée, une déjà synchronisée (empreinte 01 02 03 04).
        var page = [UInt8](repeating: 0, count: manifestSize)
        page.replaceSubrange(0..<8, with: [0xA5, 0xC4, 0, 0, 9, 9, 9, 9]); page.replaceSubrange(20..<24, with: [0, 0, 0x12, 0x34])
        page.replaceSubrange(32..<34, with: [0x5A, 0x23])
        page.replaceSubrange(64..<72, with: [0xA5, 0xC4, 0, 0, 1, 2, 3, 4])
        assert(manifest(page, fingerprint: [1, 2, 3, 4]) == ([0x1234], false), "manifeste")

        // Plongée PNF : ouvertures 0-4, 3 échantillons en circuit ouvert sur air, fermetures 0-4, record final.
        func record(_ type: UInt8, _ fields: [Int: [UInt8]] = [:]) -> [UInt8] {
            var r = [UInt8](repeating: 0, count: 32)
            r[0] = type
            for (at, bytes) in fields { r.replaceSubrange(at..<at + bytes.count, with: bytes) }
            return r
        }
        let ticks: [UInt8] = [0x67, 0x8A, 0x3C, 0x00] // 2025-01-17 11:16:16 heure de l'ordinateur
        var dive = record(0x10, [12: ticks, 20: [21, 50], 30: [0, 0]]) + record(0x11, [16: [0x03, 0xF2]])
        dive += record(0x12) + record(0x13, [3: [0x04, 0x01]]) + record(0x14, [1: [6], 16: [10], 17: [0x00, 0x01]])
        for (depth, temp): (UInt16, UInt8) in [(52, 24), (183, 22), (98, 23)] {
            dive += record(0x01, [1: [UInt8(depth >> 8), UInt8(depth & 0xFF)], 8: [21, 0], 12: [0x10], 14: [temp]])
        }
        dive += record(0x20, [4: [0, 183], 6: [0, 0, 30]]) + record(0x21) + record(0x22) + record(0x23) + record(0x24)
        dive += record(0xFF, [13: [9]])
        let utc = TimeZone(identifier: "UTC")!
        let parsed = parse(dive, timeZone: utc)
        assert(parsed?.start == Date(timeIntervalSince1970: 0x678A_3C00) && parsed?.duration == 30, "date et durée")
        assert(parsed?.maxDepth == 18.3 && parsed?.minTemperature == 22 && parsed?.mode == "Circuit ouvert", "profondeur, mode")
        assert(parsed?.gases == [Dive.Gas(oxygen: 21, helium: 0, diluent: false)], "mélanges")
        assert(parsed?.samples.map(\.time) == [10, 20, 30] && parsed?.samples[1].depth == 18.3, "échantillons")
        assert(abs((parsed?.avgDepth ?? 0) - 11.1) < 0.001 && parsed?.samples[0].ppo2 == nil, "moyenne")
        assert(fingerprint(dive) == ticks && fileName(dive) == "2025-01-17 111616", "empreinte, nom")
        assert(parse(Array(dive[32...])) == nil, "ouverture manquante")
    }
    #endif
}
