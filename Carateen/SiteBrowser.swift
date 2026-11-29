import SwiftUI
import WebKit

/// Session de navigateur intégré (sources dont le lecteur est un cadre externe, ex. Nakanime)
struct SiteSession: Identifiable {
    let id = UUID()
    var url: URL
    var title: String = ""
    var episodes: [Episode] = []
    /// adresse de la fiche : si présente, la liste d'épisodes lue dans la page visible est enregistrée sous cette clé
    var cacheKey: String?
    var showHref: String = ""
    var poster: String?
}

/// WKWebView du site : bloque les fenêtres publicitaires (popups) et les navigations de la page principale
/// vers un autre domaine que celui du site (ex. la page de pub qui s'ouvre au clic sur Lecture).
/// Les lecteurs externes (Vidmoly, Voe…) restent chargés normalement dans leurs cadres.
struct SiteWebView: UIViewRepresentable {
    let url: URL
    let host: String
    @Binding var blocked: Int
    @Binding var current: URL?
    @Binding var loading: Bool
    var cacheKey: String? = nil
    var onEpisodes: (Int) -> Void = { _ in }
    var onProgress: (String, Double) -> Void = { _, _ in }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.defaultWebpagePreferences.allowsContentJavaScript = true
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
        // Page d'épisode : en-tête, menus et pied de page du site masqués, lecteur sur toute la largeur (mise en forme seulement)
        let css = "header,nav,footer,[class*=navbar],[class*=Navbar]{display:none!important}body{margin:0!important;background:#000!important}iframe{width:100vw!important;max-width:100vw!important}"
        let js = "(function(){if(!/\\/episode\\//.test(location.pathname))return;var s=document.createElement('style');s.textContent='\(css)';(document.head||document.documentElement).appendChild(s);})();"
        cfg.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        let w = WKWebView(frame: .zero, configuration: cfg)
        w.customUserAgent = userAgent
        w.navigationDelegate = context.coordinator
        w.uiDelegate = context.coordinator
        w.allowsBackForwardNavigationGestures = true
        w.isOpaque = false
        w.backgroundColor = .black
        w.scrollView.backgroundColor = .black
        w.load(URLRequest(url: url))
        context.coordinator.lastLoaded = url
        return w
    }

    func updateUIView(_ w: WKWebView, context: Context) {
        if context.coordinator.lastLoaded != url {
            context.coordinator.lastLoaded = url
            w.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: SiteWebView
        var lastLoaded: URL?
        init(_ p: SiteWebView) { parent = p }

        private func sameSite(_ h: String?) -> Bool {
            guard let h = h?.lowercased() else { return true }
            let base = parent.host.lowercased().replacingOccurrences(of: "www.", with: "")
            return h == base || h.hasSuffix("." + base) || h == "www." + base
        }

        // Fenêtres publicitaires : jamais ouvertes
        func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration,
                     for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            DispatchQueue.main.async { self.parent.blocked += 1 }
            return nil
        }

        func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Seule la page principale est filtrée : les cadres des lecteurs vidéo gardent leur domaine
            if a.targetFrame?.isMainFrame ?? false, let u = a.request.url, u.scheme?.hasPrefix("http") == true,
               !sameSite(u.host) {
                DispatchQueue.main.async { self.parent.blocked += 1 }
                decisionHandler(.cancel)
                return
            }
            if a.targetFrame == nil { decisionHandler(.cancel); return }
            decisionHandler(.allow)
        }

        func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) {
            DispatchQueue.main.async { self.parent.loading = true; self.parent.onProgress("Chargement de la page du site…", 0.1) }
        }
        private var generation = 0

        func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
            DispatchQueue.main.async { self.parent.loading = false; self.parent.current = w.url }
            guard let key = parent.cacheKey, !((w.url?.path.contains("/episode/") ?? false) || (w.url?.path.hasSuffix("/watch") ?? false)) else { return }   // la lecture de la liste ne tourne jamais sur une page d'épisode
            // Page réellement affichée (vérification Cloudflare passée par l'utilisateur) : on y lit la liste d'épisodes
            generation += 1
            let g = generation
            Task { @MainActor in
                self.parent.onProgress("Page chargée, lecture des épisodes…", 0.3)
                for i in 0..<20 {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    if g != self.generation { return }
                    self.parent.onProgress("Lecture des épisodes… (\(i + 1)/20)", 0.3 + 0.7 * Double(i + 1) / 20)
                    guard let json = (try? await w.evaluateJavaScript(Scripts.nakanimeEpisodes)) as? String,
                          let d = json.data(using: .utf8),
                          let arr = try? JSONDecoder().decode([Episode].self, from: d), !arr.isEmpty else { continue }
                    Cache.saveEpisodes(arr, key)
                    self.parent.onProgress("\(arr.count) épisodes trouvés", 1)
                    self.parent.onEpisodes(arr.count)
                    return
                }
                self.parent.onProgress("Rien trouvé. Si une vérification apparaît dans l'aperçu, touche-la.", 1)
            }
        }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) {
            DispatchQueue.main.async { self.parent.loading = false }
        }
    }
}

/// Navigateur intégré plein écran : épisode précédent / suivant, liste des épisodes, ouverture dans Safari
struct SiteBrowserCover: View {
    @State var session: SiteSession
    @Environment(\.dismiss) private var dismiss
    @State private var blocked = 0
    @State private var current: URL?
    @State private var loading = true
    @State private var showList = false
    @State private var found = 0
    @State private var barHidden = false
    @State private var lastKey: String?

    /// Reprise (« Reprendre » sur la fiche), épisode précédent marqué vu, paysage automatique sur une page d'épisode
    private func handle(_ url: URL?) {
        guard let u = url else { return }
        let isEpisode = u.path.contains("/episode/") || u.path.hasSuffix("/watch")
        Orientation.set(isEpisode ? .landscape : .portrait)
        guard isEpisode, let ep = session.episodes.first(where: { u.absoluteString.hasPrefix($0.href) }) else { return }
        if let last = lastKey, last != ep.id { Library.shared.markWatched(last) }
        lastKey = ep.id
        Library.shared.noteWebEpisode(key: ep.id, title: ep.title, show: session.title,
                                      showHref: session.showHref.isEmpty ? (session.cacheKey ?? "") : session.showHref,
                                      poster: session.poster)
    }

    private var index: Int? {
        let c = (current ?? session.url).absoluteString
        return session.episodes.firstIndex { c.hasPrefix($0.href) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !barHidden {
            HStack(spacing: 14) {
                Button { dismiss() } label: { Image(systemName: "xmark").font(.headline) }
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.title.isEmpty ? (session.url.host ?? "") : session.title)
                        .font(.subheadline.bold()).lineLimit(1)
                    if found > 0 {
                        Text("\(found) épisodes enregistrés").font(.caption2).foregroundStyle(.green)
                    } else if session.cacheKey != nil && !loading {
                        Text("Lecture de la liste des épisodes…").font(.caption2).foregroundStyle(.orange)
                    } else if blocked > 0 {
                        Text("\(blocked) pub\(blocked > 1 ? "s" : "") bloquée\(blocked > 1 ? "s" : "")")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if loading { ProgressView() }
                Button { if let i = index, i > 0, let u = URL(string: session.episodes[i - 1].href) { session.url = u } }
                    label: { Image(systemName: "backward.end.fill") }
                    .disabled((index ?? 0) <= 0)
                Button { if let i = index, i + 1 < session.episodes.count, let u = URL(string: session.episodes[i + 1].href) { session.url = u } }
                    label: { Image(systemName: "forward.end.fill") }
                    .disabled(index == nil || (index ?? 0) + 1 >= session.episodes.count)
                if !session.episodes.isEmpty {
                    Button { showList = true } label: { Image(systemName: "list.bullet") }
                }
                Button { UIApplication.shared.open(current ?? session.url) } label: { Image(systemName: "safari") }
                Button { withAnimation { barHidden = true } } label: { Image(systemName: "chevron.up") }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .foregroundStyle(.white)
            .background(Color.black)
            }
            SiteWebView(url: session.url, host: session.url.host ?? "", blocked: $blocked, current: $current, loading: $loading,
                       cacheKey: session.cacheKey, onEpisodes: { found = $0 })
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            if barHidden {
                Button { withAnimation { barHidden = false } } label: {
                    Image(systemName: "chevron.down").font(.footnote.bold()).padding(10)
                        .background(.black.opacity(0.55), in: Circle()).foregroundStyle(.white)
                }
                .padding(10)
            }
        }
        .onChange(of: current) { _, new in handle(new) }
        .onDisappear { Orientation.set(.portrait) }
        .sheet(isPresented: $showList) {
            NavigationStack {
                List(session.episodes) { ep in
                    Button {
                        if let u = URL(string: ep.href) { session.url = u }
                        showList = false
                    } label: {
                        HStack {
                            Text(ep.title)
                            Spacer()
                            if ep.href == (current ?? session.url).absoluteString.components(separatedBy: "?")[0] {
                                Image(systemName: "play.fill")
                            }
                        }
                    }
                }
                .navigationTitle("Épisodes").navigationBarTitleDisplayMode(.inline)
            }
            .presentationDetents([.medium, .large])
        }
    }
}

/// Lecture automatique des épisodes (sources dont les épisodes ne sont lisibles que dans une vraie page du site) :
/// l'aperçu est visible, avec un pourcentage, pour pouvoir y passer la vérification anti-robot si elle apparaît.
struct EpisodeFetchPanel: View {
    let card: Card
    var onDone: () -> Void
    @State private var status = "Préparation…"
    @State private var progress = 0.0
    @State private var blocked = 0
    @State private var current: URL?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView(value: progress)
                Text("\(Int(progress * 100)) %").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
            if let u = Nakanime.overlayURL(for: card.href) {
                SiteWebView(url: u, host: u.host ?? "", blocked: $blocked, current: $current, loading: $loading,
                            cacheKey: card.href, onEpisodes: { _ in onDone() },
                            onProgress: { s, p in status = s; progress = p })
                    .frame(height: 200)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            Text("Si une case de vérification apparaît dans l'aperçu, touche-la.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

enum Orientation {
    static func set(_ mask: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
