import SwiftUI

/// Nom, icône et couleur choisis pour un appareil. Purement affiché : le nom Bluetooth réel ne change pas
/// (dossiers d'activités et reconnexion en dépendent).
struct Customization: Codable, Equatable {
    var name: String?
    var symbol: String?
    var color: String?
}

@Observable
final class Customizations {
    static let shared = Customizations()
    private static let key = "device.customizations"

    private(set) var items: [UUID: Customization] = {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([UUID: Customization].self, from: data)) ?? [:]
    }()

    subscript(device: any Device) -> Customization {
        get { items[device.identifier] ?? Customization() }
        set {
            items[device.identifier] = newValue == Customization() ? nil : newValue
            UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
        }
    }

    /// Couleurs proposées, par nom (stocké tel quel).
    static let colors: [(String, Color)] = [
        ("rouge", .red), ("orange", .orange), ("jaune", .yellow), ("vert", .green), ("menthe", .mint), ("turquoise", .teal),
        ("cyan", .cyan), ("bleu", .blue), ("indigo", .indigo), ("violet", .purple), ("rose", .pink), ("marron", .brown), ("gris", .gray),
    ]

    static let symbols = [
        "gauge.with.dots.needle.67percent", "bicycle", "figure.outdoor.cycle", "figure.road.cycle", "figure.mountain.biking",
        "applewatch.side.right", "applewatch", "figure.run", "figure.hiking", "figure.pool.swim",
        "water.waves.and.arrow.trianglehead.down", "drop.fill", "fish.fill", "mountain.2.fill", "heart.fill", "bolt.fill",
        "star.fill", "flame.fill", "leaf.fill", "sun.max.fill",
    ]
}

extension Device {
    /// Nom affiché : celui choisi par l'utilisateur, sinon le nom Bluetooth.
    var displayName: String { Customizations.shared[self].name ?? name }
}

/// Feuille de personnalisation : aperçu en direct, nom, couleur, icône.
struct CustomizeDeviceView: View {
    let device: any Device
    @Environment(\.dismiss) private var dismiss
    @State private var draft = Customization()

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section {
                        VStack(spacing: 10) {
                            BrandBadge(brand: Brand(device, customization: draft), size: 84)
                            Text(draft.name?.nilIfEmpty ?? device.name).font(.title2.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    }
                    Section("Nom") {
                        TextField(device.name, text: Binding { draft.name ?? "" } set: { draft.name = $0.nilIfEmpty })
                            .textInputAutocapitalization(.words)
                    }
                    Section("Couleur") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 12) {
                            ForEach(Customizations.colors, id: \.0) { name, color in
                                Circle().fill(color.gradient)
                                    .frame(width: 34, height: 34)
                                    .overlay { if draft.color == name { Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white) } }
                                    .onTapGesture { draft.color = name }
                                    .accessibilityLabel(name)
                                    .accessibilityAddTraits(draft.color == name ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Section("Icône") {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5), spacing: 12) {
                            ForEach(Customizations.symbols, id: \.self) { symbol in
                                let selected = (draft.symbol ?? Brand(device, customization: Customization()).symbol) == symbol
                                Image(systemName: symbol)
                                    .font(.title3)
                                    .frame(width: 48, height: 48)
                                    .background(selected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary), in: .rect(cornerRadius: 12))
                                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                                    .onTapGesture { draft.symbol = symbol }
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    Section {
                        Button("Revenir à l'apparence d'origine", role: .destructive) { draft = Customization() }
                            .disabled(draft == Customization())
                    }
                }
                .listRowBackground(Theme.surface)
            }
            .themedScreen()
            .navigationTitle("Personnaliser")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuler", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") {
                        Customizations.shared[device] = draft
                        dismiss()
                    }
                }
            }
            .onAppear { draft = Customizations.shared[device] }
        }
    }
}
