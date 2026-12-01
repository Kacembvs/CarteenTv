import Foundation
import WebKit

/// Diagnostic de franime.fr : charge le site dans le navigateur caché et relève ce que l'app peut lire
/// (liens, appels réseau, lecteurs, genres) pour écrire la source sans deviner.
enum FranimeProbe {
    private static let dump = #"""
    (function () {
      var out = {};
      out.url = location.href;
      out.title = document.title;
      var seen = {}, links = [];
      document.querySelectorAll('a[href]').forEach(function (x) { var h = x.href; if (!seen[h]) { seen[h] = 1; links.push(h); } });
      out.liens = links.length + ' : ' + links.slice(0, 25).join(' ');
      out.appels = performance.getEntriesByType('resource')
        .filter(function (r) { return r.initiatorType === 'fetch' || r.initiatorType === 'xmlhttprequest'; })
        .map(function (r) { return r.name; }).slice(0, 30);
      out.iframes = Array.prototype.map.call(document.querySelectorAll('iframe'), function (f) { return f.src || f.getAttribute('data-src') || ''; });
      out.listes = Array.prototype.map.call(document.querySelectorAll('select'), function (s) {
        return Array.prototype.map.call(s.options, function (o) { return o.text + '=' + o.value; }).join(' | ');
      });
      out.boutons = Array.prototype.map.call(document.querySelectorAll('button'), function (b) { return (b.innerText || '').trim(); })
        .filter(function (t) { return t && t.length < 30; }).slice(0, 50).join(' / ');
      out.etat = [window.__NEXT_DATA__ ? '__NEXT_DATA__' : '', window.__NUXT__ ? '__NUXT__' : '',
                  document.querySelector('#__nuxt') ? '#__nuxt' : '', document.querySelector('#__next') ? '#__next' : ''].filter(Boolean).join(',');
      out.scripts = Array.prototype.map.call(document.scripts, function (s) { return s.src; }).filter(Boolean).slice(0, 12);
      return JSON.stringify(out);
    })()
    """#

    private static func pretty(_ json: String) -> String {
        guard let d = json.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return json }
        return o.keys.sorted().map { k -> String in
            let v = o[k]
            if let a = v as? [Any] { return "\(k) (\(a.count)) :\n" + a.map { "  \($0)" }.joined(separator: "\n") }
            return "\(k) : \(v ?? "")"
        }.joined(separator: "\n")
    }

    @MainActor
    static func run() async -> String {
        var report = "Franime : relevé du site\n"
        let pages: [(String, String, Bool)] = [
            ("Accueil", "https://franime.fr/", false),
            ("Fiche One Piece, saison 1 épisode 1 (VF)", "https://franime.fr/anime/one-piece?s=1&ep=1&lang=vf&anime_id=12", true)
        ]
        for (label, address, play) in pages {
            guard let url = URL(string: address) else { continue }
            let b = HiddenBrowser()
            await b.load(url, timeout: 25)
            var s = await b.poll(dump, maxWait: 14) { $0.count > 60 }
            if play {
                // appui sur « Regarder l'épisode » pour que le lecteur (iframe) se charge, puis nouveau relevé
                _ = try? await b.web.evaluateJavaScript("(function(){var b=Array.from(document.querySelectorAll('button,a')).find(function(x){return /Regarder/i.test(x.innerText||'');}); if(b){b.click();}})()")
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if let t = (try? await b.web.evaluateJavaScript(dump)) as? String { s = t }
            }
            b.close()
            report += "\n=== \(label) ===\n" + pretty(s) + "\n"
        }
        return report
    }
}

/// Franime (franime.fr) : catalogue lu dans le sitemap (/anime/<série>), épisodes lus dans le sélecteur de la fiche,
/// lecture en cliquant « Regarder l'épisode » puis en essayant les hébergeurs. Écrit sans accès au site : à vérifier avec le diagnostic.
enum Franime {
    static var lastLog: [String] = []
    /// Genres donnés par le site (champ « themes »), par adresse de série
    static var themes: [String: [String]] = [:]
    static let hosts = ["sibnet", "vidmoly", "filemoon", "uqload"]

    static func slug(of href: String) -> String? {
        guard let u = URL(string: href) else { return nil }
        let parts = u.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "anime" else { return nil }
        return parts[1]
    }

    static func parseSitemap(_ xml: String) -> (cards: [Card], maps: [String]) {
        var cards: [Card] = [], maps: [String] = []
        let rx = try? NSRegularExpression(pattern: "<loc>\\s*([^<\\s]+)\\s*</loc>")
        let ns = xml as NSString
        for m in rx?.matches(in: xml, range: NSRange(location: 0, length: ns.length)) ?? [] {
            let loc = ns.substring(with: m.range(at: 1))
            if loc.lowercased().hasSuffix(".xml") { maps.append(loc); continue }
            if let s = slug(of: loc) { cards.append(Card(title: Nakanime.titleFromSlug(s), href: loc, poster: nil)) }
        }
        return (cards, maps)
    }

    @MainActor
    static func cards(base: URL) async -> [Card] {
        lastLog = []
        guard let root = URL(string: "/", relativeTo: base)?.absoluteURL else { return [] }
        // Voie rapide : la liste complète de l'API (quelques secondes), sans parcourir de pages
        themes = [:]
        let api = harvest(await loadAPI(force: true), root: root)
        if api.count > 500 {
            var seenHref = Set<String>()
            let list = api.filter { seenHref.insert($0.href).inserted }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            GenreStore.shared.merge(themes)
            lastLog.append("API : \(list.count) séries, genres du site : \(themes.count)")
            return list
        }
        lastLog.append("API indisponible : repli sur les pages du site")
        let b = HiddenBrowser()
        defer { b.close() }
        var queue: [URL] = [URL(string: "/sitemap.xml", relativeTo: root)!.absoluteURL]
        var visited = Set<String>(), seen = Set<String>()
        var out: [Card] = []
        var files = 0
        let xmlScript = "(function(){try{var s=new XMLSerializer().serializeToString(document);if(s.indexOf('<loc')>=0)return s;}catch(e){}return document.body?document.body.innerText:'';})()"
        while !queue.isEmpty, files < 20 {
            let u = queue.removeFirst()
            guard visited.insert(u.absoluteString).inserted else { continue }
            await b.load(u, timeout: 25)
            files += 1
            let xml = (try? await b.web.evaluateJavaScript(xmlScript)) as? String ?? ""
            let p = parseSitemap(xml)
            for c in p.cards where seen.insert(c.href).inserted { out.append(c) }
            for m in p.maps { if let mu = URL(string: m), !visited.contains(mu.absoluteString) { queue.append(mu) } }
        }
        lastLog.append("Sitemap : \(files) fichier(s), \(out.count) séries")
        if out.isEmpty {
            // Repli : liens /anime/<série> de l'accueil et de pages de liste probables, adresses ramenées à la série
            var bySlug: [String: Card] = [:]
            func add(_ cs: [Card]) {
                for c in cs {
                    guard let sl = slug(of: c.href) else { continue }
                    if let old = bySlug[sl], old.href.contains("anime_id="), !c.href.contains("anime_id=") { continue }
                    var c = c
                    if let u = URL(string: c.href), var comp = URLComponents(url: u, resolvingAgainstBaseURL: false) {
                        let id = comp.queryItems?.first { $0.name == "anime_id" }
                        comp.queryItems = id.map { [$0] }
                        c.href = comp.url?.absoluteString ?? c.href
                    }
                    bySlug[sl] = c
                }
            }
            for path in ["/", "/anime", "/animes", "/catalogue", "/recherche", "/search", "/liste"] {
                guard let u = URL(string: path, relativeTo: root)?.absoluteURL else { continue }
                let before = bySlug.count
                add(await Scraper.cards(from: u))
                lastLog.append("Page \(path) : +\(bySlug.count - before) (total \(bySlug.count))")
            }
            // Appels réseau de l'accueil : on cherche une liste JSON complète
            let apiCards = await harvestAPI(root: root, browser: b)
            lastLog.append("API : \(apiCards.count) séries")
            if apiCards.isEmpty { add([]) } else {
                // La liste complète de l'API fait foi : les cartes de l'accueil (titres approximatifs) sont écartées
                bySlug = [:]
                add(apiCards)
                GenreStore.shared.merge(themes)
                lastLog.append("Genres du site : \(themes.count) séries")
            }
            out = bySlug.values.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
        return out
    }

    /// Relève les appels fetch/XHR de l'accueil, les rejoue, et cherche dans le JSON des objets { slug, titre }.
    @MainActor
    static func harvestAPI(root: URL, browser b: HiddenBrowser) async -> [Card] {
        await b.load(root, timeout: 25)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let js = "JSON.stringify(performance.getEntriesByType('resource').filter(function(r){return r.initiatorType==='fetch'||r.initiatorType==='xmlhttprequest';}).map(function(r){return r.name;}))"
        guard let raw = (try? await b.web.evaluateJavaScript(js)) as? String,
              let urls = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String] else { lastLog.append("Appels réseau : illisibles"); return [] }
        lastLog.append("Appels réseau (\(urls.count)) :")
        var cards: [Card] = []
        var seen = Set<String>()
        for u in urls.prefix(15) where seen.insert(u).inserted {
            guard let url = URL(string: u) else { continue }
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(root.absoluteString, forHTTPHeaderField: "Referer")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { lastLog.append("  ✗ \(u)"); continue }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let found = (try? JSONSerialization.jsonObject(with: data)).map { harvest($0, root: root) } ?? []
            lastLog.append("  \(code) \(data.count) o, \(found.count) séries  \(u)")
            if data.count > 1_000_000, let j = try? JSONSerialization.jsonObject(with: data) { lastLog.append("Forme :\n" + describe(j)) }
            if data.count > 1_000_000 { cards += found; try? data.write(to: apiFile, options: .atomic) }   // seule la grande liste fait foi (annonces et calendrier ne sont pas le catalogue)
        }
        return cards
    }

    static var apiFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("franime.animes.json")
    }

    /// Liste complète de l'API (disque, rafraîchie après 12 h)
    static func loadAPI(force: Bool = false) async -> [[String: Any]] {
        let fm = FileManager.default
        let age = (try? fm.attributesOfItem(atPath: apiFile.path))?[.modificationDate] as? Date
        var data = (!force && (age.map { Date().timeIntervalSince($0) < 12 * 3600 } ?? false)) ? try? Data(contentsOf: apiFile) : nil
        if data == nil, let url = URL(string: "https://api.franime.fr/api/animes") {
            var req = URLRequest(url: url, timeoutInterval: 60)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue("https://franime.fr/", forHTTPHeaderField: "Referer")
            if let (d, _) = try? await URLSession.shared.data(for: req) { data = d; try? d.write(to: apiFile, options: .atomic) }
        }
        if data == nil { data = try? Data(contentsOf: apiFile) }
        guard let data, let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        return arr
    }

    private static func present(_ v: Any?) -> Bool {
        guard let v, !(v is NSNull) else { return false }
        if let a = v as? [Any] { return !a.isEmpty }
        if let d = v as? [String: Any] { return !d.isEmpty }
        if let s = v as? String { return !s.isEmpty }
        return true
    }

    /// Épisodes de toutes les saisons, depuis l'API : …/anime/<série>?s=<saison>&ep=<n>&lang=<vf|vo>&anime_id=<id>
    static func episodes(from url: URL) async -> [Episode] {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let sl = slug(of: url.absoluteString)
        let wantId = comps?.queryItems?.first { $0.name == "anime_id" }?.value
        let all = await loadAPI()
        guard let a = all.first(where: { d in
            if let w = wantId { return "\(d["id"] ?? "")" == w }
            return (titleOf(d).map(slugify)) == sl
        }), let seasons = a["saisons"] as? [[String: Any]] else { lastLog.append("Série introuvable dans l'API"); return [] }
        let pref = (UserDefaults.standard.string(forKey: "anisama.lang") ?? "vf") == "vostfr" ? "vo" : "vf"
        let base = "https://franime.fr/anime/\(sl ?? slugify(titleOf(a) ?? ""))"
        var out: [Episode] = []
        for (si, s) in seasons.enumerated() {
            let eps = s["episodes"] as? [[String: Any]] ?? []
            for (ei, e) in eps.enumerated() {
                let lang = e["lang"] as? [String: Any]
                func has(_ k: String) -> Bool { ((lang?[k] as? [String: Any])?["lecteurs"] as? [Any])?.isEmpty == false }
                let other = pref == "vf" ? "vo" : "vf"
                let l = has(pref) ? pref : (has(other) ? other : pref)
                let href = "\(base)?s=\(si + 1)&ep=\(ei + 1)&lang=\(l)&anime_id=\(a["id"] ?? "")"
                out.append(Episode(title: "Épisode \(ei + 1)" + (l == "vo" ? " (VOSTFR)" : " (VF)"), href: href))
            }
        }
        return out
    }

    /// « As a Reincarnated Aristocrat, I’ll Use… » → « as-a-reincarnated-aristocrat-ill-use… » (schéma des adresses du site)
    static func slugify(_ t: String) -> String {
        let noApos = t.lowercased().replacingOccurrences(of: "[’'`]", with: "", options: .regularExpression)
        let folded = noApos.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en"))
        return folded.replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// Titre d'un objet : clé « title/titre/name… » (texte, ou dictionnaire de langues)
    static func titleOf(_ d: [String: Any]) -> String? {
        let keys = d.keys.sorted { a, b in
            func rank(_ k: String) -> Int { let l = k.lowercased(); return l == "title" ? 0 : l.contains("title") ? 1 : (l == "titre" || l == "name" || l == "nom") ? 2 : 9 }
            return rank(a) < rank(b)
        }
        for k in keys {
            let l = k.lowercased()
            guard l.contains("title") || l.contains("titre") || l == "name" || l == "nom" else { continue }
            if let t = d[k] as? String, !t.isEmpty { return t }
            if let m = d[k] as? [String: Any] {
                for kk in ["en", "english", "romaji", "fr", "jp"] { if let t = m[kk] as? String, !t.isEmpty { return t } }
                if let t = m.values.compactMap({ $0 as? String }).first(where: { !$0.isEmpty }) { return t }
            }
        }
        return nil
    }

    static func harvest(_ any: Any, root: URL) -> [Card] {
        var out: [Card] = []
        func walk(_ v: Any) {
            if let a = v as? [Any] { a.forEach(walk) }
            else if let d = v as? [String: Any] {
                let sl = (d["slug"] ?? d["uid"] ?? d["url"]) as? String
                var t = titleOf(d)
                // Titre en écriture japonaise : le site utilise le titre anglais (adresse et affichage)
                if let cur = t, cur.unicodeScalars.contains(where: { $0.value >= 0x2E80 }) || slugify(cur).isEmpty,
                   let tt = d["titles"] as? [String: Any],
                   let alt = (tt["en_us"] as? String) ?? (tt["en_jp"] as? String), !alt.isEmpty, !slugify(alt).isEmpty { t = alt }
                if let t {
                    let slug = (sl?.isEmpty == false && !sl!.contains(" ")) ? (sl!.hasPrefix("/") ? String(sl!.dropFirst()) : sl!) : slugify(t)
                    let id = (d["id"] as? Int).map(String.init) ?? (d["anime_id"] as? Int).map(String.init) ?? (d["id"] as? String)
                    let path = slug.hasPrefix("anime/") ? "/" + slug : "/anime/\(slug)"
                    if var comp = URLComponents(url: URL(string: path, relativeTo: root)!.absoluteURL, resolvingAgainstBaseURL: false) {
                        if let id { comp.queryItems = [URLQueryItem(name: "anime_id", value: id)] }
                        if let u = comp.url {
                            out.append(Card(title: t, href: u.absoluteString, poster: posterOf(d)))
                            if let th = d["themes"] as? [String], !th.isEmpty { themes[u.absoluteString] = th.map { GenreStore.french[$0] ?? $0 } }
                        }
                    }
                } else { d.values.forEach(walk) }
            }
        }
        walk(any)
        return out
    }

    static func posterOf(_ d: [String: Any]) -> String? {
        for (k, v) in d where ["poster", "image", "cover", "affiche", "img", "thumbnail"].contains(where: { k.lowercased().contains($0) }) {
            if let s = v as? String, s.hasPrefix("http") { return s }
            if let m = v as? [String: Any], let s = m.values.compactMap({ $0 as? String }).first(where: { $0.hasPrefix("http") }) { return s }
        }
        return nil
    }

    /// Résumé de la forme d'un JSON (clés et échantillons) pour le journal du diagnostic
    static func describe(_ v: Any, depth: Int = 0) -> String {
        let pad = String(repeating: "  ", count: depth + 2)
        if let a = v as? [Any] { return "[\(a.count)]" + (a.first.map { " " + describe($0, depth: depth) } ?? "") }
        if let d = v as? [String: Any] {
            guard depth < 6 else { return "{…\(d.count) clés}" }
            return "{\n" + d.keys.sorted().prefix(25).map { k in "\(pad)\(k): \(describe(d[k]!, depth: depth + 1))" }.joined(separator: "\n") + "\n}"
        }
        return String("\(v)".prefix(60))
    }

    /// Ordre d'essai des hébergeurs : celui choisi dans les réglages d'abord, puis les autres
    static func hostOrder() -> [String] {
        let pref = UserDefaults.standard.string(forKey: "franime.host") ?? "auto"
        return pref == "auto" ? hosts : [pref] + hosts.filter { $0 != pref }
    }

    /// Pilote la page cachée : clic sur « Regarder l'épisode », puis changement d'hébergeur toutes les ~12 s tant qu'aucun flux n'est repéré.
    @MainActor
    static func drive(_ b: HiddenBrowser, waited: Double, lang: String) async {
        let step = Int(waited * 2)
        if step % 4 == 0 {   // toutes les 2 s : choisir la langue demandée, puis (re)cliquer sur le bouton de lecture
            let label = lang == "vf" ? "VF" : "VOSTFR"
            _ = try? await b.web.evaluateJavaScript("(\(pickHost))('\(label)')")
            _ = try? await b.web.evaluateJavaScript(clickPlay)
        }
        let n = Int(waited / 12)
        if waited.truncatingRemainder(dividingBy: 12) == 0, n >= 1 {
            let order = hostOrder()
            let h = order[(n - 1) % order.count]
            let pref = UserDefaults.standard.string(forKey: "franime.host") ?? "auto"
            // En mode automatique, le premier essai laisse l'hébergeur par défaut du site
            _ = try? await b.web.evaluateJavaScript("(\(pickHost))('\(h)')")
            lastLog.append("Hébergeur essayé : \(h) (réglage : \(pref))")
        } else if waited == 0.5, let first = UserDefaults.standard.string(forKey: "franime.host"), first != "auto" {
            _ = try? await b.web.evaluateJavaScript("(\(pickHost))('\(first)')")
        }
    }

    static let clickPlay = #"""
    (function () {
      var els = [].slice.call(document.querySelectorAll('button,a,[role=button]'));
      for (var i = 0; i < els.length; i++) {
        var t = (els[i].innerText || '').trim();
        if (/regarder/i.test(t) && t.length < 40 && els[i].getClientRects().length) { els[i].click(); return 'clic'; }
      }
      return 'rien';
    })()
    """#

    static let pickHost = #"""
    function (host) {
      var rx = new RegExp('^\\s*' + host + '\\s*$', 'i');
      var sels = [].slice.call(document.querySelectorAll('select'));
      for (var i = 0; i < sels.length; i++) {
        for (var j = 0; j < sels[i].options.length; j++) {
          if (rx.test(sels[i].options[j].text) || rx.test(sels[i].options[j].value)) {
            sels[i].selectedIndex = j;
            sels[i].dispatchEvent(new Event('input', { bubbles: true }));
            sels[i].dispatchEvent(new Event('change', { bubbles: true }));
            return 'select';
          }
        }
      }
      var els = [].slice.call(document.querySelectorAll('button,a,li,[role=option],[role=menuitem],div,span'));
      var best = null;
      els.forEach(function (e) {
        if (!rx.test((e.innerText || '').trim()) || !e.getClientRects().length) return;
        if (!best || e.innerText.length <= best.innerText.length) best = e;
      });
      if (best) { best.click(); return 'clic'; }
      return 'introuvable';
    }
    """#
}

extension Scripts {
    /// Épisodes d'une fiche Franime : options du sélecteur d'épisodes. Adresse : /anime/<série>?s=<saison>&ep=<n>&lang=<vf|vostfr>&anime_id=<id>.
    /// Renvoie « [] » tant que la liste n'est pas affichée.
    static let franimeEpisodes = #"""
    (function () {
      var u = new URL(location.href);
      var s = u.searchParams.get('s') || '1';
      var id = u.searchParams.get('anime_id') || '';
      if (!id) {
        var a = document.querySelector('a[href*="anime_id="]');
        if (a) { try { id = new URL(a.href, location.href).searchParams.get('anime_id') || ''; } catch (e) {} }
      }
      var lang = window.__frLang === 'vostfr' ? 'vostfr' : 'vf';
      var best = null, bestScore = 0;
      [].slice.call(document.querySelectorAll('select')).forEach(function (el) {
        var score = [].slice.call(el.options).filter(function (o) { return /pisode|^\s*(ep\.?\s*)?\d+\s*$/i.test(o.text); }).length;
        if (score > bestScore) { best = el; bestScore = score; }
      });
      if (!best) return '[]';
      var out = [], seen = {};
      [].slice.call(best.options).forEach(function (o, i) {
        var m = (o.text || '').match(/\d+/);
        var n = m ? parseInt(m[0], 10) : (i + 1);
        if (seen[n]) return;
        seen[n] = 1;
        var href = u.origin + u.pathname + '?s=' + s + '&ep=' + n + '&lang=' + lang + (id ? '&anime_id=' + id : '');
        out.push({ title: 'Épisode ' + n, href: href });
      });
      return JSON.stringify(out);
    })()
    """#
}

/// Diagnostic générique : relève les appels réseau (fetch / XHR) d'une page, rejoue ceux en lecture (GET) et résume la forme des JSON reçus.
/// C'est ce qui a révélé l'API de Franime ; utile pour chercher une API chez les autres sources.
enum NetProbe {
    @MainActor
    static func run(_ url: URL) async -> String {
        var log: [String] = ["Page : \(url.absoluteString)"]
        let b = HiddenBrowser()
        defer { b.close() }
        await b.load(url, timeout: 30)
        for _ in 0..<3 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            _ = try? await b.web.evaluateJavaScript("window.scrollTo(0, document.body.scrollHeight)")
        }
        let js = "JSON.stringify(performance.getEntriesByType('resource').filter(function(r){return r.initiatorType==='fetch'||r.initiatorType==='xmlhttprequest';}).map(function(r){return r.name;}))"
        guard let raw = (try? await b.web.evaluateJavaScript(js)) as? String,
              let all = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String] else { return log.joined(separator: "\n") + "\nAppels réseau illisibles" }
        var seen = Set<String>()
        let urls = all.filter { seen.insert($0).inserted }
        log.append("Appels réseau (fetch/XHR) : \(urls.count)")
        var shown = 0
        for u in urls.prefix(30) {
            guard let uu = URL(string: u) else { continue }
            var req = URLRequest(url: uu, timeoutInterval: 25)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            req.setValue(url.absoluteString, forHTTPHeaderField: "Referer")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { log.append("  ✗ \(u)"); continue }
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            log.append("  \(code) \(data.count) o  \(u)")
            if code == 200, data.count > 2_000, shown < 4, let j = try? JSONSerialization.jsonObject(with: data) {
                log.append("  Forme :\n" + Franime.describe(j))
                shown += 1
            }
        }
        let frames = b.frames
        if !frames.isEmpty { log.append("Cadres (iframes) : " + frames.prefix(10).joined(separator: " | ")) }
        return log.joined(separator: "\n")
    }
}

/// Diagnostic du chiffrement : liste les scripts d'une page, les télécharge et en extrait les passages liés au déchiffrement
/// (encryptedData, decrypt, AES, importKey…), pour comprendre comment le site lit ses propres données.
enum CryptoProbe {
    @MainActor
    static func run(_ url: URL) async -> String {
        var log: [String] = ["Page : \(url.absoluteString)"]
        let b = HiddenBrowser()
        defer { b.close() }
        await b.load(url, timeout: 30)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let js = "JSON.stringify([].slice.call(document.scripts).map(function(s){return s.src;}).filter(function(x){return x;}))"
        guard let raw = (try? await b.web.evaluateJavaScript(js)) as? String,
              let srcs = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String] else { return "Scripts illisibles" }
        log.append("Scripts : \(srcs.count)")
        let keys = ["encryptedData", "decrypt", "importKey", "createDecipher", "CryptoJS", "AES-", "\"iv\""]
        var found = 0
        for s in srcs {
            guard let u = URL(string: s) else { continue }
            var req = URLRequest(url: u, timeoutInterval: 30)
            req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req), data.count < 6_000_000,
                  let text = String(data: data, encoding: .utf8) else { continue }
            var hits: [String] = []
            for k in keys {
                var from = text.startIndex
                var n = 0
                while n < 2, let r = text.range(of: k, range: from..<text.endIndex) {
                    let a = text.index(r.lowerBound, offsetBy: -220, limitedBy: text.startIndex) ?? text.startIndex
                    let e = text.index(r.upperBound, offsetBy: 320, limitedBy: text.endIndex) ?? text.endIndex
                    hits.append("[\(k)] …" + text[a..<e].replacingOccurrences(of: "\n", with: " ") + "…")
                    from = r.upperBound
                    n += 1
                }
            }
            log.append("• \(s.suffix(70)) (\(data.count / 1000) ko) : \(hits.count) passage(s)")
            if !hits.isEmpty && found < 4 { log.append(hits.prefix(5).joined(separator: "\n")); found += 1 }
        }
        return log.joined(separator: "\n")
    }
}
