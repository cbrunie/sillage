import Foundation

/// Intégration Strava, facultative : envoie les activités des vrais appareils sur ton compte.
/// Il faut créer sa propre « app » Strava (strava.com/settings/api) : identifiant et secret restent dans le trousseau.
/// C'est le seul endroit où Sillage va sur internet, et seulement une fois connecté.
@Observable
final class Strava {
    static let shared = Strava()
    /// Adresse de retour après la connexion : le « domaine de rappel » de l'app Strava doit être `localhost`.
    static let callbackScheme = "sillage"
    private static let redirect = "sillage://localhost/strava"
    private static let uploadedKey = "strava.uploaded", autoKey = "strava.auto"

    var clientID: String { didSet { Keychain.set("strava.clientID", clientID) } }
    var clientSecret: String { didSet { Keychain.set("strava.clientSecret", clientSecret) } }
    private(set) var athlete: String? = UserDefaults.standard.string(forKey: "strava.athlete")
    var isAutoUpload: Bool { didSet { UserDefaults.standard.set(isAutoUpload, forKey: Self.autoKey) } }
    private(set) var lastError: String?
    private(set) var isUploading = false
    private(set) var uploadedCount = 0

    var hasCredentials: Bool { !clientID.isEmpty && !clientSecret.isEmpty }
    var isConnected: Bool { Keychain.get("strava.refresh") != nil }

    private init() {
        clientID = Keychain.get("strava.clientID") ?? ""
        clientSecret = Keychain.get("strava.clientSecret") ?? ""
        isAutoUpload = UserDefaults.standard.object(forKey: Self.autoKey) as? Bool ?? true
    }

    private var uploaded: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.uploadedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.uploadedKey) }
    }

    // MARK: - Connexion (OAuth)

    /// Page Strava où l'on autorise Sillage à envoyer des activités.
    var authorizeURL: URL? {
        var c = URLComponents(string: "https://www.strava.com/oauth/mobile/authorize")
        c?.queryItems = [.init(name: "client_id", value: clientID), .init(name: "redirect_uri", value: Self.redirect),
                         .init(name: "response_type", value: "code"), .init(name: "approval_prompt", value: "auto"),
                         .init(name: "scope", value: "activity:write,read_all")]
        return hasCredentials ? c?.url : nil
    }

    /// Retour de la page d'autorisation : on échange le code contre des jetons.
    func finishConnection(callback: URL) async {
        lastError = nil
        guard let code = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "code" })?.value else {
            lastError = "Connexion annulée ou refusée."
            return
        }
        do {
            let json = try await token(["grant_type": "authorization_code", "code": code])
            if let a = json["athlete"] as? [String: Any] {
                athlete = [a["firstname"] as? String, a["lastname"] as? String].compactMap(\.self).joined(separator: " ")
                UserDefaults.standard.set(athlete, forKey: "strava.athlete")
                if let id = a["id"] as? Int { UserDefaults.standard.set(id, forKey: "strava.athleteID") }
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func disconnect() async {
        if let access = try? await accessToken() {
            var request = URLRequest(url: URL(string: "https://www.strava.com/oauth/deauthorize")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
            _ = try? await URLSession.shared.data(for: request)
        }
        for key in ["strava.access", "strava.refresh", "strava.expires"] { Keychain.set(key, nil) }
        athlete = nil
        UserDefaults.standard.removeObject(forKey: "strava.athlete")
    }

    /// Jeton valide, renouvelé s'il expire dans moins d'une minute.
    private func accessToken() async throws -> String {
        if let access = Keychain.get("strava.access"), let expires = Keychain.get("strava.expires").flatMap(Double.init),
           expires > Date.now.timeIntervalSince1970 + 60 {
            return access
        }
        guard let refresh = Keychain.get("strava.refresh") else { throw StravaError("Pas connecté à Strava.") }
        let json = try await token(["grant_type": "refresh_token", "refresh_token": refresh])
        guard let access = json["access_token"] as? String else { throw StravaError("Jeton Strava invalide.") }
        return access
    }

    @discardableResult
    private func token(_ parameters: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://www.strava.com/oauth/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let all = parameters.merging(["client_id": clientID, "client_secret": clientSecret]) { $1 }
        var form = URLComponents()
        form.queryItems = all.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200, let access = json["access_token"] as? String,
              let refresh = json["refresh_token"] as? String, let expires = json["expires_at"] as? Double else {
            throw StravaError("Strava a refusé la connexion (\((json["message"] as? String) ?? "identifiant ou secret incorrect")).")
        }
        Keychain.set("strava.access", access)
        Keychain.set("strava.refresh", refresh)
        Keychain.set("strava.expires", String(expires))
        return json
    }

    // MARK: - Itinéraires (pour planifier)

    struct Route: Identifiable, Sendable { let id: Int; let name: String; let distance: Double; let ascent: Double }

    /// Tes itinéraires Strava. Il faut l'autorisation de lecture : une connexion d'avant cette fonction doit être refaite.
    func routes() async throws -> [Route] {
        var athleteID = UserDefaults.standard.integer(forKey: "strava.athleteID")
        if athleteID == 0 {
            let me = try await get("https://www.strava.com/api/v3/athlete") as? [String: Any]
            athleteID = me?["id"] as? Int ?? 0
            UserDefaults.standard.set(athleteID, forKey: "strava.athleteID")
        }
        let list = try await get("https://www.strava.com/api/v3/athletes/\(athleteID)/routes?per_page=100") as? [[String: Any]] ?? []
        return list.compactMap { r in
            guard let id = (r["id"] as? Int) ?? Int(r["id_str"] as? String ?? "") else { return nil }
            return Route(id: id, name: r["name"] as? String ?? "Itinéraire", distance: r["distance"] as? Double ?? 0,
                         ascent: r["elevation_gain"] as? Double ?? 0)
        }
    }

    /// Le GPX d'un itinéraire, écrit dans un fichier temporaire prêt à importer.
    func gpx(of route: Route) async throws -> URL {
        var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/routes/\(route.id)/export_gpx")!)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response)
        let name = route.name.replacingOccurrences(of: "/", with: "-")
        let url = URL.temporaryDirectory.appending(path: "\(name).gpx")
        try data.write(to: url)
        return url
    }

    private func get(_ address: String) async throws -> Any {
        var request = URLRequest(url: URL(string: address)!)
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try check(response)
        return try JSONSerialization.jsonObject(with: data)
    }

    private func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 401, 403: throw StravaError("Strava refuse la lecture : déconnecte-toi puis reconnecte-toi pour autoriser l'import des itinéraires.")
        case let code: throw StravaError("Strava a répondu \(code).")
        }
    }

    // MARK: - Envoi

    /// Envoie les activités pas encore envoyées (FIT seulement : Strava n'accepte pas nos plongées). Jamais la démo.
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
        var body = Data()
        func field(_ name: String, _ value: String) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        field("data_type", "fit")
        field("external_id", "sillage-\(url.lastPathComponent)")
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(url.lastPathComponent)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body += try Data(contentsOf: url)
        body += Data("\r\n--\(boundary)--\r\n".utf8)

        var request = URLRequest(url: URL(string: "https://www.strava.com/api/v3/uploads")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Une activité déjà présente sur Strava (doublon) compte comme envoyée.
        let message = [json["error"] as? String, json["message"] as? String].compactMap(\.self).joined(separator: " ")
        if (200..<300).contains(status) || message.localizedCaseInsensitiveContains("duplicate") { return }
        throw StravaError("Strava a refusé l'envoi (\(status)\(message.isEmpty ? "" : " : \(message)")).")
    }
}

nonisolated struct StravaError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}
