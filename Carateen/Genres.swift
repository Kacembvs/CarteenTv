import Foundation
import SwiftUI

/// Genres des séries (action, aventure…) : cherchés par titre dans la base AniList, en tâche de fond, puis gardés sur le téléphone.
/// Les sites eux-mêmes ne les donnent pas de façon fiable. Les titres arabes ne sont pas cherchés (absents de la base).
@MainActor
final class GenreStore: ObservableObject {
    static let shared = GenreStore()

    /// href de la série → genres en français ([] = cherché, rien trouvé)
    @Published private(set) var map: [String: [String]] = [:]
    @Published private(set) var scanned = 0
    @Published private(set) var toScan = 0
    @Published private(set) var lastError: String?
    private var running = false
    private var file: URL { Paths.absolute("Library/Caches/genres.json") }

    init() {
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: [String]].self, from: d) { map = m }
    }

    nonisolated static let french: [String: String] = [
        "Action": "Action", "Adventure": "Aventure", "Comedy": "Comédie", "Drama": "Drame", "Fantasy": "Fantastique",
        "Horror": "Horreur", "Mahou Shoujo": "Magical girl", "Mecha": "Mecha", "Music": "Musique", "Mystery": "Mystère",
        "Psychological": "Psychologique", "Romance": "Romance", "Sci-Fi": "Science-fiction", "Slice of Life": "Tranche de vie",
        "Sports": "Sport", "Supernatural": "Surnaturel", "Thriller": "Thriller"
    ]

    nonisolated static func frenchGenres(_ en: [String]) -> [String] { en.compactMap { french[$0] } }

    /// Titre débarrassé de ce qui gêne la recherche : parenthèses, VF/VOSTFR, « Saison N »
    nonisolated static func searchTitle(_ t: String) -> String {
        var s = t.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)\\b(vostfr|vf)\\b", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)\\bsaison\\s*\\d+\\b", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespaces)
    }

    nonisolated static func hasArabic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0600...0x06FF).contains($0.value) }
    }

    /// Genres présents dans le catalogue, du plus fréquent au plus rare
    var available: [String] {
        var count: [String: Int] = [:]
        for g in map.values.flatMap({ $0 }) { count[g, default: 0] += 1 }
        return count.filter { $0.value >= 3 }.sorted { $0.value > $1.value }.map { $0.key }
    }

    /// Genres fournis directement par un site (Franime) : pas besoin de les chercher sur AniList
    func merge(_ m: [String: [String]]) {
        guard !m.isEmpty else { return }
        for (k, v) in m { map[k] = v }
        save()
    }

    func has(_ card: Card, genre: String) -> Bool { map[card.href]?.contains(genre) ?? false }

    private func save() {
        if let d = try? JSONEncoder().encode(map) { try? d.write(to: file, options: .atomic) }
    }

    /// Lance l'analyse en tâche de fond (une seule à la fois, elle survit aux changements d'écran)
    func start(_ cards: [Card]) {
        guard !running else { return }
        lastError = nil
        Task { await resolve(cards) }
    }

    /// Parcourt les séries pas encore vues, 25 titres par requête
    private func resolve(_ cards: [Card]) async {
        guard !running else { return }
        running = true
        defer { running = false }
        var seen = Set<String>()
        let todo = cards.filter { map[$0.href] == nil && seen.insert($0.href).inserted }
        let searchable = todo.filter { !Self.hasArabic($0.title) && !Self.searchTitle($0.title).isEmpty }
        for c in todo where Self.hasArabic(c.title) { map[c.href] = [] }
        toScan = searchable.count
        scanned = 0
        var i = 0
        var batches = 0
        while i < searchable.count {
            if Task.isCancelled { break }
            let batch = Array(searchable[i ..< min(i + 25, searchable.count)])
            let result: [[String]]
            do { result = try await Self.query(batch.map { Self.searchTitle($0.title) }) }
            catch { lastError = error.localizedDescription; break }
            for (k, c) in batch.enumerated() { map[c.href] = Self.frenchGenres(result[k]) }
            i += batch.count
            scanned = i
            batches += 1
            if batches % 5 == 0 { save() }
            try? await Task.sleep(nanoseconds: 700_000_000)
        }
        save()
        toScan = 0
    }

    struct GenreError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Une requête AniList regroupant plusieurs titres. Échec (réseau, limite de débit) : erreur lisible, on réessaiera.
    nonisolated private static func query(_ titles: [String]) async throws -> [[String]] {
        let n = titles.count
        let decl = (0..<n).map { "$t\($0):String" }.joined(separator: ",")
        let body = (0..<n).map { "m\($0):Media(search:$t\($0),type:ANIME){genres}" }.joined(separator: " ")
        var vars: [String: Any] = [:]
        for (k, t) in titles.enumerated() { vars["t\(k)"] = t }
        let payload: [String: Any] = ["query": "query(\(decl)){\(body)}", "variables": vars]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "https://graphql.anilist.co") else { throw GenreError(message: "requête invalide") }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = data
        for attempt in 0..<3 {
            let pair: (Data, URLResponse)
            do { pair = try await URLSession.shared.data(for: req) }
            catch { throw GenreError(message: "AniList injoignable (\(error.localizedDescription))") }
            let d = pair.0, resp = pair.1
            if let h = resp as? HTTPURLResponse, h.statusCode == 429 {
                let wait = Double(h.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60
                if attempt == 2 { throw GenreError(message: "AniList limite le débit, réessaie plus tard") }
                try? await Task.sleep(nanoseconds: UInt64(min(wait, 90) * 1_000_000_000))
                continue
            }
            guard let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let dataObj = json["data"] as? [String: Any] else {
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                throw GenreError(message: "réponse AniList inattendue (HTTP \(code))")
            }
            return (0..<n).map { k in
                ((dataObj["m\(k)"] as? [String: Any])?["genres"] as? [String]) ?? []
            }
        }
        throw GenreError(message: "échec réseau")
    }
}

/// Rangée de puces « Tous / Action / Aventure… »
struct GenreBar: View {
    @ObservedObject private var store = GenreStore.shared
    @Binding var selected: String?
    let cards: [Card]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("Tous", on: selected == nil) { selected = nil }
                    ForEach(store.available, id: \.self) { g in
                        chip(g, on: selected == g) { selected = (selected == g) ? nil : g }
                    }
                }
                .padding(.horizontal)
            }
            if store.toScan > 0 {
                Text("Analyse des genres… \(store.scanned)/\(store.toScan)")
                    .font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
            } else if let e = store.lastError {
                Button { store.start(cards) } label: {
                    Text("Genres indisponibles : \(e). Toucher pour réessayer.")
                        .font(.caption2).foregroundStyle(.orange).multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain).padding(.horizontal)
            } else if store.available.isEmpty {
                Text("Genres : aucun trouvé pour l'instant.")
                    .font(.caption2).foregroundStyle(.secondary).padding(.horizontal)
            }
        }
    }

    private func chip(_ t: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(t).font(.subheadline.weight(.medium))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(on ? Color.accentColor : Color.white.opacity(0.12), in: Capsule())
                .foregroundStyle(on ? Color.black : Color.primary)
        }
        .buttonStyle(.plain)
    }
}
