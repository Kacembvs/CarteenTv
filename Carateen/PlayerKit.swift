import SwiftUI
import AVKit
import Combine
import MediaPlayer

// MARK: - Modèle du lecteur (AVPlayer, reprise, vitesse par série, minuterie, passer le générique)

@MainActor
final class PlayerModel: ObservableObject {
    let item: PlayItem
    let player: AVPlayer

    @Published var playing = false
    @Published var pos = 0.0
    @Published var dur = 0.0
    @Published var buffering = true
    @Published var rate: Float
    @Published var sleepLeft: Int?          // secondes restantes (nil = désactivée)
    @Published var sleepAtEnd = false       // « à la fin de l'épisode »
    @Published var nextCountdown: Int?      // secondes avant l'épisode suivant (carte « Épisode suivant »)
    @Published var nextCancelled = false
    @Published var introSkipped = false     // le bouton « Passer le générique » disparaît une fois utilisé

    // Pistes détectées dans le flux (rien n'est affiché si le flux n'en propose qu'une)
    @Published var audioOptions: [AVMediaSelectionOption] = []
    @Published var subtitleOptions: [AVMediaSelectionOption] = []
    @Published var audioChoice: AVMediaSelectionOption?
    @Published var subtitleChoice: AVMediaSelectionOption?
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    private var readyObs: NSKeyValueObservation?

    @Published var volume: Float = AVAudioSession.sharedInstance().outputVolume { didSet { SystemVolume.set(volume) } }
    @Published var brightness: CGFloat = UIScreen.main.brightness { didSet { UIScreen.main.brightness = brightness } }
    private let originalBrightness = UIScreen.main.brightness

    /// Fin du générique, en secondes depuis le début (réglage « Passer le générique », 0 = désactivé)
    static var introLen: Double { Double(UserDefaults.standard.object(forKey: "introLen") as? Int ?? 85) }
    private var token: Any?
    private var endToken: NSObjectProtocol?
    private var statusObs: NSKeyValueObservation?
    private var rateObs: NSKeyValueObservation?
    private var sleepTask: Task<Void, Never>?
    private var lastSaved = 0.0
    private var stopped = false

    private var rateKey: String { "rate." + (item.showHref.isEmpty ? item.show : item.showHref) }

    init(item: PlayItem) {
        self.item = item
        var opts: [String: Any]? = nil
        if !item.url.isFileURL {
            var headers = ["User-Agent": userAgent]
            if let r = item.referer { headers["Referer"] = r }
            if let c = item.cookieHeader, !c.isEmpty { headers["Cookie"] = c }
            // User-Agent imposé aussi sur les segments : certains liens y sont liés par un jeton
            opts = ["AVURLAssetHTTPHeaderFieldsKey": headers, AVURLAssetHTTPUserAgentKey: userAgent]
        }
        let asset = AVURLAsset(url: item.url, options: opts)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        let saved = UserDefaults.standard.float(forKey: "rate." + (item.showHref.isEmpty ? item.show : item.showHref))
        rate = saved > 0 ? saved : 1.0
        player.defaultRate = rate
        if let h = Library.shared.progress(item.key), h.pos > 10 {
            player.seek(to: CMTime(seconds: h.pos, preferredTimescale: 600))
        }
        attach()
        readyObs = player.currentItem?.observe(\.status, options: [.initial, .new]) { [weak self] i, _ in
            guard i.status == .readyToPlay else { return }
            Task { @MainActor in await self?.loadTracks() }
        }
        player.play()
    }

    private func loadTracks() async {
        guard let asset = player.currentItem?.asset else { return }
        if let g = try? await asset.loadMediaSelectionGroup(for: .audible) {
            audioGroup = g; audioOptions = g.options
            audioChoice = player.currentItem?.currentMediaSelection.selectedMediaOption(in: g)
        }
        if let g = try? await asset.loadMediaSelectionGroup(for: .legible) {
            subtitleGroup = g; subtitleOptions = g.options
            subtitleChoice = player.currentItem?.currentMediaSelection.selectedMediaOption(in: g)
        }
    }

    func selectAudio(_ o: AVMediaSelectionOption) {
        guard let g = audioGroup else { return }
        player.currentItem?.select(o, in: g); audioChoice = o
    }
    /// nil = sous-titres désactivés
    func selectSubtitle(_ o: AVMediaSelectionOption?) {
        guard let g = subtitleGroup else { return }
        player.currentItem?.select(o, in: g); subtitleChoice = o
    }

    private func attach() {
        token = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.pos = t.seconds.isFinite ? t.seconds : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.dur = d }
                self.updateNextCard()
                if self.dur > 0, self.pos - self.lastSaved >= 5 || self.pos < self.lastSaved {
                    self.lastSaved = self.pos
                    Library.shared.update(self.item, pos: self.pos, dur: self.dur)
                }
            }
        }
        rateObs = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] p, _ in
            Task { @MainActor in
                self?.playing = p.timeControlStatus == .playing
                self?.buffering = p.timeControlStatus == .waitingToPlayAtSpecifiedRate
            }
        }
        endToken = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                Library.shared.markWatched(self.item.key)
                Library.shared.addWatchTime(self.watchedSeconds)
                if self.sleepAtEnd { self.sleepAtEnd = false; return }   // minuterie « fin de l'épisode » : on s'arrête là
                if self.nextCancelled { return }                          // carte « Épisode suivant » annulée : on reste là
                Playback.shared.playNext()
            }
        }
        // Si AVPlayer ne peut pas lire le lien, on ferme le lecteur et on ouvre la page du site
        if !item.url.isFileURL {
            statusObs = player.currentItem?.observe(\.status, options: [.new]) { [weak self] i, _ in
                guard i.status == .failed, let self = self else { return }
                let key = self.item.key
                Task { @MainActor in
                    Playback.shared.item = nil
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    if let u = URL(string: key), u.scheme?.hasPrefix("http") == true {
                        Playback.shared.fallback = WebPage(url: u)
                    }
                }
            }
        }
    }

    /// Carte « Épisode suivant » : visible pendant les N dernières secondes (réglage), s'il existe un épisode suivant
    private func updateNextCard() {
        let lead = UserDefaults.standard.object(forKey: "nextLead") as? Int ?? 20
        let auto = UserDefaults.standard.object(forKey: "autonext") as? Bool ?? true
        let q = Playback.shared.queue
        guard lead > 0, auto, !nextCancelled, dur > 120,
              let i = q.firstIndex(where: { $0.id == item.key }), i + 1 < q.count else {
            if nextCountdown != nil { nextCountdown = nil }
            return
        }
        let remaining = dur - pos
        let n: Int? = (remaining > 0 && remaining <= Double(lead)) ? Int(remaining.rounded(.up)) : nil
        if n != nextCountdown { nextCountdown = n }
    }
    func cancelNext() { nextCancelled = true; nextCountdown = nil }

    /// Temps réellement regardé pendant cette lecture (statistiques)
    private var startPos: Double { Library.shared.progress(item.key)?.pos ?? 0 }
    var watchedSeconds: Double { max(0, pos - min(startPos, pos)) }

    // MARK: Commandes
    func toggle() { playing ? player.pause() : player.play() }
    func seek(to t: Double) { player.seek(to: CMTime(seconds: max(0, min(t, dur > 0 ? dur : t)), preferredTimescale: 600)) }
    func skip(_ d: Double) { seek(to: pos + d) }
    func skipIntro() { introSkipped = true; seek(to: max(pos, Self.introLen)) }
    var canSkipIntro: Bool { let l = Self.introLen; return l > 0 && !introSkipped && pos < l - 3 && dur > 600 }

    func setRate(_ r: Float) {
        rate = r
        player.defaultRate = r
        if playing { player.rate = r }
        UserDefaults.standard.set(r, forKey: rateKey)   // mémorisée pour cette série
    }

    func setSleep(minutes: Int?, atEnd: Bool = false) {
        sleepTask?.cancel()
        sleepAtEnd = atEnd
        guard let m = minutes else { sleepLeft = nil; return }
        sleepLeft = m * 60
        sleepTask = Task { @MainActor in
            while let left = sleepLeft, left > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                sleepLeft = (sleepLeft ?? 1) - 1
            }
            if !Task.isCancelled { player.pause(); sleepLeft = nil }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        sleepTask?.cancel()
        if let t = token { player.removeTimeObserver(t) }
        token = nil
        if let e = endToken { NotificationCenter.default.removeObserver(e) }
        endToken = nil
        statusObs = nil
        rateObs = nil
        readyObs = nil
        UIScreen.main.brightness = originalBrightness
        if dur > 0 { Library.shared.update(item, pos: pos, dur: dur) }
        Library.shared.addWatchTime(watchedSeconds)
        player.pause()
    }
}

/// Volume de l'iPhone (celui des boutons physiques), réglé par un MPVolumeView invisible
enum SystemVolume {
    private static let view: MPVolumeView = {
        let v = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        v.showsRouteButton = false      // pas de panneau de sortie audio (AirPlay) sur un toucher
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        return v
    }()
    /// Un MPVolumeView présent à l'écran empêche iOS d'afficher son panneau de volume / sortie audio par-dessus le lecteur
    static func attach() {
        if view.superview == nil {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.addSubview(view)
        }
    }
    static func set(_ v: Float) {
        attach()
        (view.subviews.compactMap { $0 as? UISlider }.first)?.value = min(1, max(0, v))
    }
}

func clock(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60)
                     : String(format: "%d:%02d", t / 60, t % 60)
}

// MARK: - Surface vidéo (sans commandes natives : les nôtres sont dessinées par-dessus)

struct PlayerSurface: UIViewControllerRepresentable {
    let player: AVPlayer
    let fill: Bool

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = false
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        return vc
    }
    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        vc.videoGravity = fill ? .resizeAspectFill : .resizeAspect
    }
}

// MARK: - Lecteur plein écran façon TV : bandeau d'épisodes, commandes, liste d'épisodes

struct PlayerCover: View {
    @StateObject private var m: PlayerModel
    @ObservedObject private var pb = Playback.shared
    @AppStorage("theme") private var themeRaw = AppTheme.netflix.rawValue
    @State private var showUI = true
    @State private var locked = false
    @State private var fill = false
    @State private var showList = false
    @State private var scrub: Double?
    @State private var hideTask: Task<Void, Never>?
    @State private var landscape = false

    init(item: PlayItem) { _m = StateObject(wrappedValue: PlayerModel(item: item)) }

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .netflix }
    private var queue: [Episode] { pb.queue }
    private var index: Int? { queue.firstIndex { $0.id == m.item.key } }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSurface(player: m.player, fill: fill).ignoresSafeArea()
            gestures
            if m.buffering { ProgressView().controlSize(.large).tint(.white) }
            if pb.switchingTo != nil {
                Color.black.ignoresSafeArea()
                ProgressView().controlSize(.large).tint(.white)
            }
            if showUI && !locked { controls.transition(.opacity) }
            if adjusting != nil { adjustHUD }
            if locked && showUI {
                VStack { HStack { Spacer(); roundButton("lock.fill") { locked = false; wake() } }.padding(); Spacer() }
            }
            if let n = m.nextCountdown, let i = index, i + 1 < queue.count, !locked { nextCard(n, queue[i + 1]) }
            if showList { episodePanel.transition(.move(edge: .trailing)) }
        }
        .statusBarHidden(true)
        .onAppear { wake(); SystemVolume.attach() }
        .task(id: pb.switchingTo) { if pb.switchingTo != nil { m.player.pause() } }
        .onDisappear { m.stop(); if Playback.shared.item == nil { Orientation.set(.portrait) } }
        .animation(.easeInOut(duration: 0.2), value: showUI)
        .animation(.easeInOut(duration: 0.15), value: adjusting)
        .animation(.easeInOut(duration: 0.25), value: showList)
    }

    // MARK: Gestes : toucher = afficher / masquer, double toucher = ±10 s
    private var gestures: some View {
        HStack(spacing: 0) {
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { if !locked { m.skip(-10) } }
                .onTapGesture { toggleUI() }
                .gesture(brightnessDrag())
            Color.clear.contentShape(Rectangle())
                .onTapGesture(count: 2) { if !locked { m.skip(10) } }
                .onTapGesture { toggleUI() }
                .gesture(volumeDrag())
        }
        .ignoresSafeArea()
    }

    /// Glisser vers le haut / le bas : moitié gauche = luminosité, moitié droite = volume (une hauteur d'écran ≈ 400 pt = 100 %)
    @State private var baseB: Double?
    @State private var baseV: Double?
    @State private var adjusting: String?        // « b » luminosité, « v » volume : curseur visible seulement pendant le geste
    @State private var adjustTask: Task<Void, Never>?
    /// Un geste qui démarre au bord bas (geste « Accueil » d'iOS) ou haut de l'écran ne règle rien
    private static func awayFromEdges(_ y: CGFloat) -> Bool {
        let h = UIScreen.main.bounds.height
        return y > 50 && y < h - 90
    }
    private func adjustBegan(_ k: String) {
        adjustTask?.cancel()
        if adjusting == nil { showUI = false; hideTask?.cancel() }   // pas de commandes en même temps que le curseur
        adjusting = k
    }
    private func adjustEnded() {
        adjustTask?.cancel()
        adjustTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if !Task.isCancelled { adjusting = nil }
        }
    }
    private var adjustHUD: some View {
        HStack {
            if adjusting == "b" { SideSlider(icon: "sun.max.fill", value: .constant(Double(m.brightness))).allowsHitTesting(false) }
            Spacer()
            if adjusting == "v" { SideSlider(icon: "speaker.wave.2.fill", value: .constant(Double(m.volume))).allowsHitTesting(false) }
        }
        .frame(maxHeight: 200)
        .padding(.horizontal, 18)
        .transition(.opacity)
        .allowsHitTesting(false)
    }
    private func brightnessDrag() -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { d in
                guard !locked, abs(d.translation.height) > abs(d.translation.width), Self.awayFromEdges(d.startLocation.y) || baseB != nil else { return }
                if baseB == nil { baseB = Double(m.brightness) }
                adjustBegan("b")
                m.brightness = CGFloat(min(1, max(0.02, (baseB ?? 0.5) - Double(d.translation.height) / 400)))
            }
            .onEnded { _ in baseB = nil; adjustEnded() }
    }
    private func volumeDrag() -> some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .onChanged { d in
                guard !locked, abs(d.translation.height) > abs(d.translation.width), Self.awayFromEdges(d.startLocation.y) || baseV != nil else { return }
                if baseV == nil { baseV = Double(m.volume) }
                adjustBegan("v")
                m.volume = Float(min(1, max(0, (baseV ?? 0.5) - Double(d.translation.height) / 400)))
            }
            .onEnded { _ in baseV = nil; adjustEnded() }
    }

    private func toggleUI() {
        if showList { showList = false; return }
        showUI.toggle()
        if showUI { wake() }
    }

    private func wake() {
        showUI = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            if !Task.isCancelled && m.playing && !showList && scrub == nil { showUI = false }
        }
    }

    // MARK: Commandes
    private func roundButton(_ icon: String, size: CGFloat = 20, action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: {
            Image(systemName: icon).font(.system(size: size, weight: .semibold))
                .frame(width: 44, height: 44).foregroundStyle(.white)
        }
    }

    private var controls: some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.75), .clear, .clear, .black.opacity(0.8)],
                           startPoint: .top, endPoint: .bottom).ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 10) {
                topBar
                episodeStrip
                Spacer(minLength: 0)
                centerButtons
                Spacer(minLength: 0)
                bottomBar
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            if m.canSkipIntro {
                VStack { Spacer(); HStack { Spacer()
                    Button { m.skipIntro(); wake() } label: {
                        Label("Passer le générique", systemImage: "forward.end.alt.fill").font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16).padding(.vertical, 10)
                            .background(theme.accent, in: Capsule()).foregroundStyle(theme.onAccent)
                    }
                    .padding(.trailing, 20).padding(.bottom, 150)
                } }
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            roundButton("xmark") { Playback.shared.item = nil }
            Spacer()
            roundButton(showList ? "list.bullet.rectangle.fill" : "list.bullet.rectangle") { showList.toggle() }
            roundButton(fill ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { fill.toggle(); wake() }
            roundButton("lock") { locked = true; wake() }
            roundButton("rotate.right") { landscape.toggle(); Orientation.set(landscape ? .landscapeRight : .portrait); wake() }
        }
    }

    /// Bandeau d'épisodes, comme la liste de chaînes d'une app TV
    private var episodeStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(queue.enumerated()), id: \.element.id) { i, ep in
                        let cur = ep.id == m.item.key
                        Button { Playback.shared.jump(to: ep) } label: {
                            Text("\(ep.number ?? (i + 1))")
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .frame(minWidth: 52, minHeight: 44)
                                .background(cur ? theme.accent : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8))
                                .foregroundStyle(cur ? theme.onAccent : .white)
                        }
                        .id(ep.id)
                    }
                }
            }
            .frame(height: 46)
            .onAppear { proxy.scrollTo(m.item.key, anchor: .center) }
        }
        .opacity(queue.count > 1 ? 1 : 0)
        .frame(height: queue.count > 1 ? 46 : 0)
    }

    private var centerButtons: some View {
        HStack(spacing: 44) {
            Button { if let i = index, i > 0 { Playback.shared.jump(to: queue[i - 1]) } } label: {
                Image(systemName: "backward.end.fill").font(.title2)
            }.disabled((index ?? 0) <= 0)
            Button { m.skip(-10); wake() } label: { Image(systemName: "gobackward.10").font(.title) }
            Button { m.toggle(); wake() } label: {
                Image(systemName: m.playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 76))
            }
            Button { m.skip(10); wake() } label: { Image(systemName: "goforward.10").font(.title) }
            Button { if let i = index, i + 1 < queue.count { Playback.shared.jump(to: queue[i + 1]) } } label: {
                Image(systemName: "forward.end.fill").font(.title2)
            }.disabled(index == nil || (index ?? 0) + 1 >= queue.count)
        }
        .foregroundStyle(.white)
    }

    private var bottomBar: some View {
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(m.item.show).font(.headline).lineLimit(1)
                    Text(m.item.title).font(.subheadline).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
                Spacer()
                Text("\(clock(scrub ?? m.pos)) / \(clock(m.dur))").font(.subheadline.monospacedDigit())
            }
            .foregroundStyle(.white)
            Slider(value: Binding(get: { scrub ?? m.pos }, set: { scrub = $0 }),
                   in: 0...max(m.dur, 1)) { editing in
                if !editing, let s = scrub { m.seek(to: s); scrub = nil; wake() }
            }
            .tint(theme.accent == .white ? Color.white : theme.accent)
            HStack(spacing: 22) {
                Menu {
                    ForEach([0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { r in
                        Button { m.setRate(Float(r)) } label: {
                            Label(r == 1 ? "Normale" : "×\(r.formatted())", systemImage: m.rate == Float(r) ? "checkmark" : "speedometer")
                        }
                    }
                } label: { Label(m.rate == 1 ? "Vitesse" : "×\(Double(m.rate).formatted())", systemImage: "speedometer") }
                Menu {
                    Button("Désactivée") { m.setSleep(minutes: nil) }
                    ForEach([15, 30, 45, 60], id: \.self) { n in Button("\(n) min") { m.setSleep(minutes: n) } }
                    Button("À la fin de l'épisode") { m.setSleep(minutes: nil, atEnd: true) }
                } label: {
                    Label(sleepLabel, systemImage: "moon.zzz")
                }
                if m.audioOptions.count > 1 {
                    Menu {
                        ForEach(m.audioOptions, id: \.self) { o in
                            Button { m.selectAudio(o) } label: {
                                Label(o.displayName, systemImage: o == m.audioChoice ? "checkmark" : "waveform")
                            }
                        }
                    } label: { Label("Audio", systemImage: "waveform") }
                }
                if !m.subtitleOptions.isEmpty {
                    Menu {
                        Button { m.selectSubtitle(nil) } label: {
                            Label("Désactivés", systemImage: m.subtitleChoice == nil ? "checkmark" : "captions.bubble")
                        }
                        ForEach(m.subtitleOptions, id: \.self) { o in
                            Button { m.selectSubtitle(o) } label: {
                                Label(o.displayName, systemImage: o == m.subtitleChoice ? "checkmark" : "captions.bubble")
                            }
                        }
                    } label: { Label("Sous-titres", systemImage: "captions.bubble") }
                }
                Spacer()
                if m.canSkipIntro == false, m.dur > 0 {
                    Button { m.skipIntro(); wake() } label: { Label("+\(Int(PlayerModel.introLen)) s", systemImage: "forward") }
                }
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.white)
        }
    }

    private var sleepLabel: String {
        if let l = m.sleepLeft { return "\(l / 60):" + String(format: "%02d", l % 60) }
        return m.sleepAtEnd ? "Fin d'épisode" : "Sommeil"
    }

    private func nextCard(_ n: Int, _ ep: Episode) -> some View {
        VStack { Spacer(); HStack { Spacer()
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle().stroke(Color.white.opacity(0.25), lineWidth: 4)
                        Circle().trim(from: 0, to: CGFloat(n) / CGFloat(max(UserDefaults.standard.object(forKey: "nextLead") as? Int ?? 20, 1)))
                            .stroke(theme.accent, style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90))
                        Text("\(n)").font(.headline.monospacedDigit())
                    }
                    .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Épisode suivant").font(.caption).foregroundStyle(.white.opacity(0.7))
                        Text(ep.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    }
                }
                HStack(spacing: 10) {
                    Button { Playback.shared.jump(to: ep) } label: {
                        Label("Lire maintenant", systemImage: "play.fill").font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(theme.accent, in: Capsule()).foregroundStyle(theme.onAccent)
                    }
                    Button { m.cancelNext() } label: {
                        Text("Annuler").font(.footnote.weight(.semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .background(Color.white.opacity(0.18), in: Capsule())
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(14)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.trailing, 16).padding(.bottom, showUI ? 110 : 24)
        } }
    }

    // MARK: Liste d'épisodes (panneau latéral, avec recherche)
    @State private var q = ""
    private var episodePanel: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.01).contentShape(Rectangle()).onTapGesture { showList = false }
            VStack(alignment: .leading, spacing: 10) {
                Text("Épisodes").font(.title3.bold())
                Text(m.item.show).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Rechercher", text: $q).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                .padding(10).background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(queue.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }) { ep in
                                let cur = ep.id == m.item.key
                                Button { Playback.shared.jump(to: ep) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: cur ? "play.fill" : (Library.shared.isWatched(ep.id) ? "checkmark.circle.fill" : "circle"))
                                            .foregroundStyle(cur ? theme.accent : .secondary).frame(width: 22)
                                        Text(ep.title).lineLimit(2).multilineTextAlignment(.leading)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 10).padding(.horizontal, 10)
                                    .background(cur ? Color.white.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
                                    .foregroundStyle(.white)
                                }
                                .id(ep.id)
                            }
                        }
                    }
                    .onAppear { proxy.scrollTo(m.item.key, anchor: .center) }
                }
            }
            .padding(16)
            .frame(width: 330)
            .background(Color(white: 0.08).ignoresSafeArea())
        }
    }
}

/// Curseur vertical (luminosité à gauche, volume à droite), comme dans une app TV
struct SideSlider: View {
    let icon: String
    @Binding var value: Double
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.footnote).foregroundStyle(.white)
            GeometryReader { g in
                ZStack(alignment: .bottom) {
                    Capsule().fill(Color.white.opacity(0.25)).frame(width: 8)
                    Capsule().fill(Color.white).frame(width: 8, height: max(8, g.size.height * CGFloat(value)))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())   // zone tactile de toute la largeur du composant (44 pt)
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    value = min(1, max(0, 1 - Double(d.location.y / g.size.height)))
                })
            }
        }
        .frame(width: 44)
    }
}
