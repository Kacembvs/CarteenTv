import Foundation
import AVFoundation
import CoreMedia

enum TSRemuxError: LocalizedError {
    case msg(String)
    var errorDescription: String? {
        switch self { case .msg(let m): return m }
    }
}

/// Un échantillon extrait du flux MPEG-TS (horloge 90 kHz)
struct TSSample {
    var isVideo: Bool
    var data: Data      // vidéo : H.264 au format AVCC (longueurs sur 4 octets) ; audio : trame AAC brute
    var pts: Int64
    var dts: Int64
    var key: Bool
    var dur: Int64      // audio : durée de la trame ; vidéo : inutilisé
}

/// Démultiplexeur MPEG-TS minimal : une piste H.264 et une piste AAC (ADTS), ce que produisent les flux HLS courants.
final class TSDemuxer {
    private var buf: [UInt8] = []
    private var synced = false
    private var pmtPID = -1
    private(set) var videoPID = -1
    private(set) var audioPID = -1
    private(set) var unsupported: String?
    private var pes: [Int: [UInt8]] = [:]

    private(set) var sps: Data?
    private(set) var pps: Data?
    private(set) var aacObject = 0
    private(set) var aacFreq = -1
    private(set) var aacChannels = 0
    private var audioNext: Int64?
    var wantVideo = true
    var wantAudio = true

    static let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]

    // MARK: paquets

    func feed(_ chunk: Data) -> [TSSample] {
        buf.append(contentsOf: chunk)
        var out: [TSSample] = []
        var i = 0
        if !synced {
            while i + 188 < buf.count, !(buf[i] == 0x47 && buf[i + 188] == 0x47) { i += 1 }
            if i + 188 >= buf.count { buf.removeFirst(min(i, buf.count)); return out }
            synced = true
        }
        while i + 188 <= buf.count {
            if buf[i] != 0x47 { i += 1; continue }
            packet(at: i, &out)
            i += 188
        }
        buf.removeFirst(min(i, buf.count))
        return out
    }

    func finish() -> [TSSample] {
        var out: [TSSample] = []
        for pid in [videoPID, audioPID] where pid >= 0 {
            if let p = pes[pid], !p.isEmpty { flush(pid, p, &out) }
            pes[pid] = nil
        }
        return out
    }

    private func packet(at i: Int, _ out: inout [TSSample]) {
        let pusi = (buf[i + 1] & 0x40) != 0
        let pid = (Int(buf[i + 1] & 0x1F) << 8) | Int(buf[i + 2])
        let afc = (buf[i + 3] >> 4) & 3
        var off = i + 4
        if afc & 2 != 0 { off += 1 + Int(buf[i + 4]) }
        guard afc & 1 != 0, off < i + 188 else { return }
        let end = i + 188

        if pid == 0 {
            guard pusi else { return }
            let s = off + 1 + Int(buf[off])
            guard s + 12 <= end, buf[s] == 0 else { return }
            let len = (Int(buf[s + 1] & 0x0F) << 8) | Int(buf[s + 2])
            var e = s + 8
            let stop = min(s + 3 + len - 4, end)
            while e + 4 <= stop {
                let prog = (Int(buf[e]) << 8) | Int(buf[e + 1])
                let p = (Int(buf[e + 2] & 0x1F) << 8) | Int(buf[e + 3])
                if prog != 0 { pmtPID = p; break }
                e += 4
            }
        } else if pid == pmtPID {
            guard pusi, videoPID < 0 else { return }
            let s = off + 1 + Int(buf[off])
            guard s + 12 <= end, buf[s] == 2 else { return }
            let len = (Int(buf[s + 1] & 0x0F) << 8) | Int(buf[s + 2])
            let pil = (Int(buf[s + 10] & 0x0F) << 8) | Int(buf[s + 11])
            var e = s + 12 + pil
            let stop = min(s + 3 + len - 4, end)
            while e + 5 <= stop {
                let type = buf[e]
                let p = (Int(buf[e + 1] & 0x1F) << 8) | Int(buf[e + 2])
                let esl = (Int(buf[e + 3] & 0x0F) << 8) | Int(buf[e + 4])
                switch type {
                case 0x1B: if videoPID < 0 { videoPID = p }
                case 0x0F: if audioPID < 0 { audioPID = p }
                case 0x24: unsupported = "vidéo HEVC"
                case 0x03, 0x04, 0x81, 0x87: unsupported = "audio non AAC"
                default: break
                }
                e += 5 + esl
            }
        } else if pid == videoPID || pid == audioPID {
            if (pid == videoPID && !wantVideo) || (pid == audioPID && !wantAudio) { return }
            if pusi {
                if let p = pes[pid], !p.isEmpty { flush(pid, p, &out) }
                pes[pid] = Array(buf[off..<end])
            } else if pes[pid] != nil {
                pes[pid]!.append(contentsOf: buf[off..<end])
            }
        }
    }

    // MARK: PES

    private func flush(_ pid: Int, _ p: [UInt8], _ out: inout [TSSample]) {
        guard p.count > 9, p[0] == 0, p[1] == 0, p[2] == 1 else { return }
        let flags = p[7]
        let hl = Int(p[8])
        func stamp(_ o: Int) -> Int64? {
            guard o + 5 <= p.count else { return nil }
            let a = Int64((p[o] >> 1) & 7) << 30
            let b = Int64(p[o + 1]) << 22
            let c = Int64(p[o + 2] >> 1) << 15
            let d = Int64(p[o + 3]) << 7
            let e = Int64(p[o + 4] >> 1)
            return a | b | c | d | e
        }
        var pts: Int64?
        var dts: Int64?
        if flags & 0x80 != 0 { pts = stamp(9) }
        if flags & 0x40 != 0 { dts = stamp(14) }
        let start = 9 + hl
        guard start < p.count else { return }
        if pid == videoPID {
            if let s = video(Array(p[start...]), pts: pts, dts: dts) { out.append(s) }
        } else {
            out += audio(Array(p[start...]), pts: pts)
        }
    }

    private func video(_ d: [UInt8], pts: Int64?, dts: Int64?) -> TSSample? {
        guard let pts = pts ?? dts else { return nil }
        var nals: [(Int, Int)] = []
        var start = -1
        var j = 0
        func close(_ upTo: Int) {
            var e = upTo
            while e > start && d[e - 1] == 0 { e -= 1 }
            if e > start { nals.append((start, e)) }
        }
        while j + 2 < d.count {
            if d[j] == 0 && d[j + 1] == 0 && d[j + 2] == 1 {
                if start >= 0 { close(j) }
                start = j + 3
                j += 3
            } else { j += 1 }
        }
        if start >= 0 && start < d.count { close(d.count) }

        var avcc = Data()
        var key = false
        for (s, e) in nals {
            let type = d[s] & 0x1F
            if type == 7 { if sps == nil { sps = Data(d[s..<e]) }; continue }
            if type == 8 { if pps == nil { pps = Data(d[s..<e]) }; continue }
            if type == 9 { continue }
            if type == 5 { key = true }
            let n = UInt32(e - s)
            avcc.append(contentsOf: [UInt8(n >> 24), UInt8((n >> 16) & 255), UInt8((n >> 8) & 255), UInt8(n & 255)])
            avcc.append(contentsOf: d[s..<e])
        }
        guard !avcc.isEmpty else { return nil }
        return TSSample(isVideo: true, data: avcc, pts: pts, dts: dts ?? pts, key: key, dur: 0)
    }

    private func audio(_ d: [UInt8], pts: Int64?) -> [TSSample] {
        if let p = pts { audioNext = p }
        var out: [TSSample] = []
        var i = 0
        while i + 7 <= d.count {
            guard d[i] == 0xFF, (d[i + 1] & 0xF0) == 0xF0 else { i += 1; continue }
            let hasCRC = (d[i + 1] & 1) == 0
            let obj = Int((d[i + 2] >> 6) & 3) + 1
            let freq = Int((d[i + 2] >> 2) & 0xF)
            let ch = (Int(d[i + 2] & 1) << 2) | Int(d[i + 3] >> 6)
            let len = (Int(d[i + 3] & 3) << 11) | (Int(d[i + 4]) << 3) | Int(d[i + 5] >> 5)
            let hdr = hasCRC ? 9 : 7
            guard len > hdr, i + len <= d.count, freq < Self.rates.count else { break }
            if aacFreq < 0 { aacObject = obj; aacFreq = freq; aacChannels = ch }
            let dur = Int64(90000 * 1024 / Self.rates[freq])
            let t = audioNext ?? 0
            out.append(TSSample(isVideo: false, data: Data(d[(i + hdr)..<(i + len)]), pts: t, dts: t, key: true, dur: dur))
            audioNext = t + dur
            i += len
        }
        return out
    }
}

/// Convertit un fichier .ts (H.264 + AAC) en .mp4 sans réencoder : même image, même son, juste un autre conteneur.
enum TSRemuxer {
    private static func videoFormat(sps: Data, pps: Data) -> CMFormatDescription? {
        var fd: CMFormatDescription?
        let a = [UInt8](sps), b = [UInt8](pps)
        let st: OSStatus = a.withUnsafeBufferPointer { (pa: UnsafeBufferPointer<UInt8>) -> OSStatus in
            b.withUnsafeBufferPointer { (pb: UnsafeBufferPointer<UInt8>) -> OSStatus in
                let ptrs: [UnsafePointer<UInt8>] = [pa.baseAddress!, pb.baseAddress!]
                let sizes: [Int] = [a.count, b.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            }
        }
        return st == noErr ? fd : nil
    }

    private static func audioFormat(object: Int, freq: Int, channels: Int) -> CMFormatDescription? {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: Double(TSDemuxer.rates[freq]), mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        let asc: [UInt8] = [UInt8((object << 3) | (freq >> 1)), UInt8(((freq & 1) << 7) | (channels << 3))]
        var esds: [UInt8] = [0x03, 0x19, 0x00, 0x00, 0x00]
        esds += [0x04, 0x11, 0x40, 0x15]
        esds += [UInt8](repeating: 0, count: 11)     // taille du tampon + débits (valeurs libres)
        esds += [0x05, 0x02]
        esds += asc
        esds += [0x06, 0x01, 0x02]
        let cookie = esds
        var fd: CMFormatDescription?
        let st = cookie.withUnsafeBytes { raw in
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &asbd, layoutSize: 0, layout: nil,
                                           magicCookieSize: cookie.count, magicCookie: raw.baseAddress,
                                           extensions: nil, formatDescriptionOut: &fd)
        }
        return st == noErr ? fd : nil
    }

    static func buffer(_ s: TSSample, _ fd: CMFormatDescription, base: Int64) -> CMSampleBuffer? {
        let n = s.data.count
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: n,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: n, flags: 0,
                                                 blockBufferOut: &block) == kCMBlockBufferNoErr, let bb = block else { return nil }
        let copied = s.data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: bb, offsetIntoDestination: 0, dataLength: n)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: max(s.dur, 1), timescale: 90000),
            presentationTimeStamp: CMTime(value: s.pts - base, timescale: 90000),
            decodeTimeStamp: CMTime(value: s.dts - base, timescale: 90000))
        var size = n
        var sb: CMSampleBuffer?
        let r = CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: bb, formatDescription: fd,
                                          sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                          sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb)
        guard r == noErr, let buf = sb else { return nil }
        if s.isVideo && !s.key,
           let arr = CMSampleBufferGetSampleAttachmentsArray(buf, createIfNecessary: true), CFArrayGetCount(arr) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(arr, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return buf
    }

    /// Écrit `mp4` à partir de `ts`. Lève une erreur (le .ts reste alors le fichier de référence) si le flux n'est pas du H.264 + AAC.
    static func convert(ts: URL, to mp4: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let total = Double((try? FileManager.default.attributesOfItem(atPath: ts.path)[.size] as? Int) ?? 0)
        guard total > 0 else { throw TSRemuxError.msg("Fichier vide") }

        // 1. Début du fichier : on y lit les paramètres vidéo et audio nécessaires à l'en-tête MP4
        let probe = TSDemuxer()
        let rh = try FileHandle(forReadingFrom: ts)
        var read = 0
        var firstV: Int64?
        var firstA: Int64?
        while read < 12_000_000, let d = try rh.read(upToCount: 1 << 20), !d.isEmpty {
            for x in probe.feed(d) {
                if x.isVideo { if firstV == nil { firstV = x.dts } } else if firstA == nil { firstA = x.pts }
            }
            read += d.count
            if probe.sps != nil, probe.pps != nil, firstV != nil, probe.audioPID < 0 || (probe.aacFreq >= 0 && firstA != nil) { break }
        }
        try? rh.close()
        if let u = probe.unsupported { throw TSRemuxError.msg("Format non géré (\(u))") }
        guard probe.videoPID >= 0, firstV != nil, let sps = probe.sps, let pps = probe.pps,
              let vfd = videoFormat(sps: sps, pps: pps) else { throw TSRemuxError.msg("Flux vidéo H.264 introuvable") }
        var afd: CMFormatDescription?
        if probe.audioPID >= 0 {
            guard probe.aacFreq >= 0, let f = audioFormat(object: probe.aacObject, freq: probe.aacFreq, channels: probe.aacChannels)
            else { throw TSRemuxError.msg("Flux audio AAC introuvable") }
            afd = f
        }

        // 2. Écriture
        try? FileManager.default.removeItem(at: mp4)
        let writer = try AVAssetWriter(outputURL: mp4, fileType: .mp4)
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: vfd)
        vIn.expectsMediaDataInRealTime = false
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if let afd = afd {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: afd)
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            aIn = a
        }
        guard writer.startWriting() else { throw TSRemuxError.msg(writer.error?.localizedDescription ?? "Écriture impossible") }
        writer.startSession(atSourceTime: .zero)

        let base: Int64 = min(firstV ?? Int64.max, firstA ?? Int64.max)   // instant zéro commun aux deux pistes
        // Chaque piste a son propre lecteur du fichier : aucune ne dépend de l'autre pour avancer
        let vp = try Pump(isVideo: true, url: ts, fd: vfd, base: base)
        var pumps: [(Pump, AVAssetWriterInput)] = [(vp, vIn)]
        if let afd = afd, let aIn = aIn {
            let ap = try Pump(isVideo: false, url: ts, fd: afd, base: base)
            pumps.append((ap, aIn))
        }
        defer { for (p, _) in pumps { try? p.fh.close() } }

        var idle = 0
        while true {
            try Task.checkCancellation()
            var moved = false
            for (p, input) in pumps {
                try p.fill(limit: 300)
                while let b = p.queue.first, input.isReadyForMoreMediaData {
                    if !input.append(b) { throw writer.error ?? TSRemuxError.msg("Écriture refusée") }
                    p.queue.removeFirst()
                    p.appended += 1
                    moved = true
                }
                if p.eof && p.queue.isEmpty && !p.closed {
                    input.markAsFinished()
                    p.closed = true
                    moved = true
                }
            }
            if writer.status == .failed { throw writer.error ?? TSRemuxError.msg("Écriture interrompue") }
            if pumps.allSatisfy({ $0.0.closed }) { break }
            progress(min(Double(vp.bytes) / total, 1))
            if moved { idle = 0 } else {
                idle += 1
                if idle > 1500 { throw TSRemuxError.msg("Écriture bloquée") }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
        }
        for (p, _) in pumps where p.appended == 0 {
            throw TSRemuxError.msg(p.isVideo ? "Piste vidéo vide" : "Piste audio vide")
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? TSRemuxError.msg("Conversion échouée") }

        // 3. Contrôle : le MP4 doit être lisible et durer quelque chose
        let asset = AVURLAsset(url: mp4)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let secs = ((try? await asset.load(.duration)).map { CMTimeGetSeconds($0) }) ?? 0
        guard playable, secs > 1 else { throw TSRemuxError.msg("MP4 produit illisible") }
        progress(1)
    }
}


/// Lit un seul type de piste du fichier .ts et en prépare les échantillons au fur et à mesure
final class Pump {
    let isVideo: Bool
    let fh: FileHandle
    let demux = TSDemuxer()
    let fd: CMFormatDescription
    let base: Int64
    var queue: [CMSampleBuffer] = []
    var eof = false
    var closed = false
    var appended = 0
    var bytes = 0
    private var held: TSSample?
    private var lastDur: Int64 = 3003

    init(isVideo: Bool, url: URL, fd: CMFormatDescription, base: Int64) throws {
        self.isVideo = isVideo
        self.fh = try FileHandle(forReadingFrom: url)
        self.fd = fd
        self.base = base
        demux.wantVideo = isVideo
        demux.wantAudio = !isVideo
    }

    func fill(limit: Int) throws {
        while queue.count < limit, !eof {
            guard let d = try fh.read(upToCount: 1 << 20), !d.isEmpty else {
                take(demux.finish(), last: true)
                eof = true
                break
            }
            bytes += d.count
            take(demux.feed(d), last: false)
        }
    }

    private func take(_ samples: [TSSample], last: Bool) {
        for s in samples where s.isVideo == isVideo {
            if s.pts < base || s.dts < base { continue }
            if isVideo {
                if let h = held { emit(h, next: s) }
                held = s
            } else if let sb = TSRemuxer.buffer(s, fd, base: base) {
                queue.append(sb)
            }
        }
        if last, let h = held {
            emit(h, next: nil)
            held = nil
        }
    }

    /// La durée d'une image vidéo est l'écart avec la suivante
    private func emit(_ v: TSSample, next: TSSample?) {
        var x = v
        if let n = next, n.dts > v.dts { x.dur = n.dts - v.dts; lastDur = x.dur } else { x.dur = lastDur }
        if let sb = TSRemuxer.buffer(x, fd, base: base) { queue.append(sb) }
    }
}
