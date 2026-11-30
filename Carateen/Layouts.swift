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
    @ObservedObject private var posters = AnisamaPosters.shared

    var body: some View {
        let full = theme.fullBleedHero
        ZStack(alignment: full ? .bottomLeading : .bottom) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: full ? 460 : 400)
                .overlay {
                    AsyncImage(url: posters.url(for: card)) { phase in
                        if let i = phase.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                    }
                }
                .task(id: card.href) { await posters.ensure(card) }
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
    @ObservedObject private var posters = AnisamaPosters.shared
    let cards: [Card]

    private func info(_ c: Card) -> String {
        let kind = c.isMovie ? "Film" : (c.episodeCount.map { "\($0) épisodes" } ?? "Série")
        return "\(kind) · \(c.source.label)"
    }

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(posters.visible(cards.uniqued())) { c in
                NavigationLink(value: c) {
                    HStack(spacing: 12) {
                        AsyncImage(url: posters.url(for: c)) { phase in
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
                .task(id: c.href) { await posters.ensure(c) }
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

// MARK: - La « Une » : plusieurs titres, qu'on fait défiler du doigt (points en dessous)

struct FeaturedCarousel: View {
    let cards: [Card]
    let theme: AppTheme
    @State private var index = 0
    @State private var pausedUntil = Date.distantPast
    private let timer = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 10) {
            TabView(selection: $index) {
                ForEach(Array(cards.enumerated()), id: \.element.id) { i, c in
                    HeroBanner(card: c, theme: theme).tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: theme.fullBleedHero ? 460 : 400)
            .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in
                pausedUntil = Date().addingTimeInterval(14)   // l'utilisateur feuillette : le défilement automatique attend
            })
            if cards.count > 1 {
                HStack(spacing: 7) {
                    ForEach(0..<cards.count, id: \.self) { i in
                        Capsule()
                            .fill(i == index ? theme.accent : Color.white.opacity(0.3))
                            .frame(width: i == index ? 20 : 7, height: 7)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: index)
            }
        }
        .onReceive(timer) { _ in
            guard cards.count > 1, Date() > pausedUntil else { return }
            withAnimation(.easeInOut(duration: 0.5)) { index = (index + 1) % cards.count }
        }
        .onChange(of: cards.count) { _, n in if index >= n { index = 0 } }
    }
}

// MARK: - Feuille de filtres (bouton à trois traits)

struct FilterSheet: View {
    @Binding var sourceRaw: String
    @Binding var filter: CatalogFilter
    @Binding var viewModeRaw: String
    @Binding var sortAZ: Bool
    let sourceCount: (Source?) -> Int
    let typeCount: (CatalogFilter) -> Int
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }

    private func pill(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); withAnimation(.easeInOut(duration: 0.15)) { action() } } label: {
            Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 10)
                .frame(maxWidth: .infinity)
                .background(on ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.white.opacity(0.1)), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .foregroundStyle(on ? theme.onAccent : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func block<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.footnote.weight(.heavy)).textCase(.uppercase).tracking(1.5).foregroundStyle(.secondary)
            content()
        }
    }

    private let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    block("Source") {
                        LazyVGrid(columns: cols, spacing: 10) {
                            let opts: [Source?] = [nil] + Source.allCases.map { Optional($0) }
                            ForEach(opts, id: \.self) { o in
                                pill("\(o?.label ?? "Toutes") · \(sourceCount(o))", on: sourceRaw == (o?.rawValue ?? "all")) {
                                    sourceRaw = o?.rawValue ?? "all"
                                }
                            }
                        }
                    }
                    block("Type") {
                        HStack(spacing: 10) {
                            ForEach(CatalogFilter.allCases) { f in
                                pill("\(f.rawValue) · \(typeCount(f))", on: filter == f) { filter = f }
                            }
                        }
                    }
                    block("Afficher") {
                        LazyVGrid(columns: cols, spacing: 10) {
                            pill("Tout", on: viewModeRaw == "all") { viewModeRaw = "all" }
                            pill("Déjà commencés", on: viewModeRaw == "started") { viewModeRaw = "started" }
                            pill("Pas commencés", on: viewModeRaw == "fresh") { viewModeRaw = "fresh" }
                            pill("Dans ma liste", on: viewModeRaw == "mylist") { viewModeRaw = "mylist" }
                        }
                    }
                    block("Tri") {
                        HStack(spacing: 10) {
                            pill("Ordre du site", on: !sortAZ) { sortAZ = false }
                            pill("A → Z", on: sortAZ) { sortAZ = true }
                        }
                    }
                }
                .padding(20)
            }
            .background(theme.bg.ignoresSafeArea())
            .navigationTitle("Filtres").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Réinitialiser") { sourceRaw = "all"; filter = .all; viewModeRaw = "all"; sortAZ = false }
                }
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
