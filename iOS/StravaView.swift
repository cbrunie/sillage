import AuthenticationServices
import SwiftUI

/// Réglages Strava : identifiants de ton app Strava, connexion, envoi automatique.
struct StravaView: View {
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    private let strava = Strava.shared
    @State private var isWorking = false

    var body: some View {
        @Bindable var strava = strava
        List {
            if strava.isConnected {
                Section {
                    LabeledContent("Compte", value: strava.athlete ?? "Connecté")
                    Toggle("Envoi automatique", isOn: $strava.isAutoUpload).tint(Theme.glow)
                    Button {
                        Task { await strava.upload(Bluetooth.shared.devices.flatMap(\.files), force: true) }
                    } label: {
                        HStack {
                            Label("Tout envoyer", systemImage: "arrow.up.circle")
                            if strava.isUploading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(strava.isUploading)
                } footer: {
                    if strava.uploadedCount > 0 { Text("\(strava.uploadedCount) activité(s) envoyée(s).") }
                }
                .listRowBackground(Theme.surface)
                Section {
                    Button("Déconnecter", role: .destructive) { Task { await strava.disconnect() } }
                }
                .listRowBackground(Theme.surface)
            } else {
                Section {
                    Label("Crée une app sur strava.com/settings/api", systemImage: "1.circle")
                    Label("« Domaine de rappel » : localhost", systemImage: "2.circle")
                    Label("Recopie ici l'identifiant et le secret", systemImage: "3.circle")
                } header: {
                    Text("Une fois")
                } footer: {
                    Text("Strava ne permet de se connecter qu'avec sa propre app déclarée chez eux. Ils restent dans le trousseau de l'iPhone.")
                }
                .listRowBackground(Theme.surface)
                Section {
                    TextField("Identifiant du client (Client ID)", text: $strava.clientID)
                        .keyboardType(.numberPad)
                    SecureField("Secret du client (Client Secret)", text: $strava.clientSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                .listRowBackground(Theme.surface)
                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            Label("Connecter", systemImage: "link")
                            if isWorking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!strava.hasCredentials || isWorking)
                }
                .listRowBackground(Theme.surface)
            }
            if let error = strava.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote)
                    .listRowBackground(Color.clear)
            }
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle("Strava")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connect() async {
        guard let url = strava.authorizeURL else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let callback = try await webAuthenticationSession.authenticate(using: url, callbackURLScheme: Strava.callbackScheme,
                                                                           preferredBrowserSession: .ephemeral)
            await strava.finishConnection(callback: callback)
            await strava.upload(Bluetooth.shared.devices.flatMap(\.files))
        } catch {}
    }
}

/// Komoot n'ouvre son API d'envoi qu'à ses partenaires : on passe par le partage du fichier.
struct KomootView: View {
    var body: some View {
        List {
            Section {
                Label("Ouvre une activité", systemImage: "1.circle")
                Label("Touche Partager, en haut à droite", systemImage: "2.circle")
                Label("Choisis Komoot, ou enregistre le fichier pour l'importer sur komoot.com", systemImage: "3.circle")
            } footer: {
                Text("Komoot réserve son API à ses partenaires : pas de connexion automatique possible. Dans l'autre sens, pour planifier : dans Komoot, exporte un tour en GPX puis choisis « Ouvrir avec Sillage », il arrive dans Planifier.")
            }
            .listRowBackground(Theme.surface)
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle("Komoot")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Réglages intervals.icu : identifiant d'athlète et clé d'API, puis envoi automatique.
struct IntervalsICUView: View {
    private let icu = IntervalsICU.shared
    @State private var isWorking = false

    var body: some View {
        @Bindable var icu = icu
        List {
            if icu.isConnected {
                Section {
                    LabeledContent("Athlète", value: icu.athleteID)
                    Toggle("Envoi automatique", isOn: $icu.isAutoUpload).tint(Theme.glow)
                    Button {
                        Task { await icu.upload(Bluetooth.shared.devices.flatMap(\.files), force: true) }
                    } label: {
                        HStack {
                            Label("Tout envoyer", systemImage: "arrow.up.circle")
                            if icu.isUploading { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(icu.isUploading)
                } footer: {
                    if icu.uploadedCount > 0 { Text("\(icu.uploadedCount) activité(s) envoyée(s).") }
                }
                .listRowBackground(Theme.surface)
                Section {
                    Button("Déconnecter", role: .destructive) { icu.disconnect() }
                }
                .listRowBackground(Theme.surface)
            } else {
                Section {
                    Label("Sur intervals.icu : Réglages › Developer Settings", systemImage: "1.circle")
                    Label("Recopie l'identifiant d'athlète et la clé d'API", systemImage: "2.circle")
                } header: {
                    Text("Une fois")
                } footer: {
                    Text("Ils restent dans le trousseau de l'iPhone.")
                }
                .listRowBackground(Theme.surface)
                Section {
                    TextField("Identifiant d'athlète (i12345)", text: $icu.athleteID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Clé d'API", text: $icu.apiKey)
                }
                .listRowBackground(Theme.surface)
                Section {
                    Button {
                        Task {
                            isWorking = true
                            await icu.connect()
                            await icu.upload(Bluetooth.shared.devices.flatMap(\.files))
                            isWorking = false
                        }
                    } label: {
                        HStack {
                            Label("Connecter", systemImage: "link")
                            if isWorking { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(!icu.hasCredentials || isWorking)
                }
                .listRowBackground(Theme.surface)
            }
            if let error = icu.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.footnote)
                    .listRowBackground(Color.clear)
            }
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle("intervals.icu")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Icône officielle d'une app (Apple Santé, Strava…) en petit, à la place d'un pictogramme.
struct AppIcon: View {
    let name: String
    var size: CGFloat = 28

    var body: some View {
        Image(name)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.225, style: .continuous))
    }
}
