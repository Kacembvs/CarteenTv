import Foundation

/// Arabic Toons : site rendu côté serveur, donc lecture directe du HTML (sans navigateur caché).
/// - Catalogue : cartoon.php?next=N (séries) et movies.php?next=N (films), pages 1…N
/// - Série : …-<horodatage>-anime-streaming.html ; épisode : …-<horodatage>-<id>.html ; film : …-<id>-movies-streaming.html
enum ArabicToons {
    // MARK: - Réseau et analyse

    static func fetch(_ url: URL) async -> String? {
        var req = URLRequest(url: url)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("ar,fr;q=0.8,en;q=0.6", forHTTPHeaderField: "Accept-Language")
        req.timeoutInterval = 25
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func matches(_ pattern: String, in s: String) -> [[String]] {
        guard let rx = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators, .caseInsensitive]) else { return [] }
        let ns = s as NSString
        return rx.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { i in
                let r = m.range(at: i)
                return r.location == NSNotFound ? "" : ns.substring(with: r)
            }
        }
    }

    static func attr(_ name: String, in tag: String) -> String? {
        guard let m = matches("(?:^|\\s)\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')", in: tag).first else { return nil }
        return m[1].isEmpty ? m[2] : m[1]
    }

    static func decode(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    /// Texte brut : balises retirées, espaces réduits
    static func clean(_ html: String) -> String {
        let noTags = html.replacingOccurrences(of: "<[^>]*>", with: " ", options: .regularExpression)
        let spaced = decode(noTags).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return spaced.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func absolute(_ href: String, base: URL) -> String? {
        URL(string: href, relativeTo: base)?.absoluteURL.absoluteString
    }

    // MARK: - Catalogue

    static func parseCards(_ html: String, base: URL) -> [Card] {
        var out: [Card] = []
        var seen = Set<String>()
        for m in matches("<a\\b([^>]*)>([\\s\\S]*?)</a>", in: html) {
            let tag = m[1], inner = m[2]
            guard let href = attr("href", in: tag),
                  href.contains("anime-streaming.html") || href.contains("movies-streaming.html"),
                  let abs = absolute(href, base: base),
                  seen.insert(abs).inserted else { continue }
            let isMovie = href.contains("movies-streaming.html")

            let img = matches("<img\\b([^>]*)>", in: inner).first?[1] ?? ""
            var title = decode(attr("title", in: tag) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if title.isEmpty { title = decode(attr("alt", in: img) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            if title.isEmpty { title = clean(inner) }
            guard !title.isEmpty else { continue }

            var poster: String?
            for k in ["data-src", "data-lazy-src", "src"] {
                if let v = attr(k, in: img), !v.isEmpty, !v.hasPrefix("data:") {
                    poster = absolute(v, base: base)
                    break
                }
            }
            // Affiche des séries : images/anime/cat_<horodatage>.jpg (horodatage = celui de l'URL)
            if poster == nil, !isMovie,
               let ts = matches("-(\\d{9,11})-anime-streaming\\.html", in: href).first?[1] {
                poster = "https://www.arabic-toons.com/images/anime/cat_\(ts).jpg"
            }
            out.append(Card(title: title, href: abs, poster: poster, category: isMovie ? "أفلام" : nil))
        }
        return out
    }

    /// Toutes les pages de séries puis de films, par lots de 6 requêtes en parallèle
    static func cards(base: URL) async -> [Card] {
        var all: [Card] = []
        var seen = Set<String>()
        for page in ["cartoon.php", "movies.php"] {
            guard let first = URL(string: page, relativeTo: base)?.absoluteURL,
                  let html = await fetch(first) else { continue }
            var cards = parseCards(html, base: first)
            let maxPage = matches("next=(\\d+)", in: html).compactMap { Int($0[1]) }.max() ?? 1
            var p = 2
            while p <= maxPage {
                await Activity.shared.sub(Double(p) / Double(max(maxPage, 1)), "Arabic Toons · \(page.replacingOccurrences(of: ".php", with: "")) page \(p)/\(maxPage)…")
                let batch = Array(p..<min(p + 6, maxPage + 1))
                let results = await withTaskGroup(of: (Int, [Card]).self) { g -> [(Int, [Card])] in
                    for n in batch {
                        g.addTask {
                            guard let u = URL(string: "\(page)?next=\(n)", relativeTo: base)?.absoluteURL,
                                  let h = await ArabicToons.fetch(u) else { return (n, []) }
                            return (n, ArabicToons.parseCards(h, base: u))
                        }
                    }
                    var r: [(Int, [Card])] = []
                    for await x in g { r.append(x) }
                    return r
                }
                for (_, c) in results.sorted(by: { $0.0 < $1.0 }) { cards += c }
                p += 6
            }
            for c in cards where seen.insert(c.href).inserted { all.append(c) }
        }
        return all
    }

    // MARK: - Épisodes

    static func episodes(from url: URL) async -> [Episode] {
        let s = url.absoluteString.components(separatedBy: "#")[0]
        // Un film = une seule « partie » : la page du film elle-même
        if s.contains("movies-streaming.html") { return [Episode(title: "مشاهدة الفيلم", href: s)] }
        guard let html = await fetch(url),
              let prefix = matches("^(.*?-\\d{9,11}-)", in: url.lastPathComponent).first?[1] else { return [] }

        var eps: [Episode] = []
        var seen = Set<String>()
        for m in matches("<a\\b([^>]*)>([\\s\\S]*?)</a>", in: html) {
            guard let href = attr("href", in: m[1]),
                  let abs = absolute(href, base: url)?.components(separatedBy: "#")[0],
                  let u = URL(string: abs) else { continue }
            let name = u.lastPathComponent
            guard name.hasPrefix(prefix), name.hasSuffix(".html"), !name.contains("anime-streaming"),
                  matches("^\\d+\\.html$", in: String(name.dropFirst(prefix.count))).count == 1,
                  seen.insert(abs).inserted else { continue }
            let text = clean(m[2])
            let title = matches("(الحلقة\\s*\\d+)", in: text).first?[1]
                ?? (decode(attr("title", in: m[1]) ?? text))
            eps.append(Episode(title: title, href: abs))
        }
        if eps.count > 1, eps.allSatisfy({ $0.number != nil }) {
            eps.sort { ($0.number ?? 0) < ($1.number ?? 0) }
        }
        return eps
    }
}
