import Foundation

/// Parcours (fichiers GPX dans Documents/Parcours) et entraînements (Documents/Entraînements.json).
@Observable
final class PlanStore {
    static let shared = PlanStore()
    private(set) var courses: [Course] = []
    private(set) var workouts: [Workout] = []

    /// En démo, des parcours et entraînements d'exemple, rangés à part (Documents/Démo).
    private var base: URL { Demo.shared.isOn ? URL.documentsDirectory.appending(path: "Démo", directoryHint: .isDirectory) : .documentsDirectory }
    private var folder: URL { base.appending(path: "Parcours", directoryHint: .isDirectory) }
    private var workoutsURL: URL { base.appending(path: "Entraînements.json") }

    private init() { reload() }

    func reload() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if Demo.shared.isOn { seedDemo() }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        courses = files.filter { $0.pathExtension.lowercased() == "gpx" }.compactMap(GPX.load).sorted { $0.name < $1.name }
        workouts = (try? JSONDecoder().decode([Workout].self, from: Data(contentsOf: workoutsURL))) ?? []
    }

    /// Copie un GPX choisi dans Fichiers (accès temporaire au fichier source).
    func importGPX(_ source: URL) throws {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var destination = folder.appending(path: source.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            destination = folder.appending(path: "\(source.deletingPathExtension().lastPathComponent) \(Int(Date.now.timeIntervalSince1970)).gpx")
        }
        try FileManager.default.copyItem(at: source, to: destination)
        guard GPX.load(destination) != nil else {
            try? FileManager.default.removeItem(at: destination)
            throw GPX.Invalid()
        }
        reload()
    }

    func delete(_ course: Course) {
        try? FileManager.default.removeItem(at: course.url)
        reload()
    }

    func save(_ workout: Workout) {
        if let i = workouts.firstIndex(where: { $0.id == workout.id }) { workouts[i] = workout } else { workouts.append(workout) }
        persist()
    }

    /// Importe un entraînement venu d'ailleurs (intervals.icu), sous un nouvel identifiant.
    func add(_ workout: Workout) {
        var copy = workout
        copy.id = UUID()
        save(copy)
    }

    func delete(_ workout: Workout) {
        workouts.removeAll { $0.id == workout.id }
        persist()
    }

    /// Exemples de la démo : la boucle du Vercors (celle de l'Edge) et deux entraînements.
    private func seedDemo() {
        let gpx = folder.appending(path: "Boucle du Vercors.gpx")
        if !FileManager.default.fileExists(atPath: gpx.path) {
            let points = (0...240).map { i -> String in
                let p = DemoFiles.Sport.ride.point(Double(i) / 240)
                return String(format: "<trkpt lat=\"%.6f\" lon=\"%.6f\"><ele>%.0f</ele></trkpt>", p.lat, p.lon, p.alt)
            }
            let xml = "<?xml version=\"1.0\"?><gpx version=\"1.1\" creator=\"Sillage\"><trk><name>Boucle du Vercors</name><trkseg>"
                + points.joined() + "</trkseg></trk></gpx>"
            try? xml.write(to: gpx, atomically: true, encoding: .utf8)
        }
        guard !FileManager.default.fileExists(atPath: workoutsURL.path) else { return }
        let intervals = Workout(name: "Fractionné 6 × 400 m", sport: .running, steps: [
            .init(kind: .warmup, duration: .time(seconds: 900), target: .heartRate(low: 120, high: 145)),
            .init(kind: .active, duration: .distance(meters: 400), target: .pace(low: 225, high: 240), repeats: 6),
            .init(kind: .recovery, duration: .time(seconds: 90), target: .none, repeats: 6),
            .init(kind: .cooldown, duration: .time(seconds: 600), target: .none),
        ])
        let sweetSpot = Workout(name: "Sweet spot 3 × 12 min", sport: .cycling, steps: [
            .init(kind: .warmup, duration: .time(seconds: 900), target: .power(low: 130, high: 170)),
            .init(kind: .active, duration: .time(seconds: 720), target: .power(low: 225, high: 245), repeats: 3),
            .init(kind: .recovery, duration: .time(seconds: 300), target: .power(low: 120, high: 150), repeats: 3),
            .init(kind: .cooldown, duration: .open, target: .none),
        ])
        try? JSONEncoder().encode([intervals, sweetSpot]).write(to: workoutsURL, options: .atomic)
    }

    private func persist() {
        try? JSONEncoder().encode(workouts).write(to: workoutsURL, options: .atomic)
    }
}

/// Lecture des GPX : traces (`trkpt`), à défaut itinéraires (`rtept`), avec l'altitude si présente.
nonisolated enum GPX {
    struct Invalid: LocalizedError { var errorDescription: String? { "Ce fichier n'est pas un GPX lisible (aucun point)." } }

    static func load(_ url: URL) -> Course? {
        guard let parser = XMLParser(contentsOf: url) else { return nil }
        let reader = Reader()
        parser.delegate = reader
        guard parser.parse() else { return nil }
        let points = reader.track.isEmpty ? reader.route : reader.track
        guard points.count > 1 else { return nil }
        return Course(url: url, name: reader.name ?? url.deletingPathExtension().lastPathComponent, points: points)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var track: [Course.Point] = [], route: [Course.Point] = []
        var name: String?
        private var current: Course.Point?, inRoute = false, text = "", depth = 0

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            text = ""
            depth += 1
            if element == "trkpt" || element == "rtept", let lat = attributes["lat"].flatMap(Double.init), let lon = attributes["lon"].flatMap(Double.init) {
                current = .init(latitude: lat, longitude: lon)
                inRoute = element == "rtept"
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            defer { depth -= 1 }
            switch element {
            case "ele": current?.elevation = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
            case "trkpt": if let current { track.append(current) }; current = nil
            case "rtept": if let current { route.append(current) }; current = nil
            // Le premier nom trouvé (piste, itinéraire ou métadonnées), hors points.
            case "name" where current == nil && name == nil:
                let n = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !n.isEmpty { name = n }
            default: break
            }
        }
    }
}
