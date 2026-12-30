import AVFoundation
import WebKit

/// 앱 안에서 연 유튜브와 웹사이트. 영상보다 앞서 소리나 자막을 읽어 옮기고, 덜 됐으면 영상을 세워 둔다.
@MainActor @Observable
final class WebModel: NSObject {
    enum Source { case none, caption, sound }

    let page: WKWebView
    private(set) var source = Source.none
    private(set) var holding = false
    private(set) var hasVideo = false
    private(set) var problem: String?
    private(set) var translated = 0
    private(set) var address = ""
    var style: CaptionStyle { didSet { if style != oldValue { style.save("web"); sendLook() } } }

    @ObservationIgnored private(set) var phrases: [Phrase] = []
    @ObservationIgnored private(set) var done: [Int: Cue] = [:]
    @ObservationIgnored private var key = ""
    @ObservationIgnored private var frame: WKFrameInfo?
    @ObservationIgnored private var now = 0.0
    @ObservationIgnored private var ahead = 0.0
    @ObservationIgnored private var length = 0.0
    @ObservationIgnored private var ad = false
    @ObservationIgnored private var wants = false
    @ObservationIgnored private var ended = false       // 끝까지 들었다
    @ObservationIgnored private var runs: [(from: Double, to: Double)] = []  // 받아쓰기를 마친 구간들
    @ObservationIgnored private var lastSound = Date()
    @ObservationIgnored private var heldSince: Date?
    @ObservationIgnored private var letGo: Date?
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var hearing: Task<Void, Never>?
    @ObservationIgnored private var sounds: AsyncStream<Input>.Continuation?
    @ObservationIgnored private var language = VideoLanguage.en
    @ObservationIgnored private var makeEngine: (() async throws -> Listener)?
    @ObservationIgnored private var engine: Listener?
    @ObservationIgnored private var write: (([String], [Cue]) async -> [String])?
    @ObservationIgnored private var fresh: (() -> Void)?
    @ObservationIgnored private var watch: NSKeyValueObservation?
    @ObservationIgnored private var clock: Timer?

    private enum Input { case piece(id: Int, offset: Double, data: Data), cut(id: Int), file(URL), quiet }

    override init() {
        let c = WKWebViewConfiguration()
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = []
        page = WKWebView(frame: .zero, configuration: c)
        style = CaptionStyle.load("web")
        super.init()
        let js = try! String(contentsOf: Bundle.main.url(forResource: "page", withExtension: "js")!, encoding: .utf8)
        c.userContentController.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        c.userContentController.add(Ear(self), name: "jm")
        page.allowsBackForwardNavigationGestures = true
        // 사파리와 같은 화면을 받는다.
        page.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_7 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Mobile/15E148 Safari/604.1"
        page.uiDelegate = self
        page.navigationDelegate = self
        watch = page.observe(\.url) { [weak self] w, _ in MainActor.assumeIsolated { self?.address = w.url?.absoluteString ?? "" } }
    }

    func start(language: VideoLanguage, engine: @escaping () async throws -> Listener, write: @escaping ([String], [Cue]) async -> [String], fresh: @escaping () -> Void) {
        (self.language, makeEngine, self.write, self.fresh) = (language, engine, write, fresh)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        clock = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sync() } }
    }

    /// 주소면 그대로 열고, 아니면 유튜브에서 찾는다.
    static func url(_ typed: String) -> URL? {
        let t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return URL(string: t) }
        if t.contains("."), !t.contains(" ") { return URL(string: "https://" + t) }
        var c = URLComponents(string: "https://m.youtube.com/results")!
        c.queryItems = [URLQueryItem(name: "search_query", value: t)]
        return c.url
    }

    func open(_ typed: String) { if let u = Self.url(typed) { page.load(URLRequest(url: u)) } }
    func small() { call("small()") }

    func close() {
        clock?.invalidate()
        writing?.cancel()
        hearing?.cancel()
        page.configuration.userContentController.removeAllScriptMessageHandlers()
        page.loadHTMLString("", baseURL: nil)
    }

    // MARK: 페이지에서 온 말

    fileprivate func got(_ m: [String: Any], _ from: WKFrameInfo) {
        guard let kind = m["k"] as? String, let k = m["key"] as? String else { return }
        if kind == "hello" { page.evaluateJavaScript("__jm.lang('\(language.rawValue)')", in: from, in: .page) { _ in }; return }
        if kind == "time" {
            if m["ad"] as? Bool == true { ad = true; if holding { hold(false) }; return }
            ad = false
            if frame == nil || k != key { begin(k, from) }
            frame = from
            hasVideo = true
            (now, ahead, length) = (m["t"] as? Double ?? 0, m["ahead"] as? Double ?? 0, m["length"] as? Double ?? 0)
            wants = m["wants"] as? Bool ?? false
            holding = m["held"] as? Bool ?? holding
            sync()
            return
        }
        guard !ad else { return } // 광고 소리는 듣지 않는다
        if k != key { begin(k, from) }
        frame = from
        switch kind {
        case "caption":
            guard (m["lang"] as? String ?? "").hasPrefix(language.rawValue), source != .caption, let text = m["text"] as? String,
                  let p = CaptionFile.phrases(text, auto: m["auto"] as? Bool ?? false), !p.isEmpty else { return }
            // 자막 파일이 받아쓰기보다 정확하다. 듣던 것은 그만둔다.
            hearing?.cancel()
            sounds = nil
            source = .caption
            phrases = p
            restart()
        case "sound":
            guard source != .caption, let s = m["data"] as? String, let d = Data(base64Encoded: s) else { return }
            listen()
            lastSound = Date()
            sounds?.yield(.piece(id: m["id"] as? Int ?? 0, offset: m["offset"] as? Double ?? 0, data: d))
        case "cut": sounds?.yield(.cut(id: m["id"] as? Int ?? 0))
        case "file":
            guard source == .none, let s = m["url"] as? String, let u = URL(string: s) else { return }
            listen()
            sounds?.yield(.file(u))
        case "locked": problem = "이 영상은 복사 방지가 걸려 있어 미리 들을 수 없습니다. 자막창 띄우기를 쓰세요."
        case "closed": problem = "이 사이트의 재생 방식은 미리 들을 수 없습니다. 자막창 띄우기를 쓰세요."
        default: break
        }
    }

    private func begin(_ k: String, _ from: WKFrameInfo) {
        key = k
        frame = from
        hearing?.cancel()
        sounds = nil
        (source, phrases, runs, ended, problem) = (.none, [], [], false, nil)
        (now, ahead, letGo, heldSince) = (0, 0, nil, nil)
        fresh?()
        restart()
        sendLook()
    }

    private func restart() {
        writing?.cancel()
        done = [:]
        translated = 0
        send([], fresh: true)
        writing = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await !self.writeNext() { try? await Task.sleep(for: .milliseconds(150)) }
            }
        }
    }

    // MARK: 번역

    /// 지금 보는 곳 바로 뒤의, 아직 옮기지 않은 대사부터 맡긴다. 건너뛰면 그 자리부터 다시 한다.
    private func writeNext() async -> Bool {
        guard let write, let first = phrases.indices.first(where: { done[$0] == nil && phrases[$0].end > now - 0.5 }),
              phrases[first].start < now + 600 else { return false }
        var batch: [Int] = []
        let most = done.isEmpty ? 2 : 6
        for i in first..<phrases.count {
            guard batch.count < most, done[i] == nil, phrases[i].end - phrases[first].start < 20 else { break }
            batch.append(i)
        }
        // 소리는 아직 들어오는 중이다. 여유가 있으면 뒷말까지 모아서 옮긴다.
        if source == .sound, batch.count < most, !ended, first + batch.count == phrases.count,
           phrases[first].start > now + 5, Date().timeIntervalSince(lastSound) < 2 { return false }
        let mine = batch.map { phrases[$0] }
        let history = (max(0, first - 6)..<first).compactMap { done[$0] }
        let korean = await write(mine.map(\.text), history)
        guard !Task.isCancelled else { return true }
        var new: [Cue] = []
        for (p, k) in zip(mine, korean) {
            guard let i = phrases.firstIndex(of: p) else { continue } // 옮기는 사이 순서가 바뀌었을 수 있다
            var c = Cue(start: p.start, end: max(p.end + 0.2, p.start + 1.2), source: p.text, text: k)
            if i + 1 < phrases.count { c.end = min(c.end, max(phrases[i + 1].start, p.start + 0.3)) }
            done[i] = c
            new.append(c)
        }
        translated += new.count
        send(new, fresh: false)
        sync()
        return true
    }

    // MARK: 싱크

    /// 지금부터 이 시각까지는 자막이 다 되어 있다.
    var readyUntil: Double {
        let heard: Double = switch source {
        case .none: now
        case .caption: .infinity
        case .sound: ended ? .infinity : runs.last { $0.from <= now + 0.6 && $0.to >= now - 0.1 }?.to ?? now
        }
        let next = phrases.indices.first { done[$0] == nil && phrases[$0].end > now - 0.2 }.map { phrases[$0].start } ?? .infinity
        return min(heard, next)
    }

    private func sync() {
        guard hasVideo, !ad, problem == nil else { if holding { hold(false) }; return }
        let left = readyUntil - now
        let nearEnd = length > 0 && now > length - 1.5
        var stop = left < (holding ? min(3, max(0.5, length - now - 0.5)) : 0.35) && !nearEnd
        // 소리도 자막도 오지 않는 영상을 붙들고 있지 않는다.
        if stop, wants {
            let since = heldSince ?? Date()
            heldSince = since
            if Date().timeIntervalSince(since) > (source == .none ? 8 : 30) { letGo = Date() }
        } else if !stop { heldSince = nil }
        if let g = letGo, Date().timeIntervalSince(g) < 15 { stop = false; heldSince = nil }
        if stop != holding { hold(stop) }
    }

    private func hold(_ on: Bool) { holding = on; call("hold(\(on))") }

    private func sendLook() { call("look({width:\(style.width),font:\(style.font)})") }

    private func send(_ cues: [Cue], fresh: Bool) {
        let list = cues.map { ["s": $0.start, "e": $0.end, "t": style.showSource && $0.source != $0.text ? $0.source + "\n" + $0.text : $0.text] as [String: Any] }
        guard let d = try? JSONSerialization.data(withJSONObject: list) else { return }
        call("cues(\(String(decoding: d, as: UTF8.self)),\(fresh))")
    }

    private func call(_ js: String) {
        guard let frame else { return }
        page.evaluateJavaScript("window.__jm&&__jm.\(js);0", in: frame, in: .page) { _ in }
    }

    // MARK: 미리 듣기

    private func listen() {
        guard sounds == nil else { return }
        source = .sound
        let (stream, input) = AsyncStream.makeStream(of: Input.self)
        sounds = input
        hearing = Task { [weak self] in
            do {
                if self?.engine == nil { self?.engine = try await self?.makeEngine?() }
                guard let engine = self?.engine else { return }
                try await self?.hear(stream, engine)
            } catch is CancellationError {
            } catch { self?.problem = error.localizedDescription }
        }
        // 페이지가 더 받지 않고 쉬면, 말하는 중이라도 거기까지를 끊어 옮긴다.
        Task { [weak self] in
            var told = Date.distantPast
            while self?.sounds != nil {
                try? await Task.sleep(for: .milliseconds(500))
                guard let self else { return }
                if Date().timeIntervalSince(self.lastSound) > 1.5, self.lastSound > told { told = self.lastSound; self.sounds?.yield(.quiet) }
            }
        }
    }

    private func hear(_ stream: AsyncStream<Input>, _ engine: Listener) async throws {
        var readers: [Int: FragmentReader] = [:]
        var open: (segmenter: Segmenter, next: Double)?

        func take(_ found: [SpeechSegment]) async throws {
            for s in found {
                let p = await engine.listen(s)
                try Task.checkCancellation()
                add(p)
            }
        }
        func feed(_ start: Double, _ samples: [Float]) async throws {
            // 되감아 다시 받은 소리는 건너뛴다.
            let end = start + Double(samples.count) / Double(Segmenter.rate)
            if let o = open, abs(o.next - start) < 0.3 {} else {
                if runs.contains(where: { $0.from <= start + 0.1 && $0.to >= end - 0.1 }) { return }
                if let o = open { try await take([o.segmenter.flush()].compactMap { $0 }); settle(o.next) }
                open = (Segmenter(base: start, maxSeconds: 7), start)
                runs.append((start, start))
            }
            guard let o = open else { return }
            open!.next = end
            // 토막을 이을 때마다 앞머리가 조금씩 빠진다. 그만큼 채워 넣어야 자막이 점점 밀리지 않는다.
            let gap = Int(((start - o.next) * Double(Segmenter.rate)).rounded())
            let fitted = gap >= 0 ? [Float](repeating: 0, count: gap) + samples : Array(samples.dropFirst(-gap))
            try await take(o.segmenter.push(fitted))
            settle(o.segmenter.settledUntil)
        }
        for await i in stream {
            try Task.checkCancellation()
            switch i {
            case .piece(let id, let offset, let data):
                let r = readers[id] ?? FragmentReader()
                readers[id] = r
                for s in await r.push(data, offset: offset) { try await feed(s.start, s.samples) }
            case .cut(let id): readers[id]?.reset()
            case .quiet:
                guard let o = open else { continue }
                try await take([o.segmenter.flush()].compactMap { $0 })
                settle(o.next)
                open = (Segmenter(base: o.next, maxSeconds: 7), o.next)
            case .file(let url):
                // 통짜 파일은 끝까지 받은 다음에 읽는다.
                var q = URLRequest(url: url)
                q.setValue(page.url?.absoluteString, forHTTPHeaderField: "Referer")
                let cookies = await page.configuration.websiteDataStore.httpCookieStore.allCookies()
                HTTPCookie.requestHeaderFields(with: cookies.filter { url.host()?.hasSuffix($0.domain.trimmingCharacters(in: ["."])) == true })
                    .forEach { q.setValue($1, forHTTPHeaderField: $0) }
                let (temp, _) = try await URLSession.shared.download(for: q)
                let local = temp.deletingPathExtension().appendingPathExtension("mp4")
                try FileManager.default.moveItem(at: temp, to: local)
                defer { try? FileManager.default.removeItem(at: local) }
                try await SoundFile.read(local) { t, s in
                    self.lastSound = Date()
                    try await feed(t, s)
                }
                if let o = open { try await take([o.segmenter.flush()].compactMap { $0 }) }
                ended = true
            }
        }
    }

    private func settle(_ t: Double) {
        guard !runs.isEmpty else { return }
        runs[runs.count - 1].to = max(runs[runs.count - 1].to, t)
    }

    /// 되감아 앞부분을 뒤늦게 들으면 순서가 바뀐다. 시각 순서로 끼워 넣고 이미 옮긴 것은 그대로 둔다.
    private func add(_ new: [Phrase]) {
        guard !new.isEmpty else { return }
        if (phrases.last?.start ?? -1) <= new[0].start { phrases += new; return }
        let old = done.map { (phrases[$0.key], $0.value) }
        phrases = (phrases + new).sorted { $0.start < $1.start }
        done = [:]
        for (p, c) in old { if let i = phrases.firstIndex(of: p) { done[i] = c } }
    }

    /// WebKit이 받는 쪽을 붙들고 있으므로 사이에 하나 둔다.
    private final class Ear: NSObject, WKScriptMessageHandler {
        weak var model: WebModel?
        init(_ m: WebModel) { model = m }
        func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
            if let b = m.body as? [String: Any] { model?.got(b, m.frameInfo) }
        }
    }
}

extension WebModel: WKUIDelegate, WKNavigationDelegate {
    /// 새 창으로 열리는 링크도 같은 자리에서 연다.
    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if a.navigationType == .linkActivated { w.load(a.request) } // 광고가 저절로 여는 창은 막는다
        return nil
    }
    /// 유튜브 앱 같은 다른 앱으로 넘어가지 않게 한다.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let s = a.request.url?.scheme?.lowercased(), ["http", "https", "about", "blob", "data"].contains(s) else { return .cancel }
        // +2는 링크를 눌러도 유튜브 앱으로 튀지 않고 여기서 열게 하는 값이다.
        return WKNavigationActionPolicy(rawValue: WKNavigationActionPolicy.allow.rawValue + 2) ?? .allow
    }
}
