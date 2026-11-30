import SwiftUI

/// Pastille « Démo » : la toucher quitte le mode démo.
struct DemoPill: View {
    var body: some View {
        Button {
            withAnimation { Demo.shared.isOn = false }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                Text("Démo")
            }
            .font(.footnote.weight(.bold))
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .foregroundStyle(Theme.background)
            .background(Theme.accent, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Quitter la démo")
    }
}

/// Bouton rond d'action, sur la ligne du titre (« + »…), dans le style verre d'iOS.
struct HeaderButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.title3.weight(.semibold)).frame(width: 30, height: 30)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .accessibilityLabel(title)
    }
}

/// Écran d'un onglet : le titre (et la pastille « Démo ») à gauche dans la barre de navigation, les actions à droite ;
/// dessous, tout défile : accessoires (filtres, recherche) puis contenu. La barre reste toujours affichée : la masquer
/// sur les onglets mais pas sur les écrans poussés faisait sauter la liste à chaque retour.
struct TabScreen<Actions: View, Accessory: View, Content: View>: View {
    let title: String
    /// Faux pour un écran poussé (Activités d'un appareil) : titre normal, au centre.
    var isRoot = true
    /// Tirer pour synchroniser.
    var refresh: (@MainActor () async -> Void)?
    @ViewBuilder var actions: Actions
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    @State private var isCollapsed = false

    var body: some View {
        // Liste sans marges : la rangée de filtres va d'un bord à l'autre de l'écran ; les autres lignes (titre,
        // recherche, cartes) ajoutent elles-mêmes la marge `Theme.margin`.
        List {
            VStack(alignment: .leading, spacing: 14) {
                if isRoot {
                    HStack(spacing: 10) {
                        Text(title).font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.7)
                        if Demo.shared.showsBadge { DemoPill() }
                        Spacer(minLength: 8)
                        actions
                    }
                    .padding(.horizontal, Theme.margin)
                }
                accessory
            }
            .padding(.top, 6)
            .padding(.bottom, 22)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            content
        }
        .listStyle(.plain)
        .refreshable(action: refresh)
        // Grand titre sorti de l'écran : un titre compact dans la barre. Sans animation sur la liste (elle sautait).
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 44
        } action: { _, collapsed in
            isCollapsed = collapsed
        }
        .solidNavigationBar()
        .themedScreen()
        .toolbar {
            if isRoot, isCollapsed {
                // À gauche plutôt qu'au centre : `.toolbar(removing: .title)` masque aussi l'emplacement central.
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Text(title).font(.headline).fixedSize()
                        if Demo.shared.showsBadge { DemoPill() }
                    }
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) { actions }
            }
        }
        // La barre reste toujours là (vide en haut de l'onglet) : la masquer faisait sauter la liste au retour.
        .toolbar(removing: isRoot ? .title : nil)
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension View {
    /// Barre du haut de la couleur du fond, à bord net : le contenu passe dessous sans flou ni bande d'une autre couleur.
    func solidNavigationBar() -> some View {
        scrollEdgeEffectStyle(.hard, for: .top)
            .toolbarBackground(Theme.background, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
    }
}

/// Une ligne-carte de liste : contenu, flèche, fond arrondi ; toute la carte mène à `destination`.
struct CardLink<Destination: View, Label: View>: View {
    @ViewBuilder var destination: Destination
    @ViewBuilder var label: Label

    var body: some View {
        ZStack {
            // Lien invisible : la flèche système resterait hors de la carte, on dessine la nôtre dedans.
            NavigationLink { destination } label: { EmptyView() }.opacity(0)
            HStack {
                label
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Theme.surface, in: .rect(cornerRadius: 18, style: .continuous))
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: Theme.margin, bottom: 10, trailing: Theme.margin))
    }
}

extension View {
    /// `.refreshable` seulement s'il y a une action (sinon la liste n'aurait pas de tirer-pour-rafraîchir).
    @ViewBuilder func refreshable(action: (@MainActor () async -> Void)?) -> some View {
        if let action { refreshable { await action() } } else { self }
    }
}

extension TabScreen where Accessory == EmptyView {
    init(title: String, @ViewBuilder actions: () -> Actions, @ViewBuilder content: () -> Content) {
        self.init(title: title, actions: actions, accessory: { EmptyView() }, content: content)
    }
}

extension TabScreen where Actions == EmptyView, Accessory == EmptyView {
    init(title: String, @ViewBuilder content: () -> Content) {
        self.init(title: title, actions: { EmptyView() }, accessory: { EmptyView() }, content: content)
    }
}

/// Champ de recherche des onglets, sous les filtres.
struct SearchField: View {
    @Binding var text: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .submitLabel(.search)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button("Effacer", systemImage: "xmark.circle.fill") { text = "" }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Theme.field, in: .capsule)
        .padding(.horizontal, Theme.margin)
    }
}

/// Rangée de pastilles de filtre qui défile horizontalement.
struct FilterChips<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        // Les pastilles débordent jusqu'au bord de l'écran : on voit qu'il y en a d'autres en faisant défiler.
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }.padding(.horizontal, Theme.margin)
        }
    }
}

/// Une pastille de filtre : icône (symbole ou image), titre, nombre.
struct FilterChip<Icon: View>: View {
    let title: String
    let count: Int
    let selected: Bool
    @ViewBuilder var icon: Icon
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(.snappy) { action() }
        } label: {
            HStack(spacing: 6) {
                icon
                Text("\(title)  \(count)").monospacedDigit()
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .foregroundStyle(selected ? Theme.background : .primary)
            .background(selected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.field), in: .capsule)
        }
        .buttonStyle(.plain)
        .opacity(count == 0 && !selected ? 0.45 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
