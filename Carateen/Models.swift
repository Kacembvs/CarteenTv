import Foundation

let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

struct Card: Codable, Identifiable, Hashable {
    var title: String
    var href: String
    var poster: String?
    var category: String? = nil       // ex. « أفلام », « شارع الأنمي »
    var episodeCount: Int? = nil      // badge « N حلقة » de la carte
    var id: String { href }
    var source: Source { Source.of(href) }

    /// Film si la catégorie ou le titre le dit (فيلم / أفلام / movie / film)
    var isMovie: Bool {
        let hay = ((category ?? "") + " " + title).lowercased()
        return hay.contains("فيلم") || hay.contains("أفلام") || hay.contains("افلام")
            || hay.contains("movie") || hay.contains("film")
    }
}

extension Array where Element == Card {
    /// Une seule carte par identité : href identique, ou même /anime/<id> pour Nakanime
    /// (deux cartes de même id dans un ForEach faisaient ouvrir la voisine).
    func uniqued() -> [Card] {
        var seen = Set<String>()
        return PartGroups.group(filter { c in
            let key: String
            if c.source == .nakanime, let i = Nakanime.seriesInfo(c.href)?.id { key = "naka:\(i)" } else { key = c.href }
            return seen.insert(key).inserted
        })
    }
}

struct Episode: Codable, Identifiable, Hashable {
    var title: String
    var href: String
    var part: String? = nil   // série regroupée (sources arabes) : « Saison 2 »
    var id: String { href }

    /// Premier nombre du titre (« الحلقة 12: … » → 12), chiffres arabes inclus
    var number: Int? {
        let s = String(title.unicodeScalars.map { u -> Character in
            if (0x0660...0x0669).contains(u.value) { return Character(String(u.value - 0x0660)) }
            if (0x06F0...0x06F9).contains(u.value) { return Character(String(u.value - 0x06F0)) }
            return Character(u)
        })
        guard let first = s.split(whereSeparator: { !$0.isWholeNumber }).first else { return nil }
        return Int(first)
    }
}

extension Episode {
    /// Saison déduite de l'adresse : Nakanime « /season/N/ », Anisama « /catalogue/<série>/<saison>/episode-N/ »
    var season: (key: String, label: String)? {
        if let p = part { return ("part:" + p, p) }
        if href.contains("franime.fr"), let m = href.range(of: #"[?&]s=(\d+)"#, options: .regularExpression) {
            let n = href[m].filter(\.isNumber)
            return ("s\(n)", "Saison \(n)")
        }
        if let m = href.range(of: #"/season/(\d+)/"#, options: .regularExpression) {
            let n = href[m].filter(\.isNumber)
            return ("s\(n)", "Saison \(n)")
        }
        if let m = href.range(of: #"/catalogue/[^/]+/([^/]+)/episode-\d+/"#, options: .regularExpression) {
            let parts = href[m].split(separator: "/").map(String.init)
            guard parts.count >= 3 else { return nil }
            let seg = parts[2]
            if seg.hasPrefix("saison-") { return (seg, "Saison " + seg.dropFirst(7)) }
            if ["oav", "ova", "oad"].contains(seg) { return (seg, seg.uppercased()) }
            let t = seg.replacingOccurrences(of: #"-episode-\d+-a-\d+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "-", with: " ")
            return (seg, t.prefix(1).uppercased() + t.dropFirst())
        }
        return nil
    }

    /// Titre sans le suffixe « · Saison N » : la saison est déjà choisie dans le sélecteur de la fiche
    var plainTitle: String {
        guard season != nil else { return title }
        return title.replacingOccurrences(of: #"^(Épisode \d+) · .+?( \((?:VOSTFR|VF)\))?$"#, with: "$1$2", options: .regularExpression)
    }
}

struct Stream {
    var url: URL
    var referer: String?
    var cookieHeader: String? = nil
}

struct PlayItem: Identifiable {
    var key: String          // href de l'épisode
    var title: String
    var show: String
    var showHref: String
    var poster: String?
    var url: URL
    var referer: String?
    var cookieHeader: String? = nil
    var id: String { key }
}

enum PlayerPref: String, CaseIterable, Identifiable {
    case builtin, vlc, outplayer, ask
    var id: String { rawValue }
    var label: String {
        switch self {
        case .builtin: return "Lecteur intégré"
        case .vlc: return "VLC"
        case .outplayer: return "Outplayer"
        case .ask: return "Demander à chaque fois"
        }
    }
    static var current: PlayerPref {
        PlayerPref(rawValue: UserDefaults.standard.string(forKey: "player") ?? "") ?? .builtin
    }
}

enum Paths {
    static var downloads: URL {
        let u = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents/Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    static func absolute(_ rel: String) -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(rel)
    }
}

enum Cache {
    // MARK: Épisodes par série (fichiers JSON, conservés entre deux lancements)
    /// Les listes d'épisodes enregistrées avant la correction des « séries similaires » (Cartoony) contenaient des intrus :
    /// un nouveau dossier les ignore, l'ancien est supprimé une fois.
    private static let purgeOldEpisodes: Void = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.removeItem(at: base.appendingPathComponent("Episodes", isDirectory: true))
    }()

    private static func episodesFile(_ href: String) -> URL {
        _ = purgeOldEpisodes
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Episodes2", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = Data(href.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return dir.appendingPathComponent(String(name.suffix(120)) + ".json")
    }
    static func episodes(_ href: String) -> [Episode] {
        guard let d = try? Data(contentsOf: episodesFile(href)) else { return [] }
        return (try? JSONDecoder().decode([Episode].self, from: d)) ?? []
    }
    /// Âge (en heures) de la liste enregistrée, nil si absente
    static func episodesAge(_ href: String) -> Double? {
        guard let d = (try? FileManager.default.attributesOfItem(atPath: episodesFile(href).path))?[.modificationDate] as? Date else { return nil }
        return Date().timeIntervalSince(d) / 3600
    }
    static func saveEpisodes(_ eps: [Episode], _ href: String) {
        guard !eps.isEmpty, let d = try? JSONEncoder().encode(eps) else { return }
        try? d.write(to: episodesFile(href), options: .atomic)
    }

    static func cards(_ source: Source = .carateen) -> [Card] {
        guard let d = UserDefaults.standard.data(forKey: source.cacheKey) else { return [] }
        let cards = (try? JSONDecoder().decode([Card].self, from: d)) ?? []
        if source == .franime { return cards.filter { !$0.href.contains("ep=") && $0.title != "default_affiche" } }   // anciennes cartes de l'accueil
        return source == .anisama ? cards.map { Anisama.withPoster($0) } : cards
    }
    static func save(_ c: [Card], _ source: Source = .carateen) {
        if let d = try? JSONEncoder().encode(c) {
            UserDefaults.standard.set(d, forKey: source.cacheKey)
            UserDefaults.standard.set(Date(), forKey: source.cacheKey + ".date")
        }
    }
    /// Une synchronisation nettement plus courte que le catalogue connu est considérée comme partielle :
    /// on garde alors les anciennes fiches manquantes au lieu de réduire le catalogue
    static func reconcile(old: [Card], new: [Card]) -> [Card] {
        guard !old.isEmpty, Double(new.count) < Double(old.count) * 0.9 else { return new }
        let hrefs = Set(new.map { $0.href })
        return new + old.filter { !hrefs.contains($0.href) && !$0.href.contains("franime.fr") }
    }
    /// Vrai si le catalogue n'a jamais été chargé ou date de plus de `hours` heures
    static func isStale(_ source: Source, hours: Double = 12) -> Bool {
        guard let d = UserDefaults.standard.object(forKey: source.cacheKey + ".date") as? Date else { return true }
        return Date().timeIntervalSince(d) > hours * 3600
    }
}
