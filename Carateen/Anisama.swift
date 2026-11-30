import Foundation
import Combine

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

    /// L'affiche d'une série suit toujours le même schéma : /uploads/covers/<série>.webp
    static func withPoster(_ c: Card) -> Card {
        var c = c
        if c.poster == nil, let s = slug(of: c.href), let u = URL(string: c.href), let h = u.host {
            c.poster = "https://\(h)/uploads/covers/\(s).webp"
        }
        return c
    }

    static func parseSitemap(_ xml: String) -> (cards: [Card], maps: [String]) {
        var cards: [Card] = [], maps: [String] = []
        let rx = try? NSRegularExpression(pattern: "<loc>\\s*([^<\\s]+)\\s*</loc>")
        let ns = xml as NSString
        for m in rx?.matches(in: xml, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let loc = ns.substring(with: m.range(at: 1))
            if loc.lowercased().hasSuffix(".xml") || loc.lowercased().contains("sitemap") { maps.append(loc); continue }
            if let s = slug(of: loc) { cards.append(withPoster(Card(title: title(fromSlug: s), href: loc.hasSuffix("/") ? loc : loc + "/", poster: nil))) }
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
      var st = window.__anis = window.__anis || { eps: {}, segs: {}, fetched: {}, pending: 0, started: false };
      // La saison est un segment d'adresse : « saison-2 » ou un nom de saga (« saga-1-east-blue-episode-1-a-61 »)
      var epRx = new RegExp('^/catalogue/' + slug + '/([^/]+)/episode-(\\d+)/(vf|vostfr)/?$');
      var segRx = new RegExp('^/catalogue/' + slug + '/([^/]+)/?$');
      function scan(doc, base) {
        doc.querySelectorAll('a[href]').forEach(function (a) {
          var u; try { u = new URL(a.getAttribute('href'), base); } catch (e) { return; }
          if (u.origin !== location.origin) return;
          var e = u.pathname.match(epRx);
          if (e) {
            st.segs[e[1]] = 1;
            var k = e[1] + '|' + e[2];
            var prev = st.eps[k];
            var want = window.__anisLang === 'vostfr' ? 'vostfr' : 'vf';
            if (!prev || (e[3] === want && prev.lang !== want)) st.eps[k] = { seg: e[1], episode: parseInt(e[2], 10), lang: e[3], href: u.origin + u.pathname };
            return;
          }
          var s2 = u.pathname.match(segRx);
          if (s2 && !/^episode-/.test(s2[1])) st.segs[s2[1]] = 1;
        });
      }
      function hasEps(seg) { return Object.keys(st.eps).some(function (k) { return st.eps[k].seg === seg; }); }
      if (!st.started) {
        st.started = true;
        scan(document, location.href);
        var cs = location.pathname.match(/^\/catalogue\/[^\/]+\/([^\/]+)/);
        if (cs) st.segs[cs[1]] = 1;
        // La fiche de la série ne montre souvent qu'un épisode (le « Regarder l'épisode 1 ») : on lit toujours la page de chaque saison
        var here = location.pathname;
        var segs = Object.keys(st.segs).filter(function (g) { return here !== '/catalogue/' + m[1] + '/' + g + '/'; }).slice(0, 40);
        if (!segs.length && !Object.keys(st.eps).length) segs = ['saison-1'];
        segs.forEach(function (g) {
          var url = location.origin + '/catalogue/' + m[1] + '/' + g + '/';
          if (st.fetched[url]) return;
          st.fetched[url] = 1; st.pending++;
          fetch(url, { credentials: 'include' }).then(function (r) { return r.text(); }).then(function (t) {
            scan(new DOMParser().parseFromString(t, 'text/html'), url);
          }).catch(function () {}).then(function () { st.pending--; });
        });
      }
      if (st.pending > 0) return '[]';
      var list = Object.keys(st.eps).map(function (k) { return st.eps[k]; });
      // saisons dans l'ordre du premier épisode (numérotation continue sur One Piece, sagas)
      var first = {};
      list.forEach(function (e) { if (first[e.seg] === undefined || e.episode < first[e.seg]) first[e.seg] = e.episode; });
      function rank(seg) {
        var n = seg.match(/^saison-(\d+)$/);
        if (n) return parseInt(n[1], 10);
        if (/^film/.test(seg)) return 1000;
        if (/^(oav|ova|oad)/.test(seg)) return 1001;
        return 2000;
      }
      // numérotation continue (sagas One Piece) : premier épisode d'abord ; sinon saisons, puis film, puis OAV
      list.sort(function (a, b) {
        return (first[a.seg] - first[b.seg]) || (rank(a.seg) - rank(b.seg)) || (a.seg < b.seg ? -1 : a.seg > b.seg ? 1 : 0) || (a.episode - b.episode);
      });
      function label(seg) {
        var n = seg.match(/^saison-(\d+)$/);
        if (n) return 'Saison ' + n[1];
        var t = seg.replace(/-episode-\d+-a-\d+$/, '').replace(/-/g, ' ');
        if (/^(oav|ova|oad)$/.test(seg)) return seg.toUpperCase();
        return t.charAt(0).toUpperCase() + t.slice(1);
      }
      var multi = Object.keys(first).length > 1;
      return JSON.stringify(list.map(function (e) {
        return { title: 'Épisode ' + e.episode + (multi ? ' · ' + label(e.seg) : '') + (e.lang === 'vostfr' ? ' (VOSTFR)' : ''), href: e.href };
      }));
    })()
    """#
}


/// Affiches Anisama : le nom du fichier est libre (« zero-no-tsukaima[1].jpg », « yuyushiki[1].jpg »…), on le lit donc
/// dans la balise og:image de chaque fiche, à la demande (cellule visible seulement), puis on le garde.
@MainActor
final class AnisamaPosters: ObservableObject {
    static let shared = AnisamaPosters()
    @Published private(set) var map: [String: String] = [:]
    private var inFlight = Set<String>()
    private var active = 0
    private var unsaved = 0
    private var file: URL { Paths.absolute("Library/Caches/anisama.posters.json") }

    init() {
        if let d = try? Data(contentsOf: file), let m = try? JSONDecoder().decode([String: String].self, from: d) { map = m }
    }

    /// Affiche connue (lue sur la fiche) sinon, en attendant, la déduction par le nom de la série
    func url(for c: Card) -> URL? {
        guard c.source == .anisama else { return URL(string: c.poster ?? "") }
        return URL(string: map[c.href] ?? c.poster ?? "")
    }

    static func ogImage(in html: String, base: URL) -> String? {
        let pats = ["<meta[^>]+property=[\"']og:image[\"'][^>]+content=[\"']([^\"']+)[\"']",
                    "<meta[^>]+content=[\"']([^\"']+)[\"'][^>]+property=[\"']og:image[\"']"]
        for p in pats {
            guard let rx = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]),
                  let m = rx.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(m.range(at: 1), in: html) else { continue }
            let raw = String(html[r]).replacingOccurrences(of: "&amp;", with: "&")
            return URL(string: raw, relativeTo: base)?.absoluteString
        }
        return nil
    }

    func ensure(_ c: Card) async {
        guard c.source == .anisama, map[c.href] == nil, !inFlight.contains(c.href), let page = URL(string: c.href) else { return }
        inFlight.insert(c.href)
        defer { inFlight.remove(c.href) }
        while active >= 4 { try? await Task.sleep(nanoseconds: 150_000_000); if Task.isCancelled { return } }
        active += 1
        defer { active -= 1 }
        var req = URLRequest(url: page, timeoutInterval: 15)
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req), !Task.isCancelled,
              let html = String(data: data.prefix(200_000), encoding: .utf8),
              let img = Self.ogImage(in: html, base: page) else { return }
        map[c.href] = img
        unsaved += 1
        if unsaved >= 10 { save() }
    }

    func save() {
        unsaved = 0
        if let d = try? JSONEncoder().encode(map) { try? d.write(to: file, options: .atomic) }
    }
}
