import Foundation

enum HLSExportError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

/// Télécharge un flux HLS (playlist .m3u8) et assemble ses segments en un seul fichier :
/// - .ts  si les segments sont du MPEG-TS (cas le plus courant)
/// - .mp4 (fragmenté) si la playlist contient un segment d'initialisation (#EXT-X-MAP)
/// Non géré (message d'erreur clair) : flux chiffrés (AES) et pistes audio séparées.
struct HLSExporter: Sendable {
    let headers: [String: String]
    /// "high" = meilleure qualité, "medium" = jusqu'à 720p, "low" = jusqu'à 480p
    var quality: String = "high"

    /// Choisit une variante dans la playlist maître selon la qualité demandée (hauteur d'image, sinon débit)
    static func pick(_ v: [(bw: Int, h: Int, url: URL)], quality: String) -> (bw: Int, h: Int, url: URL)? {
        guard !v.isEmpty else { return nil }
        let byBW = v.sorted { $0.bw < $1.bw }
        let limit = quality == "low" ? 480 : (quality == "medium" ? 720 : Int.max)
        if limit == Int.max { return byBW.last }
        let fitting = byBW.filter { $0.h > 0 && $0.h <= limit }
        if let best = fitting.last { return best }
        // pas de hauteur connue ou tout est plus grand : on se rabat sur le débit (milieu pour « moyenne », plus bas pour « économique »)
        return quality == "low" ? byBW.first : byBW[(byBW.count - 1) / 2]
    }

    // MARK: réseau

    private func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.timeoutInterval = 30
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    private func fetch(_ url: URL) async throws -> Data {
        for attempt in 0..<3 {
            do {
                let (d, resp) = try await URLSession.shared.data(for: request(url))
                if let h = resp as? HTTPURLResponse, h.statusCode >= 400 {
                    throw HLSExportError.message("Erreur HTTP \(h.statusCode)")
                }
                return d
            } catch {
                if attempt == 2 || error is CancellationError { throw error }
                if (error as NSError).code == NSURLErrorCancelled { throw error }
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
        }
        throw HLSExportError.message("Échec réseau")
    }

    // MARK: lecture des playlists

    private func absolute(_ s: String, base: URL) -> URL? {
        URL(string: s.trimmingCharacters(in: .whitespaces), relativeTo: base)?.absoluteURL
    }

    /// Valeur d'un attribut de ligne HLS (ex. URI="…", BANDWIDTH=123)
    private func attribute(_ name: String, in line: String) -> String? {
        for prefix in [":", ","] {
            guard let r = line.range(of: prefix + name + "=") else { continue }
            var rest = line[r.upperBound...]
            if rest.hasPrefix("\"") {
                rest = rest.dropFirst()
                guard let end = rest.firstIndex(of: "\"") else { return nil }
                return String(rest[..<end])
            }
            let end = rest.firstIndex(of: ",") ?? rest.endIndex
            return String(rest[..<end])
        }
        return nil
    }

    private func resolve(_ start: URL) async throws -> (segments: [URL], initURL: URL?) {
        var current = start
        for _ in 0..<4 {
            let text = String(decoding: try await fetch(current), as: UTF8.self)
            guard text.contains("#EXTM3U") else { throw HLSExportError.message("Playlist invalide") }
            let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }

            // Playlist maître : on prend la meilleure qualité
            if text.contains("#EXT-X-STREAM-INF") {
                if lines.contains(where: { $0.hasPrefix("#EXT-X-MEDIA") && $0.contains("TYPE=AUDIO") && $0.contains("URI=") }) {
                    throw HLSExportError.message("Audio séparé de la vidéo : export en fichier non géré")
                }
                var variants: [(bw: Int, h: Int, url: URL)] = []
                var i = 0
                while i < lines.count {
                    let l = lines[i]
                    if l.hasPrefix("#EXT-X-STREAM-INF") {
                        let bw = Int(attribute("BANDWIDTH", in: l) ?? "") ?? 0
                        let h = Int((attribute("RESOLUTION", in: l) ?? "").split(separator: "x").last ?? "") ?? 0
                        var j = i + 1
                        while j < lines.count && (lines[j].isEmpty || lines[j].hasPrefix("#")) { j += 1 }
                        if j < lines.count, let u = absolute(lines[j], base: current) {
                            variants.append((bw, h, u))
                        }
                        i = j
                    }
                    i += 1
                }
                guard let b = Self.pick(variants, quality: quality) else { throw HLSExportError.message("Aucune qualité trouvée dans la playlist") }
                current = b.url
                continue
            }

            // Playlist de segments
            var segs: [URL] = []
            var initURL: URL?
            for l in lines {
                if l.hasPrefix("#EXT-X-KEY") && !l.contains("METHOD=NONE") {
                    throw HLSExportError.message("Flux chiffré (AES) : export en fichier non géré")
                }
                if l.hasPrefix("#EXT-X-MAP"), let u = attribute("URI", in: l) {
                    initURL = absolute(u, base: current)
                }
                if l.isEmpty || l.hasPrefix("#") { continue }
                if let u = absolute(l, base: current) { segs.append(u) }
            }
            if segs.isEmpty { throw HLSExportError.message("Aucun segment dans la playlist") }
            return (segs, initURL)
        }
        throw HLSExportError.message("Playlist trop imbriquée")
    }

    // MARK: export

    /// Écrit le flux complet dans `dest`. Retourne l'extension à donner au fichier (« ts » ou « mp4 »).
    func export(from url: URL, to dest: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let (segs, initURL) = try await resolve(url)

        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let fh = try FileHandle(forWritingTo: dest)
        defer { try? fh.close() }

        if let i = initURL { fh.write(try await fetch(i)) }

        let batch = 4
        var idx = 0
        while idx < segs.count {
            try Task.checkCancellation()
            let slice = Array(segs[idx ..< min(idx + batch, segs.count)])
            let chunks = try await withThrowingTaskGroup(of: (Int, Data).self) { group -> [Data] in
                for (j, u) in slice.enumerated() {
                    group.addTask { (j, try await self.fetch(u)) }
                }
                var out = [Data](repeating: Data(), count: slice.count)
                for try await (j, d) in group { out[j] = d }
                return out
            }
            for d in chunks { fh.write(d) }
            idx += slice.count
            progress(Double(idx) / Double(segs.count))
        }
        return initURL != nil ? "mp4" : "ts"
    }
}
