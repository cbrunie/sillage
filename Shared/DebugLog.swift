import Foundation
import os

/// Journal des échanges Bluetooth : écran Journal de l'app, console Xcode, et fichier `Documents/Journal.log`
/// (visible dans Fichiers, et récupérable depuis le Mac avec `xcrun devicectl device copy from`).
@Observable
final class DebugLog {
    static let shared = DebugLog()
    private(set) var lines: [String] = []
    private let logger = Logger(subsystem: "fr.cbrunie.sillage", category: "bluetooth")
    let url = URL.documentsDirectory.appending(path: "Journal.log")
    private var file: FileHandle?

    private init() {
        // ponytail: on repart des 2000 dernières lignes à chaque lancement ; le fichier, lui, grossit sans limite.
        // Le tronquer s'il dépasse quelques Mo.
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            lines = text.split(separator: "\n").suffix(2000).map(String.init)
        } else {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        file = try? FileHandle(forWritingTo: url)
        _ = try? file?.seekToEnd()
        add("Sillage", "——— lancement ———")
    }

    func add(_ device: String, _ message: String) {
        let line = "\(Date.now.formatted(.iso8601.time(includingFractionalSeconds: true))) [\(device)] \(message)"
        logger.debug("\(line, privacy: .public)")
        lines.append(line)
        if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
        try? file?.write(contentsOf: Data((line + "\n").utf8))
    }

    var text: String { lines.joined(separator: "\n") }
}

extension Collection<UInt8> {
    /// Hexadécimal compact, tronqué au-delà de `limit` octets.
    func hex(limit: Int = 64) -> String {
        let shown = prefix(limit).map { String(format: "%02X", $0) }.joined()
        return count > limit ? "\(shown)… (\(count) o)" : shown
    }
}
