import SwiftUI

/// Titre de section : style propre à chaque thème (Canal+ : petites capitales espacées)
struct SectionTitle: View {
    let text: String
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    var body: some View {
        let t = AppTheme(rawValue: themeRaw) ?? .netflix
        if t == .canal {
            Text(text).font(.footnote.weight(.heavy)).textCase(.uppercase).tracking(1.8)
                .foregroundStyle(.secondary).padding(.horizontal)
        } else {
            Text(text).font(.title3.bold()).padding(.horizontal)
        }
    }
}

struct HomeRow: Identifiable {
    let title: String
    let cards: [Card]
    var id: String { title }
}

/// Grande affiche en tête de l'Accueil (thèmes Netflix et Canal+)
struct HeroBanner: View {
    let card: Card
    let theme: AppTheme
    @ObservedObject private var lib = Library.shared

    var body: some View {
        let full = theme.fullBleedHero
        ZStack(alignment: full ? .bottomLeading : .bottom) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: full ? 460 : 400)
                .overlay {
                    AsyncImage(url: URL(string: card.poster ?? "")) { phase in
                        if let i = phase.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                    }
                }
                .clipped()
                .overlay {
                    LinearGradient(colors: [.clear, theme.bg.opacity(0.6), theme.bg],
                                   startPoint: .center, endPoint: .bottom)
                }
            VStack(alignment: full ? .leading : .center, spacing: 12) {
                Text(card.source.label.uppercased())
                    .font(.caption2.weight(.heavy)).tracking(2).foregroundStyle(.secondary)
                Text(card.title)
                    .font(full ? .largeTitle.weight(.bold) : .title.bold())
                    .multilineTextAlignment(full ? .leading : .center)
                    .lineLimit(2)
                HStack(spacing: 10) {
                    NavigationLink(value: card) {
                        Label("Regarder", systemImage: "play.fill")
                            .font(.headline)
                            .padding(.horizontal, 22).padding(.vertical, 10)
                            .background(full ? Color.white : theme.accent, in: Capsule())
                            .foregroundStyle(full ? Color.black : theme.onAccent)
                    }
                    .buttonStyle(.plain)
                    Button { Haptics.tap(); lib.toggleMyList(card) } label: {
                        Image(systemName: lib.inMyList(card) ? "checkmark" : "plus")
                            .font(.headline).frame(width: 42, height: 42)
                            .background(.white.opacity(0.18), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.bottom, 18)
            .frame(maxWidth: .infinity, alignment: full ? .leading : .center)
        }
        .clipShape(RoundedRectangle(cornerRadius: full ? 0 : 18, style: .continuous))
        .padding(.horizontal, full ? 0 : 16)
    }
}

/// Liste compacte (thème TiviMate)
struct CardList: View {
    let cards: [Card]

    private func info(_ c: Card) -> String {
        let kind = c.isMovie ? "Film" : (c.episodeCount.map { "\($0) épisodes" } ?? "Série")
        return "\(kind) · \(c.source.label)"
    }

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(cards) { c in
                NavigationLink(value: c) {
                    HStack(spacing: 12) {
                        AsyncImage(url: URL(string: c.poster ?? "")) { phase in
                            if let i = phase.image { i.resizable().scaledToFill() }
                            else { Rectangle().fill(.quaternary) }
                        }
                        .frame(width: 52, height: 74)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(c.title).font(.subheadline.weight(.semibold))
                                .lineLimit(2).multilineTextAlignment(.leading)
                            Text(info(c)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 44)
                    }
                    .padding(.horizontal).padding(.vertical, 8)
                }
                .buttonStyle(.plain)
                .overlay(alignment: .trailing) { PlusButton(card: c).padding(.trailing, 12) }
                .contextMenu { CardMenu(card: c) }
                Divider().padding(.leading, 80)
            }
        }
    }
}

/// Bouton principal : couleur d'accent du thème avec un texte toujours lisible (noir sur le blanc de Canal+)
struct ThemedProminentStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        ProminentLabel(configuration: configuration)
    }

    private struct ProminentLabel: View {
        let configuration: ButtonStyleConfiguration
        @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            let t = AppTheme(rawValue: themeRaw) ?? .netflix
            configuration.label
                .font(.headline)
                .foregroundStyle(t.onAccent)
                .padding(.vertical, 12).padding(.horizontal, 16)
                .background(t.accent.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.35),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }
}

/// Léger effet de pression sur les affiches
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Grille d'affiches fantômes affichée pendant le premier chargement (à la place d'une roue seule)
struct SkeletonGrid: View {
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    @State private var pulse = false
    var body: some View {
        let t = AppTheme(rawValue: themeRaw) ?? .netflix
        LazyVGrid(columns: [GridItem(.adaptive(minimum: t.gridMin), spacing: 12)], spacing: 16) {
            ForEach(0..<12, id: \.self) { _ in
                RoundedRectangle(cornerRadius: t.radius, style: .continuous)
                    .fill(Color.white.opacity(pulse ? 0.14 : 0.06))
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
            }
        }
        .padding(.horizontal)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
        .onAppear { pulse = true }
    }
}
