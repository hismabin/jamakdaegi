import AVFoundation
import ImageIO
import Vision

/// 영상 화면에 나온 글자를 재생보다 앞서 읽는다. 1초마다 한 장면씩 본다.
enum ScreenReader {
    static let step = 1.0

    static func run(
        asset: AVAsset, from: Double, language: VideoLanguage, store: CaptionStore,
        write: @escaping ([String], [Cue]) async -> [String],
        progress: @escaping (Double) async -> Void
    ) async throws {
        let duration = try await asset.load(.duration).seconds
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1280, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 10)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 10)
        func look(_ t: Double) async -> [String] {
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image else { return [] }
            return (try? read(image, language: language)) ?? []
        }

        var showing: [(text: String, id: UUID?)] = []
        var t = from
        while t < duration {
            try Task.checkCancellation()
            let seen = await look(t)
            for s in showing where !seen.contains(where: { similar($0, s.text) }) {
                if let id = s.id { store.trimSign(id, at: t - step / 2) }
            }
            var next = showing.filter { s in seen.contains { similar($0, s.text) } }
            let fresh = seen.filter { s in !next.contains { similar($0.text, s) } }
            if !fresh.isEmpty {
                // 0.5초 앞 장면에 이미 있었는지 보고 나타난 시각을 좁힌다.
                var start = t
                if t - step / 2 > from {
                    let before = await look(t - step / 2)
                    if fresh.contains(where: { f in before.contains { similar($0, f) } }) { start = t - step / 2 }
                }
                // 대사를 그대로 적은 자막이면 두 번 번역하지 않는다.
                let new = fresh.filter { !store.isSpoken($0, near: t) }
                let texts = new.isEmpty ? [] : await write(new, store.recent(before: t))
                if Task.isCancelled { return }
                for (source, text) in zip(new, texts) {
                    // 오래 떠 있는 글자(로고 등)는 6초만 보여 준다.
                    let sign = Cue(start: start, end: start + 6, source: source, text: text)
                    store.addSign(sign)
                    next.append((source, sign.id))
                }
                next += fresh.filter { !new.contains($0) }.map { ($0, nil) }
            }
            showing = next
            t += step
            await progress(t - step / 2)
            while t - store.playhead > 600 { try await Task.sleep(for: .seconds(2)) }
        }
        await progress(.infinity)
    }

    /// 대사를 그대로 받아 적은 자막인지 본다.
    static func isSpoken(_ text: String, in said: [String]) -> Bool {
        let short = text.lowercased().filter(\.isLetter)
        return said.contains { overlap($0, text) > 0.55 || $0.lowercased().filter(\.isLetter).contains(short) }
    }

    /// subtitles: 거짓이면 박힌 대사 자막 자리(화면 아래쪽 가운데)의 글자는 뺀다.
    /// background: 다른 앱을 보는 동안에는 iOS가 그래픽 칩을 못 쓰게 하므로 CPU로만 읽는다.
    static func read(_ image: CGImage, language: VideoLanguage, background: Bool = false, subtitles: Bool = true) throws -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = [["en": "en-US", "ja": "ja-JP", "zh": "zh-Hans"][language.rawValue]!, "ko-KR"] // 한국어도 알아봐야 걸러낸다
        if background, let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                if let cpu = devices.first(where: { if case .cpu = $0 { true } else { false } }) { request.setComputeDevice(cpu, for: stage) }
            }
        }
        try VNImageRequestHandler(cgImage: image).perform([request])
        var blocks: [(text: String, box: CGRect)] = []
        for o in (request.results ?? []).sorted(by: { $0.boundingBox.maxY > $1.boundingBox.maxY }) {
            guard let top = o.topCandidates(1).first, top.confidence >= 0.5, o.boundingBox.height >= 0.03 else { continue }
            if isKorean(top.string) { continue } // 우리 자막창이나 이미 한국어인 글
            let box = o.boundingBox
            if !subtitles, box.midY < 0.4, abs(box.midX - 0.5) < 0.1 { continue }
            // 바로 아래 줄이면 한 덩어리로 잇는다.
            if let i = blocks.lastIndex(where: { b in
                b.box.minY - box.maxY < box.height * 0.8 && b.box.minX < box.maxX && box.minX < b.box.maxX
            }) {
                blocks[i] = (blocks[i].text + " " + top.string, blocks[i].box.union(box))
            } else {
                blocks.append((top.string, box))
            }
        }
        return blocks.filter { worthReading($0.text, language) }
            .sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }
            .prefix(3).map(\.text)
    }

    static func isKorean(_ s: String) -> Bool { s.contains { ("가"..."힣").contains($0) } }

    static func worthReading(_ s: String, _ language: VideoLanguage) -> Bool {
        if isKorean(s) { return false }
        let letters = s.filter(\.isLetter)
        return language == .en ? letters.count >= 3 : letters.count >= 2 && letters.contains { !$0.isASCII }
    }

    /// 글자 인식은 장면마다 조금씩 달라서, 두 글자씩 끊어 70% 넘게 겹치면 같은 글로 본다.
    static func similar(_ a: String, _ b: String) -> Bool { overlap(a, b) >= 0.7 }

    static func overlap(_ a: String, _ b: String) -> Double {
        func pairs(_ s: String) -> [String] {
            let c = Array(s.lowercased().filter { $0.isLetter || $0.isNumber })
            return c.count < 2 ? [String(c)] : (0..<c.count - 1).map { String(c[$0...$0 + 1]) }
        }
        let x = pairs(a)
        var y = pairs(b)
        let total = x.count + y.count
        var hit = 0
        for p in x { if let i = y.firstIndex(of: p) { y.remove(at: i); hit += 1 } }
        return Double(2 * hit) / Double(total)
    }
}
