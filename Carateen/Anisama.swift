import Foundation

/// Anisama (anisama.fr) : catalogue lu dans le sitemap (/catalogue/<série>/), épisodes lus sur la fiche de la série
/// (/catalogue/<série>/saison-N/episode-M/vf|vostfr/). Structure déduite de l'adresse d'un épisode : à vérifier avec le diagnostic.
enum Anisama {
    static var lastLog: [String] = []

    /// « dragon-ball-z » → « Dragon Ball Z »
    static func title(fromSlug s: String) -> String { Nakanime.titleFromSlug(s) }

    /// Série = /catalogue/<slug>/ (rien après le nom)
    static func slug(of href: String) -> String? {
        guard let u = URL(string: href) else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "catalogue" else { return nil }
        return parts[1]
    }

    static func parseSitemap(_ xml: String) -> (cards: [Card], maps: [String]) {
        var cards: [Card] = [], maps: [String] = []
        let rx = try? NSRegularExpression(pattern: "<loc>\\s*([^<\\s]+)\\s*</loc>")
        let ns = xml as NSString
        for m in rx?.matches(in: xml, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let loc = ns.substring(with: m.range(at: 1))
            if loc.lowercased().hasSuffix(".xml") || loc.lowercased().contains("sitemap") { maps.append(loc); continue }
            if let s = slug(of: loc) { cards.append(Card(title: title(fromSlug: s), href: loc.hasSuffix("/") ? loc : loc + "/", poster: nil)) }
        }
        return (cards, maps)
    }

    @MainActor
    static func cards(base: URL) async -> [Card] {
        lastLog = []
        guard let root = URL(string: "/", relativeTo: base)?.absoluteURL else { return [] }
        let b = HiddenBrowser()
        defer { b.close() }
        b.web.customUserAgent = userAgent
        var queue: [URL] = [URL(string: "/sitemap.xml", relativeTo: root)!.absoluteURL]
        var visited = Set<String>()
        var out: [Card] = []
        var seen = Set<String>()
        var files = 0
        let xmlScript = "(function(){try{var s=new XMLSerializer().serializeToString(document);if(s.indexOf('<loc')>=0)return s;}catch(e){}return document.body?document.body.innerText:'';})()"
        while !queue.isEmpty, files < 40 {
            let u = queue.removeFirst()
            guard visited.insert(u.absoluteString).inserted else { continue }
            await b.load(u, timeout: 25)
            files += 1
            let xml = (try? await b.web.evaluateJavaScript(xmlScript)) as? String ?? ""
            let p = parseSitemap(xml)
            for c in p.cards where seen.insert(c.href).inserted { out.append(c) }
            for m in p.maps { if let mu = URL(string: m), !visited.contains(mu.absoluteString) { queue.append(mu) } }
            Activity.shared.sub(Double(files) / Double(files + queue.count), "Anisama · sitemap \(files) · \(out.count) séries")
        }
        lastLog.append("Sitemap : \(files) fichier(s), \(out.count) séries")
        if out.isEmpty {
            // Repli : page catalogue elle-même (liens /catalogue/<série>/)
            let page = URL(string: "/catalogue/", relativeTo: root)!.absoluteURL
            for c in await Scraper.cards(from: page) where slug(of: c.href) != nil && seen.insert(c.href).inserted { out.append(c) }
            lastLog.append("Repli page catalogue : \(out.count) séries")
        }
        return out
    }
}

extension Scripts {
    /// Épisodes d'une série Anisama : liens /saison-N/episode-M/vf|vostfr/ de la fiche ; les autres saisons sont lues par fetch().
    /// Une seule entrée par épisode (VF de préférence). Renvoie « [] » tant que la lecture n'est pas terminée.
    static let anisamaEpisodes = #"""
    (function () {
      var m = location.pathname.match(/^\/catalogue\/([^\/]+)/);
      if (!m) return '[]';
      var slug = m[1].replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      var st = window.__anis = window.__anis || { eps: {}, seasons: {}, fetched: {}, pending: 0, started: false };
      var epRx = new RegExp('^/catalogue/' + slug + '/saison-(\\d+)/episode-(\\d+)/(vf|vostfr)/?$');
      var seRx = new RegExp('^/catalogue/' + slug + '/saison-(\\d+)/?$');
      function scan(doc, base) {
        doc.querySelectorAll('a[href]').forEach(function (a) {
          var u; try { u = new URL(a.getAttribute('href'), base); } catch (e) { return; }
          if (u.origin !== location.origin) return;
          var e = u.pathname.match(epRx);
          if (e) {
            var s = parseInt(e[1], 10); st.seasons[s] = 1;
            var k = s + '-' + e[2];
            var prev = st.eps[k];
            if (!prev || (e[3] === 'vf' && prev.lang !== 'vf')) st.eps[k] = { season: s, episode: parseInt(e[2], 10), lang: e[3], href: u.origin + u.pathname };
            return;
          }
          var s2 = u.pathname.match(seRx);
          if (s2) st.seasons[parseInt(s2[1], 10)] = 1;
        });
      }
      if (!st.started) {
        st.started = true;
        scan(document, location.href);
        var cs = location.pathname.match(/saison-(\d+)/);
        if (cs) st.seasons[parseInt(cs[1], 10)] = 1;
        if (!Object.keys(st.seasons).length) st.seasons[1] = 1;
        Object.keys(st.seasons).forEach(function (s) {
          var url = location.origin + '/catalogue/' + m[1] + '/saison-' + s + '/';
          if (st.fetched[url] || (cs && cs[1] === s)) return;
          if (Object.keys(st.eps).some(function (k) { return st.eps[k].season === parseInt(s, 10); })) return;   // déjà listée sur cette page
          st.fetched[url] = 1; st.pending++;
          fetch(url, { credentials: 'include' }).then(function (r) { return r.text(); }).then(function (t) {
            scan(new DOMParser().parseFromString(t, 'text/html'), url);
          }).catch(function () {}).then(function () { st.pending--; });
        });
      }
      if (st.pending > 0) return '[]';
      var list = Object.keys(st.eps).map(function (k) { return st.eps[k]; });
      list.sort(function (a, b) { return (a.season - b.season) || (a.episode - b.episode); });
      var multi = Object.keys(st.seasons).length > 1;
      return JSON.stringify(list.map(function (e) {
        return { title: 'Épisode ' + e.episode + (multi ? ' · Saison ' + e.season : '') + (e.lang === 'vostfr' ? ' (VOSTFR)' : ''), href: e.href };
      }));
    })()
    """#
}
