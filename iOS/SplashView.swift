import SwiftUI

/// Ouverture : l'image de l'icône en plein écran, sillage presque éteint ; la lumière s'allume à la pointe et court
/// le long du sillage, puis le nom apparaît. Les effets de lumière sont calculés par iOS/Wake.metal.
struct SplashView: View {
    var onFinish: () -> Void
    @State private var start = Date.now
    @State private var showsTitle = false

    private static let duration = 2.8

    #if DEBUG
    /// `-splashFreeze 1.2` fige l'animation à cet instant, pour la regarder image par image.
    private static let frozenTime: Double? = {
        let args = ProcessInfo.processInfo.arguments
        return args.firstIndex(of: "-splashFreeze").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil }
    }()
    #else
    private static let frozenTime: Double? = nil
    #endif

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            // Plein écran d'emblée : l'image couvre toute la hauteur, décalée pour garder la pointe du sillage
            // (à 88 % × 18 % de l'image) vers le coin haut droit de l'écran.
            let side = max(size.height, size.width)
            TimelineView(.animation) { context in
                let time = Self.frozenTime ?? context.date.timeIntervalSince(start)
                Image("Splash")
                    .resizable()
                    .frame(width: side, height: side)
                    .colorEffect(ShaderLibrary.wake(.float2(side, side), .float(Float(time)), .image(Image("SplashBack"))))
            }
            .frame(width: side, height: side)
            .position(x: size.width * 0.78 - side * (0.885 - 0.5), y: size.height / 2)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: 6) {
                Text("Sillage").font(.system(size: 44, weight: .semibold, design: .rounded))
                Text("Tes appareils. Tes données.").font(.subheadline.weight(.medium)).opacity(0.7)
            }
            .foregroundStyle(.white)
            .shadow(color: .blue.opacity(0.5), radius: 16)
            .padding(.bottom, 120)
            .opacity(showsTitle ? 1 : 0)
            .offset(y: showsTitle ? 0 : 14)
        }
        .background(Color("LaunchBackground"))
        .ignoresSafeArea()
        .task {
            start = .now
            if let frozen = Self.frozenTime {
                showsTitle = frozen > 1.2
                return
            }
            try? await Task.sleep(for: .seconds(1.05))
            withAnimation(.easeOut(duration: 0.7)) { showsTitle = true }
            try? await Task.sleep(for: .seconds(Self.duration - 1.05))
            onFinish()
        }
    }
}
