import SwiftUI

extension Device {
    /// Recherche sur le nom affiché, le nom Bluetooth, la marque et les infos (modèle, firmware…).
    func matches(_ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        let haystack = [displayName, name, Brand(self).name] + details.compactMap(\.value)
        return haystack.contains { $0.localizedStandardContains(q) }
    }
}

extension Summaries {
    /// Recherche sur le titre (« Vélo · 27 km »), la date et la durée d'une activité.
    func matches(_ url: URL, _ query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        guard let s = items[url] else { return false }
        return [s.title, s.subtitle, s.category.rawValue].contains { $0.localizedStandardContains(q) }
    }
}

