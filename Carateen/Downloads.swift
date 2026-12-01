import Foundation
import AVFoundation

enum DLState: String, Codable { case resolving, downloading, done, failed }

struct DLRecord: Codable, Identifiable {
    var id: String            // href de l'épisode
    var title: String
    var show: String
    var poster: String?
    var state: DLState
    var progress: Double
    var relPath: String?
    var message: String?
}

@MainActor
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate, AVAssetDownloadDelegate {
    static let shared = DownloadManager()

    @Published private(set) var records: [DLRecord] = []
    private var fileSession: URLSession!
    private var hlsSession: AVAssetDownloadURLSession!
    private let storeKey = "dl.records"

    // Exports HLS → fichier (tâches en cours et fichiers temporaires)
    private var exportTasks: [String: Task<Void, Never>] = [:]
    private var exportPartial: [String: URL] = [:]

    override init() {
        super.init()
        if let d = UserDefaults.standard.data(forKey: storeKey),
           var r = try? JSONDecoder().decode([DLRecord].self, from: d) {
            for i in r.indices where r[i].state == .resolving { r[i].state = .failed; r[i].message = "Interrompu" }
            // réduction de taille interrompue : le fichier d'origine est complet et lisible
            for i in r.indices where r[i].state == .downloading {
                if let rel = r[i].relPath, FileManager.default.fileExists(atPath: Paths.absolute(rel).path) {
                    r[i].state = .done; r[i].progress = 1
                }
            }
            records = r
        }
        prepareFolder()
        cleanOrphans()
        fileSession = URLSession(configuration: .background(withIdentifier: "tv.carateen.files"), delegate: self, delegateQueue: nil)
        hlsSession = AVAssetDownloadURLSession(configuration: .background(withIdentifier: "tv.carateen.hls"),
                                               assetDownloadDelegate: self, delegateQueue: .main)
    }

    /// Supprime les fichiers temporaires (nom en UUID) restés d'un téléchargement interrompu : aucun export ne tourne au lancement.
    private func cleanOrphans() {
        let fm = FileManager.default
        let known = Set(records.compactMap { $0.relPath }.map { ($0 as NSString).lastPathComponent })
        guard let names = try? fm.contentsOfDirectory(atPath: Paths.downloads.path) else { return }
        for n in names {
            let base = (n as NSString).deletingPathExtension
            let looksTemp = base.count == 36 && UUID(uuidString: base) != nil
            if looksTemp && !known.contains(n) {
                try? fm.removeItem(at: Paths.downloads.appendingPathComponent(n))
            }
        }
    }

    /// Crée Documents/Downloads et y dépose un petit fichier,
    /// pour que le dossier de l'app apparaisse dans l'app Fichiers dès le premier lancement.
    private func prepareFolder() {
        let dir = Paths.downloads
        let note = dir.appendingPathComponent("Lisez-moi.txt")
        if !FileManager.default.fileExists(atPath: note.path) {
            let text = "Les épisodes téléchargés en fichier (.mp4 ou .ts) sont enregistrés ici, rangés par série puis par saison : tu peux les copier sur une clé USB, un PC ou une TV.\nLes épisodes téléchargés en mode « dans l'app » (HLS) ne sont pas visibles dans Fichiers.\n"
            try? text.write(to: note, atomically: true, encoding: .utf8)
        }
    }

    // MARK: état

    func record(_ id: String) -> DLRecord? { records.first { $0.id == id } }

    func localURL(for id: String) -> URL? {
        guard let r = record(id), r.state == .done, let rel = r.relPath else { return nil }
        let u = Paths.absolute(rel)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private func save() {
        if let d = try? JSONEncoder().encode(records) { UserDefaults.standard.set(d, forKey: storeKey) }
    }
    private func upsert(_ r: DLRecord) {
        if let i = records.firstIndex(where: { $0.id == r.id }) { records[i] = r } else { records.insert(r, at: 0) }
        save()
    }
    private func setProgress(_ id: String, _ p: Double) {
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].progress = p; records[i].state = .downloading }
    }
    private func finish(_ id: String, rel: String) {
        if let i = records.firstIndex(where: { $0.id == id }) {
            records[i].state = .done; records[i].progress = 1; records[i].relPath = rel; records[i].message = nil
        }
        save()
    }
    private func note(_ id: String, _ msg: String) {
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].message = msg }
        save()
    }
    private func fail(_ id: String, _ msg: String) {
        if let i = records.firstIndex(where: { $0.id == id }) {
            if records[i].state == .done { return }
            records[i].state = .failed; records[i].message = msg
        }
        save()
    }

    // MARK: noms de fichiers lisibles

    /// Nom de fichier propre : sans caractère interdit ou invisible, sans points ni tirets en double
    nonisolated static func safeName(_ s: String) -> String {
        func rx(_ t: String, _ pattern: String, _ with: String) -> String {
            t.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
        }
        var t = s.precomposedStringWithCanonicalMapping
        // marques de direction et caractères invisibles (fréquents dans l'arabe copié depuis le web)
        let invisible = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{FEFF}\u{00AD}")
        t = t.components(separatedBy: invisible).joined()
        t = t.components(separatedBy: .controlCharacters).joined(separator: " ")
        t = t.replacingOccurrences(of: "·", with: " - ").replacingOccurrences(of: "…", with: " ")
        t = t.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: " ")
        t = rx(t, "\\.{2,}", " ")                 // « .. » → espace
        t = rx(t, "\\.(?=\\s*-\\s)", "")           // point juste avant un tiret séparateur
        t = rx(t, "\\s\\.+(?=\\s|$)", "")          // point isolé entouré d'espaces
        t = rx(t, "\\.(?=\\s)", "")                // « 1. Titre » → « 1 Titre »
        t = rx(t, "(\\s*-\\s*){2,}", " - ")         // tirets répétés
        t = rx(t, "\\s{2,}", " ")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".-")))
        if t.count > 100 { t = String(t.prefix(100)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".-"))) }
        // texte de droite à gauche : une marque invisible garde « .mp4 » à sa place à l'affichage
        let rtl = t.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) }
        return rtl ? t + "\u{200E}" : t
    }

    /// Renomme le fichier temporaire en « Série - Épisode.<ext> » puis marque le téléchargement terminé.
    private func finishFile(_ id: String, tmpName: String, ext: String = "mp4") {
        let root = Paths.downloads
        let src = root.appendingPathComponent(tmpName)
        var dir = root                       // Downloads / <Série> / [<Saison N>] /
        var sub = ""                         // chemin relatif du dossier, ex. « Overlord/Saison 1/ »
        var base = UUID().uuidString
        if let r = record(id) {
            let ep = Episode(title: r.title, href: r.id)
            let show = Self.safeName(r.show)
            let season = ep.season.map { Self.safeName($0.label) }
            let name = Self.safeName("\(r.show) - \(season == nil ? r.title : ep.plainTitle)")
            if !name.isEmpty { base = name }
            if !show.isEmpty {
                sub = show + "/" + (season.map { $0.isEmpty ? "" : $0 + "/" } ?? "")
                dir = root.appendingPathComponent(sub, isDirectory: true)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
        var candidate = base + "." + ext
        var n = 2
        while FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path) {
            candidate = "\(base) (\(n)).\(ext)"
            n += 1
        }
        var finalName = tmpName
        do {
            try FileManager.default.moveItem(at: src, to: dir.appendingPathComponent(candidate))
            finalName = sub + candidate
        } catch {
            finalName = tmpName
        }
        let rel = "Documents/Downloads/" + finalName
        let mode = UserDefaults.standard.string(forKey: "dlsize") ?? "orig"
        guard ext == "mp4", let preset = Compressor.preset(for: mode) else { finish(id, rel: rel); return }
        shrink(id, rel: rel, preset: preset)
    }

    /// Réencode l'épisode à une résolution plus basse en arrière-plan ; en cas d'échec ou de gain trop faible, l'original est gardé.
    private func shrink(_ id: String, rel: String, preset: String) {
        let url = Paths.absolute(rel)
        let tmp = Paths.downloads.appendingPathComponent(UUID().uuidString + ".mp4")
        if let i = records.firstIndex(where: { $0.id == id }) { records[i].relPath = rel }
        exportPartial[id] = tmp
        setProgress(id, 0)
        func size(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.size]) as? Int) ?? 0 }
        exportTasks[id] = Task { [weak self] in
            do {
                try await Compressor.compress(src: url, to: tmp, preset: preset) { p in
                    Task { @MainActor [weak self] in self?.setProgress(id, p) }
                }
                let before = size(url), after = size(tmp)
                if after > 0 && after < before * 95 / 100 {
                    try FileManager.default.removeItem(at: url)
                    try FileManager.default.moveItem(at: tmp, to: url)
                } else {
                    try? FileManager.default.removeItem(at: tmp)
                }
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                if Task.isCancelled { return }
            }
            self?.exportTasks[id] = nil
            self?.exportPartial[id] = nil
            self?.finish(id, rel: rel)
        }
    }

    /// Mode « dans l'app » : demande à iOS la variante la plus proche du débit voulu (nil = la meilleure)
    private static func hlsOptions() -> [String: Any]? {
        switch UserDefaults.standard.string(forKey: "dlquality") ?? "medium" {
        case "low": return [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: NSNumber(value: 800_000)]
        case "medium": return [AVAssetDownloadTaskMinimumRequiredMediaBitrateKey: NSNumber(value: 1_800_000)]
        default: return nil
        }
    }

    // MARK: actions

    /// `asFile` : nil = suivre le réglage « Fichiers pour USB / PC / TV » ; true/false = forcer.
    func enqueue(_ ep: Episode, show: Card, asFile: Bool? = nil) async {
        guard Source.of(ep.href).supportsDownload else { return }   // ex. Nakanime : lecture dans le navigateur seulement
        if let r = record(ep.id), r.state != .failed { return }
        upsert(DLRecord(id: ep.id, title: ep.title, show: show.title, poster: show.poster, state: .resolving, progress: 0))
        guard let page = URL(string: ep.href), let s = await Scraper.stream(for: page) else {
            fail(ep.id, "Lien vidéo introuvable"); return
        }
        setProgress(ep.id, 0)
        save()
        var headers = ["User-Agent": userAgent]
        if let r = s.referer { headers["Referer"] = r }
        let wantFile = asFile ?? UserDefaults.standard.bool(forKey: "dlfile")

        if s.url.absoluteString.lowercased().contains(".m3u8") {
            if wantFile {
                var h = headers
                if let c = s.cookieHeader, !c.isEmpty { h["Cookie"] = c }
                exportHLS(ep.id, url: s.url, headers: h)
                return
            }
            let asset = AVURLAsset(url: s.url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers,
                                                         AVURLAssetHTTPUserAgentKey: userAgent])
            guard let task = hlsSession.makeAssetDownloadTask(asset: asset, assetTitle: ep.title,
                                                              assetArtworkData: nil, options: Self.hlsOptions()) else {
                fail(ep.id, "Téléchargement HLS impossible"); return
            }
            task.taskDescription = ep.id
            task.resume()
        } else {
            var req = URLRequest(url: s.url)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let t = fileSession.downloadTask(with: req)
            t.taskDescription = ep.id
            t.resume()
        }
    }

    func delete(_ id: String) {
        for s in [fileSession!, hlsSession!] {
            s.getAllTasks { tasks in tasks.filter { $0.taskDescription == id }.forEach { $0.cancel() } }
        }
        exportTasks[id]?.cancel()
        exportTasks[id] = nil
        if let p = exportPartial[id] { try? FileManager.default.removeItem(at: p); exportPartial[id] = nil }
        if let rel = record(id)?.relPath {
            let file = Paths.absolute(rel)
            try? FileManager.default.removeItem(at: file)
            pruneEmptyFolders(from: file.deletingLastPathComponent())
        }
        records.removeAll { $0.id == id }
        save()
    }

    /// Supprime les dossiers de série / saison devenus vides (jamais Downloads lui-même)
    private func pruneEmptyFolders(from folder: URL) {
        let fm = FileManager.default
        var f = folder
        let root = Paths.downloads.standardizedFileURL.path
        while f.standardizedFileURL.path.hasPrefix(root + "/") {
            let items = (try? fm.contentsOfDirectory(atPath: f.path)) ?? ["?"]
            guard items.isEmpty else { break }
            try? fm.removeItem(at: f)
            f = f.deletingLastPathComponent()
        }
    }

    // MARK: export HLS → fichier unique

    private func exportHLS(_ id: String, url: URL, headers: [String: String]) {
        let exporter = HLSExporter(headers: headers, quality: UserDefaults.standard.string(forKey: "dlquality") ?? "medium")
        let tmpName = UUID().uuidString + ".part"
        let tmp = Paths.downloads.appendingPathComponent(tmpName)
        exportPartial[id] = tmp
        exportTasks[id] = Task { [weak self] in
            do {
                var ext = try await exporter.export(from: url, to: tmp) { p in
                    Task { @MainActor [weak self] in self?.setProgress(id, p * 0.85) }
                }
                var finalName = tmpName
                var convNote: String?
                if ext == "ts", (UserDefaults.standard.string(forKey: "dlformat") ?? "ts") == "mp4" {
                    // Conversion en MP4 en arrière-plan ; si elle échoue, on garde le .ts
                    let mp4Name = UUID().uuidString + ".mp4"   // extension réelle : AVFoundation en a besoin pour relire le fichier
                    let mp4 = Paths.downloads.appendingPathComponent(mp4Name)
                    self?.exportPartial[id] = mp4
                    do {
                        try await TSRemuxer.convert(ts: tmp, to: mp4) { p in
                            Task { @MainActor [weak self] in self?.setProgress(id, 0.85 + p * 0.15) }
                        }
                        try? FileManager.default.removeItem(at: tmp)
                        finalName = mp4Name
                        ext = "mp4"
                    } catch {
                        try? FileManager.default.removeItem(at: mp4)
                        if Task.isCancelled { throw error }
                        self?.exportPartial[id] = tmp
                        convNote = "Conversion MP4 impossible : " + error.localizedDescription
                    }
                }
                self?.exportDone(id, tmpName: finalName, ext: ext)
                if let n = convNote { self?.note(id, n) }
            } catch {
                self?.exportFailed(id, tmp: tmp, error: error)
            }
        }
    }

    private func exportDone(_ id: String, tmpName: String, ext: String) {
        exportTasks[id] = nil
        exportPartial[id] = nil
        finishFile(id, tmpName: tmpName, ext: ext)
    }

    private func exportFailed(_ id: String, tmp: URL, error: Error) {
        exportTasks[id] = nil
        exportPartial[id] = nil
        try? FileManager.default.removeItem(at: tmp)
        if Task.isCancelled || (error as NSError).code == NSURLErrorCancelled { return }
        fail(id, error.localizedDescription)
    }

    // MARK: delegates (fichiers MP4)

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0, let id = downloadTask.taskDescription else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        Task { @MainActor in self.setProgress(id, p) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        if let h = downloadTask.response as? HTTPURLResponse, h.statusCode >= 400 {
            Task { @MainActor in self.fail(id, "Erreur HTTP \(h.statusCode)") }
            return
        }
        // Le fichier temporaire est supprimé à la sortie de cette méthode : on le déplace tout de suite.
        let tmpName = UUID().uuidString + ".mp4"
        let dest = Paths.downloads.appendingPathComponent(tmpName)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            Task { @MainActor in self.finishFile(id, tmpName: tmpName, ext: "mp4") }
        } catch {
            let msg = error.localizedDescription
            Task { @MainActor in self.fail(id, msg) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error, let id = task.taskDescription else { return }
        if (error as NSError).code == NSURLErrorCancelled { return }
        let msg = error.localizedDescription
        Task { @MainActor in self.fail(id, msg) }
    }

    // MARK: delegates (HLS)

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                                totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        guard let id = assetDownloadTask.taskDescription else { return }
        let total = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        guard total > 0 else { return }
        var done = 0.0
        for v in loadedTimeRanges { done += CMTimeGetSeconds(v.timeRangeValue.duration) }
        let p = min(done / total, 1)
        Task { @MainActor in self.setProgress(id, p) }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = assetDownloadTask.taskDescription else { return }
        let rel = location.relativePath
        Task { @MainActor in self.finish(id, rel: rel) }
    }
}
