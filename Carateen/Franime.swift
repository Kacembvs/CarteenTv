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
