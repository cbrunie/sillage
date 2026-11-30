import SwiftUI

/// Réglages d'un compteur iGPSport, lus puis écrits en Bluetooth.
/// Chaque modification part tout de suite vers le compteur. Les groupes que le compteur n'a pas renvoyés
/// ne s'affichent pas, sauf le profil et les unités (Gadgetbridge sait les écrire sans les lire).
// ponytail: les valeurs dont l'unité n'est pas connue (seuils d'alerte, tours auto, poids du vélo) sont
// affichées brutes, comme le compteur les envoie. Les convertir une fois comparées à l'écran du compteur.
struct IGPSportSettingsView: View {
    let device: any BikeComputer
    typealias Setting = IGPSportPacket.Setting
    typealias Fields = [Int: [Protobuf.Value]]

    var body: some View {
        Form {
            Group {
                if !device.isReady {
                    Text("Allume le compteur à proximité pour lire et modifier ses réglages.").foregroundStyle(.secondary)
                }
                profile
                units
                language
                backlight
                automations
                laps
                alarms
                sounds
                bikes
                altitude
            }
            .listRowBackground(Theme.surface)
        }
        .themedScreen()
        .navigationTitle("Réglages du compteur")
        .task(id: device.isReady) { device.loadSettings() }
        .refreshable { device.loadSettings() }
        .disabled(!device.isReady)
    }

    // MARK: - Sections

    private var profile: some View {
        // user_data_msg : 1 sexe (0 femme, 1 homme), 2 poids en dixièmes de kg, 3 âge, 4 taille en cm.
        let defaults: Fields = [1: [.varint(1)], 2: [.varint(700)], 3: [.varint(30)], 4: [.varint(175)]]
        return Section {
            Picker("Sexe", selection: int(.user, 1, defaults: defaults)) {
                Text("Femme").tag(0)
                Text("Homme").tag(1)
            }
            Stepper("Âge : \(int(.user, 3, defaults: defaults).wrappedValue) ans", value: int(.user, 3, defaults: defaults), in: 10...99)
            Stepper("Taille : \(int(.user, 4, defaults: defaults).wrappedValue) cm", value: int(.user, 4, defaults: defaults), in: 100...230)
            let weight = int(.user, 2, defaults: defaults)
            Stepper("Poids : \(Double(weight.wrappedValue) / 10, format: .number.precision(.fractionLength(1))) kg",
                    value: weight, in: 300...1500, step: 5)
        } header: {
            Label("Profil", systemImage: "person.fill")
        } footer: {
            Text("Sert au calcul des calories et des zones.")
        }
    }

    private var units: some View {
        Section {
            ForEach([(1, "Distance et vitesse"), (2, "Altitude"), (4, "Température"), (3, "Poids")], id: \.0) { item, label in
                Picker(label, selection: unit(item)) {
                    Text(item == 4 ? "°C" : item == 3 ? "kg" : "Métrique").tag(1)
                    Text(item == 4 ? "°F" : item == 3 ? "lb" : "Impérial").tag(2)
                }
            }
        } header: {
            Label("Unités", systemImage: "ruler")
        }
    }

    @ViewBuilder private var language: some View {
        if let message = device.settings[.language]?.first?.fields {
            let supported = Self.packed(message[2] ?? [])
            Section {
                Picker("Langue", selection: int(.language, 1)) {
                    ForEach(supported.isEmpty ? Array(Self.languages.keys).sorted() : supported, id: \.self) {
                        Text(Self.languages[$0] ?? "Langue \($0)").tag($0)
                    }
                }
            } header: {
                Label("Langue", systemImage: "globe")
            }
        }
    }

    @ViewBuilder private var backlight: some View {
        if device.settings[.backlight] != nil {
            Section {
                Toggle("Automatique", isOn: bool(.backlight, 3))
                Toggle("Allumé la nuit", isOn: bool(.backlight, 1))
                Stepper("Durée : \(int(.backlight, 2).wrappedValue) s", value: int(.backlight, 2), in: 0...600, step: 5)
                Stepper("Luminosité de jour : \(int(.backlight, 4).wrappedValue) %", value: int(.backlight, 4), in: 0...100, step: 10)
                Stepper("Luminosité de nuit : \(int(.backlight, 5).wrappedValue) %", value: int(.backlight, 5), in: 0...100, step: 10)
            } header: {
                Label("Écran", systemImage: "sun.max.fill")
            }
        }
    }

    @ViewBuilder private var automations: some View {
        // auto_set_msg : 1 type, 2 état, 3 paramètre.
        if let list = device.settings[.auto], !list.isEmpty {
            Section {
                ForEach(list.indices, id: \.self) { index in
                    let type = list[index].fields[1]?.first?.int ?? 0
                    let name = Self.automations[type] ?? "Automatisme \(type)"
                    switch type {
                    case 7:
                        Picker(name, selection: int(.auto, 2, index: index)) {
                            Text("Désactivée").tag(0); Text("Activée").tag(1); Text("Intelligente").tag(2)
                        }
                    case 8:
                        Picker(name, selection: int(.auto, 2, index: index)) {
                            Text("Désactivé").tag(0); Text("Activé").tag(1); Text("Rapide").tag(2)
                            Text("Lent").tag(3); Text("Page principale").tag(4)
                        }
                    default:
                        Toggle(name, isOn: bool(.auto, 2, index: index))
                    }
                }
            } header: {
                Label("Automatismes", systemImage: "wand.and.stars")
            }
        }
    }

    @ViewBuilder private var laps: some View {
        // lap_msg : 1 type (1 lieu, 2 durée, 3 distance), 2 valeur, 3 état.
        if let list = device.settings[.lap], !list.isEmpty {
            Section {
                ForEach(list.indices, id: \.self) { index in
                    let type = list[index].fields[1]?.first?.int ?? 0
                    Toggle(["Au même endroit", "Toutes les X secondes", "Tous les X mètres"][safe: type - 1] ?? "Tour \(type)",
                           isOn: bool(.lap, 3, index: index))
                    if type != 1 {
                        Stepper("Valeur : \(int(.lap, 2, index: index).wrappedValue)", value: int(.lap, 2, index: index),
                                in: 0...1_000_000, step: type == 2 ? 60 : 500)
                    }
                }
            } header: {
                Label("Tours automatiques", systemImage: "flag.checkered")
            }
        }
    }

    @ViewBuilder private var alarms: some View {
        // alarm_msg : 1 liste d'alertes (1 type, 2 max, 3 min, 4 état), 2 intervalle de rappel.
        if let alarms = device.settings[.alarm]?.first?.fields[1], !alarms.isEmpty {
            Section {
                ForEach(alarms.indices, id: \.self) { index in
                    let type = alarms[index].fields[1]?.first?.int ?? 0
                    let isOn = alarm(index, 4)
                    Toggle(Self.alarms[type] ?? "Alerte \(type)", isOn: Binding { isOn.wrappedValue != 0 } set: { isOn.wrappedValue = $0 ? 1 : 0 })
                    if isOn.wrappedValue != 0 {
                        Stepper("Minimum : \(alarm(index, 3).wrappedValue)", value: alarm(index, 3), in: 0...100_000)
                        Stepper("Maximum : \(alarm(index, 2).wrappedValue)", value: alarm(index, 2), in: 0...100_000)
                    }
                }
            } header: {
                Label("Alertes", systemImage: "bell.badge.fill")
            }
        }
    }

    @ViewBuilder private var sounds: some View {
        // sound_set_msg : 1 types de sons (masque de bits), 2 contexte, 3 état.
        if let list = device.settings[.sound], !list.isEmpty {
            Section {
                ForEach(list.indices, id: \.self) { index in
                    let mask = list[index].fields[1]?.first?.int ?? 0
                    let names = Self.sounds.filter { mask & $0.key != 0 }.sorted { $0.key < $1.key }.map(\.value)
                    // Un groupe qui couvre presque tout (le BSC100S met tous les sons sauf les boutons ensemble).
                    let label = names.isEmpty ? "Sons" : names.count > 3 ? "Bips et alertes" : names.joined(separator: ", ")
                    Toggle(label, isOn: bool(.sound, 3, index: index))
                }
            } header: {
                Label("Sons", systemImage: "speaker.wave.2.fill")
            }
        }
    }

    @ViewBuilder private var bikes: some View {
        // bike_msg : 1 index, 2 nom, 3 poids, 4 roue (mm), 5 odomètre, 6 roue auto, 7 état.
        if let list = device.settings[.bike], !list.isEmpty {
            ForEach(list.indices, id: \.self) { index in
                let fields = list[index].fields
                Section {
                    Toggle("Circonférence de roue automatique", isOn: bool(.bike, 6, index: index))
                    if !bool(.bike, 6, index: index).wrappedValue {
                        Stepper("Roue : \(int(.bike, 4, index: index).wrappedValue) mm", value: int(.bike, 4, index: index), in: 1000...3000)
                    }
                    Stepper("Poids : \(int(.bike, 3, index: index).wrappedValue)", value: int(.bike, 3, index: index), in: 0...100_000)
                    if let odometer = fields[5]?.first?.int {
                        LabeledContent("Odomètre", value: odometer.formatted())
                    }
                } header: {
                    Label(fields[2]?.first?.string.nilIfEmpty ?? "Vélo \(index + 1)", systemImage: "bicycle")
                }
            }
        }
    }

    @ViewBuilder private var altitude: some View {
        if let value = device.settings[.altitude]?.first?.int {
            Section {
                Stepper("Altitude de référence : \(value) m", value: Binding { value } set: {
                    device.save(.altitude, [.varint(UInt64(bitPattern: Int64($0)))])
                }, in: -500...9000)
            } header: {
                Label("Altitude", systemImage: "mountain.2.fill")
            }
        }
    }

    // MARK: - Liaisons vers les valeurs brutes

    /// Champ entier du `index`-ième message d'un groupe. Écrire renvoie tout le groupe au compteur.
    private func int(_ setting: Setting, _ field: Int, index: Int = 0, defaults: Fields = [:]) -> Binding<Int> {
        Binding {
            device.settings[setting]?[safe: index]?.fields[field]?.first?.int ?? defaults[field]?.first?.int ?? 0
        } set: { value in
            update(setting, index: index, defaults: defaults) { $0[field] = [.varint(UInt64(bitPattern: Int64(value)))] }
        }
    }

    private func bool(_ setting: Setting, _ field: Int, index: Int = 0) -> Binding<Bool> {
        let value = int(setting, field, index: index)
        return Binding { value.wrappedValue != 0 } set: { value.wrappedValue = $0 ? 1 : 0 }
    }

    /// Unités : le compteur attend la liste complète, comme Gadgetbridge l'envoie.
    private func unit(_ item: Int) -> Binding<Int> {
        let current = Dictionary((device.settings[.unit] ?? []).map { ($0.fields[1]?.first?.int ?? 0, $0.fields[2]?.first?.int ?? 1) }) { $1 }
        return Binding { current[item] ?? 1 } set: { type in
            var all = [1: 1, 2: 1, 3: 1, 4: 1].merging(current) { $1 }
            all[item] = type
            device.save(.unit, all.sorted { $0.key < $1.key }.map { .bytes(Protobuf([(1, $0.key), (2, $0.value)]).bytes) })
        }
    }

    /// Champ d'une alerte, rangée dans le premier `alarm_msg`.
    private func alarm(_ index: Int, _ field: Int) -> Binding<Int> {
        Binding {
            device.settings[.alarm]?.first?.fields[1]?[safe: index]?.fields[field]?.first?.int ?? 0
        } set: { value in
            update(.alarm) { message in
                var list = message[1] ?? []
                guard list.indices.contains(index) else { return }
                var alarm = list[index].fields
                alarm[field] = [.varint(UInt64(bitPattern: Int64(value)))]
                list[index] = .bytes(Protobuf(fields: alarm).bytes)
                message[1] = list
            }
        }
    }

    private func update(_ setting: Setting, index: Int = 0, defaults: Fields = [:], _ change: (inout Fields) -> Void) {
        var list = device.settings[setting] ?? []
        while list.count <= index { list.append(.bytes([])) }
        var fields = defaults.merging(list[index].fields) { $1 }
        change(&fields)
        list[index] = .bytes(Protobuf(fields: fields).bytes)
        device.save(setting, list)
    }

    /// Entiers d'un champ répété : protobuf les envoie un par un ou « packés » dans un seul bloc.
    private static func packed(_ values: [Protobuf.Value]) -> [Int] {
        values.flatMap { value -> [Int] in
            guard case .bytes(let bytes) = value else { return [value.int] }
            var result: [Int] = [], current: UInt64 = 0, shift: UInt64 = 0
            for byte in bytes {
                current |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { result.append(Int(truncatingIfNeeded: current)); current = 0; shift = 0 } else { shift += 7 }
            }
            return result
        }
    }

    // MARK: - Libellés (énumérations de Config.proto)

    private static let languages: [Int: String] = [
        1: "English", 2: "Español", 3: "Français", 4: "Deutsch", 5: "日本語", 6: "Italiano", 7: "Português", 8: "한국어",
        9: "简体中文", 10: "繁體中文", 11: "Polski", 12: "Hrvatski", 13: "Čeština", 14: "Dansk", 15: "Nederlands", 16: "Suomi",
        17: "Ελληνικά", 18: "Magyar", 19: "Norsk", 20: "Slovenčina", 21: "Slovenščina", 22: "Svenska", 23: "Русский",
        24: "Türkçe", 25: "Latviešu", 26: "Українська", 27: "العربية",
    ]
    private static let automations: [Int: String] = [
        1: "Pause automatique", 2: "Démarrage automatique", 3: "Extinction automatique", 4: "Mise en veille",
        5: "Retour à l'accueil", 6: "Enregistrement intelligent", 7: "Économie d'énergie", 8: "Défilement des pages",
        9: "Détection de mouvement",
    ]
    private static let alarms: [Int: String] = [
        1: "Durée", 2: "Distance", 3: "Fréquence cardiaque", 4: "Cadence", 5: "Puissance", 6: "Calories",
        7: "Vitesse", 8: "Boire", 9: "Manger", 10: "Température corporelle",
    ]
    private static let sounds: [Int: String] = [
        1: "Départ", 2: "Pause", 4: "Enregistrement", 8: "Tour", 16: "Alertes", 32: "Boutons", 64: "USB", 128: "GPS",
        256: "Capteurs", 512: "Appels", 1024: "Messages", 2048: "Antivol", 4096: "Localisation",
    ]
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
