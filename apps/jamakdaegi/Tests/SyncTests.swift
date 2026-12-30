import Network
import CoreImage
import AVFoundation
@testable import Jamakdaegi
import XCTest

/// 세 사람이 대화하는 시험 영상으로 처음부터 끝까지 돌려 본다.
/// 말하는 동안 화면에 흰 네모가 켜지므로, 뽑아낸 장면만 보고도 싱크를 잴 수 있다.
final class SyncTests: XCTestCase {
    private struct Line: Decodable { let start, end: Double; let voice: String }

    func testCaptionsMatchSpeech() async throws {
        guard let models = ProcessInfo.processInfo.environment["MODEL_DIR"] else { throw XCTSkip("MODEL_DIR 없음") }
        let bundle = Bundle(for: Self.self)
        let lines = try JSONDecoder().decode([Line].self, from: Data(contentsOf: bundle.url(forResource: "dialogue", withExtension: "json")!))
        let asset = AVURLAsset(url: bundle.url(forResource: "dialogue", withExtension: "mp4")!)
        let engine = try SpeechEngine(models: URL(filePath: models), language: .en)
        let store = CaptionStore(style: CaptionStyle())

        let begun = Date()
        try await FilePipeline.run(asset: asset, from: 0, engine: engine, store: store, write: { l, _ in l }, progress: { _ in })
        let took = Date().timeIntervalSince(begun)
        let cues = store.all
        for c in cues { print("CUE", String(format: "%.2f-%.2f", c.start, c.end), c.text) }

        var worst = 0.0
        for line in lines {
            let c = try XCTUnwrap(cues.min { abs($0.start - line.start) < abs($1.start - line.start) })
            worst = max(worst, abs(c.start - line.start))
        }
        print("RESULT 가장 큰 싱크 차이 \(String(format: "%.3f", worst))초, 38초 영상 처리 \(String(format: "%.1f", took))초")
        XCTAssertLessThan(worst, 0.2)
        XCTAssertFalse(cues.contains { $0.source.contains("<") || $0.source.contains(">") }, "받아쓰기에 찌꺼기가 섞임")
        try await checkFrames(asset, store, lines)
    }

    func testReadsScreenText() async throws {
        let asset = AVURLAsset(url: Bundle(for: Self.self).url(forResource: "sign", withExtension: "mp4")!)
        let store = CaptionStore(style: CaptionStyle())
        try await ScreenReader.run(asset: asset, from: 0, language: .en, store: store, write: { l, _ in l }, progress: { _ in })
        for s in store.signs(at: 4.5) { print("RESULT 화면 글자", s.start, s.end, s.source) }
        XCTAssertTrue(store.signs(at: 2.2).isEmpty)
        XCTAssertEqual(store.signs(at: 4.5).count, 1)
        XCTAssertTrue(store.signs(at: 4.5).first?.source.contains("CLOSED") == true)
        XCTAssertTrue(store.signs(at: 8).isEmpty)
    }

    /// 다른 앱 화면이 방송 확장에서 자막창까지 가는 길. 확장이 하는 일을 시험이 대신한다.
    @MainActor
    func testReadsScreenTextFromOtherApps() async throws {
        struct Deaf: Jamakdaegi.Listener { func listen(_ s: SpeechSegment) async -> [Phrase] { [] } }
        let asset = AVURLAsset(url: Bundle(for: Self.self).url(forResource: "sign", withExtension: "mp4")!)
        let generator = AVAssetImageGenerator(asset: asset)
        func picture(_ t: Double, _ turn: CGImagePropertyOrientation) async throws -> Data {
            let image = CIImage(cgImage: try await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image)
                .oriented(turn == .right ? .left : .up) // 아이폰은 가로 화면도 눕힌 채로 넘긴다
            var pixels: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(image.extent.width), Int(image.extent.height), kCVPixelFormatType_32BGRA, nil, &pixels)
            let context = CIContext()
            context.render(image, to: pixels!)
            return try XCTUnwrap(Wire.jpeg(pixels!, turn, context))
        }
        let (sign, blank) = try await (picture(5, .right), picture(1, .right))

        let model = LiveModel()
        model.start(language: .en, engine: Deaf(), write: { l, _ in l.map { "옮김: " + $0 } })
        defer { model.stop() }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        func answer(_ body: Data) async {
            await withCheckedContinuation { (k: CheckedContinuation<Void, Never>) in
                c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in k.resume() }
            }
            c.send(content: Wire.pack(.sound, Data(count: 3200)) + Wire.pack(.picture, body), completion: .idempotent)
        }
        func wait(_ ok: () -> Bool) async -> Bool {
            for _ in 0..<600 { if ok() { return true }; try? await Task.sleep(for: .milliseconds(100)) }
            return false
        }
        await answer(sign)
        let begun = Date()
        let shown = await wait { model.signs.first?.text.contains("CLOSED") == true }
        print("RESULT 다른 앱 화면 글자", String(format: "%.1f초", Date().timeIntervalSince(begun)), model.signs.map(\.text), model.problem ?? "")
        XCTAssertTrue(shown)
        await answer(blank)
        let gone = await wait { model.signs.isEmpty }
        XCTAssertTrue(gone)
    }

    /// 실제로 쓰는 순서: 1.5배속으로 소리만 듣고 훑고, 중간부터 보통 속도로 다시 본다. 자막이 말보다 얼마나 어긋나는지 잰다.
    @MainActor
    func testScanFastThenWatchInSync() async throws {
        guard let models = ProcessInfo.processInfo.environment["MODEL_DIR"] else { throw XCTSkip("MODEL_DIR 없음") }
        let engine = try SpeechEngine(models: URL(filePath: models), language: .en)
        let bundle = Bundle(for: Self.self)
        let lines = try JSONDecoder().decode([Line].self, from: Data(contentsOf: bundle.url(forResource: "dialogue", withExtension: "json")!))
        func sound(_ url: URL) async throws -> [Float] {
            var all: [Float] = []
            try await SoundFile.read(url) { _, s in all += s }
            return all
        }
        let fast = try await sound(bundle.url(forResource: "fast", withExtension: "m4a")!)
        let slow = try await sound(bundle.url(forResource: "dialogue", withExtension: "mp4")!)
        let deck = ReelDeck(file: nil)
        deck.speed = 1.5
        deck.lead = 0
        let model = LiveModel(deck: deck)
        model.start(language: .en, engine: engine, write: { l, _ in l.map { "옮김: " + $0 } })
        defer { model.stop() }
        deck.startScan()
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        /// 진짜 방송처럼 0.1초어치씩 제때 보낸다.
        func play(_ s: [Float], from: Double, speed: Double, seconds: Double, _ each: (Double) -> Void) async throws {
            let begun = Date()
            var i = Int(from * 16_000)
            var k = 0
            while i + 1600 <= s.count, Double(k) * 0.1 < seconds {
                let body = s[i..<i + 1600].reduce(into: Data()) { d, v in withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 32_767).littleEndian) { d.append(contentsOf: $0) } }
                c.send(content: Wire.pack(.sound, body), completion: .idempotent)
                k += 1
                i += 1600
                while Date().timeIntervalSince(begun) < Double(k) * 0.1 {
                    try await Task.sleep(for: .milliseconds(10))
                    each(from + Date().timeIntervalSince(begun))
                }
            }
        }
        try await play(fast, from: 0, speed: 1.5, seconds: 40) { _ in }
        // 다시 틀기 전 잠깐. 마지막 말까지 받아쓴다.
        let since = Date()
        while (deck.reels.first?.translatedUntil ?? 0) < 33, Date().timeIntervalSince(since) < 30 { try await Task.sleep(for: .milliseconds(100)) }
        print("RESULT 훑기", String(format: "%.1f초 영상, 대사 %d줄, 끝난 뒤 %.1f초 더 걸림", deck.reels.first?.length ?? 0, deck.reels.first?.lines.count ?? 0, Date().timeIntervalSince(since)), deck.reels.first?.lines.map(\.text) ?? [])

        XCTAssertTrue(deck.reels.first?.lines.contains { $0.text.lowercased().contains("kitchen") } == true, "빠른 말을 제대로 받아쓰지 못함")

        var shown: [(String, Double)] = [], locked: Double?
        try await play(slow, from: 4, speed: 1, seconds: 26) { t in
            if deck.watching, locked == nil { locked = t }
            if deck.watching, let c = model.cue, shown.last?.0 != c.text { shown.append((c.text, t)) }
        }
        print("RESULT 다시 보기: 4초부터 틀어 \(String(format: "%.1f", (locked ?? 99) - 4))초 만에 자리를 찾음", shown.map { "\($0.0) \(String(format: "%.2f", $0.1))" })
        XCTAssertNotNil(locked)
        XCTAssertFalse(deck.scanning)
        var worst = 0.0, checked = 0
        for (i, l) in lines.enumerated() where l.start > (locked ?? 99) + 0.3 && l.start < 29 {
            let s = try XCTUnwrap(shown.min { abs($0.1 - l.start) < abs($1.1 - l.start) }, "\(i)")
            worst = max(worst, abs(s.1 - l.start))
            checked += 1
        }
        print("RESULT 다시 볼 때 싱크 차이 최대 \(String(format: "%.2f", worst))초 (\(checked)줄)")
        XCTAssertGreaterThan(checked, 3)
        XCTAssertLessThan(worst, 0.35)
    }

    /// 다른 앱을 처음 볼 때 자막이 얼마나 늦는지 잰다. 소리는 제 속도로 흘리고, 번역에는 실제로 걸릴 만한 시간을 넣는다.
    @MainActor
    func testLiveDelay() async throws {
        guard let models = ProcessInfo.processInfo.environment["MODEL_DIR"] else { throw XCTSkip("MODEL_DIR 없음") }
        let engine = try SpeechEngine(models: URL(filePath: models), language: .en)
        let bundle = Bundle(for: Self.self)
        let lines = try JSONDecoder().decode([Line].self, from: Data(contentsOf: bundle.url(forResource: "dialogue", withExtension: "json")!))
        var all: [Float] = []
        try await SoundFile.read(bundle.url(forResource: "dialogue", withExtension: "mp4")!) { _, s in all += s }
        let model = LiveModel(deck: ReelDeck(file: nil))
        model.start(language: .en, engine: engine, write: { l, _ in try? await Task.sleep(for: .milliseconds(600)); return l.map { "완성 " + $0 } })
        defer { model.stop() }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        var shown: [(text: String, t: Double)] = []
        let begun = Date()
        all += [Float](repeating: 0, count: 16_000 * 4) // 마지막 말의 자막이 뜰 때까지 조용히 더 흘린다
        for k in 0..<all.count / 1600 {
            let body = all[k * 1600..<(k + 1) * 1600].reduce(into: Data()) { d, v in withUnsafeBytes(of: Int16(max(-1, min(1, v)) * 32_767).littleEndian) { d.append(contentsOf: $0) } }
            c.send(content: Wire.pack(.sound, body), completion: .idempotent)
            while Date().timeIntervalSince(begun) < Double(k + 1) * 0.1 {
                try await Task.sleep(for: .milliseconds(10))
                if let t = model.cue?.text, shown.last?.text != t { shown.append((t, Date().timeIntervalSince(begun))) }
            }
        }
        for s in shown { print("CUE 실시간", String(format: "%.2f", s.t), s.text) }
        // 말마다 그 말이 끝난 뒤 처음 뜬 자막을 찾는다.
        var after: [Double] = []
        for (i, l) in lines.enumerated() {
            let next = i + 1 < lines.count ? lines[i + 1].end : l.end + 3
            if let s = shown.first(where: { $0.t > l.end && $0.t < next }) { after.append(s.t - l.end) }
        }
        let mean = after.reduce(0, +) / Double(max(1, after.count))
        print("RESULT 실시간: 말이 끝난 뒤 자막 평균", String(format: "%.2f초 (최대 %.2f, %d줄), 자막 %d번", mean, after.max() ?? 0, after.count, shown.count))
        XCTAssertGreaterThanOrEqual(after.count, 9)
        XCTAssertLessThan(mean, 2)
        // 한 번 뜬 자막은 고쳐 쓰지 않는다. 앞 자막의 말이 다음 자막에 또 나오면 안 된다.
        for (a, b) in zip(shown, shown.dropFirst()) { XCTAssertFalse(b.text.hasPrefix(a.text), a.text) }
        // 빠뜨린 대사가 없어야 한다.
        let said = shown.map(\.text).joined(separator: " ")
        for w in ["sold the car", "my car", "where did it go", "kitchen", "let him talk", "exactly", "new job", "promise", "everybody", "dinner", "hungry"] { XCTAssertTrue(said.contains(w), w) }
        XCTAssertLessThan(shown.map(\.text.count).max() ?? 0, 130)
    }

    /// 옛 번역이 다시 올라오지 않는지 본다. 첫 줄의 번역이 8초 걸려 늦게 오는 경우를 흉내 낸다.
    @MainActor
    func testOldCaptionsDoNotComeBack() async throws {
        struct Counter: Jamakdaegi.Listener {
            func listen(_ s: SpeechSegment) async -> [Phrase] { [Phrase(text: "line \(Int(s.start.rounded()))", start: s.start, end: s.end)] }
        }
        let deck = ReelDeck(file: nil)
        let model = LiveModel(deck: deck)
        model.start(language: .en, engine: Counter(), write: { l, _ in
            try? await Task.sleep(for: .seconds(l.first == "line 0" ? 8 : 0.1))
            return l.map { "[" + $0 + "]" }
        })
        defer { model.stop() }
        let c = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
        c.start(queue: .global())
        defer { c.cancel() }
        var shown: [String] = []
        let begun = Date()
        for k in 0..<210 { // 1초 말하고 1초 쉬기를 12초까지, 그 뒤로는 조용하다
            let loud = k < 120 && k % 20 < 10
            let body = (0..<1600).reduce(into: Data()) { d, _ in withUnsafeBytes(of: Int16(loud ? Int.random(in: -6000...6000) : 0).littleEndian) { d.append(contentsOf: $0) } }
            c.send(content: Wire.pack(.sound, body), completion: .idempotent)
            while Date().timeIntervalSince(begun) < Double(k + 1) * 0.1 {
                try await Task.sleep(for: .milliseconds(10))
                if let t = model.cue?.text, shown.last != t { shown.append(t) }
            }
        }
        print("RESULT 옛 자막 시험", shown)
        XCTAssertFalse(shown.isEmpty)
        XCTAssertFalse(shown.contains { $0.contains("[line 0]") }, "늦게 온 옛 번역이 떴음")
        XCTAssertEqual(shown.count, Set(shown).count, "지난 자막이 다시 떴음")
        XCTAssertNil(model.cue, "말이 끝났는데 자막이 남음")
        XCTAssertTrue(deck.reels.isEmpty, "훑지 않은 영상을 기록함")

        let past = [Cue(start: 0, end: 0, source: "你好", text: "안녕하세요, 대표님.")]
        XCTAssertTrue(AIPrompt.repeats(["안녕하세요, 대표님."], ["再见"], history: past, kind: .scene))
        XCTAssertFalse(AIPrompt.repeats(["안녕히 가세요, 대표님."], ["再见"], history: past, kind: .scene))
    }

    /// 폰이 바쁠 때 자막창을 여러 번 켜고 꺼도 앱이 꺼지지 않아야 한다.
    @MainActor
    func testStartsWhileBusy() async throws {
        struct Deaf: Jamakdaegi.Listener { func listen(_ s: SpeechSegment) async -> [Phrase] { [] } }
        let busy = (0..<ProcessInfo.processInfo.activeProcessorCount * 3).map { _ in
            Thread { var x = 1.0; while !Thread.current.isCancelled { x = (x * 1.000001).squareRoot() + 0.1 } }
        }
        busy.forEach { $0.qualityOfService = .userInitiated; $0.start() }
        defer { busy.forEach { $0.cancel() } }
        for i in 0..<25 {
            let model = LiveModel(deck: ReelDeck(file: nil))
            model.start(language: .en, engine: Deaf(), write: { l, _ in l })
            if i % 3 > 0 { try await Task.sleep(for: .milliseconds(150 * (i % 3))) }
            XCTAssertNil(model.problem)
            model.stop()
        }
        print("RESULT 바쁠 때 켜고 끄기 25번")
    }

    func testCloudMessages() throws {
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: CloudWriter.body(system: "지시", [("가", "나"), ("다", "")])) as? [String: Any])
        XCTAssertEqual((sent["contents"] as? [[String: Any]])?.compactMap { $0["role"] as? String }, ["user", "model", "user"])
        let got = #"{"candidates":[{"content":{"parts":[{"text":"생각","thought":true},{"text":"1|안녕"}]}}]}"#
        XCTAssertEqual(CloudWriter.text(Data(got.utf8)), "1|안녕")
        XCTAssertNil(CloudWriter.text(Data("{}".utf8)))
    }

    func testExchangeRates() async throws {
        guard let r = await ExchangeRates.current() else { throw XCTSkip("환율 서버에 닿지 않음") }
        print("RESULT 환율", r.date, "1달러", r.won("USD") ?? 0, "100엔", (r.won("JPY") ?? 0) * 100)
        XCTAssertNotNil(r.won("USD"))
    }

    func testAITranslation() async throws {
        guard #available(iOS 26, *) else { throw XCTSkip("iOS 26 미만") }
        if let why = AITranslator.obstacle { print("RESULT AI:", why); throw XCTSkip(why) }
        let out = try? await AITranslator.translate(["You sold the car without asking me?", "We needed the money.", "Give me a break."], history: [])
        print("RESULT AI:", out ?? ["이 기계에는 AI 파일이 없음"])
    }

    /// 실제로 합성된 장면에서, 말하는 동안에는 자막이 있고 말하기 직전에는 없는지 본다.
    private func checkFrames(_ asset: AVAsset, _ store: CaptionStore, _ lines: [Line]) async throws {
        for below in [false, true] {
            var style = CaptionStyle()
            style.below = below
            store.style = style
            let size = CaptionLayout(video: CGSize(width: 640, height: 360), style: style)
            let c = try await AVMutableVideoComposition.videoComposition(with: asset) { r in
                r.finish(with: store.compose(r.sourceImage, at: r.compositionTime.seconds), context: nil)
            }
            c.renderSize = size.canvas
            let g = AVAssetImageGenerator(asset: asset)
            g.videoComposition = c
            g.requestedTimeToleranceBefore = .zero
            g.requestedTimeToleranceAfter = .zero
            for line in lines.prefix(4) {
                let on = try await g.image(at: CMTime(seconds: line.start + 0.25, preferredTimescale: 600)).image
                let off = try await g.image(at: CMTime(seconds: line.start - 0.25, preferredTimescale: 600)).image
                XCTAssertEqual(CGSize(width: on.width, height: on.height), size.canvas)
                XCTAssertGreaterThan(bright(on, size.box), 100, "\(below) \(line.start) 자막이 없음")
                XCTAssertLessThan(bright(off, size.box), 1, "\(below) \(line.start) 자막이 미리 뜸")
            }
        }
    }

    private func bright(_ image: CGImage, _ box: CGRect) -> Int {
        guard let part = image.cropping(to: box) else { return -1 }
        var px = [UInt8](repeating: 0, count: part.width * part.height * 4)
        px.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?
                .draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
        return stride(from: 0, to: px.count, by: 4).filter { px[$0] > 200 }.count
    }
}
