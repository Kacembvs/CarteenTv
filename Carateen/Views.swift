import SwiftUI
import SafariServices
import AVFoundation

// MARK: - Petits composants

/// Bouton de menu
struct MI: View {
    let t: String
    let i: String
    let a: () -> Void
    var body: some View { Button(action: a) { Label(t, systemImage: i) } }
}

struct SafariView: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ vc: SFSafariViewController, context: Context) {}
}

struct ResolvingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("Recherche du lien vidéo…").font(.subheadline)
            }
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
    }
}

/// Le petit « + » (ajouter à Ma liste) / « ✓ » (retirer) sur les affiches
struct PlusButton: View {
    let card: Card
    @ObservedObject private var lib = Library.shared
    var body: some View {
        let on = lib.inMyList(card)
        Button {
            Haptics.tap()
            withAnimation(.spring(response: 0.3)) { lib.toggleMyList(card) }
        } label: {
            Image(systemName: on ? "checkmark" : "plus")
                .font(.caption.bold())
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(.black.opacity(0.6), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct CardMenu: View {
    let card: Card
    @ObservedObject private var lib = Library.shared
    var body: some View {
        MI(t: lib.inMyList(card) ? "Retirer de Ma liste" : "Ajouter à Ma liste",
           i: lib.inMyList(card) ? "checkmark" : "plus") { lib.toggleMyList(card) }
        MI(t: lib.isFavorite(card) ? "Retirer des favoris" : "Ajouter aux favoris",
           i: lib.isFavorite(card) ? "heart.slash" : "heart") { lib.toggleFavorite(card) }
        MI(t: "Ajouter à une liste…", i: "text.badge.plus") { UIState.shared.listTarget = SavedEntry(series: card) }
        if let u = URL(string: card.href) {
            ShareLink(item: u) { Label("Partager", systemImage: "square.and.arrow.up") }
        }
    }
}

struct PosterCard: View {
    let card: Card
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var radius: CGFloat { (AppTheme(rawValue: themeRaw) ?? .netflix).radius }

    private func badge(_ t: String) -> some View {
        Text(t)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.65), in: Capsule())
    }

    @ViewBuilder private var kindBadge: some View {
        if card.isMovie {
            badge("FILM")
        } else if let n = card.episodeCount {
            badge("\(n) ÉP.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    PosterImage(card: card) { phase in
                        switch phase {
                        case .success(let img): img.resizable().scaledToFill()
                        default: Rectangle().fill(.quaternary).overlay(Image(systemName: "play.rectangle").foregroundStyle(.secondary))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .topLeading) { kindBadge.padding(6) }
                .overlay(alignment: .bottomLeading) { badge(card.source.label.uppercased()).padding(6) }
            Text(card.title).font(.caption).lineLimit(2).multilineTextAlignment(.leading)
        }
    }
}

struct CardGrid: View {
    let cards: [Card]
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    var body: some View {
        let t = AppTheme(rawValue: themeRaw) ?? .netflix
        LazyVGrid(columns: [GridItem(.adaptive(minimum: t.gridMin), spacing: 12)], spacing: 16) {
            ForEach(AnisamaPosters.shared.visible(cards.uniqued())) { c in
                NavigationLink(value: c) { PosterCard(card: c).contentShape(Rectangle()) }
                    .buttonStyle(PressableStyle())
                    .overlay(alignment: .topTrailing) { PlusButton(card: c).padding(6) }
                    .contextMenu { CardMenu(card: c) }
            }
        }
        .padding(.horizontal)
    }
}

struct PosterRow: View {
    let title: String
    let cards: [Card]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(AnisamaPosters.shared.visible(cards.uniqued())) { c in
                        NavigationLink(value: c) { PosterCard(card: c).frame(width: 110).contentShape(Rectangle()) }
                            .buttonStyle(PressableStyle())
                            .overlay(alignment: .topTrailing) { PlusButton(card: c).padding(6) }
                            .contextMenu { CardMenu(card: c) }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

struct ContinueRow: View {
    @ObservedObject private var lib = Library.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "Reprendre")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(lib.history.filter { $0.pos > 0 }.prefix(10)) { h in
                        Button {
                            Task {
                                await Playback.shared.play(Episode(title: h.title, href: h.key),
                                                           in: Card(title: h.show, href: h.showHref, poster: h.poster))
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                AsyncImage(url: URL(string: h.poster ?? "")) { p in
                                    if let i = p.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                                }
                                .frame(width: 150, height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay { Image(systemName: "play.circle.fill").font(.title).foregroundStyle(.white.opacity(0.85)) }
                                ProgressView(value: min(h.pos / max(h.dur, 1), 1))
                                Text(h.show).font(.caption.bold()).lineLimit(1)
                                Text(h.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(width: 150)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            MI(t: "Retirer de Reprendre", i: "xmark.circle") { lib.history.removeAll { $0.key == h.key } }
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }
}

// MARK: - Racine

struct RootView: View {
    @ObservedObject private var pb = Playback.shared
    @ObservedObject private var ui = UIState.shared
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }

    var body: some View {
        TabView {
            HomeView().tabItem { Label("Accueil", systemImage: "house.fill") }
            LibraryView().tabItem { Label("Ma liste", systemImage: "plus.rectangle.on.rectangle") }
            DownloadsView().tabItem { Label("Hors-ligne", systemImage: "arrow.down.circle.fill") }
            SettingsView().tabItem { Label("Réglages", systemImage: "gearshape.fill") }
        }
        .tint(theme.accent)
        .toolbarBackground(theme.bg, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
        .overlay { if pb.resolving { ResolvingOverlay() } }
        // Le lecteur reste présenté quand on change d'épisode : seul son contenu est remplacé (pas de fermeture/réouverture)
        .fullScreenCover(isPresented: Binding(get: { pb.item != nil }, set: { if !$0 { pb.item = nil } })) {
            if let it = pb.item { PlayerCover(item: it).id(it.key) }
        }
        .fullScreenCover(item: $pb.site) { SiteBrowserCover(session: $0) }
        .sheet(item: $pb.fallback) { SafariView(url: $0.url).ignoresSafeArea() }
        .sheet(item: $ui.listTarget) { AddToListSheet(entry: $0) }
        .confirmationDialog("Lire avec", isPresented: $pb.showChoice, titleVisibility: .visible) {
            Button("Lecteur intégré") { pb.use(.builtin) }
            Button("VLC") { pb.use(.vlc) }
            Button("Outplayer") { pb.use(.outplayer) }
        }
        .alert("Information", isPresented: Binding(get: { pb.error != nil }, set: { if !$0 { pb.error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(pb.error ?? "") }
    }
}

// MARK: - Accueil

enum CatalogFilter: String, CaseIterable, Identifiable {
    case all = "Tout", series = "Séries", movies = "Films"
    var id: String { rawValue }
}

struct HomeView: View {
    @AppStorage("homeSource") private var sourceRaw = "all"
    @AppStorage("viewMode") private var viewModeRaw = "all"
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }
    @ObservedObject private var lib = Library.shared
    @State private var cards: [Card] = Source.allCases.flatMap { Cache.cards($0) }
    @State private var didAutoLoad = false
    @State private var loading = false
    @State private var status = ""
    @State private var search = ""
    @State private var sortAZ = false
    @State private var filter: CatalogFilter = .all
    @State private var genre: String?
    @ObservedObject private var genres = GenreStore.shared
    @State private var showFilters = false
    @AppStorage("child.on") private var childOn = false

    private var activeFilters: Int {
        (sourceRaw != "all" ? 1 : 0) + (genre != nil ? 1 : 0) + (filter != .all ? 1 : 0) + (viewModeRaw != "all" ? 1 : 0) + (sortAZ ? 1 : 0)
    }

    private var viewModeLabel: String {
        switch viewModeRaw {
        case "started": return "Déjà commencés"
        case "fresh": return "Pas encore commencés"
        case "mylist": return "Dans ma liste"
        default: return "Tout"
        }
    }

    private var selectedSource: Source? { Source(rawValue: sourceRaw) }
    private var selectedSources: [Source] { selectedSource.map { [$0] } ?? Source.allCases }

    /// Programmes de la source choisie (ou de toutes)
    private var pool: [Card] {
        guard let s = selectedSource else { return cards }
        return cards.filter { $0.source == s }
    }

    private var filtered: [Card] {
        var base = pool
        switch filter {
        case .all: break
        case .series: base = base.filter { !$0.isMovie }
        case .movies: base = base.filter { $0.isMovie }
        }
        if let g = genre { base = base.filter { genres.has($0, genre: g) } }
        // Affichage : tout / séries déjà commencées / pas encore commencées / ma liste
        let started = Set(lib.history.map { $0.showHref })
        switch viewModeRaw {
        case "started": base = base.filter { started.contains($0.href) }
        case "fresh": base = base.filter { !started.contains($0.href) }
        case "mylist":
            let mine = Set(lib.myList.map { $0.href })
            base = base.filter { mine.contains($0.href) }
        default: break
        }
        if sortAZ { base.sort { $0.title.localizedCompare($1.title) == .orderedAscending } }
        if childOn { let ok = Parental.allowed; base = base.filter { ok.contains($0.href) } }
        return search.isEmpty ? base : base.filter { Fuzzy.matches(search, in: $0.title) }
    }

    private func count(_ f: CatalogFilter) -> Int {
        switch f {
        case .all: return pool.count
        case .series: return pool.filter { !$0.isMovie }.count
        case .movies: return pool.filter { $0.isMovie }.count
        }
    }

    private func sourceCount(_ s: Source?) -> Int {
        guard let s = s else { return cards.count }
        return cards.filter { $0.source == s }.count
    }

    private var sourceChips: some View {
        let options: [Source?] = [nil] + Source.allCases.map { Optional($0) }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(options, id: \.self) { opt in
                    let on = selectedSource == opt
                    Button { withAnimation { sourceRaw = opt?.rawValue ?? "all" } } label: {
                        Text("\(opt?.label ?? "Toutes les sources") · \(sourceCount(opt))")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(on ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.white.opacity(0.12)), in: Capsule())
                            .foregroundStyle(on ? theme.onAccent : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    /// La Une : d'abord ce que tu regardes, puis des titres avec affiche (mélange stable pour la journée, suit la source choisie)
    private var featured: [Card] {
        var out: [Card] = []
        var seen = Set<String>()
        func add(_ c: Card) { if c.poster != nil, seen.insert(c.href).inserted, out.count < 6 { out.append(c) } }
        for h in lib.history where h.pos > 0 {
            if let c = pool.first(where: { $0.href == h.showHref }) { add(c) }
            if out.count >= 2 { break }
        }
        let day = Calendar.current.ordinality(of: .day, in: .year, for: Date()) ?? 0
        func score(_ c: Card) -> Int {   // empreinte déterministe (hashValue change à chaque lancement)
            var h = 5381
            for u in (c.href + String(day)).unicodeScalars { h = (h &* 33 &+ Int(u.value)) & 0x7fffffff }
            return h
        }
        let series = pool.filter { $0.poster != nil && !$0.isMovie }
        if selectedSource == nil {
            for s in Source.allCases {
                for c in series.filter({ $0.source == s }).sorted(by: { score($0) < score($1) }).prefix(2) { add(c) }
            }
        } else {
            for c in series.sorted(by: { score($0) < score($1) }) { add(c) }
        }
        return out
    }

    /// Rangées des thèmes à rangées : nouveautés (par source), séries, films
    private var homeRows: [HomeRow] {
        var r: [HomeRow] = []
        if selectedSource == nil {
            for s in Source.allCases {
                let c = cards.filter { $0.source == s }
                if !c.isEmpty { r.append(HomeRow(title: "Nouveautés · \(s.label)", cards: Array(c.prefix(20)))) }
            }
        } else if !pool.isEmpty {
            r.append(HomeRow(title: "Nouveautés", cards: Array(pool.prefix(20))))
        }
        let movies = pool.filter { $0.isMovie }
        if !movies.isEmpty { r.append(HomeRow(title: "Films", cards: Array(movies.prefix(25)))) }
        let series = pool.filter { !$0.isMovie }
        if series.count > 20 { r.append(HomeRow(title: "Séries", cards: Array(series.dropFirst(20).prefix(25)))) }
        return r
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CatalogFilter.allCases) { f in
                    Button { withAnimation { filter = f } } label: {
                        Text("\(f.rawValue) · \(count(f))").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(filter == f ? AnyShapeStyle(theme.accent) : AnyShapeStyle(Color.white.opacity(0.12)), in: Capsule())
                            .foregroundStyle(filter == f ? theme.onAccent : Color.primary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if search.isEmpty, theme.layout == .hero, !featured.isEmpty {
                        FeaturedCarousel(cards: featured, theme: theme)
                    }
                    if search.isEmpty {
                        if lib.history.contains(where: { $0.pos > 0 }) { ContinueRow() }
                        if !lib.myList.isEmpty { PosterRow(title: "Ma liste", cards: lib.myList) }
                        if !lib.favorites.isEmpty { PosterRow(title: "Mes favoris", cards: lib.favorites) }
                    }
                    if search.isEmpty, theme.layout == .hero || theme.layout == .rows {
                        ForEach(homeRows) { row in PosterRow(title: row.title, cards: row.cards) }
                    }
                    if loading { ActivityBanner().padding(.horizontal) }
                    if loading && pool.isEmpty {
                        SkeletonGrid()
                    } else if pool.isEmpty {
                        Text("Aucun programme détecté.\nRéglages → Diagnostic pour tester l'extraction.")
                            .multilineTextAlignment(.center).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(40)
                    } else {
                        SectionTitle(text: search.isEmpty
                                     ? (theme.layout == .hero || theme.layout == .rows ? "Tout le catalogue" : "Tous les programmes")
                                     : "Résultats")
                        if search.isEmpty { GenreBar(selected: $genre, cards: cards) }
                        if activeFilters > 0 {
                            Text("\(filtered.count) résultat\(filtered.count > 1 ? "s" : "") · \(activeFilters) filtre\(activeFilters > 1 ? "s" : "") actif\(activeFilters > 1 ? "s" : "")")
                                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                        }
                    }
                    if theme.layout == .list { CardList(cards: filtered) } else { CardGrid(cards: filtered) }
                }
                .padding(.top, theme.fullBleedHero && search.isEmpty ? 0 : 8)
            }
            .themed()
            .navigationTitle("Carateen")
            .task(id: cards.count) { genres.start(cards) }
            .searchable(text: $search, prompt: "Rechercher")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { Task { await load(Source.allCases) } } label: {
                        if loading { ProgressView() } else { Image(systemName: "arrow.triangle.2.circlepath") }
                    }
                    .disabled(loading)
                    .accessibilityLabel("Tout synchroniser")
                }
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button { showFilters = true } label: {
                        Image(systemName: activeFilters > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                            .overlay(alignment: .topTrailing) {
                                if activeFilters > 0 {
                                    Text("\(activeFilters)").font(.system(size: 10, weight: .bold))
                                        .padding(3).background(Circle().fill(theme.accent)).foregroundStyle(theme.onAccent)
                                        .offset(x: 8, y: -8)
                                }
                            }
                    }
                    .accessibilityLabel("Filtres")
                    Menu {
                        Button("Recharger le catalogue", systemImage: "arrow.clockwise") {
                            Task { await load(selectedSources) }
                        }
                        ForEach(Source.allCases) { s in
                            Button("Recharger \(s.label) seulement", systemImage: "arrow.clockwise") {
                                Task { await load([s]) }
                            }
                        }
                        Divider()
                        Button(AppExit.inLiveContainer ? "Quitter (retour à LiveContainer)" : "Quitter Carateen",
                               systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { AppExit.quit() }
                    } label: { Image(systemName: "ellipsis.circle") }
                }
            }
            .sheet(isPresented: $showFilters) {
                FilterSheet(sourceRaw: $sourceRaw, filter: $filter, viewModeRaw: $viewModeRaw, sortAZ: $sortAZ,
                            sourceCount: { sourceCount($0) }, typeCount: { count($0) })
            }
            .refreshable { await load(selectedSources) }
            .onAppear { syncFromCache() }
            .task {
                guard !didAutoLoad else { return }
                didAutoLoad = true
                // Au lancement : charge les sources vides ou dont le catalogue date de plus de 12 h
                let due = Source.allCases.filter { s in !cards.contains { $0.source == s } || Cache.isStale(s) }
                if !due.isEmpty { await load(due) }
            }
            .navigationDestination(for: Card.self) { ShowView(card: $0) }
        }
    }

    /// Reprend le cache enregistré (ex. après « Tester le catalogue » dans Réglages)
    private func syncFromCache() {
        var merged: [Card] = []
        for s in Source.allCases {
            let c = Cache.cards(s)
            merged += c.isEmpty ? cards.filter { $0.source == s } : c
        }
        if merged.count != cards.count { cards = merged }
    }

    private func load(_ sources: [Source]) async {
        guard !loading else { return }
        loading = true
        Activity.shared.begin("Synchronisation des catalogues", steps: sources.count)
        defer { Activity.shared.end() }
        for (i, s) in sources.enumerated() {
            status = "Synchronisation de \(s.label)…"
            Activity.shared.startStep(i, "\(s.label) (\(i + 1)/\(sources.count))…")
            let fetched = await Scraper.catalog(for: s)
            Activity.shared.sub(1, "\(s.label) : \(fetched.count) programmes")
            if fetched.isEmpty { continue }
            let r = Cache.reconcile(old: cards.filter { $0.source == s }, new: fetched)
            Cache.save(r, s)
            var merged: [Card] = []
            for x in Source.allCases {
                if x == s { merged += r } else { merged += cards.filter { $0.source == x } }
            }
            cards = merged
        }
        loading = false
    }
}

// MARK: - Série

struct ActionButton: View {
    let icon: String
    let label: String
    var active = false
    let action: () -> Void
    var body: some View {
        Button { Haptics.tap(); action() } label: {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.title3)
                Text(label).font(.caption2)
            }
            .frame(maxWidth: .infinity)
            .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        }
        .buttonStyle(.plain)
    }
}

struct ShowView: View {
    let card: Card
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }
    @ObservedObject private var lib = Library.shared
    @ObservedObject private var dm = DownloadManager.shared
    @State private var eps: [Episode] = []
    @State private var loading = true
    @State private var needsCheck = false
    @State private var similar: [Card] = []
    @State private var showFetch = false
    @State private var descending = false
    @State private var seasonSel: String?
    @AppStorage("child.on") private var childOn = false
    @State private var childAllowed = false

    /// Saisons présentes, dans l'ordre de la liste, avec leur nombre d'épisodes (sélecteur affiché dès qu'il y en a plusieurs)
    private var seasons: [(key: String, label: String, count: Int)] {
        var order: [String] = [], info: [String: (String, Int)] = [:]
        for e in eps {
            guard let s = e.season else { continue }
            if info[s.key] == nil { order.append(s.key); info[s.key] = (s.label, 0) }
            info[s.key]!.1 += 1
        }
        // Saisons numérotées dans l'ordre (0, 1, 2…), puis film, puis OAV ; sagas nommées : ordre de la liste
        func rank(_ i: Int, _ k: String) -> Int {
            let d = k.filter(\.isNumber)
            if (k.hasPrefix("saison-") || k.hasPrefix("s")) && !d.isEmpty && k.dropFirst(k.hasPrefix("saison-") ? 7 : 1).allSatisfy(\.isNumber) { return Int(d) ?? 500 }
            if k.hasPrefix("film") { return 1000 }
            if ["oav", "ova", "oad"].contains(k) { return 1001 }
            return 500 + i
        }
        let sorted = order.enumerated().sorted { (rank($0.offset, $0.element), $0.offset) < (rank($1.offset, $1.element), $1.offset) }.map(\.element)
        return sorted.map { ($0, info[$0]!.0, info[$0]!.1) }
    }
    private var activeSeason: String? {
        let all = seasons
        guard all.count > 1 else { return nil }
        if let s = seasonSel, all.contains(where: { $0.key == s }) { return s }
        return resumeEp?.season?.key ?? all.first?.key
    }
    private var shown: [Episode] {
        let base = activeSeason == nil ? eps : eps.filter { $0.season?.key == activeSeason }
        return descending ? Array(base.reversed()) : base
    }

    private var resumeEp: Episode? {
        if let h = lib.history.first(where: { $0.showHref == card.href && $0.pos > 0 }),
           let e = eps.first(where: { $0.id == h.key }) { return e }
        return eps.first { !lib.isWatched($0.id) } ?? eps.first
    }
    private var started: Bool { eps.contains { lib.isWatched($0.id) || lib.progress($0.id) != nil } }
    private var playLabel: String {
        guard let e = resumeEp else { return "Lecture" }
        return started ? "Reprendre · \(e.title)" : "Lecture"
    }
    private var watchedCount: Int { eps.filter { lib.isWatched($0.id) }.count }

    /// Page sans épisode : le site la lit comme un film (une seule entrée « Film »)
    private var isSingleFilm: Bool { eps.count == 1 && eps[0].title == "Film" && eps[0].href == card.href }

    private var subtitle: String {
        if loading { return "Chargement…" }
        if isSingleFilm { return "Film" }
        if card.isMovie { return eps.count > 1 ? "Film · \(eps.count) parties" : "Film" }
        return "\(eps.count) épisodes · \(watchedCount) vus"
    }

    /// En-tête immersif : affiche floutée en fond, affiche nette, source, titre et progression de la série
    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 300)
                .overlay {
                    PosterImage(card: card) { p in
                        if let i = p.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                    }
                    .blur(radius: 28)
                    .scaleEffect(1.2)
                }
                .clipped()
                .overlay {
                    LinearGradient(colors: [theme.bg.opacity(0.1), theme.bg.opacity(0.7), theme.bg],
                                   startPoint: .top, endPoint: .bottom)
                }
            HStack(alignment: .bottom, spacing: 16) {
                PosterImage(card: card) { p in
                    if let i = p.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
                }
                .frame(width: 118, height: 177)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 14, y: 8)
                VStack(alignment: .leading, spacing: 8) {
                    Text(card.source.label.uppercased())
                        .font(.caption2.weight(.heavy)).tracking(2).foregroundStyle(.secondary)
                    Text(card.title).font(.title2.bold()).lineLimit(3)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                    if !card.isMovie, !isSingleFilm, !eps.isEmpty {
                        ProgressView(value: Double(watchedCount), total: Double(eps.count)).tint(theme.accent)
                    }
                }
            }
            .padding(.horizontal).padding(.bottom, 16)
        }
    }

    /// Liste enregistrée affichée tout de suite ; relue seulement si elle a plus de 6 h (ou si on tire pour actualiser).
    /// Un échec de lecture ne vide jamais une liste déjà connue.
    private func reloadEpisodes(force: Bool = false) async {
        guard let u = URL(string: card.href) else { return }
        let cached = Cache.episodes(card.href)
        if eps.isEmpty && !cached.isEmpty { eps = cached }
        // Nakanime : les épisodes sont lus par l'aperçu visible (plus d'attente silencieuse de 50 s)
        if card.source.playsInBrowser {
            loading = false
            showFetch = eps.isEmpty
            return
        }
        // Série regroupée (saisons) mais liste enregistrée d'avant le regroupement : on la relit
        let staleParts = PartGroups.parts[card.href].map { p in Set(cached.compactMap { $0.part }).count < p.count } ?? false
        if !force, !staleParts, !cached.isEmpty, (Cache.episodesAge(card.href) ?? 99) < 6 {
            loading = false
            return
        }
        loading = eps.isEmpty
        Activity.episodes.begin("Lecture des épisodes", steps: 1)
        let fresh = await Scraper.episodes(for: card)
        Activity.episodes.end()
        if !fresh.isEmpty {
            eps = fresh
            Cache.saveEpisodes(fresh, card.href)
        }
        needsCheck = eps.isEmpty && card.source == .nakanime
            && Nakanime.lastEpisodesLog.contains { $0.contains("anti-robot") }
        loading = false
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(alignment: .leading, spacing: 16) {
                Button {
                    if let e = resumeEp { Task { await Playback.shared.play(e, in: card, queue: eps) } }
                } label: {
                    Label(playLabel, systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(ThemedProminentStyle())
                .disabled(eps.isEmpty)

                HStack {
                    ActionButton(icon: lib.inMyList(card) ? "checkmark" : "plus", label: "Ma liste",
                                 active: lib.inMyList(card)) { lib.toggleMyList(card) }
                    ActionButton(icon: lib.isFavorite(card) ? "heart.fill" : "heart", label: "Favori",
                                 active: lib.isFavorite(card)) { lib.toggleFavorite(card) }
                    ActionButton(icon: "text.badge.plus", label: "Listes") {
                        UIState.shared.listTarget = SavedEntry(series: card)
                    }
                    if !childOn {
                        ActionButton(icon: childAllowed ? "face.smiling.fill" : "face.smiling", label: "Enfants", active: childAllowed) {
                            var a = Parental.allowed
                            if a.contains(card.href) { a.remove(card.href) } else { a.insert(card.href) }
                            Parental.allowed = a
                            childAllowed = a.contains(card.href)
                        }
                    }
                    if let u = URL(string: card.href) {
                        ShareLink(item: u) {
                            VStack(spacing: 4) {
                                Image(systemName: "square.and.arrow.up").font(.title3)
                                Text("Partager").font(.caption2)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(card.isMovie || isSingleFilm ? "Film" : "Épisodes").font(.title3.bold())
                if showFetch && eps.isEmpty {
                    EpisodeFetchPanel(card: card) {
                        eps = Cache.episodes(card.href)
                        showFetch = false
                    }
                } else if loading {
                    VStack(spacing: 8) {
                        ActivityBanner(Activity.episodes)
                        ElapsedLoading(label: "Temps écoulé :", limit: card.source == .nakanime ? 25 : 12)
                    }
                } else if eps.isEmpty {
                    Text("Aucun épisode détecté (Réglages → Diagnostic).").foregroundStyle(.secondary)
                }
                if !loading && eps.isEmpty && !showFetch {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(needsCheck
                             ? "Nakanime demande une vérification anti-robot (Cloudflare). Termine-la une fois dans le navigateur de l'app : les épisodes se chargeront ensuite automatiquement."
                             : "Aucun épisode n'a pu être lu dans la page de cette série.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button {
                            if card.source.playsInBrowser, let u = Nakanime.overlayURL(for: card.href) {
                                Playback.shared.site = SiteSession(url: u, title: card.title, cacheKey: card.href)
                            } else if let u = URL(string: card.href) { Playback.shared.fallback = WebPage(url: u) }
                        } label: {
                            Label(needsCheck ? "Faire la vérification" : "Ouvrir la page du site", systemImage: needsCheck ? "checkmark.shield" : "safari")
                        }
                        .buttonStyle(ThemedProminentStyle())
                    }
                }
                if seasons.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(seasons.enumerated()), id: \.offset) { _, s in
                                let on = s.key == activeSeason
                                Button { seasonSel = s.key } label: {
                                    Text("\(s.label) · \(s.count)").font(.footnote.weight(.semibold))
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(on ? theme.accent : Color.white.opacity(0.1), in: Capsule())
                                        .foregroundStyle(on ? theme.onAccent : Color.primary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                LazyVStack(spacing: 8) {
                    ForEach(shown) { ep in
                        EpisodeRow(ep: ep, card: card, queue: eps, isNext: started && ep.id == resumeEp?.id)
                    }
                }
                if !similar.isEmpty {
                    Text("Séries similaires").font(.headline).padding(.top, 12)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 10) {
                            ForEach(similar) { c in
                                NavigationLink(value: c) { PosterCard(card: c).frame(width: 110).contentShape(Rectangle()) }
                                    .buttonStyle(.plain)
                            }
                        }
                    }
                }
                }
                .padding()
            }
        }
        .themed()
        .navigationTitle(card.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    MI(t: descending ? "Du premier au dernier" : "Du dernier au premier", i: "arrow.up.arrow.down") { descending.toggle() }
                    MI(t: "Tout marquer comme vu", i: "checkmark.circle") { lib.markAllWatched(eps.map { $0.id }) }
                    if card.source.supportsDownload {
                        MI(t: "Tout télécharger", i: "arrow.down.circle") {
                            let list = eps
                            Task { for e in list { await dm.enqueue(e, show: card) } }
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .refreshable { await reloadEpisodes(force: true) }
        .task { childAllowed = Parental.allowed.contains(card.href); similar = Suggestions.resolved(card.href); await reloadEpisodes(); similar = Suggestions.resolved(card.href) }
        .onReceive(Playback.shared.$site) { s in
            // le navigateur du site vient d'être fermé : on relit les épisodes (la vérification a pu être passée)
            if s == nil && card.source.playsInBrowser {
                let c = Cache.episodes(card.href)
                if !c.isEmpty { eps = c; showFetch = false }
            }
        }
    }
}

struct EpisodeRow: View {
    let ep: Episode
    let card: Card
    let queue: [Episode]
    var isNext: Bool = false
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }
    @ObservedObject private var lib = Library.shared
    private var entry: SavedEntry { SavedEntry(episode: ep, in: card) }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().fill(isNext ? theme.accent : Color.white.opacity(0.1))
                if lib.isWatched(ep.id) {
                    Image(systemName: "checkmark").font(.caption.bold())
                        .foregroundStyle(isNext ? theme.onAccent : Color.green)
                } else if let n = ep.number {
                    Text("\(n)").font(.caption.weight(.bold))
                        .foregroundStyle(isNext ? theme.onAccent : Color.primary)
                } else {
                    Image(systemName: "play.fill").font(.caption2)
                        .foregroundStyle(isNext ? theme.onAccent : Color.primary)
                }
            }
            .frame(width: 34, height: 34)
            Button {
                Task { await Playback.shared.play(ep, in: card, queue: queue) }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(ep.plainTitle).lineLimit(2).multilineTextAlignment(.leading)
                        if isNext {
                            Text("À suivre").font(.caption2.weight(.bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(theme.accent, in: Capsule())
                                .foregroundStyle(theme.onAccent)
                        }
                    }
                    if let h = lib.progress(ep.id), h.pos > 0 {
                        ProgressView(value: min(h.pos / max(h.dur, 1), 1))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if lib.isLiked(ep.id) { Image(systemName: "hand.thumbsup.fill").font(.caption).foregroundStyle(.tint) }
            if lib.isLater(ep.id) { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(.tint) }
            if card.source.supportsDownload { DLButton(ep: ep, card: card) }

            Menu {
                MI(t: lib.isLiked(ep.id) ? "Retirer des J'aime" : "J'aime",
                   i: lib.isLiked(ep.id) ? "hand.thumbsup.fill" : "hand.thumbsup") { lib.toggleLike(entry) }
                MI(t: lib.isLater(ep.id) ? "Retirer de Plus tard" : "Regarder plus tard",
                   i: lib.isLater(ep.id) ? "bookmark.fill" : "bookmark") { lib.toggleLater(entry) }
                MI(t: lib.isWatched(ep.id) ? "Marquer comme non vu" : "Marquer comme vu",
                   i: "checkmark.circle") { lib.toggleWatched(ep.id) }
                MI(t: "Ajouter à une liste…", i: "text.badge.plus") { UIState.shared.listTarget = entry }
                Divider()
                if card.source.playsInBrowser {
                    MI(t: "Ouvrir la page de l'épisode", i: "safari") {
                        Task { await Playback.shared.play(ep, in: card, queue: queue) }
                    }
                } else {
                    MI(t: "Lire dans le lecteur intégré", i: "play.rectangle") {
                        Task { await Playback.shared.play(ep, in: card, queue: queue, using: .builtin) }
                    }
                    MI(t: "Lire dans VLC", i: "arrow.up.forward.app") {
                        Task { await Playback.shared.play(ep, in: card, using: .vlc) }
                    }
                    MI(t: "Lire dans Outplayer", i: "arrow.up.forward.app") {
                        Task { await Playback.shared.play(ep, in: card, using: .outplayer) }
                    }
                }
                if let u = URL(string: ep.href) {
                    ShareLink(item: u) { Label("Partager", systemImage: "square.and.arrow.up") }
                }
            } label: {
                Image(systemName: "ellipsis").frame(width: 32, height: 32).contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: theme.radius, style: .continuous))
    }
}

struct DLButton: View {
    let ep: Episode
    let card: Card
    @ObservedObject private var dm = DownloadManager.shared

    var body: some View {
        let r = dm.record(ep.id)
        Button {
            Haptics.tap()
            if r == nil || r?.state == .failed { Task { await dm.enqueue(ep, show: card) } }
            else if r?.state == .downloading || r?.state == .resolving { dm.delete(ep.id) }
        } label: {
            switch r?.state {
            case .resolving: ProgressView()
            case .downloading:
                ZStack {
                    ProgressView(value: r?.progress ?? 0).progressViewStyle(.circular)
                    Text("\(Int((r?.progress ?? 0) * 100))").font(.system(size: 9, weight: .bold).monospacedDigit())
                }
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            default: Image(systemName: "arrow.down.circle").font(.title3)
            }
        }
        .buttonStyle(.plain)
        .frame(width: 34, height: 34)
    }
}

// MARK: - Ajouter à une liste

struct AddToListSheet: View {
    let entry: SavedEntry
    @ObservedObject private var lib = Library.shared
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { creating = true } label: { Label("Nouvelle liste", systemImage: "plus.circle.fill") }
                }
                if entry.isEpisode {
                    Section {
                        Button { lib.toggleLater(entry) } label: {
                            HStack {
                                Label("Regarder plus tard", systemImage: lib.isLater(entry.key) ? "bookmark.fill" : "bookmark")
                                Spacer()
                                if lib.isLater(entry.key) { Image(systemName: "checkmark") }
                            }
                        }
                    }
                }
                Section("Mes listes") {
                    if lib.lists.isEmpty { Text("Aucune liste pour l'instant.").foregroundStyle(.secondary) }
                    ForEach(lib.lists) { l in
                        Button { lib.toggle(entry, in: l.id) } label: {
                            HStack {
                                Text(l.name)
                                Spacer()
                                Image(systemName: lib.contains(entry, in: l.id) ? "checkmark.circle.fill" : "plus.circle")
                            }
                        }
                    }
                }
            }
            .themed()
            .navigationTitle("Ajouter à…")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("OK") { dismiss() } }
            }
            .alert("Nouvelle liste", isPresented: $creating) {
                TextField("Nom de la liste", text: $newName)
                Button("Créer") {
                    if let id = lib.createList(newName) { lib.toggle(entry, in: id) }
                    newName = ""
                }
                Button("Annuler", role: .cancel) { newName = "" }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Ma liste (onglet)

enum LibTab: String, CaseIterable, Identifiable {
    case myList = "Ma liste", favorites = "Favoris", later = "Plus tard", liked = "J'aime", lists = "Listes"
    var id: String { rawValue }
}

struct EntryRow: View {
    let entry: SavedEntry
    var body: some View {
        let label = HStack(spacing: 12) {
            AsyncImage(url: URL(string: entry.poster ?? "")) { p in
                if let i = p.image { i.resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
            }
            .frame(width: 80, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                if entry.isEpisode { Text(entry.show).font(.caption).foregroundStyle(.secondary) }
                Text(entry.title).lineLimit(2).multilineTextAlignment(.leading)
            }
            Spacer()
            if entry.isEpisode { Image(systemName: "play.fill").font(.caption).foregroundStyle(.secondary) }
        }
        if entry.isEpisode {
            Button { Task { await Playback.shared.play(entry.episode, in: entry.card) } } label: { label }
                .buttonStyle(.plain)
        } else {
            NavigationLink(value: entry.card) { label }
        }
    }
}

struct EntryList: View {
    let entries: [SavedEntry]
    let emptyText: String
    let remove: (SavedEntry) -> Void
    var body: some View {
        if entries.isEmpty {
            VStack { Spacer(); Text(emptyText).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40); Spacer() }
                .frame(maxWidth: .infinity)
        } else {
            List {
                ForEach(entries) { e in
                    EntryRow(entry: e)
                        .swipeActions { Button("Retirer", role: .destructive) { remove(e) } }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}

struct LibraryView: View {
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    @ObservedObject private var lib = Library.shared
    @State private var tab: LibTab = .myList
    @State private var creating = false
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LibTab.allCases) { t in
                            Button { withAnimation { tab = t } } label: {
                                Text(t.rawValue).font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(tab == t ? AnyShapeStyle((AppTheme(rawValue: themeRaw) ?? .netflix).accent) : AnyShapeStyle(Color.white.opacity(0.12)), in: Capsule())
                                    .foregroundStyle(tab == t ? (AppTheme(rawValue: themeRaw) ?? .netflix).onAccent : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal).padding(.vertical, 8)
                }
                content
            }
            .themed()
            .navigationTitle("Ma liste")
            .toolbar {
                if tab == .lists {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { creating = true } label: { Image(systemName: "plus") }
                    }
                }
            }
            .alert("Nouvelle liste", isPresented: $creating) {
                TextField("Nom de la liste", text: $newName)
                Button("Créer") { lib.createList(newName); newName = "" }
                Button("Annuler", role: .cancel) { newName = "" }
            }
            .navigationDestination(for: Card.self) { ShowView(card: $0) }
            .navigationDestination(for: String.self) { ListDetailView(listID: $0) }
        }
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .myList:
            cardsOrEmpty(lib.myList, "Touche + sur une affiche pour l'ajouter à Ma liste.")
        case .favorites:
            cardsOrEmpty(lib.favorites, "Touche ♡ sur une série pour la mettre en favori.")
        case .later:
            EntryList(entries: lib.later, emptyText: "Rien à regarder plus tard.\nMenu ⋯ d'un épisode → Regarder plus tard.") { lib.toggleLater($0) }
        case .liked:
            EntryList(entries: lib.liked, emptyText: "Aucun épisode aimé.\nMenu ⋯ d'un épisode → J'aime.") { lib.toggleLike($0) }
        case .lists:
            if lib.lists.isEmpty {
                VStack { Spacer(); Text("Crée ta première liste avec +").foregroundStyle(.secondary); Spacer() }
                    .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(lib.lists) { l in
                        NavigationLink(value: l.id) {
                            HStack(spacing: 12) {
                                Image(systemName: "list.bullet.rectangle").font(.title3).foregroundStyle(.tint)
                                VStack(alignment: .leading) {
                                    Text(l.name)
                                    Text("\(l.items.count) éléments").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .swipeActions { Button("Supprimer", role: .destructive) { lib.deleteList(l.id) } }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    @ViewBuilder private func cardsOrEmpty(_ cards: [Card], _ empty: String) -> some View {
        if cards.isEmpty {
            VStack { Spacer(); Text(empty).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(40); Spacer() }
                .frame(maxWidth: .infinity)
        } else {
            ScrollView { CardGrid(cards: cards).padding(.top, 8) }
        }
    }
}

struct ListDetailView: View {
    let listID: String
    @ObservedObject private var lib = Library.shared
    var body: some View {
        let list = lib.lists.first { $0.id == listID }
        EntryList(entries: list?.items ?? [], emptyText: "Liste vide.\nAjoute des séries ou des épisodes avec « Ajouter à une liste… ».") {
            lib.remove($0.key, from: listID)
        }
        .themed()
        .navigationTitle(list?.name ?? "Liste")
    }
}

// MARK: - Hors-ligne

struct DownloadsView: View {
    @ObservedObject private var dm = DownloadManager.shared
    @State private var chooser: DLRecord?
    @State private var shareURL: URL?
    var body: some View {
        NavigationStack {
            List {
                if dm.records.isEmpty {
                    Text("Aucun épisode téléchargé.").foregroundStyle(.secondary).listRowBackground(Color.clear)
                }
                ForEach(dm.records) { r in
                    Button {
                        if r.state == .done {
                            guard let rel = r.relPath else { return }
                            if rel.hasSuffix(".ts") {
                                // lecteur intégré d'abord ; s'il ne sait pas lire ce .ts, on propose une autre app
                                Task {
                                    let ok = (try? await AVURLAsset(url: Paths.absolute(rel)).load(.isPlayable)) ?? false
                                    if ok { Playback.shared.playLocal(r) } else { chooser = r }
                                }
                            } else {
                                Playback.shared.playLocal(r)
                            }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.show).font(.caption).foregroundStyle(.secondary)
                            Text(r.title).lineLimit(2).multilineTextAlignment(.leading)
                            switch r.state {
                            case .resolving: Text("Étape 1/2 · recherche du lien vidéo…").font(.caption).foregroundStyle(.secondary)
                            case .downloading:
                                HStack(spacing: 8) {
                                    ProgressView(value: r.progress)
                                    Text("\(Int(r.progress * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            case .failed: Text(r.message ?? "Échec").font(.caption).foregroundStyle(.red)
                            case .done:
                                Label("Disponible hors-ligne",
                                      systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                                if let m = r.message {
                                    Text(m).font(.caption2).foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .listRowBackground(Color.white.opacity(0.06))
                    .swipeActions { Button("Supprimer", role: .destructive) { dm.delete(r.id) } }
                }
            }
            .listStyle(.plain)
            .themed()
            .navigationTitle("Hors-ligne")
            .confirmationDialog("Le lecteur intégré ne lit pas ce fichier", isPresented: Binding(get: { chooser != nil }, set: { if !$0 { chooser = nil } }), titleVisibility: .visible) {
                Button("Ouvrir avec VLC, Outplayer…") {
                    if let rel = chooser?.relPath { shareURL = Paths.absolute(rel) }
                    chooser = nil
                }
                Button("Annuler", role: .cancel) { chooser = nil }
            } message: {
                Text("Choisis une application (VLC, Outplayer…) : le fichier lui est transmis directement.")
            }
            .sheet(item: Binding(get: { shareURL.map { ShareItem(url: $0) } }, set: { if $0 == nil { shareURL = nil } })) { item in
                ActivityView(items: [item.url]).ignoresSafeArea()
            }
        }
    }
}

// MARK: - Réglages / diagnostic

struct SettingsView: View {
    @AppStorage("player") private var playerRaw = PlayerPref.builtin.rawValue
    @AppStorage("baseURL") private var baseURL = "https://carateen.tv/"
    @AppStorage("baseURL.cartoony") private var baseURLCartoony = "https://cartoony.net/"
    @AppStorage("baseURL.arabictoons") private var baseURLArabic = "https://arabic-toons.com/"
    @AppStorage("baseURL.nakanime") private var baseURLNakanime = "https://nakanime.tv/"
    @AppStorage("baseURL.anisama") private var baseURLAnisama = "https://anisama.fr/catalogue/"
    @AppStorage("baseURL.franime") private var baseURLFranime = "https://franime.fr/"
    @AppStorage("franime.host") private var franimeHost = "auto"
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    @AppStorage("autonext") private var autoNext = true
    @AppStorage("splash") private var splash = true
    @AppStorage("nextLead") private var nextLead = 20
    @AppStorage("introLen") private var introLen = 85
    @AppStorage("anisama.lang") private var anisamaLang = "vf"
    @AppStorage("dlfile") private var dlFile = false
    @AppStorage("dlsize") private var dlSize = "orig"
    @AppStorage("dlformat") private var dlFormat = "ts"
    @AppStorage("dlquality") private var dlQuality = "medium"
    @State private var testURL = ""
    @State private var report = ""
    @State private var busy = false
    @AppStorage("child.on") private var childOn = false
    @State private var parentUnlocked = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(role: .destructive) { AppExit.quit() } label: {
                        Label(AppExit.inLiveContainer ? "Quitter Carateen (retour à LiveContainer)" : "Quitter Carateen",
                              systemImage: "rectangle.portrait.and.arrow.right")
                    }
                } footer: {
                    if AppExit.inLiveContainer { Text("Ferme Carateen et rouvre la liste des applis de LiveContainer.") }
                }
                Section("Thème") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(AppTheme.allCases) { t in
                                Button { themeRaw = t.rawValue } label: {
                                    VStack(spacing: 6) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 12).fill(t.bg)
                                            VStack(spacing: 4) {
                                                Circle().fill(t.accent).frame(width: 14, height: 14)
                                                Image(systemName: t.icon).font(.caption).foregroundStyle(t.accent)
                                            }
                                        }
                                        .frame(width: 78, height: 58)
                                        .overlay(RoundedRectangle(cornerRadius: 12)
                                            .stroke(themeRaw == t.rawValue ? t.accent : Color.gray.opacity(0.4),
                                                    lineWidth: themeRaw == t.rawValue ? 3 : 1))
                                        Text(t.label).font(.caption2)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    Text("Disposition : \((AppTheme(rawValue: themeRaw) ?? .netflix).layoutLabel). Le thème change l'Accueil (grande affiche, rangées, grille ou liste), pas seulement les couleurs.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Lecture") {
                    Picker("Lecteur par défaut", selection: $playerRaw) {
                        ForEach(PlayerPref.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    Toggle("Animation au démarrage", isOn: $splash)
                    Toggle("Épisode suivant automatique", isOn: $autoNext)
                        .tint((AppTheme(rawValue: themeRaw) ?? .netflix).controlTint)
                    Picker("Carte « Épisode suivant »", selection: $nextLead) {
                        Text("Désactivée").tag(0)
                        Text("10 s avant la fin").tag(10)
                        Text("20 s avant la fin").tag(20)
                        Text("30 s avant la fin").tag(30)
                    }
                    Picker("Passer le générique", selection: $introLen) {
                        Text("Désactivé").tag(0)
                        Text("Jusqu'à 30 s").tag(30)
                        Text("Jusqu'à 60 s").tag(60)
                        Text("Jusqu'à 85 s").tag(85)
                        Text("Jusqu'à 120 s").tag(120)
                    }
                    Text("Le bouton n'apparaît que pendant ce début d'épisode et saute jusqu'à cet instant, pas au-delà.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Picker("Langue Anisama", selection: $anisamaLang) {
                        Text("Français (VF)").tag("vf")
                        Text("VOSTFR").tag("vostfr")
                        Text("Tout afficher").tag("all")
                    }
                    Text("Catalogue : masque les séries qui n'existent que dans l'autre langue (« Tout afficher » ne masque rien). Épisodes : la langue choisie est prise en priorité, l'autre sert de secours (en « Tout afficher », le VF passe d'abord). La langue est lue sur la fiche de chaque série au fil du défilement ; celles pas encore vérifiées restent visibles.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("VLC et Outplayer reçoivent le lien direct de la vidéo. Le lecteur intégré envoie en plus le Referer du site et enchaîne les épisodes.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Téléchargements") {
                    Toggle("Fichiers pour USB / PC / TV", isOn: $dlFile)
                        .tint((AppTheme(rawValue: themeRaw) ?? .netflix).controlTint)
                    Picker("Qualité des téléchargements", selection: $dlQuality) {
                        Text("Moyenne (jusqu'à 720p)").tag("medium")
                        Text("Économique (jusqu'à 480p)").tag("low")
                        Text("Maximale (fichiers très gros)").tag("high")
                    }
                    Text("Choisit une version plus légère du flux quand le site en propose plusieurs (Anisama, etc.) : jusqu'à 3 à 4 fois moins de place. Sans effet sur les .mp4 directs d'une seule qualité, comme sur certaines sources arabes : pour ceux-là, utilise « Taille des .mp4 » ci-dessous.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Picker("Format des fichiers", selection: $dlFormat) {
                        Text("TS (stable)").tag("ts")
                        Text("MP4 (expérimental)").tag("mp4")
                    }
                    Text("TS : le flux est enregistré tel quel, sans conversion (qualité d'origine, lisible avec VLC). MP4 : conversion en fin de téléchargement, encore expérimentale (peut saccader). S'applique aux nouveaux téléchargements.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Picker("Taille des .mp4", selection: $dlSize) {
                        Text("Originale").tag("orig")
                        Text("Réduite (720p)").tag("720")
                        Text("Très réduite (540p)").tag("540")
                    }
                    Text("Ne concerne que les fichiers .mp4 (directs ou convertis) : réencodage à une résolution plus basse, qui peut dégrader l'image. Originale = aucun réencodage.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("Activé : les épisodes sont enregistrés en un seul fichier, dans Fichiers → Carateen → Downloads, lisibles sur PC, TV ou clé USB (VLC). Garde l'app ouverte pendant le téléchargement. Si le lecteur intégré ne sait pas lire un .ts, l'app te propose de l'ouvrir dans VLC ou une autre app. Désactivé : téléchargement dans l'app, lisible dans Hors-ligne uniquement.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                ParentalSection()
                StatsSection()
                BackupSection()
                Section("Sources") {
                    TextField("Catalogue Carateen", text: $baseURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Catalogue Cartoony", text: $baseURLCartoony)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Catalogue Arabic Toons", text: $baseURLArabic)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Catalogue Nakanime (plusieurs adresses possibles)", text: $baseURLNakanime)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Catalogue Anisama", text: $baseURLAnisama)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Catalogue Franime", text: $baseURLFranime)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Picker("Hébergeur Franime", selection: $franimeHost) {
                        Text("Automatique").tag("auto")
                        ForEach(Franime.hosts, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                }
                Section("Diagnostic") {
                    TextField("URL d'une page (série ou épisode)", text: $testURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Tester le catalogue Carateen") { run { await testCatalog(.carateen) } }
                    Button("Tester le catalogue Cartoony") { run { await testCatalog(.cartoony) } }
                    Button("Tester le catalogue Arabic Toons") { run { await testCatalog(.arabicToons) } }
                    Button("Tester le catalogue Nakanime") { run { await testCatalog(.nakanime) } }
                    Button("Tester le catalogue Anisama") { run { await testCatalog(.anisama) } }
                    Button("Tester le catalogue Franime") { run { await testCatalog(.franime) } }
                    Button("Relever franime.fr (diagnostic)") { run { await FranimeProbe.run() } }
                    Button("Vérifier les sources (routage, motifs, scripts)") { run { SourceSelfTest.run() } }
                    Button("Vider le cache du catalogue") {
                        for src in Source.allCases { UserDefaults.standard.removeObject(forKey: src.cacheKey) }
                        report = "Cache du catalogue vidé. Revenez sur Accueil ou lancez un test de catalogue."
                    }
                    Button("Tester la liste d'épisodes") {
                        run {
                            guard let u = URL(string: testURL) else { return "URL invalide" }
                            let e = await Scraper.episodes(from: u)
                            var out = "\(e.count) épisodes\n" + e.prefix(5).map { "• \($0.title)\n  \($0.href)" }.joined(separator: "\n")
                            if e.isEmpty {
                                if Source.of(u.absoluteString) == .nakanime { out += "\n\nRoutes essayées :\n" + Nakanime.lastEpisodesLog.joined(separator: "\n") }
                                out += "\n\nDiagnostic de la page :\n" + (await Scraper.linkDump(u))
                            }
                            return out
                        }
                    }
                    Button("Tester le lien vidéo") {
                        run {
                            guard let u = URL(string: testURL) else { return "URL invalide" }
                            let s = await Scraper.stream(for: u)
                            let found = s.map { "Lien : \($0.url.absoluteString)\nReferer : \($0.referer ?? "-")" } ?? "Aucun lien trouvé"
                            return found + "\n\nTests de lecture :\n" + Scraper.lastProbeLog.joined(separator: "\n")
                                + "\n\nCandidats :\n" + Scraper.lastCandidates.joined(separator: "\n")
                                + "\n\nCadres (iframes) :\n" + Scraper.lastFrames.joined(separator: "\n")
                        }
                    }
                    Button("Copier le code source de l'accueil Nakanime") {
                        run {
                            guard let u = Source.nakanime.catalogURLs.first else { return "URL invalide" }
                            let h = await Scraper.html(of: u)
                            UIPasteboard.general.string = h
                            return "Code source copié (\(h.count) caractères)."
                        }
                    }
                    Button("Copier le code source de l'accueil Cartoony") {
                        run {
                            guard let u = URL(string: Source.cartoony.baseURL) else { return "URL invalide" }
                            let h = await Scraper.html(of: u)
                            UIPasteboard.general.string = h
                            return "Code source copié (\(h.count) caractères)."
                        }
                    }
                    Button("Copier le code source de la page") {
                        run {
                            guard let u = URL(string: testURL.isEmpty ? baseURL : testURL) else { return "URL invalide" }
                            let h = await Scraper.html(of: u)
                            UIPasteboard.general.string = h
                            return "Code source copié (\(h.count) caractères)."
                        }
                    }
                    if busy { HStack { ProgressView(); Text("En cours…").foregroundStyle(.secondary) } }
                    if !report.isEmpty { Text(report).font(.caption.monospaced()).textSelection(.enabled) }
                }
            }
            .themed()
            .navigationTitle("Réglages")
            .overlay { if childOn && !parentUnlocked { ChildLockView { parentUnlocked = true } } }
            .onDisappear { parentUnlocked = false }
        }
    }

    private func testCatalog(_ s: Source) async -> String {
        guard !s.catalogURLs.isEmpty else { return "URL invalide" }
        let c = await Scraper.catalog(for: s)
        if !c.isEmpty { Cache.save(Cache.reconcile(old: Cache.cards(s), new: c), s) }
        let films = c.filter { $0.isMovie }.count
        return "\(s.label) : \(c.count) programmes (\(c.count - films) séries, \(films) films)\n"
            + c.prefix(8).map { "• \($0.title) [\($0.isMovie ? "film" : "série")]\n  \($0.href)" }.joined(separator: "\n")
            + (s == .nakanime ? "\n\nJournal :\n" + Nakanime.lastLog.joined(separator: "\n") : "")
            + (s == .franime ? "\n\nJournal :\n" + Franime.lastLog.joined(separator: "\n") : "")
    }

    private func run(_ work: @escaping () async -> String) {
        busy = true
        report = ""
        Task {
            report = await work()
            busy = false
        }
    }
}


struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

/// Feuille « Ouvrir avec… » d'iOS (VLC, Outplayer, Fichiers…)
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
