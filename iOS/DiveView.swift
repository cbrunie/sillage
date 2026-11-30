import Charts
import SwiftUI

/// Détail d'une plongée Shearwater (le .json écrit à la synchro) : chiffres clés et profil.
struct DiveView: View {
    let url: URL
    @State private var result: Result<Shearwater.Dive, any Error>?

    var body: some View {
        Loading(result: result) { dive in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        Image(systemName: "water.waves.and.arrow.down")
                            .font(.title)
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(.blue.gradient, in: .circle)
                        VStack(alignment: .leading) {
                            Text(dive.start.formatted(date: .complete, time: .shortened)).font(.headline)
                            Text(dive.mode).foregroundStyle(.secondary)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        StatTile("Profondeur max", Format.meters(dive.maxDepth), "arrow.down.to.line")
                        StatTile("Profondeur moy.", Format.meters(dive.avgDepth), "arrow.down")
                        StatTile("Durée", Format.duration(Double(dive.duration)), "stopwatch")
                        if let t = dive.minTemperature { StatTile("Température min", Format.temperature(t), "thermometer.low") }
                        if !dive.gases.isEmpty { StatTile("Gaz", dive.gases.map(Self.name).formatted(.list(type: .and, width: .narrow)), "bubbles.and.sparkles") }
                    }
                    let minutes = { (value: (Shearwater.Dive.Sample) -> Double?) in
                        dive.samples.compactMap { s in value(s).map { (s.time / 60, $0) } }
                    }
                    LineChart(title: "Profondeur", unit: "m", xLabel: "min", points: minutes(\.depth), color: .blue, area: true, reversed: true,
                              style: AnyShapeStyle(.linearGradient(colors: [.cyan, .blue, Color(red: 0, green: 0.08, blue: 0.3)],
                                                                   startPoint: .top, endPoint: .bottom)))
                    LineChart(title: "Température", unit: "°C", xLabel: "min", points: minutes(\.temperature), color: .orange)
                    LineChart(title: "ppO₂", unit: "bar", xLabel: "min", points: minutes(\.ppo2), color: .green)
                }
                .padding()
            }
        }
        .navigationTitle("Plongée")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            let bin = url.deletingPathExtension().appendingPathExtension("bin")
            ShareLink(items: FileManager.default.fileExists(atPath: bin.path) ? [url, bin] : [url])
        }
        .task { result = await Self.load(url) }
    }

    @concurrent nonisolated static func load(_ url: URL) async -> Result<Shearwater.Dive, any Error> {
        Result {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Shearwater.Dive.self, from: Data(contentsOf: url))
        }
    }

    /// « Air », « Nx32 », « O₂ », « Tx18/45 », « (dil.) » en recycleur.
    static func name(_ g: Shearwater.Dive.Gas) -> String {
        let name = g.helium > 0 ? "Tx\(g.oxygen)/\(g.helium)" : g.oxygen == 21 ? "Air" : g.oxygen == 100 ? "O₂" : "Nx\(g.oxygen)"
        return g.diluent ? "\(name) (dil.)" : name
    }
}
