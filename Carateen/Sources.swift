import Foundation
import JavaScriptCore

/// Sources de contenu. La source d'un programme ou d'un épisode se déduit du NOM D'HÔTE de son URL.
enum Source: String, CaseIterable, Identifiable, Codable {
    case carateen, cartoony, arabicToons, nakanime, anisama, franime

    var id: String { rawValue }
    var label: String {
        switch self {
        case .carateen: return "Carateen"
        case .cartoony: return "Cartoony"
        case .arabicToons: return "Arabic Toons"
        case .nakanime: return "Nakanime"
        case .anisama: return "Anisama"
        case .franime: return "Franime"
        }
    }
    var defaultURL: String {
        switch self {
        case .carateen: return "https://carateen.tv/"
        case .cartoony: return "https://cartoony.net/"
        case .arabicToons: return "https://arabic-toons.com/"
        case .nakanime: return "https://nakanime.tv/"
        case .anisama: return "https://anisama.fr/catalogue/"
        case .franime: return "https://franime.fr/"
        }
    }
    /// Clé de réglage de l'URL du catalogue (« baseURL » conservée pour Carateen : réglage existant)
    var urlKey: String {
        switch self {
        case .carateen: return "baseURL"
        case .cartoony: return "baseURL.cartoony"
        case .arabicToons: return "baseURL.arabictoons"
        case .nakanime: return "baseURL.nakanime"
        case .anisama: return "baseURL.anisama"
        case .franime: return "baseURL.franime"
        }
    }
    var cacheKey: String {
        switch self {
        case .carateen: return "cards.cache"
        case .cartoony: return "cards.cache.cartoony"
        case .arabicToons: return "cards.cache.arabictoons"
        case .nakanime: return "cards.cache.nakanime"
        case .anisama: return "cards.cache.anisama"
        case .franime: return "cards.cache.franime"
        }
    }
    var baseURL: String {
        let v = UserDefaults.standard.string(forKey: urlKey) ?? ""
        return v.isEmpty ? defaultURL : v
    }

    /// Pages de catalogue : une ou plusieurs adresses séparées par un espace, une virgule ou un retour à la ligne
    var catalogURLs: [URL] { Source.parseURLs(baseURL) }

    static func parseURLs(_ text: String) -> [URL] {
        text.components(separatedBy: CharacterSet(charactersIn: " ,;\n\t"))
            .filter { !$0.isEmpty }
            .compactMap { URL(string: $0) }
    }

    /// Détection par nom d'hôte (et non par simple « contient » sur toute l'URL) ; Carateen est le choix par défaut
    static func of(_ href: String) -> Source {
        let host = (URL(string: href)?.host ?? href).lowercased()
        if host.contains("arabic-toons") { return .arabicToons }
        if host.contains("nakanime") { return .nakanime }
        if host.contains("anisama") { return .anisama }
        if host.contains("franime") { return .franime }
        if host.contains("cartoony") { return .cartoony }
        return .carateen
    }

    /// Nakanime : le lecteur est un cadre externe (Vidmoly). Pas d'extraction de flux : la page de l'épisode
    /// s'ouvre dans le navigateur intégré, où le lecteur du site fonctionne normalement.
    var playsInBrowser: Bool { self == .nakanime }
    /// Pas de téléchargement hors-ligne quand il n'y a pas de flux directement fourni
    var supportsDownload: Bool { !playsInBrowser }
    /// Le script d'extraction renvoie déjà les épisodes dans le bon ordre (saisons comprises) : pas de tri par numéro
    var scriptOrdersEpisodes: Bool { self == .nakanime || self == .anisama || self == .franime }

    // Scripts d'extraction (navigateur caché). Arabic Toons lit le HTML directement (ArabicToons.swift) : ses scripts ne servent pas.
    var readyScript: String {
        switch self {
        case .carateen: return "!!document.getElementById('allShowsGrid')"
        case .nakanime: return "document.querySelectorAll('a[href*=\"/anime/\"]').length > 2"
        case .anisama: return "document.querySelectorAll('a[href*=\"/catalogue/\"]').length > 2"
        case .franime: return "document.querySelectorAll('a[href*=\"/anime/\"]').length > 2"
        case .cartoony, .arabicToons: return "document.querySelectorAll('a img').length > 3"
        }
    }
    var loadAllScript: String { self == .carateen ? Scripts.loadAll : Scripts.cartoonyLoadAll }
    var cardsScript: String {
        switch self {
        case .carateen: return Scripts.cards
        case .nakanime: return Scripts.nakanimeCards
        case .anisama: return Scripts.cartoonyCards
        case .franime: return Scripts.cartoonyCards
        case .cartoony, .arabicToons: return Scripts.cartoonyCards
        }
    }
    var episodesScript: String {
        switch self {
        case .carateen: return Scripts.episodes
        case .nakanime: return Scripts.nakanimeEpisodes
        case .anisama:
            let l = UserDefaults.standard.string(forKey: "anisama.lang") ?? "vf"
            return "window.__anisLang='\(l == "vostfr" ? "vostfr" : "vf")';" + Scripts.anisamaEpisodes
        case .franime:
            let l = UserDefaults.standard.string(forKey: "anisama.lang") ?? "vf"
            return "window.__frLang='\(l == "vostfr" ? "vostfr" : "vf")';" + Scripts.franimeEpisodes
        case .cartoony, .arabicToons: return Scripts.cartoonyEpisodes
        }
    }
    /// Nombre minimal d'épisodes avant de considérer le résultat comme complet (sinon on attend encore)
    var episodesSettleCount: Int {
        switch self {
        case .carateen: return 4
        case .nakanime: return 1
        default: return 2
        }
    }
    /// Passes consécutives en bas de page sans nouveau programme avant d'arrêter
    var idleLimit: Int {
        switch self {
        case .carateen: return 4
        case .nakanime: return 10
        default: return 16
        }
    }
}

extension Scripts {
    /// Cartoony : extraction générique (liens avec affiche, hors menu / pied de page), cumulée entre deux appels.
    /// Le site rend sa grille en JavaScript : les sélecteurs exacts sont à affiner avec le diagnostic.
    static let cartoonyCards = #"""
    (function () {
      var store = window.__csCards = window.__csCards || {};
      var skipRx = /\/(login|signin|signup|register|account|profile|search|about|contact|privacy|terms|dmca|faq|help|live|favorites|favourites|history|watchlist|settings|assets|static|cdn-cgi)(\/|$)/i;
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (!h || h.indexOf(location.origin) !== 0) return;
        var path = h.split(/[?#]/)[0].slice(location.origin.length);
        if (path.replace(/\//g, '') === '' || skipRx.test(path)) return;
        if (a.closest('header,nav,footer')) return;

        var img = a.querySelector('img');
        var p = '';
        if (img) {
          var v = img.currentSrc || img.getAttribute('src') || img.getAttribute('data-src') || img.getAttribute('data-lazy-src') || '';
          if (!v) {
            var ss = img.getAttribute('srcset') || '';
            if (ss) v = ss.split(',')[0].trim().split(/\s+/)[0];
          }
          if (v && v.indexOf('data:') !== 0) { try { p = new URL(v, location.href).href; } catch (e) {} }
        } else {
          var bgEl = a.querySelector('[style*="background-image"]');
          var m = bgEl && (bgEl.getAttribute('style') || '').match(/url\((['"]?)(.*?)\1\)/);
          if (m && m[2]) { try { p = new URL(m[2], location.href).href; } catch (e) {} }
        }
        if (!img && !p) return;

        var t = '';
        var hd = a.querySelector('h1,h2,h3,h4,h5,h6,.line-clamp-2,.title,[class*="title" i]');
        t = clean(hd && hd.textContent);
        if (!t && img) t = clean(img.getAttribute('alt'));
        if (!t) t = clean(a.getAttribute('title') || a.getAttribute('aria-label'));
        if (!t) t = clean(a.textContent);
        if (!t) return;

        var n = 0;
        a.querySelectorAll('small,span').forEach(function (s) {
          var mm = clean(s.textContent).match(/^(\d+)\s*(حلقة|حلقات|episodes?)/i);
          if (mm && !n) n = parseInt(mm[1], 10);
        });

        var c = store[h] || (store[h] = { title: '', href: h, poster: '', category: '', episodeCount: 0 });
        if (!c.title && t) c.title = t;
        if (!c.poster && p) c.poster = p;
        if (!c.episodeCount && n) c.episodeCount = n;
      });

      var out = [];
      for (var k in store) { if (store[k].title) out.push(store[k]); }
      return JSON.stringify(out);
    })()
    """#

    /// Cartoony : clique sur un éventuel bouton « عرض المزيد » / « Load more » (jamais sur un vrai lien)
    static let cartoonyLoadAll = #"""
    (function () {
      var rx = /(عرض|إظهار|اظهار|تحميل)\s*(المزيد|الكل|جميع)|^\s*المزيد\s*$|load more|show more/i;
      var els = document.querySelectorAll('button,[role="button"],a');
      for (var i = 0; i < els.length; i++) {
        var el = els[i];
        if (el.tagName === 'A') {
          var hr = el.getAttribute('href') || '';
          if (hr && hr !== '#' && hr.indexOf('javascript:') !== 0) continue;
        }
        var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
        if (t && t.length < 40 && rx.test(t)) { el.click(); return 1; }
      }
      return 0;
    })()
    """#

    /// Cartoony : épisodes d'une page de série (liens « حلقة / episode », sinon liens enfants de la page)
    static let cartoonyEpisodes = #"""
    (function () {
      var cur = location.href.split('#')[0];
      var base = cur.split(/[?#]/)[0].replace(/\/+$/, '');
      var epRx = /حلقة|الحلقة|episode|\bep\b|\/ep[-_\/]?\d+|[?&]ep(isode)?=\d+/i;
      var t0 = window.__epT0 = window.__epT0 || Date.now();
      var seen = {}, cand = [];
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }

      // Bloc « séries similaires » (مسلسلات مشابهة) : ce ne sont pas des épisodes de cette page
      var sim = [];
      [].slice.call(document.querySelectorAll('h1,h2,h3,h4,h5,h6,div,span,p')).forEach(function (h) {
        if (h.children.length || h.textContent.length > 40 || !/مشابه|similar|related/i.test(h.textContent)) return;
        var box = h.parentElement;
        for (var d = 0; box && d < 5; d++) {
          if (box.querySelectorAll('a[href*="/watch/"]').length >= 3) break;
          box = box.parentElement;
        }
        if (box) [].slice.call(box.querySelectorAll('a[href]')).forEach(function (a) { sim.push(a); });
      });
      var sug = [], sseen = {};
      sim.forEach(function (a) {
        var h = a.href;
        if (h.indexOf(location.origin) !== 0 || sseen[h]) return;
        var im = a.querySelector('img');
        if (!im) return;
        sseen[h] = 1;
        var t = clean(im.getAttribute('alt') || a.getAttribute('aria-label') || a.getAttribute('title') || a.textContent);
        sug.push({ title: t || 'Série', href: h, poster: im.currentSrc || im.getAttribute('src') || im.getAttribute('data-src') || '' });
      });
      window.__csSuggest = sug;

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (h.indexOf(location.origin) !== 0 || seen[h] || h.split('#')[0] === cur) return;
        if (a.closest('header,nav,footer') || sim.indexOf(a) >= 0) return;

        var t = '';
        var els = a.querySelectorAll('small,span,p,h1,h2,h3,h4,h5,h6');
        for (var i = 0; i < els.length; i++) {
          var x = clean(els[i].textContent);
          if (/حلقة|episode/i.test(x)) { t = x; break; }
        }
        if (!t) t = clean(a.textContent);
        if (!t) { var im = a.querySelector('img[alt]'); t = clean(im && im.getAttribute('alt')); }
        if (!t) return;

        seen[h] = 1;
        cand.push({ title: t, href: h, ep: epRx.test(t) || epRx.test(h), child: h.indexOf(base + '/') === 0 });
      });

      var eps = cand.filter(function (c) { return c.ep; });
      if (!eps.length) eps = cand.filter(function (c) { return c.child; });
      // Écarte les épisodes d'autres séries : l'adresse doit contenir le numéro de la série
      var idm = location.pathname.match(/\/(\d+)(?:\/|$)/);
      if (idm) {
        var idRx = new RegExp('(^|[\\/=?&_-])' + idm[1] + '($|[\\/&?#_-])');
        var own = eps.filter(function (c) { return idRx.test(c.href.slice(location.origin.length)); });
        if (own.length >= 2) eps = own;
      }
      // Aucun épisode : c'est un film (la page elle-même se lit). On laisse 5 s à la liste pour s'afficher avant de conclure.
      if (!eps.length) {
        if (Date.now() - t0 < 5000) return '[]';
        return JSON.stringify([{ title: 'Film', href: cur }]);
      }
      return JSON.stringify(eps.map(function (c) { return { title: c.title, href: c.href }; }));
    })()
    """#
}

// MARK: - Nakanime

extension Scripts {
    // Motifs d'URL déduits de l'adresse d'un épisode : /anime/<id>/season/<saison>/episode/<épisode>
    // (partagés entre les scripts ci-dessous et l'auto-vérification, pour tester exactement les mêmes expressions)
    /// Fiche d'un anime : /anime/<id>, éventuellement suivi d'un seul segment (slug) — jamais /season/ ni /episode/
    static let nakanimeSeriesPattern = #"^\/anime\/(\d+)(?:\/([^\/]*))?\/?$"#
    static let nakanimeEpisodePattern = #"^\/anime\/(\d+)(?:\/[^\/]+)?\/season\/(\d+)\/episode\/(\d+)\/?$"#

    /// Nakanime : catalogue = liens vers /anime/<id> (avec affiche), hors menu et pied de page. Cumulatif entre deux appels.
    /// HYPOTHÈSE : les fiches sont des liens <a href="/anime/<id>"> contenant une image ; à confirmer avec le diagnostic.
    static let nakanimeCards = #"""
    (function () {
      var store = window.__csCards = window.__csCards || {};
      var seriesRx = /\#(nakanimeSeriesPattern)/;
      var genericRx = /^(voir|regarder|lire|watch|détails?|details?|fiche|plus d|en savoir)/i;
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }
      function good(t) { return t && t.length > 1 && !genericRx.test(t); }
      function slugTitle(s) {
        var x = s || '';
        try { x = decodeURIComponent(x); } catch (e) {}
        return x.replace(/[-_]+/g, ' ').trim().replace(/\b\w/g, function (c) { return c.toUpperCase(); });
      }
      function pathOf(h) { return h.split(/[?#]/)[0].slice(location.origin.length); }
      function idsIn(el) {
        var o = {};
        el.querySelectorAll('a[href]').forEach(function (x) {
          var mm = pathOf(x.href).match(seriesRx);
          if (mm) o[mm[1]] = 1;
        });
        return Object.keys(o).length;
      }

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (!h || h.indexOf(location.origin) !== 0) return;
        var m = pathOf(h).match(seriesRx);
        if (!m || m[2] === 'season' || m[2] === 'episode') return;
        if (a.closest('header,nav,footer')) return;

        // Carte = plus grand parent qui ne contient QUE cette fiche (le bouton « Voir la fiche » et l'affiche sont souvent des liens frères)
        var box = a, up = a.parentElement, lvl = 0;
        while (up && up !== document.body && lvl < 4 && idsIn(up) <= 1) { box = up; up = up.parentElement; lvl++; }

        var img = a.querySelector('img') || box.querySelector('img');
        var p = '';
        if (img) {
          var v = img.currentSrc || img.getAttribute('src') || img.getAttribute('data-src') || img.getAttribute('data-lazy-src') || '';
          if (!v) {
            var ss = img.getAttribute('srcset') || '';
            if (ss) v = ss.split(',')[0].trim().split(/\s+/)[0];
          }
          if (v && v.indexOf('data:') !== 0) { try { p = new URL(v, location.href).href; } catch (e) {} }
        } else {
          var bgEl = box.querySelector('[style*="background-image"]');
          var bm = bgEl && (bgEl.getAttribute('style') || '').match(/url\((['"]?)(.*?)\1\)/);
          if (bm && bm[2]) { try { p = new URL(bm[2], location.href).href; } catch (e) {} }
        }

        var hd = box.querySelector('h1,h2,h3,h4,h5,h6,[class*="title" i],[class*="name" i]');
        var t = clean(hd && hd.textContent);
        if (!good(t) && img) t = clean(img.getAttribute('alt'));
        if (!good(t)) t = clean(a.getAttribute('title') || a.getAttribute('aria-label'));
        if (!good(t)) t = clean(a.textContent);
        if (!good(t) || t.length > 120) t = '';

        var n = 0;
        var cm = clean(box.textContent).match(/(\d+)\s*(épisodes?|episodes?|eps?\b)/i);
        if (cm) n = parseInt(cm[1], 10);

        // clé préfixée : une clé purement numérique serait réordonnée par JavaScript (ordre croissant) au lieu de l'ordre du site
        var key = 'a' + m[1];
        var c = store[key] || (store[key] = { title: '', href: h.split('#')[0], poster: '', category: '', episodeCount: 0, slug: m[2] || '' });
        if (!c.title && t) c.title = t;
        if (!c.poster && p) c.poster = p;
        if (!c.episodeCount && n) c.episodeCount = n;
        if (m[2] && h.split('#')[0].length > c.href.length) c.href = h.split('#')[0];
      });

      var out = [];
      for (var k in store) {
        if (!store[k].title && store[k].slug) store[k].title = slugTitle(store[k].slug);
        if (store[k].title) out.push(store[k]);
      }
      return JSON.stringify(out);
    })()
    """#

    /// Nakanime : épisodes = liens /anime/<id>[/slug]/season/<s>/episode/<n> de la même série, triés par saison puis épisode.
    /// HYPOTHÈSE : la page de la fiche (ou d'un épisode) contient ces liens dans le HTML rendu.
    static let nakanimeEpisodes = #"""
    (function () {
      var epRx = /\#(nakanimeEpisodePattern)/;
      // fiche ouverte directement (/anime/<id>…) ou en superposition du catalogue (/catalog?overlay=%2Fanime%2F<id>%2F<slug>)
      var ov = '';
      try { ov = new URLSearchParams(location.search).get('overlay') || ''; } catch (e) {}
      var cur = location.pathname.match(/^\/anime\/(\d+)/) || ov.match(/^\/anime\/(\d+)/);
      var id = cur ? cur[1] : '';
      // Menu des saisons (« East Blue — 61 épisodes », « Alabasta — 82 épisodes »…) : lu une fois, le menu est ouvert puis refermé
      function readSeasons() {
        if (window.__csSeasons && window.__csSeasons.length) return window.__csSeasons;
        var found = [], names = {};
        document.querySelectorAll('*').forEach(function (el) {
          if (el.children.length > 6) return;
          var t = (el.innerText || '').trim();
          var m = t.match(/^([^\n]{2,80})\n+\s*(\d{1,4})\s*[ée]pisodes?$/i);
          if (m && !names[m[1]]) { names[m[1]] = 1; found.push({ name: m[1].trim(), count: parseInt(m[2], 10) }); }
        });
        if (found.length >= 2) {
          window.__csSeasons = found;
          try { document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true })); } catch (e) {}
          return found;
        }
        if (!window.__csOpened) {
          var tab = null;
          document.querySelectorAll('button,[role="tab"],a,div').forEach(function (e) {
            if (!tab && /Saisons?\s*(&|et)\s*[ÉéEe]pisodes?/i.test(e.innerText || '') && (e.innerText || '').length < 40) tab = e;
          });
          if (!tab || /\/episode\//.test(location.pathname)) return [];   // jamais de clic hors de la fiche (pages d'épisode : lecteur, « Signaler un problème »…)
          var top = tab.getBoundingClientRect().top + window.scrollY;
          var cands = Array.prototype.slice.call(document.querySelectorAll('[aria-haspopup],[role="combobox"],button,[role="button"]'));
          for (var i = 0; i < cands.length; i++) {
            var r = cands[i].getBoundingClientRect(), tx = (cands[i].innerText || '').trim();
            if (r.width > 180 && tx.length > 1 && tx.length < 60 && (r.top + window.scrollY) > top) {
              window.__csOpened = 1;
              try { cands[i].click(); } catch (e) {}
              break;
            }
          }
        }
        return [];
      }
      var seen = {}, list = [];
      function add(season, episode, href) {
        if (!isFinite(season) || !isFinite(episode) || seen[href]) return;
        seen[href] = 1;
        list.push({ season: season, episode: episode, href: href });
      }

      document.querySelectorAll('a[href]').forEach(function (a) {
        var h = a.href;
        if (!h || h.indexOf(location.origin) !== 0) return;
        var clean = h.split(/[?#]/)[0];
        var path = clean.slice(location.origin.length);
        var m = path.match(epRx);
        if (m) { if (!id || m[1] === id) add(parseInt(m[2], 10), parseInt(m[3], 10), clean); return; }
        // variante tolérante : /anime/<id>/…/episode-12 ou …/ep/12 (saison 1 par défaut)
        var g = path.match(/^\/anime\/(\d+)\/.*?(?:épisode|episode|ep)[-\/]?(\d+)/i);
        if (g && (!id || g[1] === id)) {
          var sm = path.match(/season[-\/]?(\d+)/i);
          add(sm ? parseInt(sm[1], 10) : 1, parseInt(g[2], 10), clean);
        }
      });

      // Données intégrées (JSON de l'application, liens de routeur sans <a>) : adresses d'épisodes présentes dans le code de la page
      if (!list.length && id) {
        var html = document.documentElement ? document.documentElement.innerHTML : '';
        var re = /\\?\/anime\\?\/(\d+)(?:\\?\/[^"'\s<>\\\/]+)?\\?\/season\\?\/(\d+)\\?\/episode\\?\/(\d+)/g;
        var mm;
        while ((mm = re.exec(html)) !== null) {
          if (mm[1] === id) add(parseInt(mm[2], 10), parseInt(mm[3], 10), location.origin + '/anime/' + id + '/season/' + mm[2] + '/episode/' + mm[3]);
        }
      }

      // Numérotation continue (ex. l'épisode 82 ouvre la saison 2) : le nombre annoncé dans l'onglet « Saisons & Épisodes 1181 »
      // permet de compléter la liste. Les liens réellement trouvés gardent leur adresse ; les manquants → /season/1/episode/<n>.
      var txt = document.body ? document.body.innerText : '';
      var cm = txt.match(/Saisons?\s*(?:&|et)\s*[ÉéEe]pisodes?\s*(\d{1,5})/i) || txt.match(/(\d{1,5})\s*[ÉéEe]pisodes?\b/i);
      var total = cm ? parseInt(cm[1], 10) : 0;
      var filled = false;
      var seasonInfo = readSeasons();
      window.__csTry = (window.__csTry || 0) + 1;
      // le menu s'ouvre au premier passage : on laisse quelques passages avant de se contenter du nombre total
      if (!seasonInfo.length && total > 0 && window.__csTry < 6 && !/Regarder le film/i.test(txt)) return '[]';
      if (id && seasonInfo.length >= 2) {
        var start = 1;
        var byEp = {};
        list.forEach(function (e) { byEp[e.episode] = e.href; });
        var out = [];
        seasonInfo.forEach(function (sn, idx) {
          for (var n = start; n < start + sn.count; n++) {
            var h = byEp[n] || (location.origin + '/anime/' + id + '/season/' + (idx + 1) + '/episode/' + n);
            out.push({ title: 'Épisode ' + n + ' · ' + sn.name, href: h });
          }
          start += sn.count;
        });
        return JSON.stringify(out);
      }
      if (id && total > 0 && total <= 5000) {
        var have = {};
        list.forEach(function (e) { have[e.episode] = 1; });
        for (var k = 1; k <= total; k++) {
          if (!have[k]) add(1, k, location.origin + '/anime/' + id + '/season/1/episode/' + k);
        }
        filled = true;
      }

      // Film (ou spécial) : pas d'épisodes, un bouton « Regarder le film » qui mène à /anime/<id>/watch
      if (!list.length && id && /Regarder le film/i.test(txt)) {
        return JSON.stringify([{ title: 'Film', href: location.origin + '/anime/' + id + '/watch' }]);
      }

      list.sort(function (x, y) { return (x.season - y.season) || (x.episode - y.episode); });
      if (filled) list.sort(function (x, y) { return x.episode - y.episode; });
      var seasons = {};
      list.forEach(function (e) { seasons[e.season] = 1; });
      var multi = !filled && Object.keys(seasons).length > 1;
      return JSON.stringify(list.map(function (e) {
        return { title: 'Épisode ' + e.episode + (multi ? ' · Saison ' + e.season : ''), href: e.href };
      }));
    })()
    """#

    /// Diagnostic : liens liés aux épisodes, boutons / onglets et début du texte de la page
    static let linkDump = #"""
    (function () {
      function clean(t) { return (t || '').replace(/\s+/g, ' ').trim(); }
      var as = Array.prototype.slice.call(document.querySelectorAll('a[href]'));
      var rel = as.filter(function (a) {
        return /\/anime\/|episode|saison|season/i.test(a.href) || /épisode|episode|saison|season/i.test(clean(a.textContent));
      });
      var lines = rel.slice(0, 40).map(function (a) { return clean(a.textContent).slice(0, 40) + ' → ' + a.href; });
      var btns = Array.prototype.slice.call(document.querySelectorAll('button,[role="tab"],select option')).slice(0, 20)
        .map(function (b) { return clean(b.textContent).slice(0, 30); }).filter(Boolean);
      var res = [];
      try {
        res = performance.getEntriesByType('resource').map(function (e) { return e.name; })
          .filter(function (n) { return /api|json|graphql|episode|season|anime|stream|embed/i.test(n); }).slice(0, 25);
      } catch (e) {}
      var nd = document.getElementById('__NEXT_DATA__');
      var data = nd ? ('__NEXT_DATA__ : ' + clean(nd.textContent).slice(0, 500))
                    : (window.__NUXT__ ? '__NUXT__ présent' : '');
      return JSON.stringify({
        title: document.title, anchors: as.length, related: rel.length, lines: lines, buttons: btns, res: res, data: data,
        text: clean(document.body ? document.body.innerText : '').slice(0, 400)
      });
    })()
    """#
}

// MARK: - Auto-vérification (Réglages → « Vérifier les sources »)

/// Contrôles sans réseau : routage des URL, motifs Nakanime (exécutés dans JavaScriptCore, comme dans le navigateur),
/// syntaxe de tous les scripts d'extraction, lecture des adresses de catalogue et analyse HTML d'Arabic Toons.
enum SourceSelfTest {
    static func run() -> String {
        var lines: [String] = []
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            if !ok { failures += 1 }
            lines.append((ok ? "✓ " : "✗ ") + name)
        }

        // Routage : aucune URL Nakanime ne doit retomber sur Carateen
        check("Épisode Nakanime → Nakanime", Source.of("https://nakanime.tv/anime/404/season/1/episode/1") == .nakanime)
        check("Fiche Nakanime → Nakanime", Source.of("https://nakanime.tv/anime/404") == .nakanime)
        check("www.nakanime.tv → Nakanime", Source.of("https://www.nakanime.tv/anime/404") == .nakanime)
        check("Route overlay Nakanime", Nakanime.overlayURL(for: "https://nakanime.tv/anime/404/dragon-ball-z")?.absoluteString
              == "https://nakanime.tv/catalog?overlay=%2Fanime%2F404%2Fdragon-ball-z")
        check("Écran de connexion détecté", Nakanime.isLoginWall("Bon retour. Connecte-toi… MOT DE PASSE Se connecter Créer un compte"))
        check("Anisama : og:image lue sur la fiche",
              AnisamaPosters.ogImage(in: "<meta property=\"og:image\" content=\"/uploads/covers/yuyushiki%5B1%5D.jpg\">", base: URL(string: "https://anisama.fr/catalogue/x/")!)
              == "https://anisama.fr/uploads/covers/yuyushiki%5B1%5D.jpg")
        check("Anisama : nom de fichier avec crochets encodé",
              AnisamaPosters.candidates(in: "<img src=\"/uploads/covers/zero no[1].jpg\"><meta property=\"og:image\" content=\"https://anisama.fr/logo.png\">", base: URL(string: "https://anisama.fr/catalogue/x/")!)
              == ["https://anisama.fr/uploads/covers/zero%20no%5B1%5D.jpg"])
        check("Anisama : langue lue sur la fiche",
              AnisamaPosters.langs(in: "<a href=\"/catalogue/x/saison-1/episode-1/vostfr/\">") == "vostfr"
              && AnisamaPosters.langs(in: "<a href=\"/catalogue/x/saison-1/episode-1/vf/\">") == "vf"
              && AnisamaPosters.langs(in: "/episode-1/vf/ /episode-1/vostfr/") == "both")
        check("Nom de fichier propre", DownloadManager.safeName("Toriko - Épisode 1..") == "Toriko - Épisode 1"
              && DownloadManager.safeName("Épisode 1 · Saison 1") == "Épisode 1 - Saison 1"
              && DownloadManager.safeName("A/B: C?.. - . D") == "A B C - D")
        check("Genres : titre nettoyé et traduit",
              GenreStore.searchTitle("One Piece (VF) Saison 2") == "One Piece"
              && GenreStore.frenchGenres(["Action", "Sci-Fi", "Ecchi"]) == ["Action", "Science-fiction"])
        check("Épisode Anisama : dossier de saison", Episode(title: "Épisode 3 · Saison 2", href: "https://anisama.fr/catalogue/x/saison-2/episode-3/vf/").season?.label == "Saison 2"
              && Episode(title: "Épisode 3 · Saison 2", href: "https://anisama.fr/catalogue/x/saison-2/episode-3/vf/").plainTitle == "Épisode 3")
        check("Anisama → Anisama", Source.of("https://anisama.fr/catalogue/dragon-ball-z/saison-1/episode-1/vf/") == .anisama)
        check("Anisama : série reconnue", Anisama.slug(of: "https://anisama.fr/catalogue/dragon-ball-z/") == "dragon-ball-z"
              && Anisama.slug(of: "https://anisama.fr/catalogue/dragon-ball-z/saison-1/") == nil)
        check("Anisama : sitemap", Anisama.parseSitemap("<urlset><url><loc>https://anisama.fr/catalogue/dragon-ball-z/</loc></url><url><loc>https://anisama.fr/catalogue/x/saison-1/episode-1/vf/</loc></url></urlset>").cards.count == 1)
        check("Anisama : affiche déduite du nom de la série",
              Anisama.withPoster(Card(title: "DBZ", href: "https://anisama.fr/catalogue/dragon-ball-z/")).poster == "https://anisama.fr/uploads/covers/dragon-ball-z.webp")
        check("Script navigateur caché · coupe-son : syntaxe", jsSyntaxError(Scripts.muteMedia) == nil)
        check("Saison déduite de l'adresse",
              Episode(title: "x", href: "https://anisama.fr/catalogue/a/saison-2/episode-3/vf/").season?.key == "saison-2"
              && Episode(title: "x", href: "https://nakanime.tv/anime/16/season/2/episode/62").season?.label == "Saison 2"
              && Episode(title: "Épisode 1 · Saison 2 (VOSTFR)", href: "https://anisama.fr/catalogue/a/saison-2/episode-1/vostfr/").plainTitle == "Épisode 1 (VOSTFR)")
        check("Script Anisama · épisodes : syntaxe", jsSyntaxError(Scripts.anisamaEpisodes) == nil)
        check("Carateen reste Carateen", Source.of("https://carateen.tv/watch/sp/12") == .carateen)
        check("Cartoony reste Cartoony", Source.of("https://cartoony.net/watch/1141") == .cartoony)
        check("Arabic Toons reste Arabic Toons", Source.of("https://arabic-toons.com/x-1740913514-anime-streaming.html") == .arabicToons)
        check("Nakanime : lecture dans le navigateur, sans téléchargement",
              Source.nakanime.playsInBrowser && !Source.nakanime.supportsDownload)
        check("Autres sources : lecteur intégré et téléchargement",
              Source.allCases.filter { $0 != .nakanime }.allSatisfy { !$0.playsInBrowser && $0.supportsDownload })

        // Adresses de catalogue multiples
        check("Plusieurs adresses de catalogue (espace, virgule)",
              Source.parseURLs("https://a.tv/ https://b.tv/x,https://c.tv").count == 3)

        // Motifs Nakanime évalués en JavaScript
        let ser = Scripts.nakanimeSeriesPattern, epi = Scripts.nakanimeEpisodePattern
        check("Motif fiche : /anime/404 → id 404", jsExec(ser, "/anime/404")?.dropFirst().first == "404")
        check("Motif fiche : /anime/404/mon-slug accepté", jsExec(ser, "/anime/404/mon-slug") != nil)
        check("Motif fiche : refuse un épisode", jsExec(ser, "/anime/404/season/1/episode/1") == nil)
        check("Motif fiche : refuse /anime et /animes/5", jsExec(ser, "/anime") == nil && jsExec(ser, "/animes/5") == nil)
        let e = jsExec(epi, "/anime/404/season/2/episode/13")
        check("Motif épisode : /anime/404/season/2/episode/13 → 404, 2, 13", e.map { Array($0.dropFirst()) == ["404", "2", "13"] } ?? false)
        check("Motif épisode : refuse une fiche", jsExec(epi, "/anime/404") == nil)
        let e2 = jsExec(epi, "/anime/3477/fool-night-2026/season/1/episode/5")
        check("Motif épisode avec slug : 3477, 1, 5", e2.map { Array($0.dropFirst()) == ["3477", "1", "5"] } ?? false)
        check("Script diagnostic des liens : syntaxe", jsSyntaxError(Scripts.linkDump) == nil)

        // Nakanime : adresses réelles, titres, sitemap
        check("Fiche avec slug : id 3477", Nakanime.seriesInfo("https://nakanime.tv/anime/3477/fool-night-2026")?.id == 3477)
        check("Épisode refusé comme fiche", Nakanime.seriesInfo("https://nakanime.tv/anime/404/season/1/episode/1") == nil)
        check("Titre depuis l'adresse", Nakanime.titleFromSlug("fool-night-2026") == "Fool Night 2026")
        check("« Voir la fiche » = titre générique", Nakanime.isGenericTitle("Voir la fiche") && !Nakanime.isGenericTitle("One Piece"))
        let sm = Nakanime.parseSitemap("<urlset><url><loc>https://nakanime.tv/anime/16/one-piece</loc>"
            + "<image:image><image:loc>https://nakanime.tv/img/16.jpg</image:loc></image:image></url>"
            + "<url><loc>https://nakanime.tv/anime/16/season/1/episode/1</loc></url>"
            + "<url><loc>https://nakanime.tv/anime/3477/fool-night-2026</loc></url></urlset>")
        check("Sitemap : 2 fiches (épisode ignoré), affiche lue",
              sm.cards.count == 2 && sm.cards.contains { $0.title == "One Piece" && $0.poster == "https://nakanime.tv/img/16.jpg" })
        check("Sitemap : index repéré",
              Nakanime.parseSitemap("<sitemapindex><sitemap><loc>https://nakanime.tv/sitemap-anime.xml</loc></sitemap></sitemapindex>").maps.count == 1)
        check("Fusion du catalogue : ne rétrécit pas",
              Cache.reconcile(old: (0..<10).map { Card(title: "t\($0)", href: "h\($0)") }, new: [Card(title: "c", href: "z")]).count == 11)
        check("Script Nakanime · page suivante : syntaxe", jsSyntaxError(Nakanime.nextPageScript) == nil)

        // Syntaxe de tous les scripts d'extraction
        for s in Source.allCases {
            for (name, src) in [("prêt", s.readyScript), ("tout charger", s.loadAllScript),
                                ("catalogue", s.cardsScript), ("épisodes", s.episodesScript)] {
                let err = jsSyntaxError(src)
                check("Script \(s.label) · \(name) : syntaxe", err == nil)
                if let err = err { lines.append("    \(err)") }
            }
        }

        // Arabic Toons : analyse HTML d'un extrait simulé
        let sample = "<a href=\"/sponge-bob-11-1740913514-anime-streaming.html\" title=\"Série test\"><img src=\"\"></a>"
            + "<a href=\"/film-x-38062-movies-streaming.html\" title=\"Film test\"><img src=\"/i/m.jpg\"></a>"
            + "<a href=\"/livre-books-reading.html\" title=\"Livre\">x</a>"
        let cards = ArabicToons.parseCards(sample, base: URL(string: "https://arabic-toons.com/")!)
        check("Arabic Toons : 2 programmes (série + film, sans livre)", cards.count == 2)
        check("Arabic Toons : affiche de série déduite de l'horodatage",
              cards.first?.poster == "https://www.arabic-toons.com/images/anime/cat_1740913514.jpg")

        lines.append("")
        lines.append(failures == 0 ? "Tout est correct." : "\(failures) contrôle(s) en échec.")
        return lines.joined(separator: "\n")
    }

    private static func jsExec(_ pattern: String, _ input: String) -> [String]? {
        guard let ctx = JSContext() else { return nil }
        ctx.setObject(pattern, forKeyedSubscript: "p" as NSString)
        ctx.setObject(input, forKeyedSubscript: "s" as NSString)
        guard let str = ctx.evaluateScript("(function(){ var m = new RegExp(p).exec(s); return m ? JSON.stringify(m) : ''; })()")?.toString(),
              !str.isEmpty, let d = str.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: d) as? [Any] else { return nil }
        return arr.map { "\($0)" }
    }

    /// nil si le script est syntaxiquement valide (il n'est pas exécuté)
    private static func jsSyntaxError(_ src: String) -> String? {
        guard let ctx = JSContext() else { return "JavaScriptCore indisponible" }
        ctx.setObject(src, forKeyedSubscript: "src" as NSString)
        let r = ctx.evaluateScript("(function(){ try { new Function(src); return 'ok'; } catch (e) { return 'erreur : ' + e.message; } })()")?.toString() ?? "?"
        return r == "ok" ? nil : r
    }
}
