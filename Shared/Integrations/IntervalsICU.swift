import Foundation

/// Intégration intervals.icu, facultative : envoie les activités des vrais appareils avec ta clé d'API personnelle
/// (intervals.icu › Réglages › Developer Settings). Identifiant d'athlète et clé restent dans le trousseau.
@Observable
final class IntervalsICU {
    static let shared = IntervalsICU()
    private static let uploadedKey = "icu.uploaded", autoKey = "icu.auto"

    var athleteID: String { didSet { Keychain.set("icu.athlete", athleteID) } }
    var apiKey: String { didSet { Keychain.set("icu.key", apiKey) } }
    var isAutoUpload: Bool { didSet { UserDefaults.standard.set(isAutoUpload, forKey: Self.autoKey) } }
    private(set) var lastError: String?
    private(set) var isUploading = false
    private(set) var uploadedCount = 0
    /// Vrai une fois la clé vérifiée auprès d'intervals.icu.
    private(set) var isConnected = UserDefaults.standard.bool(forKey: "icu.connected") {
        didSet { UserDefaults.standard.set(isConnected, forKey: "icu.connected") }
    }

    var hasCredentials: Bool { !athleteID.isEmpty && !apiKey.isEmpty }

    private init() {
        athleteID = Keychain.get("icu.athlete") ?? ""
        apiKey = Keychain.get("icu.key") ?? ""
        isAutoUpload = UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true
    }

    private var uploaded: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.uploadedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.uploadedKey) }
    }

    /// L'identifiant tel qu'affiché par intervals.icu (« i12345 ») ou juste le nombre.
    private var athlete: String { athleteID.hasPrefix("i") ? athleteID : "i\(athleteID)" }

    private func request(_ path: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://intervals.icu/api/v1/athlete/\(athlete)\(path)")!)
        let basic = Data("API_KEY:\(apiKey)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// Vérifie identifiant et clé en lisant le profil.
    func connect() async {
        lastError = nil
        do {
            let (_, response) = try await URLSession.shared.data(for: request(""))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw StravaError("intervals.icu a refusé (\(status)) : vérifie l'identifiant et la clé.") }
            isConnected = true
        } catch {
            lastError = error.localizedDescription
        }
    }

    func disconnect() {
        isConnected = false
        apiKey = ""
    }

    // MARK: - Entraînements prévus (pour planifier)

    struct Planned: Identifiable, Sendable { let id: Int; let date: String; let workout: Workout }

    /// Entraînements prévus au calendrier sur les 3 prochaines semaines, convertis en entraînements Sillage.
    func plannedWorkouts() async throws -> [Planned] {
        let today = Date.now, later = Calendar.current.date(byAdding: .day, value: 21, to: today)!
        let day = Date.ISO8601FormatStyle().year().month().day()
        var request = request("/events?oldest=\(today.formatted(day))&newest=\(later.formatted(day))&resolve=true")
        request.httpMethod = "GET"
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw StravaError("intervals.icu n'a pas répondu à la lecture du calendrier.") }
        let events = (try JSONSerialization.jsonObject(with: data) as? [[String: Any]]) ?? []
        return events.compactMap { e in
            guard (e["category"] as? String) == "WORKOUT", let id = e["id"] as? Int,
                  let doc = e["workout_doc"] as? [String: Any], let steps = doc["steps"] as? [[String: Any]] else { return nil }
            let type = (e["type"] as? String ?? "").lowercased()
            let sport: Workout.Sport = type.contains("run") ? .running : .cycling
            let workout = Workout(name: e["name"] as? String ?? "Entraînement", sport: sport, steps: Self.steps(steps))
            return Planned(id: id, date: String((e["start_date_local"] as? String ?? "").prefix(10)), workout: workout)
        }
    }

    /// Étapes intervals.icu → étapes Sillage. Les blocs répétés (`reps` + `steps`) sont aplatis en étapes répétées.
    // ponytail: une cible exprimée seulement en % (FTP, FC max…) sans valeur absolue résolue est ignorée.
    private static func steps(_ raw: [[String: Any]]) -> [Workout.Step] {
        raw.flatMap { s -> [Workout.Step] in
            if let inner = s["steps"] as? [[String: Any]] {
                let reps = s["reps"] as? Int ?? 1
                return steps(inner).map { var step = $0; step.repeats *= reps; return step }
            }
            let kind: Workout.Step.Kind = (s["warmup"] as? Bool ?? false) ? .warmup : (s["cooldown"] as? Bool ?? false) ? .cooldown
                : ((s["intensity"] as? String) == "recovery" || (s["text"] as? String ?? "").localizedCaseInsensitiveContains("récup")) ? .recovery : .active
            let duration: Workout.Step.Duration = if let m = s["distance"] as? Double, m > 0 { .distance(meters: Int(m)) }
                else if let t = s["duration"] as? Double, t > 0 { .time(seconds: Int(t)) } else { .open }
            return [Workout.Step(kind: kind, duration: duration, target: target(s))]
        }
    }

    private static func target(_ s: [String: Any]) -> Workout.Step.Target {
        func range(_ key: String) -> (Int, Int, String)? {
            guard let t = s[key] as? [String: Any] else { return nil }
            let units = t["units"] as? String ?? ""
            let start = (t["start"] as? Double) ?? (t["value"] as? Double)
            let end = (t["end"] as? Double) ?? start
            guard let start, let end else { return nil }
            return (Int(min(start, end)), Int(max(start, end)), units)
        }
        if let (l, h, u) = range("power"), u == "w" { return .power(low: l, high: h) }
        if let (l, h, u) = range("hr"), u == "bpm" { return .heartRate(low: l, high: h) }
        // Allure : intervals.icu la donne en m/s ; on la convertit en s/km.
        if let (l, h, u) = range("pace"), u == "m/s" || u == "mps", l > 0 { return .pace(low: 1000 / max(h, 1), high: 1000 / l) }
        return .none
    }

    /// Envoie les activités FIT pas encore envoyées. Jamais la démo.
    func upload(_ files: [URL], force: Bool = false) async {
        guard isConnected, force || isAutoUpload, !isUploading else { return }
        isUploading = true
        defer { isUploading = false }
        var done = uploaded
        for url in files where url.pathExtension == "fit" && !done.contains(url.lastPathComponent) && !url.path.contains("/Démo/") {
            do {
                try await send(url)
                done.insert(url.lastPathComponent)
                uploaded = done
                uploadedCount += 1
            } catch {
                lastError = "\(url.deletingPathExtension().lastPathComponent) : \(error.localizedDescription)"
                return
            }
        }
    }

    private func send(_ url: URL) async throws {
        let boundary = "sillage-\(UUID().uuidString)"
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(url.lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body += try Data(contentsOf: url)
        body += Data("\r\n--\(boundary)--\r\n".utf8)
        var request = request("/activities")
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let message = String(decoding: data.prefix(200), as: UTF8.self)
        // intervals.icu repère lui-même les doublons : une activité déjà présente compte comme envoyée.
        if (200..<300).contains(status) || message.localizedCaseInsensitiveContains("duplicate") { return }
        throw StravaError("intervals.icu a refusé l'envoi (\(status)).")
    }
}
