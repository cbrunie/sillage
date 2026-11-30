import Foundation

/// Un parcours à suivre : un fichier GPX importé, rangé dans Documents/Parcours.
nonisolated struct Course: Identifiable, Hashable, Sendable {
    var id: URL { url }
    let url: URL
    var name: String
    var points: [Point]

    nonisolated struct Point: Hashable, Sendable {
        var latitude: Double, longitude: Double
        var elevation: Double?
    }

    /// Distance totale en mètres (haversine entre points successifs).
    var distance: Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + Self.meters($1.0, $1.1) }
    }

    /// Dénivelé positif en mètres (seuil de 2 m pour ignorer le bruit du GPS).
    var ascent: Double {
        var total = 0.0, reference = points.first?.elevation
        for p in points {
            guard let e = p.elevation, let r = reference else { continue }
            if e - r > 2 { total += e - r; reference = e } else if r - e > 2 { reference = e }
        }
        return total
    }

    static func meters(_ a: Point, _ b: Point) -> Double {
        let r = 6_371_000.0, rad = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * rad, dLon = (b.longitude - a.longitude) * rad
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * rad) * cos(b.latitude * rad) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * r * asin(min(1, h.squareRoot()))
    }
}

/// Un entraînement structuré : une suite d'étapes, éventuellement répétées.
nonisolated struct Workout: Identifiable, Hashable, Codable, Sendable {
    var id = UUID()
    var name: String
    var sport: Sport
    var steps: [Step]

    nonisolated enum Sport: String, Codable, CaseIterable, Sendable { case running = "Course", cycling = "Vélo" }

    nonisolated struct Step: Identifiable, Hashable, Codable, Sendable {
        var id = UUID()
        var kind: Kind
        var duration: Duration
        var target: Target
        /// Nombre de répétitions de cette étape et des `repeatCount`… — simple : répéter `repeats` fois cette étape seule.
        var repeats = 1

        nonisolated enum Kind: String, Codable, CaseIterable, Sendable {
            case warmup = "Échauffement", active = "Effort", recovery = "Récupération", cooldown = "Retour au calme"
        }
        nonisolated enum Duration: Hashable, Codable, Sendable {
            case time(seconds: Int), distance(meters: Int), open
        }
        nonisolated enum Target: Hashable, Codable, Sendable {
            case none
            case heartRate(low: Int, high: Int)   // bpm
            case pace(low: Int, high: Int)        // s/km (course)
            case power(low: Int, high: Int)       // W (vélo)
        }
    }
}

/// Un appareil capable de recevoir des parcours et/ou des entraînements.
protocol PlanReceiver: Device {
    var acceptsCourses: Bool { get }
    var acceptsWorkouts: Bool { get }
    /// Envoie un parcours ; lève une erreur lisible en cas d'échec.
    func send(course: Course) async throws
    func send(workout: Workout) async throws
}
