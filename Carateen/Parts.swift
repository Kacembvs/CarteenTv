import Foundation

/// Sources aux titres arabes : une même série y apparaît en plusieurs fiches (« … الجزء الأول », « … الجزء الثاني »…).
/// On les regroupe en une seule fiche dont les parties deviennent des saisons.
enum PartGroups {
    /// href de la fiche regroupée → parties dans l'ordre (libellé « Saison N », href de la fiche d'origine)
    static var parts: [String: [(label: String, href: String)]] = [:]
    private static var memoKey = ""
    private static var memo: [Card] = []

    private static let ordinals: [String: Int] = ["اول": 1, "ثاني": 2, "ثالث": 3, "رابع": 4, "خامس": 5,
                                                   "سادس": 6, "سابع": 7, "ثامن": 8, "تاسع": 9, "عاشر": 10]
    private static let rx = try? NSRegularExpression(pattern: "(الجزء|جزء|الموسم|موسم)\\s*(?:ال)?(اول|ثاني|ثالث|رابع|خامس|سادس|سابع|ثامن|تاسع|عاشر|\\d+)")

    /// Normalisation lettre à lettre (même longueur que l'original) : hamza, ta marbouta, chiffres arabes
    private static func normalize(_ s: String) -> String {
        String(s.map { ch -> Character in
            switch ch {
            case "أ", "إ", "آ": return "ا"
            case "ى": return "ي"
            default:
                if let u = ch.unicodeScalars.first, (0x0660...0x0669).contains(u.value) { return Character(String(u.value - 0x0660)) }
                if let u = ch.unicodeScalars.first, (0x06F0...0x06F9).contains(u.value) { return Character(String(u.value - 0x06F0)) }
                return ch
            }
        })
    }

    /// Film d'après le titre seul (la catégorie, trop large, rangeait aussi des séries dans les films)
    private static func isFilmTitle(_ t: String) -> Bool {
        let l = t.lowercased()
        return l.contains("فيلم") || l.contains("movie")
    }

    private static func isArabicSource(_ s: Source) -> Bool { s == .carateen || s == .cartoony || s == .arabicToons }

    /// (titre sans la mention de partie, numéro de partie) ; nil si le titre n'en contient pas
    static func split(_ title: String) -> (base: String, number: Int)? {
        let n = normalize(title)
        let ns = n as NSString
        guard let m = rx?.firstMatch(in: n, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let word = ns.substring(with: m.range(at: 2))
        guard let num = Int(word) ?? ordinals[word] else { return nil }
        let orig = title as NSString
        guard orig.length == ns.length else { return nil }
        var base = orig.replacingCharacters(in: m.range, with: "")
        base = base.replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|•"))
        return base.isEmpty ? nil : (base, num)
    }

    /// Noms des saisons ; deux fiches avec le même numéro sont distinguées par le reste de leur titre (ex. « مدبلج »), sinon par une lettre.
    static func labels(_ list: [(card: Card, number: Int)], base: String) -> [(label: String, href: String)] {
        let counts = Dictionary(grouping: list, by: { $0.number }).mapValues { $0.count }
        var seen: [Int: Int] = [:]
        var used = Set<String>()
        return list.map { m -> (label: String, href: String) in
            let label = "Saison \(m.number)"
            guard (counts[m.number] ?? 0) > 1 else { used.insert(label); return (label: label, href: m.card.href) }
            seen[m.number, default: 0] += 1
            var rest = m.card.title.replacingOccurrences(of: base, with: "")
            if let r = rx { rest = r.stringByReplacingMatches(in: normalize(rest), range: NSRange(location: 0, length: (normalize(rest) as NSString).length), withTemplate: "") }
            rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|•()"))
            let letter = String(Character(UnicodeScalar(UInt8(64 + min(seen[m.number] ?? 1, 26)))))
            var l = rest.isEmpty ? "\(label) \(letter)" : "\(label) · \(rest)"
            if used.contains(l) { l += " \(letter)" }
            used.insert(l)
            return (label: l, href: m.card.href)
        }
    }

    /// Une fiche par série ; les autres parties sont retrouvées par `parts`.
    static func group(_ cards: [Card]) -> [Card] {
        let key = "\(cards.count)|\(cards.first?.href ?? "")|\(cards.last?.href ?? "")"
        if key == memoKey { return memo }
        var members: [String: [(card: Card, number: Int, marked: Bool)]] = [:]
        var order: [String] = []      // ordre d'apparition des groupes (clé = source + titre de base normalisé)
        var slot: [String: Int] = [:] // position de la première fiche de chaque groupe
        var out: [[Card]] = []
        for c in cards {
            // Les films ne sont jamais regroupés : une fiche par version (arabe, japonais…)
            guard isArabicSource(c.source), !isFilmTitle(c.title) else { out.append([c]); continue }
            let sp = split(c.title)
            let base = sp?.base ?? c.title
            let k = c.source.rawValue + "|" + normalize(base).lowercased()
            if members[k] == nil { order.append(k); slot[k] = out.count; out.append([]) }
            members[k, default: []].append((c, sp?.number ?? 1, sp != nil))
        }
        var newParts: [String: [(label: String, href: String)]] = [:]
        for k in order {
            guard var list = members[k], let pos = slot[k] else { continue }
            list.sort { ($0.number, $0.marked ? 1 : 0) < ($1.number, $1.marked ? 1 : 0) }
            // Pas de regroupement sans mention de saison/partie, ni quand plusieurs fiches SANS mention portent le même titre
            // (doublon du catalogue). Des numéros en double (« الموسم 1 » + fiche sans mention…) ne bloquent plus le regroupement.
            guard list.count > 1, list.contains(where: { $0.marked }), list.filter({ !$0.marked }).count <= 1 else {
                out[pos] = list.map { $0.card }
                continue
            }
            var head = list[0].card
            head.title = split(head.title)?.base ?? head.title
            out[pos] = [head]
            newParts[head.href] = labels(list.map { (card: $0.card, number: $0.number) }, base: head.title)
        }
        // Fusion : un appel sur une partie du catalogue (une rangée de l'accueil) ne doit pas effacer les autres séries
        parts.merge(newParts) { _, new in new }
        memoKey = key
        memo = out.flatMap { $0 }
        return memo
    }
}

/// Séries similaires proposées par la page d'une série (Cartoony), gardées sur le téléphone
enum Suggestions {
    private static var file: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("suggestions.json") }
    private static var store: [String: [Card]] = {
        guard let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: [Card]].self, from: d) else { return [:] }
        return m
    }()

    static func get(_ href: String) -> [Card] { store[href] ?? [] }

    /// Suggestions avec le vrai titre et la vraie affiche du catalogue quand la série y est connue
    /// (le texte lu sur la page mélange titre, type, année et numéro d'épisode)
    static func resolved(_ href: String) -> [Card] {
        let raw = get(href)
        guard !raw.isEmpty else { return [] }
        func key(_ h: String) -> String { h.replacingOccurrences(of: "/+$", with: "", options: .regularExpression) }
        var known: [String: Card] = [:]
        for c in Cache.cards(.cartoony) { known[key(c.href)] = c }
        return raw.map { c in
            if var k = known[key(c.href)] { if k.poster == nil { k.poster = c.poster }; return k }
            var c = c
            c.title = c.title.replacingOccurrences(of: "\\d+\\s*حلقة|فيلم|مسلسل|مدبلج|مترجم|•|\\b(19|20)\\d{2}\\b", with: " ", options: .regularExpression)
                .replacingOccurrences(of: "\\s{2,}", with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if c.title.isEmpty { c.title = "Série" }
            return c
        }
    }

    static func set(_ href: String, json: String) {
        guard let d = json.data(using: .utf8),
              let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]], !arr.isEmpty else { return }
        let cards: [Card] = arr.compactMap { o in
            guard let h = o["href"] as? String, h != href else { return nil }
            let p = o["poster"] as? String
            return Card(title: (o["title"] as? String) ?? "Série", href: h, poster: (p?.isEmpty == false) ? p : nil)
        }
        guard !cards.isEmpty else { return }
        store[href] = cards
        if let d = try? JSONEncoder().encode(store) { try? d.write(to: file, options: .atomic) }
    }
}
