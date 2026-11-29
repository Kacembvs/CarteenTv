import Foundation

struct HistoryItem: Codable, Identifiable {
    var key: String
    var title: String
    var show: String
    var showHref: String
    var poster: String?
    var pos: Double
    var dur: Double
    var date: Date
    var id: String { key }
}

/// Un élément sauvegardé : épisode ou série
struct SavedEntry: Codable, Identifiable, Hashable {
    var key: String          // href (épisode ou série)
    var title: String
    var show: String
    var showHref: String
    var poster: String?
    var isEpisode: Bool
    var id: String { key }

    var card: Card { Card(title: isEpisode ? show : title, href: showHref, poster: poster) }
    var episode: Episode { Episode(title: title, href: key) }

    init(episode e: Episode, in show: Card) {
        key = e.href; title = e.title; self.show = show.title
        showHref = show.href; poster = show.poster; isEpisode = true
    }
    init(series c: Card) {
        key = c.href; title = c.title; show = c.title
        showHref = c.href; poster = c.poster; isEpisode = false
    }
}

struct UserList: Codable, Identifiable {
    var id: String
    var name: String
    var items: [SavedEntry]
}

final class Library: ObservableObject {
    static let shared = Library()

    @Published var favorites: [Card] = [] { didSet { save("lib.fav", favorites) } }
    @Published var myList: [Card] = [] { didSet { save("lib.mylist", myList) } }
    @Published var later: [SavedEntry] = [] { didSet { save("lib.later", later) } }
    @Published var liked: [SavedEntry] = [] { didSet { save("lib.liked", liked) } }
    @Published var lists: [UserList] = [] { didSet { save("lib.lists", lists) } }
    @Published var history: [HistoryItem] = [] { didSet { save("lib.hist", history) } }
    @Published var watched: Set<String> = [] {
        didSet { UserDefaults.standard.set(Array(watched), forKey: "lib.watched") }
    }

    init() {
        favorites = load("lib.fav")
        myList = load("lib.mylist")
        later = load("lib.later")
        liked = load("lib.liked")
        lists = load("lib.lists")
        history = load("lib.hist")
        watched = Set(UserDefaults.standard.stringArray(forKey: "lib.watched") ?? [])
    }

    private func load<T: Decodable>(_ k: String) -> [T] {
        guard let d = UserDefaults.standard.data(forKey: k) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: d)) ?? []
    }
    private func save<T: Encodable>(_ k: String, _ v: [T]) {
        if let d = try? JSONEncoder().encode(v) { UserDefaults.standard.set(d, forKey: k) }
    }

    // Favoris (séries)
    func isFavorite(_ c: Card) -> Bool { favorites.contains { $0.href == c.href } }
    func toggleFavorite(_ c: Card) {
        if let i = favorites.firstIndex(where: { $0.href == c.href }) { favorites.remove(at: i) } else { favorites.insert(c, at: 0) }
    }

    // Ma liste (séries) : le bouton + / ✓
    func inMyList(_ c: Card) -> Bool { myList.contains { $0.href == c.href } }
    func toggleMyList(_ c: Card) {
        if let i = myList.firstIndex(where: { $0.href == c.href }) { myList.remove(at: i) } else { myList.insert(c, at: 0) }
    }

    // À regarder plus tard (épisodes)
    func isLater(_ k: String) -> Bool { later.contains { $0.key == k } }
    func toggleLater(_ e: SavedEntry) {
        if let i = later.firstIndex(where: { $0.key == e.key }) { later.remove(at: i) } else { later.insert(e, at: 0) }
    }

    // J'aime (épisodes)
    func isLiked(_ k: String) -> Bool { liked.contains { $0.key == k } }
    func toggleLike(_ e: SavedEntry) {
        if let i = liked.firstIndex(where: { $0.key == e.key }) { liked.remove(at: i) } else { liked.insert(e, at: 0) }
    }

    // Vu / non vu
    func isWatched(_ k: String) -> Bool { watched.contains(k) }
    func toggleWatched(_ k: String) { if watched.contains(k) { watched.remove(k) } else { watched.insert(k) } }
    func markWatched(_ k: String) { watched.insert(k) }
    func markAllWatched(_ keys: [String]) { watched.formUnion(keys) }

    // Listes personnalisées
    @discardableResult
    func createList(_ name: String) -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let l = UserList(id: UUID().uuidString, name: n, items: [])
        lists.append(l)
        return l.id
    }
    func deleteList(_ id: String) { lists.removeAll { $0.id == id } }
    func contains(_ e: SavedEntry, in id: String) -> Bool {
        lists.first { $0.id == id }?.items.contains { $0.key == e.key } ?? false
    }
    func toggle(_ e: SavedEntry, in id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        if let j = lists[i].items.firstIndex(where: { $0.key == e.key }) { lists[i].items.remove(at: j) } else { lists[i].items.insert(e, at: 0) }
    }
    func remove(_ key: String, from id: String) {
        guard let i = lists.firstIndex(where: { $0.id == id }) else { return }
        lists[i].items.removeAll { $0.key == key }
    }

    // Progression
    func progress(_ key: String) -> HistoryItem? { history.first { $0.key == key } }

    // Statistiques de visionnage
    @Published var watchSeconds: Double = UserDefaults.standard.double(forKey: "stats.seconds") {
        didSet { UserDefaults.standard.set(watchSeconds, forKey: "stats.seconds") }
    }
    func addWatchTime(_ s: Double) { if s > 1 && s < 4 * 3600 { watchSeconds += s } }

    /// Épisode ouvert dans le lecteur du site (pas de position lisible) : sert à « Reprendre » sur la fiche
    func noteWebEpisode(key: String, title: String, show: String, showHref: String, poster: String?) {
        let h = HistoryItem(key: key, title: title, show: show, showHref: showHref,
                            poster: poster, pos: 1, dur: 1, date: Date())
        history.removeAll { $0.key == key }
        history.insert(h, at: 0)
        if history.count > 40 { history.removeLast(history.count - 40) }
    }

    func update(_ item: PlayItem, pos: Double, dur: Double) {
        guard dur > 0, pos > 1 else { return }
        let finished = dur - pos < 30
        if finished || pos / dur > 0.92 { markWatched(item.key) }
        let h = HistoryItem(key: item.key, title: item.title, show: item.show, showHref: item.showHref,
                            poster: item.poster, pos: finished ? 0 : pos, dur: dur, date: Date())
        history.removeAll { $0.key == item.key }
        history.insert(h, at: 0)
        if history.count > 40 { history.removeLast(history.count - 40) }
    }
}
