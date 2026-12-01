import SwiftUI

/// Animation d'ouverture façon Netflix / Crunchyroll : nom de l'app qui grandit sur fond noir, balayage lumineux, puis fondu vers l'accueil.
/// L'accueil n'est construit qu'une fois l'animation presque finie : son chargement (catalogues) ne fige plus l'écran pendant l'animation.
struct SplashView: View {
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    var onMount: () -> Void
    var onFinish: () -> Void
    @State private var grow = false
    @State private var glow = false
    @State private var sweep: CGFloat = -1.2
    @State private var fade = false

    private var accent: Color { (AppTheme(rawValue: themeRaw) ?? .netflix).accent }
    private let letters = Array("CARATEEN")

    private func word(_ gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            ForEach(Array(letters.enumerated()), id: \.offset) { _, ch in
                Text(String(ch)).font(.system(size: 44, weight: .heavy, design: .rounded))
            }
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [accent.opacity(glow ? 0.38 : 0), .clear], center: .center, startRadius: 0, endRadius: 280)
                .ignoresSafeArea()
            word(grow ? 6 : -2)
                .foregroundStyle(accent)
                .opacity(grow ? 1 : 0)
                .overlay(
                    LinearGradient(colors: [.clear, .white.opacity(0.8), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 90)
                        .offset(x: sweep * 220)
                        .mask(word(6))
                )
                .scaleEffect(fade ? 1.5 : (grow ? 1.0 : 0.85))
        }
        .opacity(fade ? 0 : 1)
        .onAppear {
            withAnimation(.easeOut(duration: 0.6)) { grow = true }
            withAnimation(.easeInOut(duration: 1.0).delay(0.3)) { glow = true }
            withAnimation(.easeInOut(duration: 0.9).delay(0.9)) { sweep = 1.2 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { onMount() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                withAnimation(.easeIn(duration: 0.45)) { fade = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { onFinish() }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Affiche le splash par-dessus l'app au lancement (désactivable dans les réglages)
struct SplashHost<Content: View>: View {
    @AppStorage("splash") private var enabled = true
    @State private var showing = true
    @State private var mounted = false
    let content: () -> Content
    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }
    var body: some View {
        ZStack {
            if mounted || !enabled || !showing { content() }
            if enabled && showing {
                SplashView(onMount: { mounted = true }, onFinish: { showing = false }).zIndex(1)
            }
        }
    }
}
