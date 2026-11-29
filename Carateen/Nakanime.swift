import Foundation
import WebKit

/// Synchronisation COMPLÈTE du catalogue Nakanime.
///  1. pages de catalogue réglées, avec suivi automatique de la pagination (« suivant », ?page=N, /page/N) ;
///  2. sitemap du site (liste publique de toutes les fiches : /sitemap.xml, robots.txt…) ;
///  3. fusion par identifiant : titres et affiches des pages, fiches du sitemap seul complétées par le titre de l'adresse.
/// Aucun contournement : seules des pages publiques du site sont lues, avec le navigateur caché de l'app.
enum Nakanime {
    @MainActor static var lastLog: [String] = []

    @MainActor static var lastEpisodesLog: [String] = []

    /// Page de la fiche telle que le site l'affiche aux visiteurs sans compte : en superposition du catalogue.
    /// https://nakanime.tv/anime/404/dragon-ball-z → https://nakanime.tv/catalog?overlay=%2Fanime%2F404%2Fdragon-ball-z
    static func overlayURL(for href: String) -> URL? {
        guard let u = URL(string: href), let host = u.host, seriesInfo(href) != nil else { return nil }
        var c = URLComponents()
        c.scheme = u.scheme ?? "https"
        c.host = host
        c.path = "/catalog"
        c.percentEncodedQuery = "overlay=" + (u.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? u.path)
        return c.url
    }

    /// Page « Un instant… » de Cloudflare : le site vérifie que le visiteur n'est pas un robot.
    /// L'app ne la contourne pas : l'utilisateur la passe lui-même dans le navigateur visible.
    static func isChallenge(_ text: String) -> Bool {
        let l = text.lowercased()
        return l.contains("vérification de sécurité") || l.contains("un instant") || l.contains("checking your browser") || l.contains("verify you are human") || l.contains("just a moment")
            || l.contains("cloudflare") && l.contains("bot")
    }

    /// Le navigateur caché est tombé sur l'écran de connexion (page réservée aux comptes)
    static func isLoginWall(_ text: String) -> Bool {
        let l = text.lowercased()
        return l.contains("se connecter") && (l.contains("mot de passe") || l.contains("créer un compte"))
    }

    // MARK: - Analyse (pure, testable sans réseau)

    private static let seriesRx = try! NSRegularExpression(pattern: "^/anime/(\\d+)(?:/([^/]+))?/?$")

    /// (id, slug) si l'adresse est une fiche d'anime (pas une saison ni un épisode)
    static func seriesInfo(_ url: String) -> (id: Int, slug: String)? {
        guard let u = URL(string: url) else { return nil }
        let path = u.path
        guard let m = seriesRx.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
              let idR = Range(m.range(at: 1), in: path), let id = Int(path[idR]) else { return nil }
        var slug = ""
        if m.range(at: 2).location != NSNotFound, let sR = Range(m.range(at: 2), in: path) { slug = String(path[sR]) }
        if slug == "season" || slug == "episode" { return nil }
        return (id, slug)
    }

    /// « fool-night-2026 » → « Fool Night 2026 »
    static func titleFromSlug(_ slug: String) -> String {
        let s = (slug.removingPercentEncoding ?? slug)
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
        return s.split(separator: " ")
            .map { String($0.prefix(1)).uppercased() + String($0.dropFirst()) }
            .joined(separator: " ")
    }

    /// Libellés de boutons pris à tort pour des titres (« Voir la fiche »…)
    static func isGenericTitle(_ t: String) -> Bool {
        let l = t.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if l.count < 2 { return true }
        return ["voir", "regarder", "lire", "watch", "détail", "detail", "fiche", "plus d", "en savoir"].contains { l.hasPrefix($0) }
    }

    private static func urls(in s: String) -> [String] {
        ArabicToons.matches("https?://[^\\s<>\"']+", in: s).map { $0[0] }
    }

    /// Fiches (avec affiche si le sitemap en donne une) et sous-sitemaps d'un texte de sitemap
    static func parseSitemap(_ text: String) -> (cards: [Card], maps: [String]) {
        var cards: [Int: Card] = [:]
        let blocks = ArabicToons.matches("<url>([\\s\\S]*?)</url>", in: text).map { $0[1] }
        let chunks = blocks.isEmpty ? urls(in: text) : blocks
        for chunk in chunks {
            let us = urls(in: chunk)
            guard let loc = us.first(where: { seriesInfo($0) != nil }), let info = seriesInfo(loc) else { continue }
            let poster = us.first { $0.range(of: "\\.(jpe?g|png|webp|avif)(\\?|$)", options: [.regularExpression, .caseInsensitive]) != nil }
            let title = info.slug.isEmpty ? "Anime \(info.id)" : titleFromSlug(info.slug)
            if cards[info.id] != nil && info.slug.isEmpty { continue }   // garde la version avec titre
            cards[info.id] = Card(title: title, href: loc, poster: poster)
        }
        let maps = urls(in: text).filter {
            $0.lowercased().contains(".xml") && seriesInfo($0) == nil && !$0.contains("sitemaps.org")
        }
        return (Array(cards.values), maps)
    }

    // MARK: - Script de pagination

    /// Adresse de la page suivante d'une liste (rel=next, « Suivant / › / » », ?page=N, /page/N), sinon ''
    static let nextPageScript = #"""
    (function () {
      var cur = location.href.split('#')[0];
      var link = document.querySelector('a[rel="next"]');
      if (link && link.href && link.href.split('#')[0] !== cur) return link.href;

      var rx = /^(suivant|next|›|»|>|→|التالي)$/i;
      var anchors = Array.prototype.slice.call(document.querySelectorAll('a[href]'));
      var cands = anchors.filter(function (x) {
        var t = (x.textContent || '').replace(/\s+/g, ' ').trim();
        var al = (x.getAttribute('aria-label') || '').trim();
        return (rx.test(t) || rx.test(al) || /(^|\s)(next|suivant)(\s|$)/i.test(x.className || ''))
          && x.href && x.href.split('#')[0] !== cur && x.origin === location.origin && !x.closest('footer');
      });
      if (cands.length) return cands[0].href;

      var m = cur.match(/([?&]page=)(\d+)/);
      var n = m ? parseInt(m[2], 10) + 1 : 2;
      var key = m ? m[1] + n : 'page=' + n;
      var byParam = anchors.filter(function (x) { return x.href.indexOf(key) >= 0 && x.origin === location.origin; });
      if (byParam.length) return byParam[0].href;

      var p = cur.match(/\/page\/(\d+)/);
      var q = p ? parseInt(p[1], 10) + 1 : 2;
      var byPath = anchors.filter(function (x) { return x.href.indexOf('/page/' + q) >= 0 && x.origin === location.origin; });
      return byPath.length ? byPath[0].href : '';
    })()
    """#

    /// Lit le texte d'un sitemap affiché dans le navigateur (XML sérialisé, sinon texte brut)
    private static let xmlScript = """
    (function () {
      try { var s = new XMLSerializer().serializeToString(document); if (s.indexOf('<loc') >= 0) return s; } catch (e) {}
      return document.body ? document.body.innerText : '';
    })()
    """

    // MARK: - Réseau (navigateur caché)

    /// Parcourt une page de catalogue, puis les suivantes tant qu'elles apportent de nouvelles fiches
    @MainActor
    static func crawl(from start: URL, maxPages: Int = 150) async -> [Card] {
        let b = HiddenBrowser()
        defer { b.close() }
        var url: URL? = start
        var visited = Set<String>()
        var all: [Card] = []
        var seen = Set<String>()
        var emptyStreak = 0
        while let u = url, visited.count < maxPages, visited.insert(u.absoluteString).inserted {
            await b.load(u)
            let json = await b.collectCards(source: .nakanime, maxSeconds: 40)
            let before = all.count
            Scraper.appendUnique(Scraper.decodeCards(from: json), into: &all, seen: &seen)
            Activity.shared.sub(0.5 * min(1, Double(visited.count) / 40), "Nakanime · page \(visited.count) · \(all.count) fiches")
            emptyStreak = all.count == before ? emptyStreak + 1 : 0
            if emptyStreak >= 2 { break }
            let next = (try? await b.web.evaluateJavaScript(nextPageScript)) as? String ?? ""
            url = next.isEmpty ? nil : URL(string: next)
        }
        lastLog.append("Pages parcourues depuis \(start.absoluteString) : \(visited.count) → \(all.count) fiches")
        return all
    }

    /// Fiches listées dans le sitemap du site (robots.txt, puis adresses usuelles)
    @MainActor
    static func sitemapCards(base: URL) async -> [Card] {
        let b = HiddenBrowser()
        defer { b.close() }
        var queue: [URL] = []
        func add(_ s: String) {
            if let u = URL(string: s, relativeTo: base)?.absoluteURL, !queue.contains(u) { queue.append(u) }
        }

        if let robots = URL(string: "/robots.txt", relativeTo: base)?.absoluteURL {
            await b.load(robots, timeout: 15)
            let txt = (try? await b.web.evaluateJavaScript("document.body ? document.body.innerText : ''")) as? String ?? ""
            for line in txt.components(separatedBy: .newlines) where line.lowercased().hasPrefix("sitemap:") {
                add(line.dropFirst(8).trimmingCharacters(in: .whitespaces))
            }
        }
        for p in ["/sitemap.xml", "/sitemap_index.xml", "/sitemap-index.xml", "/sitemaps/sitemap.xml",
                  "/anime-sitemap.xml", "/sitemap-anime.xml", "/sitemap-animes.xml"] { add(p) }

        var visited = Set<String>()
        var out: [Int: Card] = [:]
        var files = 0
        while !queue.isEmpty, files < 60 {
            let u = queue.removeFirst()
            guard visited.insert(u.absoluteString).inserted else { continue }
            await b.load(u, timeout: 25)
            files += 1
            let xml = (try? await b.web.evaluateJavaScript(xmlScript)) as? String ?? ""
            if xml.isEmpty { continue }
            let parsed = parseSitemap(xml)
            for c in parsed.cards { if let i = seriesInfo(c.href)?.id { out[i] = c } }
            for m in parsed.maps { add(m) }
            Activity.shared.sub(0.5 + 0.5 * Double(files) / Double(files + queue.count), "Nakanime · sitemap \(files) · \(out.count) fiches")
            // sitemap(s) trouvé(s) et file épuisée : inutile d'essayer d'autres adresses
        }
        lastLog.append("Sitemap : \(files) fichier(s) lu(s), \(out.count) fiches")
        return Array(out.values)
    }

    /// Catalogue complet : pages (avec pagination) + sitemap, fusionnés par identifiant
    @MainActor
    static func fullCatalog(_ urls: [URL]) async -> [Card] {
        lastLog = []
        var rich: [Card] = []
        var seen = Set<String>()
        for u in urls { Scraper.appendUnique(await crawl(from: u), into: &rich, seen: &seen) }

        guard let first = urls.first, let base = URL(string: "/", relativeTo: first)?.absoluteURL else { return rich }
        let site = await sitemapCards(base: base)
        var byId: [Int: Card] = [:]
        for c in site { if let i = seriesInfo(c.href)?.id { byId[i] = c } }

        var out: [Card] = []
        var used = Set<Int>()
        for var c in rich {
            if let info = seriesInfo(c.href) {
                if isGenericTitle(c.title) { c.title = byId[info.id]?.title ?? titleFromSlug(info.slug) }
                if c.poster == nil { c.poster = byId[info.id]?.poster }
                used.insert(info.id)
            }
            if !isGenericTitle(c.title) { out.append(c) }
        }
        let rest = byId.filter { !used.contains($0.key) }.sorted { $0.key > $1.key }.map { $0.value }
        out += rest
        out = out.uniqued()
        lastLog.append("Total : \(out.count) fiches (dont \(rest.count) issues du sitemap seul)")
        return out
    }
}
