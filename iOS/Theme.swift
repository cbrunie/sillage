import SwiftUI

/// Les couleurs de l'app sont celles de son icône : le bleu nuit du fond et le bleu clair du sillage.
enum Theme {
    /// Marge gauche/droite des écrans.
    static let margin: CGFloat = 16
    /// Fond des écrans : le bleu nuit des bords de l'icône.
    static let background = Color(red: 0.008, green: 0.035, blue: 0.13)
    /// Cartes et lignes de liste : le bleu un peu plus clair du centre de l'icône.
    static let surface = Color(red: 0.03, green: 0.10, blue: 0.24)
    /// Champs et filtres : un bleu plus lumineux que les cartes, pour les distinguer de la liste.
    static let field = Color(red: 0.07, green: 0.19, blue: 0.40)
    /// Interrupteurs et pastilles pleines : le bleu lumineux de la pointe du sillage.
    static let glow = Color(red: 0.12, green: 0.42, blue: 0.86)
    /// Boutons et accents : le bleu clair des filaments du sillage.
    static let accent = Color(red: 0.62, green: 0.86, blue: 0.98)
}

extension View {
    /// Fond bleu nuit d'un écran (liste, formulaire, défilement ou écran vide).
    func themedScreen() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
    }
}
