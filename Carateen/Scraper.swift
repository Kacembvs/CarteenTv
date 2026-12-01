import Foundation
import WebKit
import UIKit
import AVFoundation

// MARK: - Scripts injectés

enum Scripts {
    /// Cartes de programmes sur la page d'accueil.
    /// Les cartes sont cumulées dans window.__csCards entre deux appels,
    /// car le site ne rend les cartes de la grille que lorsqu'elles sont visibles.
    static let cards = #"""
    (function () {
      var store = window.__csCards = window.__csCards || {};
      var progRx = /\/watch\/(sp\/)?\d+\/?$/i;
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (!h || h.indexOf(location.origin) !== 0 || !progRx.test(h.split(/[?#]/)[0])) return;

        var el = a.querySelector('.line-clamp-2');
        var t = clean(el && el.textContent);
        if (!t) { var im = a.querySelector('img[alt]'); t = clean(im && im.getAttribute('alt')); }
        if (!t) t = clean(a.getAttribute('title') || a.getAttribute('aria-label'));

        var p = '';
        var img = a.querySelector('img.show-card-bg') || a.querySelector('img:not([src*="logo"])');
        if (img) {
          var v = img.currentSrc || img.getAttribute('src') || img.getAttribute('data-src') || '';
          if (!v) {
            var ss = img.getAttribute('srcset') || '';
            if (ss) v = ss.split(',')[0].trim().split(/\s+/)[0];
          }
          if (v && v.indexOf('data:') !== 0) {
            try { p = new URL(v, location.href).href; } catch (e) {}
          }
        }

        var cat = '';
        a.querySelectorAll('.show-card-collapsable-optional small').forEach(function (s) {
          var x = clean(s.textContent);
          if (x && x !== '•') cat += (cat ? ' • ' : '') + x;
        });
        var n = 0;
        a.querySelectorAll('small').forEach(function (s) {
          var m = clean(s.textContent).match(/^(\d+)\s*حلقة/);
          if (m && !n) n = parseInt(m[1], 10);
        });

        var c = store[h] || (store[h] = { title: '', href: h, poster: '', category: '', episodeCount: 0 });
        if (!c.title && t) c.title = t;
        if (!c.poster && p) c.poster = p;
        if (!c.category && cat) c.category = cat;
        if (!c.episodeCount && n) c.episodeCount = n;
      });

      var out = [];
      for (var k in store) { if (store[k].title) out.push(store[k]); }
      return JSON.stringify(out);
    })()
    """#

    /// Clique sur « إظهار جميع الأعمال » s'il est présent
    static let loadAll = #"""
    (function () {
      var b = document.getElementById('loadAllButton');
      if (b) { b.click(); return 1; }
      return 0;
    })()
    """#

    /// Liste d'épisodes sur une page de série : liens /watch/sp/<série>/<épisode>
    static let episodes = #"""
    (function () {
      var seen = {}, out = [];
      var rx = /\/watch\/(?:sp\/)?(\d+)\/(\d+)/;
      var cur = (location.pathname.match(/\/watch\/(?:sp\/)?(\d+)/) || [])[1];
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (h.indexOf(location.origin) !== 0 || seen[h]) return;
        var m = h.match(rx);
        if (!m || m[1] !== cur) return;

        var t = '';
        var els = a.querySelectorAll('small,span,p,h1,h2,h3,h4,h5,h6');
        for (var i = 0; i < els.length; i++) {
          var x = clean(els[i].textContent);
          if (/حلقة|episode/i.test(x)) { t = x; break; }
        }
        if (!t) t = clean(a.textContent);
        if (!t) return;

        seen[h] = 1;
        out.push({ title: t, href: h });
      });
      return JSON.stringify(out);
    })()
    """#

    /// Déclenche la lecture et intercepte les flux vidéo (.m3u8 / .mp4 / sources vidéo)
    static let sniffer = #"""
    (function () {
      if (window.__cs) return; window.__cs = true;
      var mediaRx = /\.(m3u8|mp4|webm|mkv|mov)(\?|#|$)|videoplayback/i;

      function post(u) {
        try {
          window.webkit.messageHandlers.sniff.postMessage({
            url: u,
            page: location.href
          });
        } catch (e) {}
      }

      function check(u) {
        try {
          if (typeof u !== 'string' || !u || u.indexOf('blob:') === 0 || u.indexOf('javascript:') === 0) return;
          var abs = new URL(u, location.href).href;
          if (mediaRx.test(abs)) {
            window.__csFound = true;
            post(abs);
          }
        } catch (e) {}
      }

      var of = window.fetch;
      if (of) {
        window.fetch = function (i) {
          try { check(typeof i === 'string' ? i : (i && i.url)); } catch (e) {}
          return of.apply(this, arguments);
        };
      }

      var ox = XMLHttpRequest.prototype.open;
      XMLHttpRequest.prototype.open = function (m, u) {
        check(u);
        return ox.apply(this, arguments);
      };

      function triggerClick(el) {
        if (!el) return;
        try {
          var r = el.getBoundingClientRect();
          var cx = r.left + r.width / 2;
          var cy = r.top + r.height / 2;
          ['pointerdown', 'mousedown', 'mouseup', 'click'].forEach(function (ev) {
            el.dispatchEvent(new MouseEvent(ev, { bubbles: true, cancelable: true, clientX: cx, clientY: cy }));
          });
          if (typeof el.click === 'function') el.click();
        } catch (e) {}
      }

      var clickedVideo = false;

      setInterval(function () {
        document.querySelectorAll('video,source').forEach(function (v) {
          check(v.currentSrc);
          check(v.src);
          if (v.tagName === 'VIDEO') {
            if (!clickedVideo) {
              clickedVideo = true;
              triggerClick(v);
            }
            if (v.paused) {
              v.muted = true;
              var p = v.play();
              if (p && p.catch) p.catch(function () {});
            }
          }
        });

        var playSelectors = [
          '.vjs-big-play-button',
          '.jw-icon-display',
          '.plyr__control--overlaid',
          '[aria-label*="Play" i]',
          '[title*="Play" i]',
          '.play-button',
          '.btn-play',
          '.play',
          '#play',
          'button[class*="play" i]',
          'div[class*="play" i]'
        ];
        document.querySelectorAll(playSelectors.join(',')).forEach(function (b) {
          if (!b.dataset.__csClicked) {
            b.dataset.__csClicked = '1';
            triggerClick(b);
          }
        });
        // Cadres (iframes) : adresse remontée pour le diagnostic, et traitée comme vidéo si c'est un fichier
        document.querySelectorAll('iframe[src]').forEach(function (f) {
          if (f.dataset.__csFr) return;
          f.dataset.__csFr = '1';
          try {
            var fu = new URL(f.getAttribute('src'), location.href).href;
            window.webkit.messageHandlers.sniff.postMessage({ url: fu, page: location.href, kind: 'frame' });
            check(fu);
          } catch (e) {}
        });
        // Sélecteurs de lecteur (ex. Arabic Toons : « المشغل 1 / 2 / 3 ») : on essaie le suivant toutes les 7 s tant que rien n'est trouvé
        if (window.top === window && !window.__csFound) {
          window.__csTick = (window.__csTick || 0) + 1;
          var idx = Math.floor(window.__csTick * 0.6 / 7);
          var prx = /^المشغل\s*[0-9١-٣]+$/;
          var btns = [];
          document.querySelectorAll('button,a,li,span,div,label').forEach(function (b) {
            var t = (b.textContent || '').replace(/\s+/g, ' ').trim();
            if (!prx.test(t)) return;
            for (var i = 0; i < b.children.length; i++) {
              if (prx.test((b.children[i].textContent || '').replace(/\s+/g, ' ').trim())) return;
            }
            btns.push(b);
          });
          var target = btns[idx];
          if (target && !target.dataset.__csPl) {
            target.dataset.__csPl = '1';
            triggerClick(target);
            var c = target.closest('button,a,li,[onclick]');
            if (c && c !== target) triggerClick(c);
          }
        }
      }, 600);
    })();
    """#
}

// MARK: - Navigateur invisible

@MainActor
final class HiddenBrowser: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let web: WKWebView
    private let ucc: WKUserContentController
    private var loadCont: CheckedContinuation<Void, Never>?
    var sniffed: [(url: String, page: String)] = []
    var frames: [String] = []
    private let created = Date()
    private static var live: [HiddenBrowser] = []

    /// Ferme les navigateurs cachés restés ouverts trop longtemps (sécurité)
    private static func sweep() {
        for b in live where Date().timeIntervalSince(b.created) > 120 { b.close() }
    }

    override init() {
        let ucc = WKUserContentController()
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        // Lecture automatique permise seulement SANS son : une vidéo muette n'active pas la session audio, donc iOS
        // n'ouvre pas son panneau « Carateen / sortie audio » (WebKit le demande pour toute vidéo longue avec du son)
        cfg.mediaTypesRequiringUserActionForPlayback = .audio
        cfg.allowsAirPlayForMediaPlayback = false      // jamais de sélecteur de sortie audio déclenché par la page cachée
        cfg.userContentController = ucc
        self.ucc = ucc
        self.web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 640), configuration: cfg)
        super.init()
        ucc.addUserScript(WKUserScript(source: Scripts.sniffer, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        // Le lecteur de la page cachée démarre tout seul pour qu'on voie le flux : on le coupe (le son et le panneau
        // « Lecture en cours / sortie audio » d'iOS viennent de là)
        ucc.addUserScript(WKUserScript(source: Scripts.muteMedia, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.add(self, name: "sniff")
        web.navigationDelegate = self
        web.alpha = 0.01
        web.isUserInteractionEnabled = false
        let win = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        // Placé derrière le contenu de l'app : jamais visible, mais toujours « à l'écran » pour WebKit
        win?.insertSubview(web, at: 0)
        HiddenBrowser.sweep()
        HiddenBrowser.live.append(self)
    }

    func close() {
        HiddenBrowser.live.removeAll { $0 === self }
        web.setAllMediaPlaybackSuspended(true)
        web.stopLoading()
        web.load(URLRequest(url: URL(string: "about:blank")!))
        ucc.removeScriptMessageHandler(forName: "sniff")
        ucc.removeAllUserScripts()
        web.removeFromSuperview()
    }

    func load(_ url: URL, timeout: TimeInterval = 20) async {
        web.load(URLRequest(url: url))
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            loadCont = c
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishLoad() }
        }
    }

    private func finishLoad() {
        loadCont?.resume()
        loadCont = nil
    }

    func cookieHeader(for targetURL: URL) async -> String? {
        let cookies = await web.configuration.websiteDataStore.httpCookieStore.allCookies()
        guard let host = targetURL.host?.lowercased() else { return nil }
        let matched = cookies.filter { cookie in
            let domain = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
            return host == domain || host.hasSuffix("." + domain)
        }
        guard !matched.isEmpty else { return nil }
        return matched.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// Exécute le script jusqu'à ce que le résultat soit stable et valide (les pages sont rendues en JavaScript)
    func poll(_ script: String, maxWait: Double, ok: (String) -> Bool) async -> String {
        var last = "[]"
        var stable = 0
        let end = Date().addingTimeInterval(maxWait)
        while Date() < end {
            _ = try? await web.evaluateJavaScript("window.scrollTo(0, document.body.scrollHeight)")
            if let s = (try? await web.evaluateJavaScript(script)) as? String {
                if ok(s) && s == last { stable += 1; if stable >= 2 { return s } } else { stable = 0 }
                last = s
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        return last
    }

    /// Attend la grille du catalogue, clique « tout afficher », puis défile par petits pas
    /// pour déclencher le rendu paresseux du site, en cumulant les cartes trouvées.
    func collectCards(source: Source = .carateen, maxSeconds: Double = 300) async -> String {
        for _ in 0..<20 {
            if let ok = (try? await web.evaluateJavaScript(source.readyScript)) as? Bool, ok { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        var last = "[]"
        var lastCount = -1
        var idle = 0
        let end = Date().addingTimeInterval(maxSeconds)
        while Date() < end {
            _ = try? await web.evaluateJavaScript(source.loadAllScript)
            _ = try? await web.evaluateJavaScript("window.scrollBy(0, Math.max(300, window.innerHeight * 0.7))")
            try? await Task.sleep(nanoseconds: 450_000_000)
            if let s = (try? await web.evaluateJavaScript(source.cardsScript)) as? String { last = s }
            let count = ((try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [Any])?.count ?? 0
            let atBottom = ((try? await web.evaluateJavaScript(
                "window.scrollY + window.innerHeight >= document.documentElement.scrollHeight - 8")) as? Bool) ?? false
            if atBottom && count == lastCount { idle += 1 } else { idle = 0 }
            lastCount = count
            if idle >= source.idleLimit { break }
        }
        return last
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoad() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoad() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoad() }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let d = message.body as? [String: Any], let u = d["url"] as? String else { return }
        let p = d["page"] as? String ?? ""
        if (d["kind"] as? String) == "frame" {
            if !frames.contains(u) { frames.append(u) }
            return
        }
        if !sniffed.contains(where: { $0.url == u }) { sniffed.append((u, p)) }
    }
}

// MARK: - API

@MainActor
enum Scraper {
    static var lastCandidates: [String] = []
    static var lastFrames: [String] = []

    static func decodeCards(from json: String) -> [Card] {
        guard let d = json.data(using: .utf8),
              let arr = try? JSONDecoder().decode([Card].self, from: d) else { return [] }
        return arr.filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    static func appendUnique(_ incoming: [Card], into all: inout [Card], seen: inout Set<String>) {
        for var c in incoming {
            if seen.insert(c.href).inserted {
                if let p = c.poster, p.isEmpty { c.poster = nil }
                if let k = c.category, k.isEmpty { c.category = nil }
                if let n = c.episodeCount, n <= 0 { c.episodeCount = nil }
                all.append(c)
            }
        }
    }

    static func cards(from url: URL) async -> [Card] {
        let source = Source.of(url.absoluteString)
        if source == .arabicToons { return await ArabicToons.cards(base: url) }
        let b = HiddenBrowser()
        defer { b.close() }
        await b.load(url)
        let json = await b.collectCards(source: source)
        var all: [Card] = []
        var seen = Set<String>()
        appendUnique(decodeCards(from: json), into: &all, seen: &seen)
        return all
    }

    /// Catalogue complet d'une source : une ou plusieurs pages (réglage), sans doublons
    static func catalog(for s: Source) async -> [Card] {
        if s == .nakanime { return await Nakanime.fullCatalog(s.catalogURLs) }
        if s == .anisama, let u = s.catalogURLs.first { return await Anisama.cards(base: u) }
        if s == .franime, let u = s.catalogURLs.first { return await Franime.cards(base: u) }
        var out: [Card] = []
        var seen = Set<String>()
        let urls = s.catalogURLs
        for (k, url) in urls.enumerated() {
            await Activity.shared.sub(Double(k) / Double(max(urls.count, 1)), "\(s.label) · page \(k + 1)/\(urls.count)…")
            for c in await cards(from: url) where seen.insert(c.href).inserted { out.append(c) }
        }
        return out
    }

    /// Épisodes d'une fiche ; pour une série regroupée (parties arabes), ceux de toutes les parties, marqués « Saison N »
    static func episodes(for card: Card) async -> [Episode] {
        guard let parts = PartGroups.parts[card.href] else {
            guard let u = URL(string: card.href) else { return [] }
            return await episodes(from: u)
        }
        var out: [Episode] = []
        for p in parts {
            guard let u = URL(string: p.href) else { continue }
            var es = await episodes(from: u)
            for i in es.indices { es[i].part = p.label }
            out += es
        }
        return out
    }

    static func episodes(from url: URL) async -> [Episode] {
        let source = Source.of(url.absoluteString)
        if source == .arabicToons { return await ArabicToons.episodes(from: url) }
        if source == .nakanime { return await nakanimeEpisodes(from: url) }
        if source == .franime { return await Franime.episodes(from: url) }
        let b = HiddenBrowser()
        defer { b.close() }
        await Activity.episodes.sub(0.1, "Ouverture de la page \(source.label)…")
        await b.load(url)
        await Activity.episodes.sub(0.45, "Page chargée · recherche des épisodes…")
        // On attend qu'au moins un épisode soit réellement présent (la longueur du JSON « [] » ne compte pas)
        let s = await b.poll(source.episodesScript, maxWait: source == .nakanime ? 25 : 12) { json in
            (((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Any])?.count ?? 0) >= 1
        }
        if source == .cartoony,
           let sg = (try? await b.web.evaluateJavaScript("JSON.stringify(window.__csSuggest||[])")) as? String {
            Suggestions.set(url.absoluteString, json: sg)
        }
        let n = ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [Any])?.count ?? 0
        await Activity.episodes.sub(0.95, n > 0 ? "\(n) épisodes trouvés" : "Aucun épisode trouvé")
        guard let d = s.data(using: .utf8), var arr = try? JSONDecoder().decode([Episode].self, from: d) else { return [] }
        if !source.scriptOrdersEpisodes, arr.count > 1, arr.allSatisfy({ $0.number != nil }) {
            arr.sort { ($0.number ?? 0) < ($1.number ?? 0) }
        }
        return arr
    }

    /// Nakanime : la fiche s'ouvre sans compte en superposition du catalogue. On essaie d'abord cette route,
    /// puis l'adresse directe ; si l'écran de connexion apparaît, on le signale dans le journal de diagnostic.
    static func nakanimeEpisodes(from url: URL) async -> [Episode] {
        var routes: [URL] = []
        if let o = Nakanime.overlayURL(for: url.absoluteString) { routes.append(o) }
        routes.append(url)
        var log: [String] = []
        for r in routes {
            let b = HiddenBrowser()
            b.web.customUserAgent = userAgent
            await b.load(r)
            let s = await b.poll(Source.nakanime.episodesScript, maxWait: 25) { json in
                (((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [Any])?.count ?? 0) >= 1
            }
            let text = ((try? await b.web.evaluateJavaScript("(document.body&&document.body.innerText||'').slice(0,600)")) as? String) ?? ""
            b.close()
            if let d = s.data(using: .utf8), let arr = try? JSONDecoder().decode([Episode].self, from: d), !arr.isEmpty {
                log.append("OK \(arr.count) épisodes via \(r.absoluteString)")
                await MainActor.run { Nakanime.lastEpisodesLog = log }
                return arr
            }
            if Nakanime.isChallenge(text) {
                log.append("Vérification anti-robot Cloudflare via \(r.absoluteString)")
                break
            }
            log.append((Nakanime.isLoginWall(text) ? "Écran de connexion" : "0 épisode") + " via \(r.absoluteString)")
        }
        await MainActor.run { Nakanime.lastEpisodesLog = log }
        return []
    }

    static var lastProbeLog: [String] = []

    private static func looksLikeAd(_ u: String) -> Bool {
        let l = u.lowercased()
        return ["/ads/", "/ad/", "advert", "banner", "preroll", "pre-roll", "promo", "doubleclick", "googlesyndication"]
            .contains { l.contains($0) }
    }

    /// Durée en secondes si AVPlayer sait lire ce lien (avec les mêmes en-têtes que le lecteur), sinon nil
    private static func probe(_ url: URL, referer: String, cookies: String?) async -> Double? {
        var headers = ["User-Agent": userAgent, "Referer": referer]
        if let c = cookies, !c.isEmpty { headers["Cookie"] = c }
        let asset = AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers,
                                                   AVURLAssetHTTPUserAgentKey: userAgent])
        return await withTaskGroup(of: Double?.self) { g -> Double? in
            g.addTask {
                guard let ok = try? await asset.load(.isPlayable), ok,
                      let d = try? await asset.load(.duration) else { return nil }
                return d.isIndefinite ? 99999 : (d.seconds.isFinite ? max(d.seconds, 0) : 0)
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                return nil
            }
            let first = await g.next() ?? nil
            g.cancelAll()
            return first
        }
    }

    static func stream(for url: URL) async -> Stream? {
        let b = HiddenBrowser()
        defer { b.close() }
        // Les liens d'Arabic Toons contiennent un jeton lié au User-Agent : le navigateur caché doit avoir
        // exactement celui que le lecteur enverra ensuite
        if Source.of(url.absoluteString) == .arabicToons { b.web.customUserAgent = userAgent }
        await b.load(url)

        lastProbeLog = []
        var checked = Set<String>()
        var shortClip: (url: URL, referer: String, cookies: String?)?
        var waited = 0.0
        let franime = Source.of(url.absoluteString) == .franime
        let maxWait = franime ? 55.0 : 30.0
        while waited < maxWait {
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 0.5
            if franime && b.sniffed.isEmpty {
                let lang = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "lang" }?.value ?? "vf"
                await Franime.drive(b, waited: waited, lang: lang == "vf" ? "vf" : "vostfr")
            }
            lastCandidates = b.sniffed.map { $0.url }
            lastFrames = b.frames
            if !b.sniffed.isEmpty { b.web.pauseAllMediaPlayback { } }   // flux repéré : la page cachée n'a plus à lire quoi que ce soit

            // Chaque nouveau lien est testé : on garde le premier que AVPlayer sait lire et qui dure ≥ 1 min (écarte pubs et extraits)
            let fresh = b.sniffed.filter { !checked.contains($0.url) }
            let ordered = fresh.filter { $0.url.lowercased().contains(".m3u8") }
                + fresh.filter { !$0.url.lowercased().contains(".m3u8") }
            for hit in ordered {
                checked.insert(hit.url)
                guard !looksLikeAd(hit.url), let u = URL(string: hit.url) else {
                    lastProbeLog.append("– ignoré  \(hit.url)")
                    continue
                }
                let ref = hit.page.isEmpty ? url.absoluteString : hit.page
                let cookies = await b.cookieHeader(for: u)
                if let d = await probe(u, referer: ref, cookies: cookies) {
                    lastProbeLog.append("✓ \(Int(d)) s  \(hit.url)")
                    if d >= 60 { return Stream(url: u, referer: ref, cookieHeader: cookies) }
                    if shortClip == nil { shortClip = (u, ref, cookies) }
                } else {
                    lastProbeLog.append("✗ illisible  \(hit.url)")
                }
            }
            if shortClip != nil && waited >= 18 { break }
        }

        if let s = shortClip { return Stream(url: s.url, referer: s.referer, cookieHeader: s.cookies) }
        // Aucun lien confirmé : ancien choix (le lecteur ouvrira la page du site s'il échoue)
        let hit = b.sniffed.first { $0.url.lowercased().contains(".m3u8") }
            ?? b.sniffed.first { $0.url.lowercased().contains(".mp4") }
            ?? b.sniffed.first
        guard let h = hit, let u = URL(string: h.url) else { return nil }
        let cookies = await b.cookieHeader(for: u)
        return Stream(url: u, referer: h.page.isEmpty ? url.absoluteString : h.page, cookieHeader: cookies)
    }

    /// Diagnostic : ce que la page contient comme liens liés aux épisodes, boutons et texte (après chargement et défilement)
    static func linkDump(_ url: URL) async -> String {
        let b = HiddenBrowser()
        defer { b.close() }
        var url = url
        if Source.of(url.absoluteString) == .nakanime, let o = Nakanime.overlayURL(for: url.absoluteString) {
            url = o
            b.web.customUserAgent = userAgent
        }
        await b.load(url)
        for _ in 0..<8 {
            _ = try? await b.web.evaluateJavaScript("window.scrollTo(0, document.body.scrollHeight)")
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        guard let json = (try? await b.web.evaluateJavaScript(Scripts.linkDump)) as? String,
              let d = json.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return "Page illisible." }
        var out = "Titre de la page : \(o["title"] as? String ?? "-")\nLiens : \(o["anchors"] ?? 0) (liés aux épisodes : \(o["related"] ?? 0))"
        out += "\n" + ((o["lines"] as? [String]) ?? []).map { "• " + $0 }.joined(separator: "\n")
        out += "\nBoutons / onglets : " + ((o["buttons"] as? [String]) ?? []).joined(separator: " | ")
        out += "\nRequêtes de la page :\n" + ((o["res"] as? [String]) ?? []).map { "• " + $0 }.joined(separator: "\n")
        out += "\nDonnées intégrées : \(o["data"] as? String ?? "")"
        out += "\nDébut du texte : \(o["text"] as? String ?? "")"
        return out
    }

    static func html(of url: URL) async -> String {
        let b = HiddenBrowser()
        defer { b.close() }
        await b.load(url)
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        return ((try? await b.web.evaluateJavaScript("document.documentElement.outerHTML")) as? String) ?? ""
    }
}


extension Scripts {
    /// Coupe le son de tout élément audio / vidéo de la page cachée, sans empêcher la lecture (les requêtes du flux restent visibles)
    static let muteMedia = #"""
    (function () {
      try {
        function mute(el) { try { el.muted = true; el.defaultMuted = true; el.setAttribute('muted', ''); el.volume = 0; } catch (x) {} }
        new MutationObserver(function (ms) {
          ms.forEach(function (m) { m.addedNodes.forEach(function (n) {
            if (n.nodeType !== 1) return;
            if (n.matches && n.matches('video,audio')) mute(n);
            if (n.querySelectorAll) n.querySelectorAll('video,audio').forEach(mute);
          }); });
        }).observe(document, { childList: true, subtree: true });
        var origCreate = document.createElement;
        document.createElement = function (t) { var el = origCreate.apply(document, arguments); if (/^(video|audio)$/i.test(t)) mute(el); return el; };
        var P = HTMLMediaElement.prototype, orig = P.play;
        P.play = function () { try { this.muted = true; this.volume = 0; } catch (e) {} return orig.apply(this, arguments); };
        document.addEventListener('play', function (e) { try { e.target.muted = true; e.target.volume = 0; } catch (x) {} }, true);
        document.addEventListener('volumechange', function (e) { try { if (!e.target.muted) e.target.muted = true; } catch (x) {} }, true);
      } catch (e) {}
    })();
    """#
}
