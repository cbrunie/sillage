import SwiftUI

/// Familles de sports, pour filtrer la liste des activités.
nonisolated enum SportCategory: String, CaseIterable, Identifiable, Sendable {
    case cycling = "Vélo", running = "Course", walking = "Marche", swimming = "Natation", diving = "Plongée", other = "Autre"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .cycling: "figure.outdoor.cycle"
        case .running: "figure.run"
        case .walking: "figure.hiking"
        case .swimming: "figure.pool.swim"
        case .diving: "water.waves.and.arrow.down"
        case .other: "figure.mixed.cardio"
        }
    }

    /// D'après le symbole du sport FIT (voir `FitActivity.sportSymbol`), pour ne pas dupliquer la table des sports.
    init(fitSymbol: String) {
        switch fitSymbol {
        case "figure.outdoor.cycle": self = .cycling
        case "figure.run": self = .running
        case "figure.walk", "figure.hiking": self = .walking
        case "figure.pool.swim": self = .swimming
        default: self = .other
        }
    }
}

/// Résumés des fichiers (titre, sport, date), décodés une fois et partagés par la liste et son filtre.
@Observable
final class Summaries {
    static let shared = Summaries()

    struct Summary: Sendable {
        var symbol: String, title: String, subtitle: String, category: SportCategory
    }

    // ponytail: en mémoire seulement, vidé au relancement ; décode tout le fichier pour trois lignes de texte.
    // Suffisant pour quelques centaines d'activités ; sinon, mettre le résumé en cache sur disque.
    private(set) var items: [URL: Summary] = [:]

    func load(_ urls: [URL]) async {
        for url in urls where items[url] == nil {
            items[url] = await Self.summarize(url)
        }
    }

    func forget(_ url: URL) { items[url] = nil }

    @concurrent nonisolated private static func summarize(_ url: URL) async -> Summary {
        let when = { (date: Date?, duration: Double?) in
            [date?.formatted(date: .abbreviated, time: .shortened), duration.map(Format.duration)].compactMap(\.self).joined(separator: " · ")
        }
        if url.pathExtension == "json", case .success(let dive) = await DiveView.load(url) {
            return Summary(symbol: SportCategory.diving.symbol, title: "Plongée · \(Format.meters(dive.maxDepth))",
                           subtitle: when(dive.start, Double(dive.duration)), category: .diving)
        }
        if url.pathExtension == "fit", let a = try? FitActivity.load(url) {
            let title = a.distance.flatMap { $0 > 0 ? "\(a.sportName) · \(Format.distance($0))" : nil } ?? a.sportName
            return Summary(symbol: a.sportSymbol, title: title, subtitle: when(a.start, a.timerTime ?? a.elapsedTime),
                           category: SportCategory(fitSymbol: a.sportSymbol))
        }
        return Summary(symbol: "exclamationmark.triangle", title: url.deletingPathExtension().lastPathComponent,
                       subtitle: "Illisible", category: .other)
    }
}

/// Ligne de liste pour un fichier récupéré : activité FIT ou plongée.
struct FileRow: View {
    let url: URL

    var body: some View {
        let s = Summaries.shared.items[url]
        HStack(spacing: 12) {
            Image(systemName: s?.symbol ?? "doc")
                .font(.title3)
                .foregroundStyle(Theme.accent)
                .frame(width: 36)
            VStack(alignment: .leading) {
                Text(s?.title ?? url.deletingPathExtension().lastPathComponent).font(.headline)
                Text(s?.subtitle ?? " ").font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .task(id: url) { await Summaries.shared.load([url]) }
    }

    static func destination(for url: URL) -> some View { ActivityScreen(url: url) }
}

/// Supprime une activité : son fichier (et, pour une plongée, le brut `.bin` à côté), puis la retire de son appareil.
/// Elle ne sera pas retéléchargée : chaque appareil retient ce qu'il a déjà récupéré.
func deleteActivity(_ url: URL) {
    try? FileManager.default.removeItem(at: url)
    if url.pathExtension == "json" { try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("bin")) }
    for device in Bluetooth.shared.allDevices { device.forget(file: url) }
    Summaries.shared.forget(url)
}

extension View {
    /// Confirmation avant de supprimer l'activité `pending` : c'est la seule copie du fichier.
    func confirmsActivityDeletion(_ pending: Binding<URL?>) -> some View {
        confirmationDialog("Supprimer cette activité ?", isPresented: Binding { pending.wrappedValue != nil } set: { if !$0 { pending.wrappedValue = nil } },
                           titleVisibility: .visible) {
            Button("Supprimer", role: .destructive) {
                if let url = pending.wrappedValue { withAnimation { deleteActivity(url) } }
            }
        } message: {
            Text("Le fichier est effacé de l'iPhone. L'appareil ne le renverra pas à la prochaine synchronisation.")
        }
    }
}

/// Écran d'une activité, avec la corbeille en haut : on revient à la liste une fois l'activité supprimée.
struct ActivityScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var pendingDeletion: URL?

    var body: some View {
        Group {
            if url.pathExtension == "json" { DiveView(url: url) } else { ActivityView(url: url) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Supprimer", systemImage: "trash", role: .destructive) { pendingDeletion = url }
            }
        }
        .confirmsActivityDeletion($pendingDeletion)
        .onChange(of: pendingDeletion) { old, new in
            // La confirmation se ferme : si le fichier n'existe plus, c'est qu'on l'a supprimé.
            if old != nil, new == nil, !FileManager.default.fileExists(atPath: url.path) { dismiss() }
        }
    }
}

/// Une activité dans une liste : une carte arrondie qui glisse d'un seul bloc (fond, coins et flèche compris)
/// pour révéler « Supprimer », avec le menu de l'appui long. La liste qui l'accueille fournit `pending` et la confirmation.
struct ActivityListRow: View {
    let url: URL
    @Binding var pending: URL?

    var body: some View {
        CardLink { FileRow.destination(for: url) } label: { FileRow(url: url) }
        .swipeActions {
            Button("Supprimer", systemImage: "trash", role: .destructive) { pending = url }
                .tint(.red)
        }
        .activityContextMenu(url, pending: $pending)
    }
}

extension View {
    /// Appui long sur une ligne d'activité : menu avec « Supprimer ».
    func activityContextMenu(_ url: URL, pending: Binding<URL?>) -> some View {
        contextMenu {
            Button("Supprimer", systemImage: "trash", role: .destructive) { pending.wrappedValue = url }
        }
    }
}
