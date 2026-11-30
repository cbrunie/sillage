import CoreLocation
import Foundation
import HealthKit

/// Copie facultative des activités dans Apple Santé. Désactivée par défaut (Sillage garde tout pour lui) ;
/// une fois activée, chaque nouvelle activité des vrais appareils y est ajoutée une seule fois.
/// Seulement l'écriture : Sillage ne lit rien dans Santé.
@Observable
final class HealthSync {
    static let shared = HealthSync()
    private let store = HKHealthStore()
    private static let enabledKey = "health.enabled", exportedKey = "health.exported"

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: HealthSync.enabledKey)
    private(set) var lastError: String?
    private var isExporting = false

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Noms des fichiers déjà copiés (le nom suffit : il commence par la date et l'heure).
    private var exported: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.exportedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.exportedKey) }
    }

    private static let writeTypes: Set<HKSampleType> = [
        .workoutType(), HKSeriesType.workoutRoute(),
        HKQuantityType(.distanceCycling), HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceSwimming),
        HKQuantityType(.activeEnergyBurned), HKQuantityType(.heartRate),
    ]

    func setEnabled(_ on: Bool) async {
        lastError = nil
        guard on else {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            return
        }
        do {
            try await store.requestAuthorization(toShare: Self.writeTypes, read: [])
            isEnabled = true
            UserDefaults.standard.set(true, forKey: Self.enabledKey)
        } catch {
            lastError = "Apple Santé a refusé : \(error.localizedDescription)"
        }
    }

    /// Copie dans Santé les activités pas encore copiées. Les appareils de démo ne sont jamais copiés.
    func exportNew(_ files: [URL]) async {
        guard isEnabled, !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        var done = exported
        for url in files where !done.contains(url.lastPathComponent) && !url.path.contains("/Démo/") {
            do {
                if url.pathExtension == "fit" {
                    try await save(activity: try FitActivity.load(url))
                } else if url.pathExtension == "json", case .success(let dive) = await DiveView.load(url) {
                    try await save(dive: dive)
                }
                done.insert(url.lastPathComponent)
                exported = done
            } catch {
                lastError = "\(url.deletingPathExtension().lastPathComponent) : \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Écriture

    private func save(activity a: FitActivity) async throws {
        guard let start = a.start, let duration = a.elapsedTime ?? a.timerTime, duration > 0 else { return }
        let end = start.addingTimeInterval(duration)
        let (type, distanceType): (HKWorkoutActivityType, HKQuantityTypeIdentifier?) = switch a.sportSymbol {
        case "figure.outdoor.cycle": (.cycling, .distanceCycling)
        case "figure.run": (.running, .distanceWalkingRunning)
        case "figure.walk": (.walking, .distanceWalkingRunning)
        case "figure.hiking": (.hiking, .distanceWalkingRunning)
        case "figure.pool.swim": (.swimming, .distanceSwimming)
        default: (.other, nil)
        }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = type
        configuration.locationType = a.records.contains { $0.latitude != nil } ? .outdoor : .unknown
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: start)

        var samples: [HKSample] = []
        if let distanceType, let distance = a.distance, distance > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(distanceType), quantity: HKQuantity(unit: .meter(), doubleValue: distance),
                                            start: start, end: end))
        }
        if let calories = a.calories, calories > 0 {
            samples.append(HKQuantitySample(type: HKQuantityType(.activeEnergyBurned),
                                            quantity: HKQuantity(unit: .kilocalorie(), doubleValue: Double(calories)), start: start, end: end))
        }
        // Cardio : un point toutes les 30 s suffit pour Santé.
        var lastHeartRate: Date?
        let bpm = HKUnit.count().unitDivided(by: .minute())
        for record in a.records {
            guard let time = record.timestamp, let hr = record.heartRate, hr > 0 else { continue }
            if let lastHeartRate, time.timeIntervalSince(lastHeartRate) < 30 { continue }
            lastHeartRate = time
            samples.append(HKQuantitySample(type: HKQuantityType(.heartRate), quantity: HKQuantity(unit: bpm, doubleValue: Double(hr)),
                                            start: time, end: time))
        }
        if !samples.isEmpty { try await builder.addSamples(samples) }
        try await builder.endCollection(at: end)
        guard let workout = try await builder.finishWorkout() else { return }

        let locations = a.records.compactMap { r -> CLLocation? in
            guard let lat = r.latitude, let lon = r.longitude, let time = r.timestamp else { return nil }
            return CLLocation(coordinate: .init(latitude: lat, longitude: lon), altitude: r.altitude ?? 0,
                              horizontalAccuracy: 5, verticalAccuracy: r.altitude == nil ? -1 : 5, timestamp: time)
        }
        if !locations.isEmpty {
            let route = HKWorkoutRouteBuilder(healthStore: store, device: .local())
            try await route.insertRouteData(locations)
            try await route.finishRoute(with: workout, metadata: nil)
        }
    }

    /// Plongée : une séance « plongée sous-marine » avec sa durée. La profondeur n'est pas copiée
    /// (Apple réserve son écriture aux apps d'Apple Watch Ultra autorisées).
    private func save(dive: Shearwater.Dive) async throws {
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = .underwaterDiving
        configuration.locationType = .outdoor
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        try await builder.beginCollection(at: dive.start)
        try await builder.endCollection(at: dive.start.addingTimeInterval(Double(dive.duration)))
        _ = try await builder.finishWorkout()
    }
}
