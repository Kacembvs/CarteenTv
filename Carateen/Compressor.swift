import Foundation
import AVFoundation

/// Réduit la taille d'un .mp4 téléchargé : réencodage matériel (puce vidéo de l'iPhone) à une résolution plus basse.
enum Compressor {
    static func preset(for mode: String) -> String? {
        switch mode {
        case "720": return AVAssetExportPreset1280x720
        case "540": return AVAssetExportPreset960x540
        default: return nil
        }
    }

    static func compress(src: URL, to dst: URL, preset: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let ex = AVAssetExportSession(asset: AVURLAsset(url: src), presetName: preset) else {
            throw TSRemuxError.msg("Réduction indisponible pour ce fichier")
        }
        try? FileManager.default.removeItem(at: dst)
        let poll = Task {
            while !Task.isCancelled {
                progress(Double(ex.progress))
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
        }
        defer { poll.cancel() }
        try await withTaskCancellationHandler {
            try await ex.export(to: dst, as: .mp4)
        } onCancel: {
            ex.cancelExport()
        }
    }
}
