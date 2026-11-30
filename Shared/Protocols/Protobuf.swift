import Foundation

// ponytail: protobuf minimal à la main (varint + sous-messages). Les messages iGPSport sont tout petits ;
// passer à swift-protobuf si on en utilise beaucoup plus (Garmin en a des dizaines).
nonisolated struct Protobuf {
    var bytes: [UInt8] = []

    enum Value {
        case varint(UInt64)
        case bytes([UInt8])

        var int: Int { if case .varint(let v) = self { Int(truncatingIfNeeded: v) } else { 0 } }
        /// Sous-message décodé (vide s'il est corrompu).
        var fields: [Int: [Value]] { Protobuf.decode(data) ?? [:] }
        var data: [UInt8] { if case .bytes(let b) = self { b } else { [] } }
        var string: String { String(decoding: data, as: UTF8.self) }
    }

    init() {}

    init(_ fields: [(Int, Int)]) {
        for (field, value) in fields { varint(field, UInt64(value)) }
    }

    /// Ré-encode un message décodé, pour en modifier un champ sans perdre ceux qu'on ne connaît pas.
    // ponytail: les champs fixed32/64 reviennent en varint (le décodeur les fusionne). Aucun message iGPSport
    // n'en utilise ; garder le type filaire dans `Value` si ça change.
    init(fields: [Int: [Value]]) {
        for (field, values) in fields.sorted(by: { $0.key < $1.key }) {
            for value in values { append(field, value) }
        }
    }

    mutating func append(_ field: Int, _ value: Value) {
        switch value {
        case .varint(let v): varint(field, v)
        case .bytes(let b): lengthDelimited(field, b)
        }
    }

    mutating func lengthDelimited(_ field: Int, _ data: [UInt8]) {
        Self.writeVarint(UInt64(field << 3 | 2), into: &bytes)
        Self.writeVarint(UInt64(data.count), into: &bytes)
        bytes += data
    }

    mutating func varint(_ field: Int, _ value: UInt64) {
        Self.writeVarint(UInt64(field << 3), into: &bytes)
        Self.writeVarint(value, into: &bytes)
    }

    mutating func message(_ field: Int, _ message: Protobuf) { lengthDelimited(field, message.bytes) }

    private static func writeVarint(_ value: UInt64, into bytes: inout [UInt8]) {
        var v = value
        while v >= 0x80 { bytes.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        bytes.append(UInt8(v))
    }

    /// Champs d'un message, par numéro. Les champs répétés gardent leur ordre. `nil` si le message est corrompu.
    static func decode(_ data: some Collection<UInt8>) -> [Int: [Value]]? {
        let b = Array(data)
        var i = 0
        func varint() -> UInt64? {
            var result: UInt64 = 0, shift: UInt64 = 0
            while i < b.count, shift < 64 {
                let byte = b[i]; i += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }
        var fields: [Int: [Value]] = [:]
        while i < b.count {
            guard let key = varint() else { return nil }
            let value: Value
            switch key & 7 {
            case 0:
                guard let v = varint() else { return nil }
                value = .varint(v)
            case 1, 5:
                let size = key & 7 == 1 ? 8 : 4
                guard i + size <= b.count else { return nil }
                value = .varint(b[i..<i + size].reversed().reduce(0) { $0 << 8 | UInt64($1) })
                i += size
            case 2:
                guard let n = varint(), i + Int(n) <= b.count else { return nil }
                value = .bytes(Array(b[i..<i + Int(n)]))
                i += Int(n)
            default:
                return nil
            }
            fields[Int(key >> 3), default: []].append(value)
        }
        return fields
    }
}
