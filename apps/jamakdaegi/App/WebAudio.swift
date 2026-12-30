import AVFoundation

/// 웹페이지가 미리 받은 소리 조각(fMP4)을 풀어 16kHz 소리와 영상 속 시각으로 바꾼다.
/// 페이지는 조각을 아무 데서나 잘라 넘기므로, 상자가 다 모일 때까지 기다렸다가 푼다.
final class FragmentReader {
    struct Sound { let start: Double; let samples: [Float] }

    private static let known: Set<String> = ["ftyp", "styp", "moov", "moof", "mdat", "sidx", "ssix", "emsg", "free", "skip", "prft", "uuid", "mfra", "udta"]
    private var rest = Data()
    private var head = Data()       // ftyp + moov
    private var scale = 0.0
    private var trackID: UInt32 = 0
    private var moof: Data?

    func reset() { rest = Data(); moof = nil }

    func push(_ data: Data, offset: Double) async -> [Sound] {
        rest.append(data)
        var out: [Sound] = []
        while let (type, size, _) = Self.box(rest, 0) {
            guard Self.known.contains(type) else { reset(); break } // 조각 중간부터 받은 경우. 다음 조각을 기다린다.
            guard rest.count >= size else { break }
            let whole = Data(rest.prefix(size))
            rest = Data(rest.dropFirst(size))
            switch type {
            case "ftyp": head = whole
            case "moov": readHead(whole)
            case "moof": moof = whole
            case "mdat":
                guard var m = moof, scale > 0, let at = Self.zeroStart(&m, trackID) else { break }
                moof = nil
                if let (skip, samples) = await Self.decode(head + m + whole) { out.append(Sound(start: at / scale + offset + skip, samples: samples)) }
            default: break
            }
        }
        return out
    }

    private func readHead(_ moov: Data) {
        if head.count > 4096 || Self.box(head, 0)?.0 != "ftyp" { head = Data() }
        if let f = Self.box(head, 0) { head = Data(head.prefix(f.1)) }
        head += moov
        scale = 0
        for trak in Self.children(moov, 8..<moov.count) where trak.0 == "trak" {
            var id: UInt32 = 0, s = 0.0, sound = false
            func walk(_ r: Range<Int>) {
                for (type, body) in Self.children(moov, r) {
                    let v1 = moov[body.lowerBound] == 1
                    switch type {
                    case "tkhd": id = Self.u32(moov, body.lowerBound + (v1 ? 20 : 12))
                    case "mdhd": s = Double(Self.u32(moov, body.lowerBound + (v1 ? 20 : 12)))
                    case "hdlr": sound = String(decoding: moov[body.lowerBound + 8..<body.lowerBound + 12], as: UTF8.self) == "soun"
                    case "mdia": walk(body)
                    default: break
                    }
                }
            }
            walk(trak.1)
            if sound { (trackID, scale) = (id, s) }
        }
    }

    /// 조각의 시작 시각을 읽고, 풀기 쉽게 파일 안에서는 0초로 고쳐 둔다.
    private static func zeroStart(_ moof: inout Data, _ track: UInt32) -> Double? {
        var found: Double?
        for traf in children(moof, 8..<moof.count) where traf.0 == "traf" {
            var id: UInt32 = 0
            for (type, body) in children(moof, traf.1) {
                if type == "tfhd" { id = u32(moof, body.lowerBound + 4) }
                guard type == "tfdt" else { continue }
                let long = moof[body.lowerBound] == 1, at = body.lowerBound + 4
                let t = long ? Double(u32(moof, at)) * 4_294_967_296 + Double(u32(moof, at + 4)) : Double(u32(moof, at))
                if id == track { found = t }
                moof.replaceSubrange(at..<at + (long ? 8 : 4), with: Data(count: long ? 8 : 4))
            }
        }
        return found
    }

    private static func u32(_ d: Data, _ i: Int) -> UInt32 {
        guard i + 4 <= d.count else { return 0 }
        return d[i..<i + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    /// (이름, 전체 크기, 머리 크기)
    private static func box(_ d: Data, _ i: Int) -> (String, Int, Int)? {
        guard i + 8 <= d.count else { return nil }
        let type = String(decoding: d[i + 4..<i + 8], as: UTF8.self)
        let size = Int(u32(d, i))
        guard size == 1 else { return size < 8 ? ("?", 8, 8) : (type, size, 8) }
        guard i + 16 <= d.count else { return nil }
        let big = Int(u32(d, i + 8)) << 32 + Int(u32(d, i + 12))
        return big < 16 ? ("?", 8, 8) : (type, big, 16)
    }
    private static func children(_ d: Data, _ r: Range<Int>) -> [(String, Range<Int>)] {
        var out: [(String, Range<Int>)] = [], i = r.lowerBound
        while i < r.upperBound, let (type, size, h) = box(d, i), i + size <= r.upperBound {
            if size > h + 4 { out.append((type, i + h..<i + size)) }
            i += size
        }
        return out
    }

    private static func decode(_ file: Data) async -> (Double, [Float])? {
        let url = URL.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            try file.write(to: url)
            var all: [Float] = [], first: Double?
            try await SoundFile.read(url) { t, s in first = first ?? t; all += s }
            return (max(0, first ?? 0), all)
        } catch {
            print("WEBAUDIO", error)
            return nil
        }
    }
}

enum SoundFile {
    /// 파일의 소리를 16kHz 모노로 차례차례 읽는다. (시각, 소리)
    static func read(_ url: URL, _ each: (Double, [Float]) async throws -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw FilePipeline.NoAudio() }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Segmenter.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FilePipeline.NoAudio() }
        defer { reader.cancelReading() }
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            guard samples.withUnsafeMutableBytes({
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }) == noErr else { continue }
            try await each(CMSampleBufferGetPresentationTimeStamp(buffer).seconds, samples)
        }
        if reader.status == .failed { throw reader.error ?? FilePipeline.NoAudio() }
    }
}

/// 유튜브 자막(json3)을 문장으로 묶는다.
enum CaptionFile {
    private struct File: Decodable {
        struct Event: Decodable { let tStartMs: Double?; let dDurationMs: Double?; let aAppend: Int?; let segs: [Seg]? }
        struct Seg: Decodable { let utf8: String?; let tOffsetMs: Double? }
        let events: [Event]
    }

    static func phrases(_ text: String, auto: Bool) -> [Phrase]? {
        guard let file = try? JSONDecoder().decode(File.self, from: Data(text.utf8)) else { return nil }
        var pieces: [Phrase] = []
        for e in file.events where e.aAppend != 1 {
            guard let start = e.tStartMs, let segs = e.segs else { continue }
            let end = (start + (e.dDurationMs ?? 2000)) / 1000
            if auto { // 자동 자막은 낱말마다 시각이 있다
                for s in segs {
                    let w = (s.utf8 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !w.isEmpty, !w.hasPrefix("[") { pieces.append(Phrase(text: w, start: (start + (s.tOffsetMs ?? 0)) / 1000, end: end)) }
                }
            } else {
                let line = segs.compactMap(\.utf8).joined().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    .replacing(/\[[^\]]*\]|\([^)]*\)|♪/, with: "").trimmingCharacters(in: .whitespaces)
                if line.contains(where: \.isLetter) { pieces.append(Phrase(text: line, start: start / 1000, end: end)) }
            }
        }
        if auto { // 다음 낱말이 나오기 전까지가 그 낱말의 길이다
            for i in pieces.indices.dropLast() { pieces[i].end = min(pieces[i].end, max(pieces[i].start + 0.2, min(pieces[i + 1].start, pieces[i].start + 1))) }
        }
        return join(pieces, auto: auto)
    }

    /// 문장이 끝나거나, 쉬거나, 자막 한 장으로 너무 길어질 때까지 잇는다.
    static func join(_ pieces: [Phrase], auto: Bool) -> [Phrase] {
        var out: [Phrase] = []
        for p in pieces {
            if let last = out.last, let c = last.text.last, !".?!。？！…".contains(c), p.start - last.end < (auto ? 0.45 : 0.25),
               p.end - last.start < 5.5, last.text.count + p.text.count < 90 {
                let wide = c.unicodeScalars.first!.value > 0x2E80
                out[out.count - 1] = Phrase(text: last.text + (wide ? "" : " ") + p.text, start: last.start, end: p.end)
            } else { out.append(p) }
        }
        return out
    }
}
