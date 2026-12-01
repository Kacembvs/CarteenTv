import SwiftUI

/// Animation d'ouverture façon Netflix / Crunchyroll : nom de l'app qui grandit sur fond noir, balayage lumineux, puis fondu vers l'accueil.
struct SplashView: View {
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    var onFinish: () -> Void
    @State private var grow = false
    @State private var glow = false
    @State private var sweep: CGFloat = -1.2
    @State private var fade = false

    private var accent: Color { (AppTheme(rawValue: themeRaw) ?? .netflix).accent }
    private let letters = Array("CARATEEN")

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [accent.opacity(glow ? 0.38 : 0), .clear], center: .center, startRadius: 0, endRadius: 280)
                .ignoresSafeArea()
            HStack(spacing: grow ? 6 : -2) {
                ForEach(Array(letters.enumerated()), id: \.offset) { i, ch in
                    Text(String(ch))
                        .font(.system(size: 44, weight: .heavy, design: .rounded))
                        .foregroundStyle(accent)
                        .opacity(grow ? 1 : 0)
                        .offset(y: grow ? 0 : 18)
                        .animation(.spring(response: 0.55, dampingFraction: 0.72).delay(Double(i) * 0.06), value: grow)
                }
            }
            .overlay(
                LinearGradient(colors: [.clear, .white.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 90)
                    .offset(x: sweep * 220)
                    .blendMode(.overlay)
                    .mask(HStack(spacing: grow ? 6 : -2) {
                        ForEach(Array(letters.enumerated()), id: \.offset) { _, ch in
                            Text(String(ch)).font(.system(size: 44, weight: .heavy, design: .rounded))
                        }
                    })
            )
            .scaleEffect(fade ? 1.6 : (grow ? 1.0 : 0.85))
        }
        .opacity(fade ? 0 : 1)
        .onAppear {
            withAnimation(.easeOut(duration: 0.5)) { grow = true }
            withAnimation(.easeInOut(duration: 1.0).delay(0.3)) { glow = true }
            withAnimation(.easeInOut(duration: 0.9).delay(0.9)) { sweep = 1.2 }
            withAnimation(.easeIn(duration: 0.45).delay(2.0)) { fade = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { onFinish() }
        }
        .accessibilityHidden(true)
    }
}

/// Affiche le splash par-dessus l'app au lancement (désactivable dans les réglages)
struct SplashHost<Content: View>: View {
    @AppStorage("splash") private var enabled = true
    @State private var showing = true
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ZStack {
            content
            if enabled && showing {
                SplashView { showing = false }.transition(.opacity).zIndex(1)
            }
        }
    }
}
