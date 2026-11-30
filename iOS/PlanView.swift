import Charts
import MapKit
import SwiftUI
import UniformTypeIdentifiers

/// Onglet Planifier : parcours GPX à suivre et entraînements structurés, à envoyer sur un appareil.
struct PlanView: View {
    private let store = PlanStore.shared
    @State private var kind: Kind?
    @State private var query = ""
    @State private var isImporting = false
    @State private var importError: String?
    @State private var newWorkout: Workout?
    @State private var source: Source?

    enum Source: String, Identifiable { case strava, intervals; var id: Self { self } }

    enum Kind: String, CaseIterable { case courses = "Parcours", workouts = "Entraînements" }

    private var courses: [Course] {
        guard kind != .workouts else { return [] }
        return store.courses.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    private var workouts: [Workout] {
        guard kind != .courses else { return [] }
        return store.workouts.filter { query.isEmpty || $0.name.localizedStandardContains(query) || $0.sport.rawValue.localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            TabScreen(title: "Planifier") {
                Menu {
                    Button("Importer un GPX", systemImage: "map") { isImporting = true }
                    Button("Nouvel entraînement", systemImage: "list.bullet.rectangle") {
                        newWorkout = Workout(name: "Nouvel entraînement", sport: .running, steps: [
                            .init(kind: .warmup, duration: .time(seconds: 600), target: .none),
                            .init(kind: .active, duration: .time(seconds: 1200), target: .none),
                            .init(kind: .cooldown, duration: .time(seconds: 300), target: .none),
                        ])
                    }
                    // Seulement les intégrations connectées.
                    if Strava.shared.isConnected || IntervalsICU.shared.isConnected {
                        Section("Intégrations") {
                            if Strava.shared.isConnected {
                                Button("Strava", systemImage: "arrow.down.circle") { source = .strava }
                            }
                            if IntervalsICU.shared.isConnected {
                                Button("intervals.icu", systemImage: "calendar") { source = .intervals }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "plus").font(.title3.weight(.semibold)).frame(width: 30, height: 30)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Ajouter")
            } accessory: {
                FilterChips {
                    FilterChip(title: "Tout", count: store.courses.count + store.workouts.count, selected: kind == nil) {
                        Image(systemName: "square.grid.2x2")
                    } action: { kind = nil }
                    FilterChip(title: Kind.courses.rawValue, count: store.courses.count, selected: kind == .courses) {
                        Image(systemName: "map")
                    } action: { kind = kind == .courses ? nil : .courses }
                    FilterChip(title: Kind.workouts.rawValue, count: store.workouts.count, selected: kind == .workouts) {
                        Image(systemName: "list.bullet.rectangle")
                    } action: { kind = kind == .workouts ? nil : .workouts }
                }
                SearchField(text: $query, prompt: "Nom, sport")
            } content: {
                ForEach(courses) { course in
                    CardLink { CourseView(course: course) } label: { CourseRow(course: course) }
                        .swipeActions {
                            Button("Supprimer", systemImage: "trash", role: .destructive) { store.delete(course) }.tint(.red)
                        }
                }
                ForEach(workouts) { workout in
                    CardLink { WorkoutEditor(workout: workout) } label: { WorkoutRow(workout: workout) }
                        .swipeActions {
                            Button("Supprimer", systemImage: "trash", role: .destructive) { store.delete(workout) }.tint(.red)
                        }
                }
                if courses.isEmpty, workouts.isEmpty {
                    ContentUnavailableView {
                        Label(query.isEmpty ? "Rien de prévu" : "Aucun résultat", systemImage: "calendar.badge.plus")
                    } description: {
                        Text(query.isEmpty ? "Importe un parcours GPX ou crée un entraînement avec +, puis envoie-le sur ton appareil." : "")
                    }
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            .navigationTitle("Planifier")
            .fileImporter(isPresented: $isImporting, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml],
                          allowsMultipleSelection: true) { result in
                importError = nil
                do {
                    for url in try result.get() { try store.importGPX(url) }
                    kind = nil
                } catch {
                    importError = error.localizedDescription
                }
            }
            .sheet(item: $source) { source in
                switch source {
                case .strava: StravaRoutesView()
                case .intervals: IntervalsPlannedView()
                }
            }
            .sheet(item: $newWorkout) { workout in
                NavigationStack { WorkoutEditor(workout: workout, isNew: true) }
            }
        }
    }
}

// MARK: - Lignes

struct CourseRow: View {
    let course: Course

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "map").font(.title3).foregroundStyle(Theme.accent).frame(width: 36)
            VStack(alignment: .leading) {
                Text(course.name).font(.headline).lineLimit(1)
                Text("\(Format.distance(course.distance)) · ↗ \(Format.meters(course.ascent))")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

struct WorkoutRow: View {
    let workout: Workout

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: workout.sport == .running ? "figure.run" : "figure.outdoor.cycle")
                .font(.title3).foregroundStyle(Theme.accent).frame(width: 36)
            VStack(alignment: .leading) {
                Text(workout.name).font(.headline).lineLimit(1)
                Text("\(workout.sport.rawValue) · \(workout.steps.reduce(0) { $0 + $1.repeats }) étapes\(workout.totalTime.map { " · " + Format.duration(Double($0)) } ?? "")")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

extension Workout {
    /// Durée totale si toutes les étapes sont en temps.
    var totalTime: Int? {
        var total = 0
        for step in steps {
            guard case .time(let s) = step.duration else { return nil }
            total += s * step.repeats
        }
        return total
    }
}

// MARK: - Parcours

struct CourseView: View {
    let course: Course

    private var profile: [(distance: Double, elevation: Double)] {
        var d = 0.0, result: [(Double, Double)] = []
        for (i, p) in course.points.enumerated() {
            if i > 0 { d += Course.meters(course.points[i - 1], p) }
            if let e = p.elevation { result.append((d / 1000, e)) }
        }
        let step = max(result.count / 400, 1)
        return stride(from: 0, to: result.count, by: step).map { result[$0] }
    }

    var body: some View {
        List {
            Section {
                Map {
                    MapPolyline(coordinates: course.points.map { .init(latitude: $0.latitude, longitude: $0.longitude) })
                        .stroke(Theme.accent, lineWidth: 4)
                    if let first = course.points.first {
                        Marker("Départ", systemImage: "flag", coordinate: .init(latitude: first.latitude, longitude: first.longitude))
                    }
                }
                .frame(height: 260)
                .clipShape(.rect(cornerRadius: 18, style: .continuous))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                LabeledContent("Distance", value: Format.distance(course.distance))
                LabeledContent("Dénivelé positif", value: Format.meters(course.ascent))
                LabeledContent("Points", value: "\(course.points.count)")
            }
            .listRowBackground(Theme.surface)
            if profile.count > 1 {
                Section("Profil") {
                    Chart(profile, id: \.distance) { p in
                        AreaMark(x: .value("km", p.distance), y: .value("m", p.elevation))
                            .foregroundStyle(Theme.accent.opacity(0.35).gradient)
                        LineMark(x: .value("km", p.distance), y: .value("m", p.elevation)).foregroundStyle(Theme.accent)
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 140)
                }
                .listRowBackground(Theme.surface)
            }
            SendSection(kind: .course(course))
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle(course.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: course.url) }
    }
}

// MARK: - Entraînement

struct WorkoutEditor: View {
    @State var workout: Workout
    var isNew = false
    @Environment(\.dismiss) private var dismiss
    private let store = PlanStore.shared

    var body: some View {
        List {
            Section {
                TextField("Nom", text: $workout.name)
                Picker("Sport", selection: $workout.sport) {
                    ForEach(Workout.Sport.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            .listRowBackground(Theme.surface)
            Section {
                ForEach($workout.steps) { $step in
                    StepEditor(step: $step, sport: workout.sport)
                }
                .onDelete { workout.steps.remove(atOffsets: $0) }
                .onMove { workout.steps.move(fromOffsets: $0, toOffset: $1) }
                Menu {
                    ForEach(Workout.Step.Kind.allCases, id: \.self) { kind in
                        Button(kind.rawValue) {
                            workout.steps.append(.init(kind: kind, duration: .time(seconds: 300), target: .none))
                        }
                    }
                } label: {
                    Label("Ajouter une étape", systemImage: "plus.circle")
                }
            } header: {
                Text("Étapes")
            } footer: {
                if let total = workout.totalTime { Text("Durée totale : \(Format.duration(Double(total)))") }
            }
            .listRowBackground(Theme.surface)
            if !isNew { SendSection(kind: .workout(workout)) }
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle(isNew ? "Nouvel entraînement" : workout.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isNew {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Enregistrer") { store.save(workout); dismiss() }
                }
            } else {
                ToolbarItem { EditButton() }
            }
        }
        // Une modification d'un entraînement existant est enregistrée tout de suite.
        .onChange(of: workout) { if !isNew { store.save(workout) } }
    }
}

/// Une étape : type, durée (temps, distance ou libre), cible (cardio, allure ou puissance), répétitions.
struct StepEditor: View {
    @Binding var step: Workout.Step
    let sport: Workout.Sport
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Picker("Type", selection: $step.kind) {
                ForEach(Workout.Step.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Durée", selection: durationKind) {
                Text("Temps").tag(0); Text("Distance").tag(1); Text("Libre").tag(2)
            }
            switch step.duration {
            case .time(let s):
                Stepper("\(Format.duration(Double(s)))", value: Binding { s } set: { step.duration = .time(seconds: $0) }, in: 30...7200, step: 30)
            case .distance(let m):
                Stepper("\(Format.distance(Double(m)))", value: Binding { m } set: { step.duration = .distance(meters: $0) }, in: 100...50000, step: 100)
            case .open:
                Text("Jusqu'à l'appui sur Tour").foregroundStyle(.secondary)
            }
            Picker("Cible", selection: targetKind) {
                Text("Aucune").tag(0); Text("Cardio").tag(1)
                if sport == .running { Text("Allure").tag(2) } else { Text("Puissance").tag(3) }
            }
            targetEditor
            Stepper("Répéter : \(step.repeats) ×", value: $step.repeats, in: 1...30)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(step.repeats > 1 ? "\(step.repeats) × \(step.kind.rawValue)" : step.kind.rawValue).font(.headline)
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        let duration: String = switch step.duration {
        case .time(let s): Format.duration(Double(s))
        case .distance(let m): Format.distance(Double(m))
        case .open: "Libre"
        }
        let target: String? = switch step.target {
        case .none: nil
        case .heartRate(let l, let h): "\(l)–\(h) bpm"
        case .pace(let l, let h): "\(Self.pace(l))–\(Self.pace(h)) /km"
        case .power(let l, let h): "\(l)–\(h) W"
        }
        return [duration, target].compactMap(\.self).joined(separator: " · ")
    }

    static func pace(_ seconds: Int) -> String { String(format: "%d:%02d", seconds / 60, seconds % 60) }

    private var durationKind: Binding<Int> {
        Binding {
            switch step.duration { case .time: 0; case .distance: 1; case .open: 2 }
        } set: {
            step.duration = [.time(seconds: 600), .distance(meters: 1000), .open][$0]
        }
    }

    private var targetKind: Binding<Int> {
        Binding {
            switch step.target { case .none: 0; case .heartRate: 1; case .pace: 2; case .power: 3 }
        } set: {
            step.target = [.none, .heartRate(low: 130, high: 150), .pace(low: 300, high: 330), .power(low: 180, high: 220)][$0]
        }
    }

    @ViewBuilder private var targetEditor: some View {
        switch step.target {
        case .none: EmptyView()
        case .heartRate(let l, let h):
            Stepper("Min : \(l) bpm", value: Binding { l } set: { step.target = .heartRate(low: $0, high: max($0, h)) }, in: 60...220)
            Stepper("Max : \(h) bpm", value: Binding { h } set: { step.target = .heartRate(low: min(l, $0), high: $0) }, in: 60...220)
        case .pace(let l, let h):
            Stepper("Rapide : \(Self.pace(l)) /km", value: Binding { l } set: { step.target = .pace(low: $0, high: max($0, h)) }, in: 150...600, step: 5)
            Stepper("Lent : \(Self.pace(h)) /km", value: Binding { h } set: { step.target = .pace(low: min(l, $0), high: $0) }, in: 150...600, step: 5)
        case .power(let l, let h):
            Stepper("Min : \(l) W", value: Binding { l } set: { step.target = .power(low: $0, high: max($0, h)) }, in: 50...600, step: 5)
            Stepper("Max : \(h) W", value: Binding { h } set: { step.target = .power(low: min(l, $0), high: $0) }, in: 50...600, step: 5)
        }
    }
}

// MARK: - Envoi

/// « Envoyer sur… » : les appareils qui acceptent ce parcours ou cet entraînement, avec l'état de l'envoi.
struct SendSection: View {
    enum Item { case course(Course), workout(Workout) }
    let kind: Item
    @State private var sending: UUID?
    @State private var results: [UUID: String] = [:]

    private var receivers: [any PlanReceiver] {
        Bluetooth.shared.allDevices.compactMap { $0 as? any PlanReceiver }.filter {
            switch kind { case .course: $0.acceptsCourses; case .workout: $0.acceptsWorkouts }
        }
    }

    var body: some View {
        Section {
            if receivers.isEmpty {
                Text(noneText).foregroundStyle(.secondary)
            }
            ForEach(receivers, id: \.identifier) { device in
                Button {
                    Task { await send(to: device) }
                } label: {
                    HStack {
                        BrandBadge(brand: Brand(device), size: 30)
                        VStack(alignment: .leading) {
                            Text(device.displayName).foregroundStyle(.primary)
                            if let result = results[device.identifier] { Text(result).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if sending == device.identifier { ProgressView() } else { Image(systemName: "paperplane").foregroundStyle(.tint) }
                    }
                }
                .disabled(sending != nil || !device.isReady)
            }
        } header: {
            Text("Envoyer sur")
        } footer: {
            Text("L'appareil doit être allumé et connecté.")
        }
        .listRowBackground(Theme.surface)
    }

    private var noneText: String {
        switch kind {
        case .course: "Aucun appareil connecté n'accepte les parcours (compteurs Garmin et iGPSport, montres Garmin)."
        case .workout: "Aucun appareil connecté n'accepte les entraînements (montres et compteurs Garmin)."
        }
    }

    private func send(to device: any PlanReceiver) async {
        sending = device.identifier
        defer { sending = nil }
        do {
            switch kind {
            case .course(let course): try await device.send(course: course)
            case .workout(let workout): try await device.send(workout: workout)
            }
            results[device.identifier] = "Envoyé ✓"
        } catch {
            results[device.identifier] = error.localizedDescription
        }
    }
}

// MARK: - Import depuis une intégration

/// Itinéraires Strava : en toucher un l'importe comme parcours.
struct StravaRoutesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var routes: [Strava.Route]?
    @State private var error: String?
    @State private var importing: Int?
    @State private var imported: Set<Int> = []

    var body: some View {
        NavigationStack {
            List {
                if let routes {
                    if routes.isEmpty { Text("Aucun itinéraire sur ton compte Strava.").foregroundStyle(.secondary) }
                    ForEach(routes) { route in
                        Button {
                            Task {
                                importing = route.id
                                defer { importing = nil }
                                do {
                                    try PlanStore.shared.importGPX(try await Strava.shared.gpx(of: route))
                                    imported.insert(route.id)
                                } catch { self.error = error.localizedDescription }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(route.name).font(.headline).foregroundStyle(.primary)
                                    Text("\(Format.distance(route.distance)) · ↗ \(Format.meters(route.ascent))").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if importing == route.id { ProgressView() }
                                else if imported.contains(route.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                                else { Image(systemName: "arrow.down.circle").foregroundStyle(.tint) }
                            }
                        }
                        .disabled(importing != nil || imported.contains(route.id))
                    }
                    .listRowBackground(Theme.surface)
                } else if error == nil {
                    HStack { ProgressView(); Text("Lecture de tes itinéraires…") }.listRowBackground(Color.clear)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                        .listRowBackground(Color.clear)
                }
            }
            .themedScreen()
            .navigationTitle("Strava")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("OK") { dismiss() } }
            .task {
                do { routes = try await Strava.shared.routes() } catch { self.error = error.localizedDescription }
            }
        }
    }
}

/// Entraînements prévus sur intervals.icu (3 semaines) : en toucher un l'importe.
struct IntervalsPlannedView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var planned: [IntervalsICU.Planned]?
    @State private var error: String?
    @State private var imported: Set<Int> = []

    var body: some View {
        NavigationStack {
            List {
                if let planned {
                    if planned.isEmpty { Text("Aucun entraînement prévu dans les 3 prochaines semaines.").foregroundStyle(.secondary) }
                    ForEach(planned) { item in
                        Button {
                            PlanStore.shared.add(item.workout)
                            imported.insert(item.id)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    WorkoutRow(workout: item.workout)
                                    Text(item.date).font(.caption2).foregroundStyle(.tertiary).padding(.leading, 48)
                                }
                                Spacer()
                                Image(systemName: imported.contains(item.id) ? "checkmark.circle.fill" : "arrow.down.circle")
                                    .foregroundStyle(imported.contains(item.id) ? AnyShapeStyle(.green) : AnyShapeStyle(.tint))
                            }
                        }
                        .disabled(imported.contains(item.id))
                    }
                    .listRowBackground(Theme.surface)
                } else if error == nil {
                    HStack { ProgressView(); Text("Lecture du calendrier…") }.listRowBackground(Color.clear)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                        .listRowBackground(Color.clear)
                }
            }
            .themedScreen()
            .navigationTitle("intervals.icu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("OK") { dismiss() } }
            .task {
                do { planned = try await IntervalsICU.shared.plannedWorkouts() } catch { self.error = error.localizedDescription }
            }
        }
    }
}
