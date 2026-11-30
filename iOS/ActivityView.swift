import Charts
import MapKit
import SwiftUI

/// Détail d'une activité FIT : carte du parcours, chiffres clés et courbes.
struct ActivityView: View {
    let url: URL
    @State private var result: Result<FitActivity, any Error>?

    var body: some View {
        Loading(result: result) { activity in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(activity)
                    route(activity)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(tiles(activity), id: \.title) { $0 }
                    }
                    charts(activity)
                }
                .padding()
            }
            .navigationTitle(activity.sportName)
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: url) }
        .task { result = await Self.load(url) }
    }

    @concurrent nonisolated private static func load(_ url: URL) async -> Result<FitActivity, any Error> {
        Result { try FitActivity.load(url) }
    }

    private func header(_ a: FitActivity) -> some View {
        HStack(spacing: 14) {
            Image(systemName: a.sportSymbol)
                .font(.title)
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(.orange.gradient, in: .circle)
            VStack(alignment: .leading) {
                Text(a.sportName).font(.title2.bold())
                if let start = a.start {
                    Text(start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func route(_ a: FitActivity) -> some View {
        let coordinates = a.records.compactMap { r -> CLLocationCoordinate2D? in
            guard let lat = r.latitude, let lon = r.longitude, abs(lat) <= 90, abs(lon) <= 180, lat != 0 || lon != 0 else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
        if let first = coordinates.first, let last = coordinates.last {
            Map(initialPosition: .automatic) {
                MapPolyline(coordinates: coordinates).stroke(.orange, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                Marker("Départ", systemImage: "flag", coordinate: first).tint(.green)
                Marker("Arrivée", systemImage: "flag.checkered", coordinate: last).tint(.red)
            }
            .mapStyle(.standard(elevation: .realistic))
            .frame(height: 280)
            .clipShape(.rect(cornerRadius: 16))
        }
    }

    private func tiles(_ a: FitActivity) -> [StatTile] {
        let running = a.sport == 1 || a.sport == 11 || a.sport == 17
        var t: [StatTile] = []
        if let d = a.distance, d > 0 { t.append(StatTile("Distance", Format.distance(d), "point.topleft.down.to.point.bottomright.curvepath")) }
        if let d = a.timerTime ?? a.elapsedTime { t.append(StatTile("Durée", Format.duration(d), "stopwatch")) }
        if let v = a.avgSpeed, v > 0 {
            t.append(running ? StatTile("Allure moy.", Format.pace(v), "speedometer") : StatTile("Vitesse moy.", Format.speed(v), "speedometer"))
        }
        if let v = a.maxSpeed, v > 0, !running { t.append(StatTile("Vitesse max", Format.speed(v), "gauge.with.dots.needle.100percent")) }
        if let e = a.ascent { t.append(StatTile("Dénivelé +", Format.meters(e), "arrow.up.right")) }
        if let hr = a.avgHeartRate { t.append(StatTile("FC moy.", "\(hr) bpm", "heart")) }
        if let hr = a.maxHeartRate { t.append(StatTile("FC max", "\(hr) bpm", "heart.fill")) }
        if let p = a.avgPower { t.append(StatTile("Puissance moy.", "\(p) W", "bolt")) }
        if let c = a.avgCadence { t.append(StatTile("Cadence moy.", "\(c) \(running ? "pas/min" : "tr/min")", "metronome")) }
        if let c = a.calories { t.append(StatTile("Calories", Format.calories(c), "flame")) }
        return t
    }

    @ViewBuilder private func charts(_ a: FitActivity) -> some View {
        // Abscisse : distance (km) si les points l'ont, sinon temps écoulé (min).
        // ponytail: au plus ~600 points par courbe (un point sur n), assez pour un écran ; sinon Charts rame sur 10 000 points.
        let step = max(1, a.records.count / 600)
        let records = stride(from: 0, to: a.records.count, by: step).map { a.records[$0] }
        let t0 = a.records.first?.timestamp
        let byDistance = records.contains { ($0.distance ?? 0) > 0 }
        let x: (FitActivity.Record) -> Double? = byDistance ? { $0.distance.map { $0 / 1000 } }
            : { r in r.timestamp.flatMap { t in t0.map { t.timeIntervalSince($0) / 60 } } }
        let xLabel = byDistance ? "km" : "min"
        let series = { (value: (FitActivity.Record) -> Double?) in
            records.compactMap { r in x(r).flatMap { x in value(r).map { (x, $0) } } }
        }
        let running = a.sport == 1 || a.sport == 11 || a.sport == 17
        LineChart(title: "Altitude", unit: "m", xLabel: xLabel, points: series(\.altitude), color: .green, area: true)
        if !running { LineChart(title: "Vitesse", unit: Format.speedUnit, xLabel: xLabel, points: series { $0.speed.map(Format.speedValue) }, color: .blue) }
        LineChart(title: "Fréquence cardiaque", unit: "bpm", xLabel: xLabel, points: series { $0.heartRate.map(Double.init) },
                  color: .red, style: AnyShapeStyle(.linearGradient(colors: [.blue, .green, .yellow, .orange, .red], startPoint: .bottom, endPoint: .top)))
        LineChart(title: "Puissance", unit: "W", xLabel: xLabel, points: series { $0.power.map(Double.init) }, color: .purple)
        LineChart(title: "Cadence", unit: running ? "pas/min" : "tr/min", xLabel: xLabel, points: series { $0.cadence.map(Double.init) }, color: .teal)
        LineChart(title: "Température", unit: "°C", xLabel: xLabel, points: series(\.temperature), color: .orange)
    }
}

/// Courbe dans une carte, rien du tout s'il n'y a pas de données.
struct LineChart: View {
    let title: String, unit: String, xLabel: String
    let points: [(x: Double, y: Double)]
    var color: Color
    var area = false
    var reversed = false
    var style: AnyShapeStyle?

    var body: some View {
        if points.count > 1 {
            VStack(alignment: .leading, spacing: 8) {
                Text("\(title) (\(unit))").font(.headline)
                Chart(points.indices, id: \.self) { i in
                    if area {
                        AreaMark(x: .value(xLabel, points[i].x), yStart: .value(unit, reversed ? 0 : lowest), yEnd: .value(unit, points[i].y))
                            .foregroundStyle(style ?? AnyShapeStyle(color.opacity(0.3).gradient))
                    }
                    LineMark(x: .value(xLabel, points[i].x), y: .value(unit, points[i].y))
                        .foregroundStyle(style ?? AnyShapeStyle(color))
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.monotone)
                }
                .chartYScale(domain: .automatic(includesZero: reversed, reversed: reversed))
                .chartXAxisLabel(xLabel)
                .frame(height: 180)
            }
            .padding()
            .background(Theme.surface, in: .rect(cornerRadius: 16))
        }
    }

    /// Bas de l'aire : un peu sous le minimum, pour ne pas écraser la courbe contre zéro (altitude).
    private var lowest: Double { points.map(\.y).min() ?? 0 }
}

/// Une tuile « titre / valeur ».
struct StatTile: View {
    let title: String, value: String, symbol: String
    init(_ title: String, _ value: String, _ symbol: String) { (self.title, self.value, self.symbol) = (title, value, symbol) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Theme.surface, in: .rect(cornerRadius: 14))
    }
}

/// `ProgressView` pendant le chargement, `ContentUnavailableView` si le fichier est illisible.
struct Loading<Value, Content: View>: View {
    let result: Result<Value, any Error>?
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        Group {
            switch result {
            case nil: ProgressView()
            case .failure(let error)?:
                ContentUnavailableView("Fichier illisible", systemImage: "exclamationmark.triangle", description: Text(error.localizedDescription))
            case .success(let value)?: content(value)
            }
        }
        .themedScreen()
    }
}

/// Mise en forme selon la langue et les unités de l'appareil.
nonisolated enum Format {
    private static var imperial: Bool { Locale.current.measurementSystem == .us }

    static func distance(_ m: Double) -> String {
        Measurement(value: m, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    /// Altitudes, dénivelés, profondeurs.
    static func meters(_ m: Double) -> String {
        Measurement(value: m, unit: UnitLength.meters).converted(to: imperial ? .feet : .meters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }

    static func duration(_ s: Double) -> String {
        Duration.seconds(s).formatted(.time(pattern: s >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }

    static var speedUnit: String { imperial ? "mph" : "km/h" }
    static func speedValue(_ mps: Double) -> Double { Measurement(value: mps, unit: UnitSpeed.metersPerSecond).converted(to: imperial ? .milesPerHour : .kilometersPerHour).value }
    static func speed(_ mps: Double) -> String { "\(speedValue(mps).formatted(.number.precision(.fractionLength(1)))) \(speedUnit)" }

    /// Allure en min/km (min/mi en impérial).
    static func pace(_ mps: Double) -> String {
        let perUnit = (imperial ? 1609.344 : 1000) / mps
        return Duration.seconds(perUnit.rounded()).formatted(.time(pattern: .minuteSecond)) + (imperial ? " /mi" : " /km")
    }

    static func calories(_ kcal: Int) -> String {
        Measurement(value: Double(kcal), unit: UnitEnergy.kilocalories).formatted(.measurement(width: .abbreviated, usage: .asProvided))
    }

    static func temperature(_ c: Double) -> String {
        Measurement(value: c, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .abbreviated, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
}
