import SwiftUI

/// Réglages d'un ordinateur de plongée Shearwater, en lecture seule : ceux enregistrés dans sa dernière plongée.
/// Les modifier passerait par un protocole Shearwater non documenté ; on ne l'improvise pas sur un ordinateur de plongée.
struct DiveComputerSettingsView: View {
    let device: any Device
    @State private var dive: Shearwater.Dive?
    @State private var loaded = false

    var body: some View {
        List {
            if let dive {
                Section {
                    LabeledContent("Mode", value: dive.mode)
                    ForEach(Array(dive.gases.enumerated()), id: \.offset) { index, gas in
                        LabeledContent(gas.diluent ? "Diluant \(index + 1)" : "Gaz \(index + 1)", value: Self.name(gas))
                    }
                } header: {
                    Text("Configuration")
                } footer: {
                    Text("Lue dans la plongée du \(dive.start.formatted(date: .long, time: .shortened)).")
                }
                .listRowBackground(Theme.surface)
                Section("Dernière plongée") {
                    LabeledContent("Profondeur max", value: Format.meters(dive.maxDepth))
                    LabeledContent("Durée", value: Format.duration(Double(dive.duration)))
                    if let temperature = dive.minTemperature {
                        LabeledContent("Température min", value: temperature.formatted(.number.precision(.fractionLength(0))) + " °C")
                    }
                }
                .listRowBackground(Theme.surface)
            } else if loaded {
                ContentUnavailableView("Aucune plongée", systemImage: "water.waves.and.arrow.down",
                                       description: Text("Synchronise l'ordinateur : ses réglages sont lus dans la dernière plongée."))
                    .listRowBackground(Color.clear)
            }
            Section {} footer: {
                Text("Les réglages se modifient sur l'ordinateur lui-même : Sillage les affiche, mais ne les change pas.")
            }
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .themedScreen()
        .navigationTitle("Réglages")
        .task {
            if let latest = device.files.first(where: { $0.pathExtension == "json" }), case .success(let d) = await DiveView.load(latest) {
                dive = d
            }
            loaded = true
        }
    }

    /// « Air », « Nitrox 32 % », « Trimix 18/45 », « Oxygène ».
    static func name(_ gas: Shearwater.Dive.Gas) -> String {
        switch (gas.oxygen, gas.helium) {
        case (21, 0): "Air"
        case (100, _): "Oxygène"
        case (let o2, 0): "Nitrox \(o2) %"
        case (let o2, let he): "Trimix \(o2)/\(he)"
        }
    }
}
