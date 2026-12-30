@testable import Jamakdaegi
import WebKit
import XCTest

/// 소리를 토막으로 받아 트는 웹페이지를 진짜 브라우저로 열어, 자막이 말보다 먼저 준비되는지 본다.
final class WebTests: XCTestCase {
    private struct Line: Decodable { let start, end: Double }

    @MainActor private func show(_ m: WebModel) -> UIWindow {
        let w = UIWindow(windowScene: UIApplication.shared.connectedScenes.first as! UIWindowScene)
        m.page.frame = w.bounds
        w.rootViewController = UIViewController()
        w.rootViewController!.view.addSubview(m.page)
        w.makeKeyAndVisible()
        return w
    }

    @MainActor func testWebVideoWaitsForCaptions() async throws {
        guard let models = ProcessInfo.processInfo.environment["MODEL_DIR"] else { throw XCTSkip("MODEL_DIR 없음") }
        let bundle = Bundle(for: Self.self)
        let lines = try JSONDecoder().decode([Line].self, from: Data(contentsOf: bundle.url(forResource: "dialogue", withExtension: "json")!))
        let file = try Data(contentsOf: bundle.url(forResource: "stream", withExtension: "mp4")!)
        let m = WebModel()
        let w = show(m)
        defer { m.close(); w.isHidden = true }
        let engine = try SpeechEngine(models: URL(filePath: models), language: .en)
        // 번역에 한 번 1.5초가 걸린다고 치고, 그래도 영상이 앞지르지 않는지 본다.
        m.start(language: .en, engine: { engine }, write: { l, _ in try? await Task.sleep(for: .seconds(1.5)); return l }, fresh: {})
        m.page.loadHTMLString(Demo.site(file), baseURL: URL(string: "https://example.com/watch?v=test"))

        var late = 0.0, held = false, t = 0.0
        let begun = Date()
        while t < 26, Date().timeIntervalSince(begun) < 75 {
            try await Task.sleep(for: .milliseconds(100))
            held = held || m.holding
            t = (try? await m.page.evaluateJavaScript("__jm.now()") as? Double) ?? 0
            late = max(late, t - m.readyUntil)
        }
        let cues = m.done.values.sorted { $0.start < $1.start }
        for c in cues { print("CUE 웹", String(format: "%.2f-%.2f", c.start, c.end), c.text) }
        XCTAssertGreaterThan(t, 26, "영상이 끝까지 나아가지 못함: \(m.problem ?? "")")
        XCTAssertTrue(held)
        XCTAssertEqual(m.source, .sound)
        XCTAssertLessThan(late, 0.1, "영상이 자막을 앞지름")
        var worst = 0.0
        for l in lines where l.start < 25 {
            let c = try XCTUnwrap(cues.min { abs($0.start - l.start) < abs($1.start - l.start) })
            worst = max(worst, abs(c.start - l.start))
        }
        let inPage = try await m.page.evaluateJavaScript("document.querySelector('video').textTracks[0].cues.length") as? Int
        XCTAssertEqual(inPage, m.done.count)
        print("RESULT 웹 영상 싱크 차이 \(String(format: "%.3f", worst))초, 앞지른 시간 \(String(format: "%.2f", max(0, late)))초, \(String(format: "%.0f", t))초 보는 데 \(Int(Date().timeIntervalSince(begun)))초")
        XCTAssertLessThan(worst, 0.2)
    }

    /// 유튜브가 자막을 받는 모양을 흉내 낸다. 진짜 유튜브는 자동 빌드 기계를 막아서 여기서 볼 수 없다.
    @MainActor func testCaptionFileIsReadFromPage() async throws {
        let file = try Data(contentsOf: Bundle(for: Self.self).url(forResource: "stream", withExtension: "mp4")!)
        let m = WebModel()
        let w = show(m)
        defer { m.close(); w.isHidden = true }
        struct Deaf: Jamakdaegi.Listener { func listen(_ s: SpeechSegment) async -> [Phrase] { [] } }
        m.start(language: .en, engine: { Deaf() }, write: { l, _ in l.map { "옮김: " + $0 } }, fresh: {})
        let json = #"{"events":[{"tStartMs":2000,"dDurationMs":3000,"segs":[{"utf8":"Hello there."}]}]}"#
        let ask = "<script>fetch('data:application/json,' + encodeURIComponent('\(json)') + '#timedtext?v=test&lang=en')</script>"
        m.page.loadHTMLString(Demo.site(file) + ask, baseURL: URL(string: "https://example.com/watch?v=test"))
        for _ in 0..<150 where m.done.isEmpty || !m.hasVideo { try await Task.sleep(for: .milliseconds(100)) }
        // 자막이 영상보다 먼저 왔어도 영상에 심겨 있어야 한다.
        var planted = 0
        for _ in 0..<30 where planted == 0 {
            planted = (try? await m.page.evaluateJavaScript("(document.querySelector('video').textTracks[0]||{cues:[]}).cues.length") as? Int) ?? 0
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(planted, 1)
        print("RESULT 자막 파일", m.done.values.map(\.text), m.source)
        XCTAssertEqual(m.done[0]?.text, "옮김: Hello there.")
        XCTAssertEqual(m.source, .caption)
    }

    /// 앱의 받기 단추가 하는 일을 진짜 파일로 해 본다. 중간에 끊고, 앱을 다시 켠 것처럼 이어받는다.
    @MainActor func testDownloadsAndResumes() async throws {
        guard ProcessInfo.processInfo.environment["MODEL_DIR"] != nil else { throw XCTSkip("자동 빌드에서만") }
        defer { try? FileManager.default.removeItem(at: ModelStore.folder.appending(path: "gemma.gguf")) }
        let first = ModelStore(ModelStore.gemma)
        let work = Task { await first.download() }
        while (first.progress ?? 0) < 0.1, first.error == nil { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertNil(first.error)
        work.cancel()
        await work.value
        XCTAssertFalse(first.hasFiles)

        let begun = Date()
        let second = ModelStore(ModelStore.gemma)
        let again = Task { await second.download() }
        try await Task.sleep(for: .milliseconds(300))
        let from = second.progress ?? 0
        await again.value
        print("RESULT 받기: \(Int(from * 100))%부터 이어서 \(Int(Date().timeIntervalSince(begun)))초", second.error ?? "문제없음")
        XCTAssertGreaterThan(from, 0.09)
        XCTAssertTrue(second.hasFiles)
    }

    /// 폰에 들어가는 번역 AI를 그대로 돌린다. 번역이 맞는지만 본다. 빌드용 맥은 붐비면 38초짜리가 487초까지 걸린다.
    func testLocalWriter() async throws {
        guard let dir = ProcessInfo.processInfo.environment["MODEL_DIR"], FileManager.default.fileExists(atPath: dir + "/gemma.gguf") else { throw XCTSkip("번역 AI 파일 없음") }
        let w = LocalWriter(path: dir + "/gemma.gguf")
        for (kind, lines) in [(TalkKind.scene, ["I can't believe you sold the car without asking me.", "It was my car, and honestly we needed the money.", "Give me a break."]),
                              (.talk, ["Hey guys, welcome back to the channel.", "I spent 500 bucks on this and it broke in two days."])] {
            let begun = Date()
            let answer = try await w.answer(AIPrompt.gemma(system: AIPrompt.instructions(kind), AIPrompt.turns(lines, history: [], names: [], kind: kind)), limit: 200, seconds: 900)
            print("RESULT 번역 AI", String(format: "%.1f초", Date().timeIntervalSince(begun)), answer.replacingOccurrences(of: "\n", with: " / "))
            XCTAssertNotNil(AIPrompt.parse(answer, count: lines.count))
        }
        XCTAssertFalse(LocalWriter.died)
    }
}
