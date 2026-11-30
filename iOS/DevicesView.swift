import CoreBluetooth
import SwiftUI

// MARK: - Marques

/// Apparence d'une marque : pastille (couleur et pictogramme, personnalisables) et logo officiel.
struct Brand {
    let name: String
    var color: Color
    var symbol: String

    /// Apparence de la marque, remplacée par ce que l'utilisateur a choisi (couleur, icône).
    init(_ device: any Device, customization: Customization? = nil) {
        self.init(brandOf: device)
        let custom = customization ?? Customizations.shared[device]
        if let symbol = custom.symbol { self.symbol = symbol }
        if let color = Customizations.colors.first(where: { $0.0 == custom.color })?.1 { self.color = color }
    }

    private init(brandOf device: any Device) {
        switch device {
        case let demo as DemoDevice:
            switch demo.kind {
            case .igpsport: self.init(name: "iGPSport", color: Color(red: 0.89, green: 0.15, blue: 0.13), symbol: "gauge.with.dots.needle.67percent")
            case .shearwater: self.init(name: "Shearwater", color: Color(red: 0.05, green: 0.6, blue: 0.62), symbol: "water.waves.and.arrow.trianglehead.down")
            case .garminWatch: self.init(name: "Garmin", color: Color(red: 0, green: 0.48, blue: 0.76), symbol: "applewatch.side.right")
            case .garminEdge: self.init(name: "Garmin", color: Color(red: 0, green: 0.48, blue: 0.76), symbol: "bicycle")
            }
        case is IGPSportDevice:
            self.init(name: "iGPSport", color: Color(red: 0.89, green: 0.15, blue: 0.13), symbol: "gauge.with.dots.needle.67percent")
        case is GarminDevice:
            let isBike = device.name.localizedCaseInsensitiveContains("Edge")
            self.init(name: "Garmin", color: Color(red: 0, green: 0.48, blue: 0.76), symbol: isBike ? "bicycle" : "applewatch.side.right")
        default:
            self.init(name: "Shearwater", color: Color(red: 0.05, green: 0.6, blue: 0.62), symbol: "water.waves.and.arrow.trianglehead.down")
        }
    }

    private init(name: String, color: Color, symbol: String) {
        self.name = name
        self.color = color
        self.symbol = symbol
    }

    /// Logo officiel (icône du site de la marque), dans Assets : `logo-igpsport`, `logo-garmin`, `logo-shearwater`.
    var logo: String { "logo-" + name.lowercased() }
}

/// Logo officiel d'une marque, en version claire pour le fond bleu nuit (voir les images `logo-…` dans Assets).
struct BrandLogo: View {
    let brand: Brand
    var size: CGFloat = 20

    var body: some View {
        Image(brand.logo)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .accessibilityLabel(brand.name)
    }
}

struct BrandBadge: View {
    let brand: Brand
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: brand.symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(brand.color.gradient, in: .rect(cornerRadius: size * 0.28))
    }
}

struct BatteryLabel: View {
    let level: Int

    var body: some View {
        let symbol = switch level {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text(Double(level) / 100, format: .percent)
        }
        .foregroundStyle(level < 20 ? .red : .secondary)
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

struct StatusLabel: View {
    let device: any Device

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(device.isReady ? .green : device.status == "Déconnecté" ? .gray : .orange)
                .frame(width: 8, height: 8)
            Text(device.status).lineLimit(1)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

// MARK: - Liste

struct DevicesView: View {
    private let bluetooth = Bluetooth.shared
    @State private var isAdding = false
    @State private var brand: String?
    @State private var query = ""

    private var shown: [any Device] {
        bluetooth.allDevices.filter { (brand == nil || Brand($0).name == brand) && $0.matches(query) }
    }

    /// Marques présentes, avec leur nombre d'appareils, et un appareil pour en tirer le logo.
    private var brands: [(Brand, Int)] {
        var seen: [String: (Brand, Int)] = [:]
        for device in bluetooth.allDevices {
            let b = Brand(device)
            seen[b.name] = (seen[b.name]?.0 ?? b, (seen[b.name]?.1 ?? 0) + 1)
        }
        return seen.values.sorted { $0.0.name < $1.0.name }
    }

    var body: some View {
        NavigationStack {
            Group {
                if bluetooth.allDevices.isEmpty {
                    ContentUnavailableView {
                        Label("Aucun appareil", systemImage: "sensor")
                    } description: {
                        Text("Ajoute ton compteur, ta montre ou ton ordinateur de plongée. Tes données restent sur ton iPhone, sans compte ni cloud.")
                    } actions: {
                        Button("Ajouter un appareil") { isAdding = true }.buttonStyle(.borderedProminent)
                        Button("Voir une démo") { Demo.shared.isOn = true }
                    }
                    .themedScreen()
                } else {
                    TabScreen(title: "Appareils", refresh: { await bluetooth.syncAll() }) {
                        HeaderButton(title: "Ajouter un appareil", symbol: "plus") { isAdding = true }
                    } accessory: {
                        FilterChips {
                            FilterChip(title: "Tout", count: bluetooth.allDevices.count, selected: brand == nil) {
                                Image(systemName: "square.grid.2x2")
                            } action: { brand = nil }
                            ForEach(brands, id: \.0.name) { b, count in
                                FilterChip(title: b.name, count: count, selected: brand == b.name) {
                                    BrandLogo(brand: b, size: 16)
                                } action: { brand = brand == b.name ? nil : b.name }
                            }
                        }
                        SearchField(text: $query, prompt: "Nom, marque, modèle")
                    } content: {
                        ForEach(shown, id: \.identifier) { device in
                            CardLink { DeviceView(device: device) } label: { DeviceRow(device: device) }
                        }
                        if shown.isEmpty {
                            ContentUnavailableView.search(text: query).listRowBackground(Color.clear).listRowSeparator(.hidden)
                        }
                        Label("Aucun compte, aucun cloud : Sillage parle directement à tes appareils, et tes données restent sur ton iPhone.",
                              systemImage: "lock.shield")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .listRowInsets(EdgeInsets(top: 4, leading: Theme.margin + 4, bottom: 16, trailing: Theme.margin))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .navigationTitle("Appareils")
            .sheet(isPresented: $isAdding) { AddDeviceView() }
        }
    }
}

struct DeviceRow: View {
    let device: any Device

    var body: some View {
        HStack(spacing: 14) {
            BrandBadge(brand: Brand(device))
                // Connecté : une pastille verte sur l'icône, pas besoin de l'écrire.
                .overlay(alignment: .topTrailing) {
                    if device.isReady {
                        Circle().fill(.green).frame(width: 12, height: 12)
                            .overlay { Circle().stroke(Theme.surface, lineWidth: 2.5) }
                            .offset(x: 4, y: -4)
                            .accessibilityLabel("Connecté")
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    BrandLogo(brand: Brand(device), size: 16)
                    Text(device.displayName).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                }
                if !device.isReady || device.progress != nil {
                    Text(device.status).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(device.files.isEmpty ? "Aucune activité" : "\(device.files.count) activité\(device.files.count > 1 ? "s" : "")")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 8)
            if let battery = device.batteryLevel { BatteryLabel(level: battery).font(.footnote).fixedSize() }
        }
    }
}

// MARK: - Recherche

struct AddDeviceView: View {
    @Environment(\.dismiss) private var dismiss
    private let bluetooth = Bluetooth.shared

    var body: some View {
        NavigationStack {
            List {
                Group {
                    if !bluetooth.isPoweredOn {
                        Label("Active le Bluetooth et autorise Sillage à l'utiliser dans Réglages.", systemImage: "exclamationmark.triangle")
                    }
                    Section {
                        ForEach(bluetooth.discovered, id: \.identifier) { peripheral in
                            Button {
                                bluetooth.add(peripheral)
                                dismiss()
                            } label: {
                                Label(peripheral.name ?? "Appareil inconnu", systemImage: "dot.radiowaves.left.and.right")
                            }
                        }
                    } header: {
                        HStack { Text("Appareils à proximité"); ProgressView() }
                    } footer: {
                        Text("iGPSport, Garmin et Shearwater. Sur l'appareil, lance l'appairage Bluetooth ; iOS demandera ensuite de le confirmer.")
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .themedScreen()
            .navigationTitle("Ajouter un appareil")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Annuler", role: .cancel) { dismiss() } }
            .onAppear { bluetooth.startScan() }
            .onChange(of: bluetooth.isPoweredOn) { bluetooth.startScan() }
            .onDisappear { bluetooth.stopScan() }
        }
    }
}

// MARK: - Détail

struct DeviceView: View {
    let device: any Device
    @Environment(\.dismiss) private var dismiss
    @State private var isCustomizing = false

    private var bike: (any BikeComputer)? {
        (device as? any BikeComputer).flatMap { $0.hasBikeFeatures ? $0 : nil }
    }

    var body: some View {
        let brand = Brand(device)
        List {
            Section {
                VStack(spacing: 10) {
                    BrandBadge(brand: brand, size: 84)
                    Text(device.displayName).font(.title2.bold())
                    HStack(spacing: 16) {
                        StatusLabel(device: device)
                        if let battery = device.batteryLevel { BatteryLabel(level: battery).font(.subheadline) }
                    }
                    SyncButton(progress: device.progress, status: device.status, isReady: device.isReady,
                               result: (device as? IGPSportDevice)?.lastSyncResult) { device.sync() }
                        .padding(.top, 8)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section {
                if Brand(device).name == "Shearwater" {
                    NavigationLink { DiveComputerSettingsView(device: device) } label: {
                        Label("Réglages", systemImage: "slider.horizontal.3")
                    }
                }
                if let bike {
                    NavigationLink { IGPSportSettingsView(device: bike) } label: {
                        Label("Réglages", systemImage: "slider.horizontal.3")
                    }
                    NavigationLink { IGPSportSensorsView(device: bike) } label: {
                        HStack {
                            Label("Capteurs", systemImage: "sensor.tag.radiowaves.forward.fill")
                            Spacer()
                            SensorSummary(sensors: bike.sensors)
                        }
                    }
                }
                NavigationLink {
                    ActivityBrowser(files: device.files, isRoot: false) { await Bluetooth.shared.syncAll([device]) }
                        .navigationTitle("Activités")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent {
                        Text("\(device.files.count)").monospacedDigit()
                    } label: {
                        Label("Activités", systemImage: "point.topright.arrow.triangle.backward.to.point.bottomleft.scurvepath")
                    }
                }
                NavigationLink { DeviceInfoView(device: device) } label: {
                    Label("Informations", systemImage: "info.circle")
                }
            }
            .listRowBackground(Theme.surface)

            Section {
                if device is DemoDevice {
                    if Demo.shared.showsBadge {
                    Button("Quitter la démo", role: .destructive) {
                        Demo.shared.isOn = false
                        dismiss()
                    }
                    }
                } else {
                    Button("Oublier cet appareil", role: .destructive) {
                        Bluetooth.shared.remove(device)
                        dismiss()
                    }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .themedScreen()
        .refreshable { await Bluetooth.shared.syncAll([device]) }
        .navigationTitle(device.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Personnaliser", systemImage: "paintbrush") { isCustomizing = true } }
        .sheet(isPresented: $isCustomizing) { CustomizeDeviceView(device: device) }
        // Pour le résumé des capteurs : liste lue puis on quitte l'écran capteurs du compteur.
        .task(id: device.isReady) { bike?.refreshSensorSummary() }
    }
}

/// Informations d'un appareil : marque, modèle, firmware, numéro de série…
struct DeviceInfoView: View {
    let device: any Device

    var body: some View {
        let brand = Brand(device)
        List {
            Section {
                LabeledContent("Marque") {
                    HStack(spacing: 8) {
                        BrandLogo(brand: brand, size: 18)
                        Text(brand.name)
                    }
                }
                LabeledContent("Nom Bluetooth", value: device.name)
                ForEach(device.details.filter { $0.value != nil }, id: \.key) { LabeledContent($0.key, value: $0.value!) }
                if let battery = device.batteryLevel {
                    LabeledContent("Batterie") { BatteryLabel(level: battery) }
                }
                LabeledContent("Activités", value: "\(device.files.count)")
            }
            .listRowBackground(Theme.surface)
        }
        .themedScreen()
        .navigationTitle("Informations")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Bouton de synchronisation, en verre comme les commandes d'iOS. Pendant le transfert, il montre la progression ;
/// en dessous, une ligne discrète rappelle le résultat de la dernière synchro.
struct SyncButton: View {
    let progress: Double?
    let status: String
    let isReady: Bool
    let result: String?
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                HStack(spacing: 8) {
                    if let progress {
                        ProgressView().controlSize(.small)
                        Text(progress > 0 ? "\(status) \(Int(progress * 100)) %" : status)
                            .monospacedDigit()
                    } else {
                        Image(systemName: "arrow.trianglehead.2.clockwise")
                        Text("Synchroniser")
                    }
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 6)
                .contentTransition(.numericText())
                .animation(.default, value: progress)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .disabled(!isReady)
            .allowsHitTesting(progress == nil)

            if progress == nil, let result {
                Text(result).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Icônes des capteurs enregistrés, et leur nombre : on voit d'un coup d'œil ce qui est appairé.
struct SensorSummary: View {
    let sensors: [Protobuf.Value]

    var body: some View {
        if sensors.isEmpty {
            Text("Aucun").foregroundStyle(.secondary)
        } else {
            HStack(spacing: 6) {
                ForEach(sensors.indices, id: \.self) { index in
                    let fields = sensors[index].fields
                    let connected = fields[3]?.first?.int == 1
                    Image(systemName: SensorRow.types[fields[1]?.first?.int ?? 0]?.1 ?? "sensor")
                        .foregroundStyle(connected ? Color.accentColor : .secondary)
                }
                Text("\(sensors.count)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.quaternary, in: .capsule)
            }
            .font(.caption)
        }
    }
}

// MARK: - Journal

/// Journal Bluetooth à partager quand un appareil ne se comporte pas comme prévu.
struct LogView: View {
    private let log = DebugLog.shared

    var body: some View {
        ScrollView {
            Text(log.text.isEmpty ? "Rien pour l'instant. Connecte ou synchronise un appareil." : log.text)
                .font(.caption2.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .defaultScrollAnchor(.bottom)
        .themedScreen()
        .navigationTitle("Journal Bluetooth")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: log.text) }
    }
}
