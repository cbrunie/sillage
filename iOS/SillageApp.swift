import SwiftUI

@main
struct SillageApp: App {
    init() {
        #if DEBUG
        IGPSportPacket.selfCheck()
        Shearwater.selfCheck()
        GFDI.selfCheck()
        FitActivity.selfCheck()
        FitWriter.selfCheck()
        #endif
    }

    @State private var showsSplash = true
    @State private var tab = "Activités"

    var body: some Scene {
        WindowGroup {
            ZStack {
                TabView(selection: $tab) {
                    Tab("Activités", systemImage: "point.topright.arrow.triangle.backward.to.point.bottomleft.scurvepath.fill", value: "Activités") { ActivitiesView() }
                    Tab("Planifier", systemImage: "calendar.badge.plus", value: "Planifier") { PlanView() }
                    Tab("Appareils", systemImage: "sensor.fill", value: "Appareils") { DevicesView() }
                    Tab("Réglages", systemImage: "gearshape.fill", value: "Réglages") { SettingsView() }
                }
                .tint(Theme.accent)
                // Un GPX partagé depuis Komoot, Strava, Fichiers, un mail… (« Ouvrir avec Sillage ») devient un parcours.
                .onOpenURL { url in
                    guard url.pathExtension.lowercased() == "gpx" else { return }
                    try? PlanStore.shared.importGPX(url)
                    tab = "Planifier"
                }
                // Copie facultative dans Apple Santé des nouvelles activités (des vrais appareils seulement).
                .task(id: Bluetooth.shared.devices.flatMap(\.files)) { await HealthSync.shared.exportNew(Bluetooth.shared.devices.flatMap(\.files)) }
                .onChange(of: HealthSync.shared.isEnabled) { Task { await HealthSync.shared.exportNew(Bluetooth.shared.devices.flatMap(\.files)) } }
                // Envoi facultatif sur Strava des nouvelles activités, une fois connecté.
                .task(id: Bluetooth.shared.devices.flatMap(\.files)) {
                    let files = Bluetooth.shared.devices.flatMap(\.files)
                    await Strava.shared.upload(files)
                    await IntervalsICU.shared.upload(files)
                }
                // L'app est toujours en bleu nuit, comme son icône.
                .preferredColorScheme(.dark)
                if showsSplash {
                    SplashView { withAnimation(.easeInOut(duration: 0.5)) { showsSplash = false } }
                        .transition(.opacity)
                        .zIndex(1)
                }
            }
        }
    }
}

/// Toutes les activités de tous les appareils, de la plus récente à la plus ancienne, filtrables par sport.
struct ActivitiesView: View {
    private let bluetooth = Bluetooth.shared

    var body: some View {
        NavigationStack {
            // Même écran avec ou sans activité : le message « aucune activité » s'affiche dans la liste.
            ActivityBrowser(files: bluetooth.allDevices.flatMap(\.files)) { await bluetooth.syncAll() }
                .navigationTitle("Activités")
        }
    }
}

/// Liste d'activités avec filtres par sport et recherche : l'onglet Activités, et les activités d'un appareil.
struct ActivityBrowser: View {
    let files: [URL]
    /// Faux pour l'écran « Activités » d'un appareil (poussé, avec le retour).
    var isRoot = true
    var refresh: (@MainActor () async -> Void)?
    private let bluetooth = Bluetooth.shared
    private let summaries = Summaries.shared
    @State private var filter: SportCategory?
    @State private var query = ""
    @State private var pendingDeletion: URL?

    /// Les noms de fichiers commencent par la date : un tri sur le nom suffit.
    private var sorted: [URL] { files.sorted { $0.lastPathComponent > $1.lastPathComponent } }

    /// Activités affichées : filtre de sport, puis recherche (résumé, ou appareil qui l'a enregistrée).
    private var shown: [URL] {
        let owners = query.isEmpty ? [] : Set(bluetooth.allDevices.filter { $0.matches(query) }.flatMap(\.files))
        return sorted.filter { url in
            (filter == nil || summaries.items[url]?.category == filter) && (owners.contains(url) || summaries.matches(url, query))
        }
    }

    /// Les sports pratiqués, avec leur nombre d'activités (et celui sélectionné, même s'il n'en reste plus).
    private var categories: [(SportCategory, Int)] {
        let counts = Dictionary(grouping: files.compactMap { summaries.items[$0]?.category }, by: \.self).mapValues(\.count)
        return SportCategory.allCases.compactMap { c in (counts[c] ?? 0) > 0 || c == filter ? (c, counts[c] ?? 0) : nil }
    }

    var body: some View {
        TabScreen(title: filter?.rawValue ?? "Activités", isRoot: isRoot, refresh: refresh) {
            EmptyView()
        } accessory: {
            if categories.count > 1 || filter != nil {
                FilterChips {
                    FilterChip(title: "Tout", count: files.count, selected: filter == nil) {
                        Image(systemName: "square.grid.2x2")
                    } action: { filter = nil }
                    ForEach(categories, id: \.0) { category, count in
                        FilterChip(title: category.rawValue, count: count, selected: filter == category) {
                            Image(systemName: category.symbol)
                        } action: { filter = filter == category ? nil : category }
                    }
                }
            }
            SearchField(text: $query, prompt: "Sport, date, distance, appareil")
        } content: {
            Section {
                ForEach(shown, id: \.self) { ActivityListRow(url: $0, pending: $pendingDeletion) }
                if shown.isEmpty {
                    Group {
                        if files.isEmpty {
                            ContentUnavailableView {
                                Label("Aucune activité", systemImage: "point.topright.arrow.triangle.backward.to.point.bottomleft.scurvepath")
                            } description: {
                                Text("Synchronise un appareil : tes activités apparaîtront ici.")
                            }
                        } else if !query.isEmpty {
                            ContentUnavailableView.search(text: query)
                        } else if let filter {
                            ContentUnavailableView("Aucune activité « \(filter.rawValue) »", systemImage: filter.symbol,
                                                   description: Text("Elles apparaîtront ici après une synchronisation."))
                        }
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
        }
        .task(id: files) { await summaries.load(files) }
        .confirmsActivityDeletion($pendingDeletion)
    }
}
