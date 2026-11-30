import SwiftUI
import AVKit

@MainActor
final class Playback: ObservableObject {
    static let shared = Playback()

    @Published var resolving = false
    @Published var item: PlayItem?
    @Published var fallback: WebPage?
    @Published var site: SiteSession?
    @Published var showChoice = false
    @Published var error: String?
    private var pending: PlayItem?
    private(set) var queue: [Episode] = []
    private(set) var queueShow: Card?

    func play(_ ep: Episode, in show: Card, queue: [Episode] = [], using forced: PlayerPref? = nil) async {
        guard let page = URL(string: ep.href) else { return }
        // Lancé depuis « Reprendre » / l'historique : pas de liste passée → on reprend celle enregistrée pour la série
        // (sans elle, ni carte « Épisode suivant » ni enchaînement automatique)
        let q = queue.isEmpty ? Cache.episodes(show.href) : queue
        self.queue = q
        self.queueShow = show
        // Nakanime : le lecteur est un cadre externe (Vidmoly). On n'extrait aucun flux : la page de l'épisode
        // s'ouvre dans le navigateur intégré (Safari), où le lecteur du site fonctionne normalement.
        if Source.of(ep.href).playsInBrowser {
            site = SiteSession(url: page, title: show.title, episodes: q, cacheKey: show.href,
                               showHref: show.href, poster: show.poster)
            return
        }
        var it = PlayItem(key: ep.id, title: ep.title, show: show.title, showHref: show.href,
                          poster: show.poster, url: page, referer: nil)
        // Épisode téléchargé : toujours lecteur intégré
        if let local = DownloadManager.shared.localURL(for: ep.id) {
            it.url = local
            item = it
            return
        }
        resolving = true
        let s = await Scraper.stream(for: page)
        resolving = false
        guard let s = s else {
            fallback = WebPage(url: page)   // dernier recours : page du site
            return
        }
        it.url = s.url
        it.referer = s.referer
        it.cookieHeader = s.cookieHeader
        launch(it, forced ?? PlayerPref.current)
    }

    /// Lecture d'un épisode choisi depuis le lecteur (liste d'épisodes / barre du haut)
    func jump(to ep: Episode) {
        guard let show = queueShow else { return }
        let q = queue
        item = nil
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await self.play(ep, in: show, queue: q, using: .builtin)
        }
    }

    /// Enchaîne l'épisode suivant (lecteur intégré)
    func playNext() {
        let auto = UserDefaults.standard.object(forKey: "autonext") as? Bool ?? true
        guard auto, let cur = item, let show = queueShow,
              let i = queue.firstIndex(where: { $0.id == cur.key }), i + 1 < queue.count else { return }
        let next = queue[i + 1]
        let q = queue
        item = nil
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            await self.play(next, in: show, queue: q, using: .builtin)
        }
    }

    func launch(_ it: PlayItem, _ pref: PlayerPref) {
        switch pref {
        case .builtin: item = it
        case .ask: pending = it; showChoice = true
        case .vlc, .outplayer: openExternal(pref, it.url)
        }
    }

    func use(_ pref: PlayerPref) {
        guard let it = pending else { return }
        pending = nil
        launch(it, pref)
    }

    func playLocal(_ r: DLRecord) {
        guard let rel = r.relPath else { return }
        queue = []
        item = PlayItem(key: r.id, title: r.title, show: r.show, showHref: "", poster: r.poster,
                        url: Paths.absolute(rel), referer: nil)
    }

    private func openExternal(_ pref: PlayerPref, _ url: URL) {
        let full = url.absoluteString
        let enc = full.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? full
        let s = pref == .vlc ? "vlc-x-callback://x-callback-url/stream?url=\(enc)" : "outplayer://\(full)"
        guard let u = URL(string: s) else { return }
        UIApplication.shared.open(u) { ok in
            if !ok { Task { @MainActor in self.error = "\(pref.label) n'est pas installé ou n'a pas pu s'ouvrir." } }
        }
    }
}

struct WebPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

