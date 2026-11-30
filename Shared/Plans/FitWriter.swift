import Foundation

/// Échec d'envoi d'un parcours ou d'un entraînement, avec un message lisible.
nonisolated struct PlanError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Écrit les fichiers FIT envoyés aux appareils : parcours (course) et entraînement (workout).
/// Mêmes messages que Gadgetbridge (GpxRouteFileConverter, GarminWorkoutFitEncoder), numéros de champs du FIT SDK.
/// ponytail: un seul type de message local (0), redéfini à chaque changement de forme : valide en FIT, un peu plus gros.
nonisolated enum FitWriter {
    // Types de base FIT.
    private static let enumT: UInt8 = 0x00, uint8: UInt8 = 0x02, uint16: UInt8 = 0x84, sint32: UInt8 = 0x85,
                       uint32: UInt8 = 0x86, string: UInt8 = 0x07, uint32z: UInt8 = 0x8C

    private typealias Field = (num: UInt8, type: UInt8, bytes: [UInt8])

    private static func f(_ num: UInt8, _ type: UInt8, _ value: Int) -> Field {
        let size = [enumT: 1, uint8: 1, uint16: 2][type] ?? 4
        return (num, type, GFDI.le(value, size))
    }

    /// Texte nul-terminé, 255 octets au plus.
    private static func text(_ num: UInt8, _ s: String) -> Field {
        var t = s
        while t.utf8.count > 254 { t.removeLast() }
        return (num, string, Array(t.utf8) + [0])
    }

    private static func semicircles(_ degrees: Double) -> Int { Int((degrees * 2_147_483_648 / 180).rounded()) }

    private struct Writer {
        var body: [UInt8] = []
        var definition: [UInt8] = []

        mutating func add(_ global: Int, _ fields: [Field]) {
            let def: [UInt8] = [0x40, 0, 0] + GFDI.le(global, 2) + [UInt8(fields.count)]
                + fields.flatMap { [$0.num, UInt8($0.bytes.count), $0.type] }
            if def != definition { body += def; definition = def }
            body.append(0)
            for field in fields { body += field.bytes }
        }

        /// En-tête de 14 octets (protocole 1.0, profil 21.117 comme Gadgetbridge), données, CRC du fichier.
        var file: [UInt8] {
            var header: [UInt8] = [14, 16] + GFDI.le(21117, 2) + GFDI.le(body.count, 4) + Array(".FIT".utf8)
            header += GFDI.le(Int(GFDI.crc(header)), 2)
            let all = header + body
            return all + GFDI.le(Int(GFDI.crc(all)), 2)
        }
    }

    /// file_id + file_creator, communs aux deux fichiers. Fabricant 1 / produit 65534 : « développement », comme Gadgetbridge.
    private static func header(_ w: inout Writer, type: Int, time: Int) {
        w.add(0, [f(0, enumT, type), f(1, uint16, 1), f(2, uint16, 65534), f(3, uint32z, 1), f(4, uint32, time),
                  f(5, uint16, 1), text(8, "Sillage")])
        w.add(49, [f(0, uint16, 1)])
    }

    // MARK: - Parcours

    /// Parcours FIT (file_id type 6) : course, lap, event start, un record par point, event stop.
    /// Horodatage fictif à 1,4 m/s depuis `date`, sport générique : comme Gadgetbridge.
    // ponytail: pas de course_point (virages) : `Course` n'a pas de points de navigation.
    static func course(_ course: Course, date: Date = .now) -> [UInt8] {
        let t0 = GFDI.garminTime(date)
        var t = t0, distance = 0.0, ascent = 0.0, descent = 0.0
        var records: [[Field]] = []
        var previous = course.points.first
        for p in course.points {
            let step = previous.map { Course.meters($0, p) } ?? 0
            if let a = previous?.elevation, let b = p.elevation { if b > a { ascent += b - a } else { descent += a - b } }
            distance += step
            t += Int(step / 1.4)
            var fields = [f(253, uint32, t), f(0, sint32, semicircles(p.latitude)), f(1, sint32, semicircles(p.longitude)),
                          f(5, uint32, Int((distance * 100).rounded()))]
            if let e = p.elevation { fields.append(f(2, uint16, Int(((e + 500) * 5).rounded()))) }
            records.append(fields)
            previous = p
        }
        let first = course.points.first, last = course.points.last

        var w = Writer()
        header(&w, type: 6, time: t0)
        w.add(31, [f(4, enumT, 0), text(5, course.name)])
        var lap = [f(254, uint16, 0), f(253, uint32, t0), f(2, uint32, t0), f(7, uint32, (t - t0) * 1000),
                   f(8, uint32, (t - t0) * 1000), f(9, uint32, Int((distance * 100).rounded())),
                   f(21, uint16, Int(ascent.rounded())), f(22, uint16, Int(descent.rounded())), f(25, enumT, 0)]
        if let first, let last {
            lap += [f(3, sint32, semicircles(first.latitude)), f(4, sint32, semicircles(first.longitude)),
                    f(5, sint32, semicircles(last.latitude)), f(6, sint32, semicircles(last.longitude))]
        }
        w.add(19, lap)
        w.add(21, [f(253, uint32, t0), f(0, enumT, 0), f(1, enumT, 0), f(4, uint8, 0)])  // timer, start
        for r in records { w.add(20, r) }
        // L'arrêt doit être à la fin, sinon certaines montres se figent (Gadgetbridge).
        w.add(21, [f(253, uint32, t), f(0, enumT, 0), f(1, enumT, 9), f(4, uint8, 0)])  // timer, stop_disable_all
        return w.file
    }

    // MARK: - Entraînement

    /// Entraînement FIT (file_id type 5) : workout, puis workout_step. Une étape répétée est suivie
    /// d'une étape « répéter jusqu'à » (duration_type 6) qui renvoie à elle.
    static func workout(_ workout: Workout, date: Date = .now) -> [UInt8] {
        var steps: [[Field]] = []
        for step in workout.steps {
            let index = steps.count
            var fields = [f(254, uint16, index), f(7, enumT, intensity(step.kind))]
            switch step.duration {
            case .time(let s): fields += [f(1, enumT, 0), f(2, uint32, s * 1000)]   // ms
            case .distance(let m): fields += [f(1, enumT, 1), f(2, uint32, m * 100)] // cm
            case .open: fields += [f(1, enumT, 5)]
            }
            // Cibles « personnalisées » : target_value 0, bornes basses et hautes (#7426 de Gadgetbridge).
            switch step.target {
            case .none: fields += [f(3, enumT, 2), f(4, uint32, 0)]
            case .heartRate(let low, let high):  // bpm + 100
                fields += [f(3, enumT, 1), f(4, uint32, 0), f(5, uint32, min(low, high) + 100), f(6, uint32, max(low, high) + 100)]
            case .pace(let low, let high):  // s/km → mm/s, l'allure lente donne la vitesse basse
                let slow = max(low, high, 1), fast = max(min(low, high), 1)
                fields += [f(3, enumT, 0), f(4, uint32, 0), f(5, uint32, 1_000_000 / slow), f(6, uint32, 1_000_000 / fast)]
            case .power(let low, let high):  // W + 1000, puissance 3 s
                fields += [f(3, enumT, 7), f(4, uint32, 0), f(5, uint32, min(low, high) + 1000), f(6, uint32, max(low, high) + 1000)]
            }
            steps.append(fields)
            if step.repeats > 1 {
                steps.append([f(254, uint16, steps.count), f(1, enumT, 6), f(2, uint32, index), f(4, uint32, step.repeats)])
            }
        }

        var w = Writer()
        header(&w, type: 5, time: GFDI.garminTime(date))
        w.add(26, [f(254, uint16, 0), text(8, workout.name), f(4, enumT, workout.sport == .running ? 1 : 2),
                   f(11, enumT, 0), f(5, uint32z, 32), f(6, uint16, steps.count)])
        for s in steps { w.add(27, s) }
        return w.file
    }

    /// Intensité FIT : active 0, warmup 2, cooldown 3, recovery 4.
    private static func intensity(_ kind: Workout.Step.Kind) -> Int {
        switch kind {
        case .active: 0
        case .warmup: 2
        case .cooldown: 3
        case .recovery: 4
        }
    }

    #if DEBUG
    static func selfCheck() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let course = Course(url: URL(filePath: "/tmp/test.gpx"), name: "Boucle d'essai", points: [
            .init(latitude: 45.19, longitude: 5.72, elevation: 210),
            .init(latitude: 45.20, longitude: 5.72, elevation: 250),
            .init(latitude: 45.20, longitude: 5.73, elevation: nil),
            .init(latitude: 45.19, longitude: 5.73, elevation: 220),
        ])
        let fit = FitWriter.course(course, date: date)
        assert(fit[0] == 14 && Array(fit[8..<12]) == Array(".FIT".utf8), "en-tête FIT")
        assert(GFDI.crc(fit[0..<14]) == 0 && GFDI.crc(fit) == 0, "CRC en-tête et fichier")
        assert(Int(fit[4]) | Int(fit[5]) << 8 | Int(fit[6]) << 16 == fit.count - 16, "taille des données")
        let a = try! FitActivity.decode(fit)
        assert(a.records.count == 4, "records")
        assert(abs(a.records[1].latitude! - 45.20) < 1e-6 && abs(a.records[2].longitude! - 5.73) < 1e-6, "positions")
        assert(a.records.map(\.altitude) == [210, 250, nil, 220], "altitudes")
        assert(abs(a.records.last!.distance! - course.distance) < 0.02, "distance cumulée")
        assert(a.records[0].timestamp == date && a.records[1].timestamp == date.addingTimeInterval(Double(Int(Course.meters(course.points[0], course.points[1]) / 1.4))), "horodatages à 1,4 m/s")

        let workout = Workout(name: "Fractionné", sport: .running, steps: [
            .init(kind: .warmup, duration: .time(seconds: 600), target: .heartRate(low: 120, high: 140)),
            .init(kind: .active, duration: .distance(meters: 400), target: .pace(low: 240, high: 250), repeats: 6),
            .init(kind: .cooldown, duration: .open, target: .none),
        ])
        let w = FitWriter.workout(workout, date: date)
        assert(GFDI.crc(w[0..<14]) == 0 && GFDI.crc(w) == 0, "CRC entraînement")
        assert((try? FitActivity.decode(w)) != nil, "entraînement lisible")
        // 4 étapes : échauffement, 400 m, répéter ×6 l'étape 1, retour au calme. Vitesse 1e6/250 = 4000 mm/s.
        let repeatStep: [UInt8] = [0] + GFDI.le(2, 2) + [6] + GFDI.le(1, 4) + GFDI.le(6, 4)
        assert(w.firstRange(of: repeatStep) != nil, "étape de répétition")
        assert(w.firstRange(of: GFDI.le(4000, 4) + GFDI.le(4166, 4)) != nil, "cible d'allure")
    }
    #endif
}
