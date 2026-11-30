import SwiftUI

/// Réglages : confidentialité, puis une section Dev (journal Bluetooth, démo).
struct SettingsView: View {
    @State private var isCollapsed = false

    var body: some View {
        NavigationStack {
            List {
                // Pas de pastille « Démo » ici : l'interrupteur est plus bas.
                Text("Réglages").font(.largeTitle.bold())
                .listRowInsets(EdgeInsets(top: 6, leading: 4, bottom: 0, trailing: 0))
                .listRowBackground(Color.clear)
                Section {
                    Label("Aucun compte, aucun cloud", systemImage: "lock.shield")
                }
                .listRowBackground(Theme.surface)
                Section {
                    if HealthSync.shared.isAvailable {
                        Toggle(isOn: Binding { HealthSync.shared.isEnabled } set: { on in Task { await HealthSync.shared.setEnabled(on) } }) {
                            // Apple interdit l'icône de l'app Santé ailleurs que chez elle : un cœur, dans le même format que les autres logos.
                            Label { Text("Apple Santé") } icon: {
                                Image(systemName: "heart.fill").font(.system(size: 15)).foregroundStyle(.pink)
                                    .frame(width: 28, height: 28).background(.white, in: .rect(cornerRadius: 6.3, style: .continuous))
                            }
                        }
                        .tint(Theme.glow)
                    }
                    NavigationLink { StravaView() } label: {
                        LabeledContent {
                            Text(Strava.shared.isConnected ? "Connecté" : "")
                        } label: {
                            Label { Text("Strava") } icon: { AppIcon(name: "app-strava") }
                        }
                    }
                    NavigationLink { IntervalsICUView() } label: {
                        LabeledContent {
                            Text(IntervalsICU.shared.isConnected ? "Connecté" : "")
                        } label: {
                            Label { Text("intervals.icu") } icon: { AppIcon(name: "app-icu") }
                        }
                    }
                    NavigationLink { KomootView() } label: { Label { Text("Komoot") } icon: { AppIcon(name: "app-komoot") } }
                } header: {
                    Text("Intégrations")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let error = HealthSync.shared.lastError {
                            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        Text("Facultatif : tes activités quittent alors ton iPhone.")
                    }
                }
                .listRowBackground(Theme.surface)
                Section {
                    NavigationLink { LogView() } label: { Label("Journal Bluetooth", systemImage: "text.page") }
                    Toggle(isOn: Binding { Demo.shared.isOn } set: { new in withAnimation { Demo.shared.isOn = new } }) {
                        Label("Démo", systemImage: "sparkles")
                    }
                    .tint(Theme.glow)
                } header: {
                    Text("Dev")
                } footer: {
                    Text("La démo remplace tes appareils par des appareils fictifs.")
                }
                .listRowBackground(Theme.surface)
                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                }
                .listRowBackground(Theme.surface)
            }
            .contentMargins(.top, 4, for: .scrollContent)
            .listSectionSpacing(20)
            .themedScreen()
            .navigationTitle("Réglages")
            // Grand titre sorti de l'écran : un titre compact dans la barre, comme les autres onglets.
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 44
            } action: { _, collapsed in
                isCollapsed = collapsed
            }
            .toolbar {
                if isCollapsed {
                    ToolbarItem(placement: .topBarLeading) { Text("Réglages").font(.headline).fixedSize() }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
            .solidNavigationBar()
            .toolbar(removing: .title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

