import SwiftUI

/// Capteurs du compteur : ceux enregistrés ; « + » ouvre la recherche pour en ajouter.
struct IGPSportSensorsView: View {
    let device: any BikeComputer
    @State private var isAdding = false

    var body: some View {
        List {
            Group {
                if !device.isReady {
                    Text("Allume le compteur à proximité pour gérer ses capteurs.").foregroundStyle(.secondary)
                }
                Section {
                    if device.sensors.isEmpty {
                        ContentUnavailableView {
                            Label("Aucun capteur", systemImage: "sensor.tag.radiowaves.forward")
                        } description: {
                            Text("Ajoute un capteur de vitesse, de cadence ou de fréquence cardiaque avec +.")
                        }
                        .listRowBackground(Color.clear)
                    }
                    ForEach(device.sensors.indices, id: \.self) { index in
                        NavigationLink {
                            SensorDetailView(device: device, key: device.sensors[index].fields[4]?.first?.string ?? "")
                        } label: {
                            SensorRow(sensor: device.sensors[index])
                        }
                        .swipeActions {
                            Button("Oublier", role: .destructive) { device.delete(sensor: device.sensors[index]) }.tint(.red)
                        }
                    }
                }
            }
            .listRowBackground(Theme.surface)
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle("Capteurs")
        .toolbar { Button("Ajouter un capteur", systemImage: "plus") { isAdding = true } }
        .sheet(isPresented: $isAdding) { AddSensorView(device: device) }
        .task(id: device.isReady) { device.loadSensors() }
        .refreshable { device.loadSensors() }
        .disabled(!device.isReady)
    }
}

struct SensorRow: View {
    let sensor: Protobuf.Value

    var body: some View {
        let fields = sensor.fields
        let type = fields[1]?.first?.int ?? 0
        let (name, symbol) = Self.types[type] ?? ("Capteur", "sensor")
        let custom = fields[5]?.first?.string.nilIfEmpty
        let connected = fields[3]?.first?.int == 1
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(Color.accentColor.gradient, in: .rect(cornerRadius: 9))
                // Connecté : une pastille verte sur l'icône.
                .overlay(alignment: .topTrailing) {
                    if connected {
                        Circle().fill(.green).frame(width: 11, height: 11)
                            .overlay { Circle().stroke(Theme.surface, lineWidth: 2) }
                            .offset(x: 3, y: -3)
                            .accessibilityLabel("Connecté")
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(custom ?? name).font(.headline).lineLimit(1)
                Text([custom == nil ? nil : name, fields[2]?.first?.int == 2 ? "ANT+" : "Bluetooth", fields[4]?.first?.string.nilIfEmpty]
                    .compactMap(\.self).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            // 0 et 255 : batterie inconnue (comme l'app iGPSport).
            if let battery = fields[7]?.first?.int, (1...100).contains(battery) {
                BatteryLabel(level: battery).font(.caption).fixedSize()
            }
        }
    }

    static let types: [Int: (String, String)] = [
        1: ("Cardio", "heart.fill"), 2: ("Vitesse et cadence", "speedometer"), 3: ("Pédales à capteur de puissance", "bolt.fill"),
        4: ("Capteur de puissance", "bolt.fill"), 5: ("Cadence", "arrow.triangle.2.circlepath"), 6: ("Vitesse", "speedometer"),
        7: ("Changement de vitesse", "gearshape.2.fill"), 8: ("Shimano Di2", "gearshape.2.fill"), 9: ("Home trainer", "bicycle"),
        10: ("VAE", "bolt.car.fill"), 11: ("Dérailleur", "gearshape.fill"), 12: ("Radar", "dot.radiowaves.right"), 13: ("Éclairage", "light.beacon.max.fill"),
    ]
}

/// Fiche d'un capteur enregistré. Pour la vitesse : la circonférence de roue, choisie dans la liste de l'app
/// iGPSport ou calculée automatiquement par le compteur avec le GPS.
struct SensorDetailView: View {
    let device: any BikeComputer
    let key: String
    @Environment(\.dismiss) private var dismiss

    private var sensor: Protobuf.Value? { device.sensors.first { $0.fields[4]?.first?.string == key } }

    var body: some View {
        List {
            Group {
                if let sensor {
                    let fields = sensor.fields
                    let type = fields[1]?.first?.int ?? 0
                    Section {
                        SensorRow(sensor: sensor)
                        LabeledContent("Radio", value: fields[2]?.first?.int == 2 ? "ANT+" : "Bluetooth")
                        LabeledContent("Identifiant", value: key)
                    } footer: {
                        if [2, 5, 6].contains(type) {
                            Text("Vitesse ou cadence : c'est le capteur qui choisit son mode, pas le compteur. Pour en changer, suis la notice du capteur (en général, retirer puis remettre la pile, ou le monter sur le moyeu plutôt que la manivelle), puis oublie-le ici et appaire-le à nouveau.")
                        }
                    }
                    if [2, 6].contains(type) {
                        wheel(sensor, fields)
                    }
                    Section {
                        Button("Oublier ce capteur", role: .destructive) {
                            device.delete(sensor: sensor)
                            dismiss()
                        }
                    }
                } else {
                    ContentUnavailableView("Capteur introuvable", systemImage: "sensor", description: Text("Il n'est plus enregistré sur le compteur."))
                }
            }
            .listRowBackground(Theme.surface)
        }
        .themedScreen()
        .navigationTitle(Self.title(sensor))
        .navigationBarTitleDisplayMode(.inline)
        .disabled(!device.isReady)
    }

    @ViewBuilder private func wheel(_ sensor: Protobuf.Value, _ fields: [Int: [Protobuf.Value]]) -> some View {
        let circumference = fields[8]?.first?.int ?? 0
        let automatic = (fields[11]?.first?.int ?? 0) != 0
        Section {
            Toggle("Taille automatique (GPS)", isOn: Binding { automatic } set: {
                device.setWheel(of: sensor, circumference: circumference > 0 ? circumference : 2105, automatic: $0)
            })
            if !automatic {
                Picker("Pneu", selection: Binding { circumference } set: {
                    device.setWheel(of: sensor, circumference: $0, automatic: false)
                }) {
                    if !Self.wheels.contains(where: { $0.0 == circumference }) {
                        Text("\(circumference) mm").tag(circumference)
                    }
                    ForEach(Self.wheels, id: \.0) { Text("\($0.1) — \($0.0) mm").tag($0.0) }
                }
                .pickerStyle(.navigationLink)
                Stepper("Circonférence : \(circumference) mm", value: Binding { circumference } set: {
                    device.setWheel(of: sensor, circumference: $0, automatic: false)
                }, in: 900...2400)
            }
        } header: {
            Label("Roue", systemImage: "circle.circle")
        } footer: {
            Text("La taille est écrite sur le flanc du pneu (par exemple 700×25C). En automatique, le compteur la calcule avec le GPS au fil des sorties.")
        }
    }

    private static func title(_ sensor: Protobuf.Value?) -> String {
        guard let fields = sensor?.fields else { return "Capteur" }
        return fields[5]?.first?.string.nilIfEmpty ?? SensorRow.types[fields[1]?.first?.int ?? 0]?.0 ?? "Capteur"
    }

    /// Circonférences (mm) de l'app iGPSport (WheelSizeSelectActivity), triées : route et VTT d'abord.
    static let wheels: [(Int, String)] = [
        (2105, "700×25C"), (2096, "700×23C"), (2136, "700×28C"), (2146, "700×30C"), (2155, "700×32C"), (2168, "700×35C"),
        (2180, "700×38C"), (2200, "700×40C"), (2235, "700×44C"), (2242, "700×45C"), (2268, "700×47C"), (2086, "700×20C"),
        (2288, "29×2.1"), (2298, "29×2.2"), (2281, "29×2.25"), (2326, "29×2.3"), (2090, "27.5×1.95"), (2182, "27.5×2.25"),
        (2023, "26×1.75"), (2055, "26×2.00"), (2068, "26×2.10"), (2070, "26×2.125"), (2083, "26×2.35"), (2170, "26×3.00"),
        (1950, "26×1.25"), (2005, "26×1.40"), (1952, "26×1 · 650×25C"), (1944, "650×23C"), (1938, "650×20C"),
        (2125, "650×38A"), (1890, "24×1.75"), (1925, "24×2.00"), (1965, "24×2.125"), (1515, "20×1.75"), (1565, "20×1.95"),
        (1490, "20×1.50"), (1195, "16×1.75"), (1245, "16×2.00"), (1055, "14×1.75"), (935, "12×1.75"),
    ]
}

/// Ajouter un capteur : le compteur cherche tant que la feuille est ouverte ; filtre par type et recherche,
/// comme pour ajouter un appareil.
struct AddSensorView: View {
    let device: any BikeComputer
    @Environment(\.dismiss) private var dismiss
    @State private var type: Int?
    @State private var query = ""
    /// Capteurs touchés pendant cette recherche : en cours d'enregistrement, puis cochés.
    @State private var added: [Protobuf.Value] = []

    private func key(_ sensor: Protobuf.Value) -> String { sensor.fields[4]?.first?.string ?? "" }

    private var candidates: [Protobuf.Value] {
        let addedKeys = Set(added.map(key))
        return added + device.foundSensors.filter { !addedKeys.contains(key($0)) }
    }

    private var shown: [Protobuf.Value] {
        candidates.filter { sensor in
            let f = sensor.fields
            let typeName = SensorRow.types[f[1]?.first?.int ?? 0]?.0 ?? ""
            let text = [typeName, f[5]?.first?.string ?? "", key(sensor), f[2]?.first?.int == 2 ? "ANT+" : "Bluetooth"]
            return (type == nil || f[1]?.first?.int == type) && (query.isEmpty || text.contains { $0.localizedStandardContains(query) })
        }
    }

    private var types: [(Int, Int)] {
        let counts = Dictionary(grouping: candidates.compactMap { $0.fields[1]?.first?.int }, by: \.self).mapValues(\.count)
        return counts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationStack {
            List {
                VStack(alignment: .leading, spacing: 14) {
                    if !types.isEmpty {
                        FilterChips {
                            FilterChip(title: "Tout", count: candidates.count, selected: type == nil) {
                                Image(systemName: "square.grid.2x2")
                            } action: { type = nil }
                            ForEach(types, id: \.0) { t, count in
                                FilterChip(title: SensorRow.types[t]?.0 ?? "Capteur", count: count, selected: type == t) {
                                    Image(systemName: SensorRow.types[t]?.1 ?? "sensor")
                                } action: { type = type == t ? nil : t }
                            }
                        }
                    }
                    SearchField(text: $query, prompt: "Type, nom, identifiant")
                }
                .padding(.top, 6)
                .padding(.bottom, 8)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                ForEach(shown, id: \.data) { sensor in
                    let k = key(sensor)
                    let isSaved = device.sensors.contains { key($0) == k }
                    let isConnecting = device.connectingSensors.contains(k)
                    Button {
                        added.append(sensor)
                        device.connect(sensor: sensor)
                    } label: {
                        HStack {
                            SensorRow(sensor: sensor)
                            if isSaved {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
                            } else if isConnecting {
                                ProgressView()
                            } else {
                                Image(systemName: "plus.circle.fill").foregroundStyle(.tint).font(.title3)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Theme.surface, in: .rect(cornerRadius: 18, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaved || isConnecting)
                    .listRowInsets(EdgeInsets(top: 0, leading: Theme.margin, bottom: 10, trailing: Theme.margin))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                VStack(spacing: 8) {
                    if let error = device.sensorError {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Recherche des capteurs à proximité…")
                    }
                    Text("Réveille le capteur : fais tourner la roue ou le pédalier, ou mets la ceinture cardio.")
                        .multilineTextAlignment(.center)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
            .themedScreen()
            .navigationTitle("Ajouter un capteur")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("OK") { dismiss() } }
            .onAppear { device.searchSensors(true) }
            .onDisappear { device.searchSensors(false) }
        }
    }
}
