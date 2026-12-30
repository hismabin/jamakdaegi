import AVFoundation
import AVKit
import ImageIO
import Network

/// 다른 앱의 소리와 화면을 받아(방송 확장 → 폰 안 통신) 자막만 든 PIP창에 그린다.
/// 말이 끝나면 AI가 정리한 자막을 한 번만 띄우고, 띄운 자막은 바꾸지 않는다. 훑기로 미리 들은 곳만 말에 맞춘다(ReelDeck).
@MainActor @Observable
final class LiveModel: NSObject {
    private(set) var connected = false
    private(set) var silent = false
    private(set) var cue: Cue?
    private(set) var signs: [Cue] = []   // 지금 화면에 떠 있는 글자
    var readsSigns = true { didSet { if !readsSigns { signs = []; render() } } }
    var readsPortrait = false
    private(set) var pipActive = false
    private(set) var problem: String?
    var style: CaptionStyle { didSet { if style != oldValue { style.save("live"); render() } } }

    @ObservationIgnored let layer = AVSampleBufferDisplayLayer()
    @ObservationIgnored private var pip: AVPictureInPictureController?
    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var connection: NWConnection?
    let deck: ReelDeck
    @ObservationIgnored private var queue: AsyncStream<ReelDeck.Piece>.Continuation?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var polish: Task<Void, Never>?
    @ObservationIgnored private var waiting: [(line: Cue, spoken: Date)] = []       // AI가 다듬을 말
    @ObservationIgnored private var session = 0                 // 방송이 새로 이어질 때마다 오른다
    @ObservationIgnored private var shownAt = Date.distantPast
    @ObservationIgnored private var keepAlive = AVAudioEngine()
    @ObservationIgnored private var history: [Cue] = []
    @ObservationIgnored private var lastSound = Date()
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var language = VideoLanguage.en
    @ObservationIgnored private var wasWatching = false
    @ObservationIgnored private var write: (([String], [Cue]) async -> [String])?
    @ObservationIgnored private var pictures: Task<Void, Never>?
    @ObservationIgnored private var known: [Cue] = []   // 이미 옮긴 화면 글자. 다시 떠도 또 번역하지 않는다.

    init(deck: ReelDeck? = nil) {
        self.deck = deck ?? .shared
        var s = CaptionStyle.load("live")
        s.below = true
        style = s
        super.init()
    }

    /// 자막창의 실제 픽셀 크기. 가로 720을 기준으로 가로·세로 비율을 따로 바꾼다.
    var canvas: CGSize { CGSize(width: (720 * style.width / 2).rounded() * 2, height: (720 * style.height / 2).rounded() * 2) }

    func start(language: VideoLanguage, engine: Listener, write: @escaping ([String], [Cue]) async -> [String]) {
        guard work == nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
            // 무음을 틀어 두어야 다른 앱을 보는 동안에도 자막대기가 멈추지 않는다.
            // 재생 명령(play)은 폰이 바쁠 때 실패하면 앱을 꺼 버린다. 그래서 무음을 직접 만들어 흘린다.
            let node = Self.silence()
            keepAlive.attach(node)
            keepAlive.connect(node, to: keepAlive.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
            try keepAlive.start()
            try serve()
        } catch {
            problem = "시작하지 못했습니다. (\(error.localizedDescription))"
        }
        let (stream, continuation) = AsyncStream.makeStream(of: ReelDeck.Piece.self)
        queue = continuation
        work = Task { [weak self] in
            for await piece in stream {
                guard let self else { return }
                await self.settle(piece, engine)
            }
        }
        polish = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await !self.polishNext(write) { try? await Task.sleep(for: .milliseconds(50)) }
            }
        }
        self.language = language
        self.write = write
        deck.start(write: write)
        ticker = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        clock = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.beat() }
        }
        render()
    }

    /// 소리 스레드에서 불리므로 화면 쪽 코드와 떼어 둔다.
    nonisolated private static func silence() -> AVAudioSourceNode {
        AVAudioSourceNode { _, _, _, list in
            for b in UnsafeMutableAudioBufferListPointer(list) { if let p = b.mData { memset(p, 0, Int(b.mDataByteSize)) } }
            return noErr
        }
    }

    // MARK: 들은 말 → 정리한 자막

    /// 말 한 덩어리가 끝났다. 받아쓰기를 확정하고 AI에게 넘긴다.
    private func settle(_ piece: ReelDeck.Piece, _ engine: Listener) async {
        let s = piece.segment
        let slow = min(piece.reel.speed, 1.5)
        let phrases = await engine.listen(Stretch.slow(s, by: slow)).map {
            Phrase(text: $0.text, start: s.audioStart + ($0.start - s.audioStart) / slow, end: s.audioStart + ($0.end - s.audioStart) / slow)
        }
        deck.add(phrases, piece.reel)
        // 훑는 중이거나, 이미 아는 자리로 넘어갔거나, 너무 밀렸으면 바로 번역하지 않는다.
        guard !phrases.isEmpty, !piece.scanning, !deck.watching, Date().timeIntervalSince(piece.born) < 12 else { return }
        waiting.append((Cue(start: s.start, end: 0, source: Self.joined(phrases.map(\.text)), text: ""), piece.born))
    }

    /// 확정된 말을 AI가 문맥에 맞게 다듬는다. 밀렸으면 최근 두 줄만 맡기고, 너무 늦게 온 번역은 띄우지 않는다.
    private func polishNext(_ write: ([String], [Cue]) async -> [String]) async -> Bool {
        guard !waiting.isEmpty else { return false }
        let jobs = waiting.suffix(2)
        let (lines, spoken, now) = (jobs.map { $0.line }, jobs.map { $0.spoken }, session)
        waiting = []
        let texts = await write(lines.map(\.source), history)
        guard !Task.isCancelled, now == session, texts.count == lines.count else { return true }
        let done = zip(lines, texts).map { Cue(id: $0.id, start: $0.start, end: 0, source: $0.source, text: $1) }
        history = Array((history + done).suffix(8))
        // 짧은 대사가 잇따르면 앞 자막을 읽을 틈을 준다.
        let rest = 0.8 - Date().timeIntervalSince(shownAt)
        if rest > 0 { try? await Task.sleep(for: .seconds(rest)) }
        let fresh = zip(done, spoken).filter { pair in Date().timeIntervalSince(pair.1) < Self.tooLate }.map { pair in pair.0 }
        guard !Task.isCancelled, now == session, !deck.watching, !deck.scanning, let last = fresh.last else { return true }
        show(Cue(id: last.id, start: fresh[0].start, end: 0, source: Self.joined(fresh.map(\.source)), text: fresh.map(\.text).joined(separator: " ")))
        shownAt = Date()
        return true
    }

    /// 말이 끝나고 이만큼(초) 지난 번역은 이미 지난 장면의 것이다.
    private static let tooLate = 6.0

    private static func joined(_ parts: [String]) -> String {
        parts.reduce("") { a, b in
            guard let z = a.unicodeScalars.last else { return b }
            return a + (z.value > 0x2E80 ? "" : " ") + b
        }
    }

    /// PIP 준비는 그림 층이 화면에 올라간 뒤에 해야 한다.
    func attachPiP() {
        guard pip == nil, AVPictureInPictureController.isPictureInPictureSupported() else { return }
        let p = AVPictureInPictureController(contentSource: .init(sampleBufferDisplayLayer: layer, playbackDelegate: self))
        p.delegate = self
        p.canStartPictureInPictureAutomaticallyFromInline = true
        p.requiresLinearPlayback = true
        pip = p
    }

    func togglePiP() { pipActive ? pip?.stopPictureInPicture() : pip?.startPictureInPicture() }

    func showDemo(_ c: Cue, _ signs: [Cue]) { self.signs = signs; show(c) }

    private func show(_ c: Cue) {
        cue = c
        render()
    }

    /// 훑어 둔 곳을 보는 중이면 그 시각의 자막을 띄운다.
    private func follow() {
        if deck.watching {
            let c = deck.cue
            if c?.id != cue?.id { cue = c; render() }
            wasWatching = true
        } else if let note = deck.note {
            if cue?.text != note { show(Cue(start: 0, end: 0, source: note, text: note)) }
        } else if wasWatching { wasWatching = false; cue = nil; render() }
    }

    private func beat() {
        Task { await deck.look() }
        // 읽을 만큼 보여 줬으면 치운다. 다음 번역이 늦어도 지난 자막이 남아 있지 않게 한다.
        if !deck.watching, !deck.scanning, let c = cue, Date().timeIntervalSince(shownAt) > min(6, max(2.5, 1.5 + Double(c.text.count) * 0.12)) { cue = nil }
        silent = connected && Date().timeIntervalSince(lastSound) > 10
        render() // PIP는 새 그림이 계속 들어와야 살아 있다
    }

    private func render() {
        let size = canvas
        guard let image = CaptionRenderer.draw(cue, signs: signs, size: size, fontSize: 720 * style.font, showSource: style.showSource),
              let sample = Self.sample(image, size) else { return }
        let r = layer.sampleBufferRenderer
        if r.status == .failed { r.flush() }
        r.enqueue(sample)
    }

    private static func sample(_ image: CGImage, _ size: CGSize) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attrs, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
            .draw(image, in: CGRect(origin: .zero, size: size))
        CVPixelBufferUnlockBaseAddress(pixels, [])
        guard let format = try? CMVideoFormatDescription(imageBuffer: pixels) else { return nil }
        let timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        guard let s = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing) else { return nil }
        if let a = CMSampleBufferGetSampleAttachmentsArray(s, createIfNecessary: true) as? [NSMutableDictionary] {
            a.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return s
    }

    // MARK: 방송 확장에서 오는 소리 받기 (폰 안에서만 열리는 통로)

    private func serve() throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: Wire.port)!)
        l.newConnectionHandler = { [weak self] c in
            Task { @MainActor in self?.accept(c) }
        }
        l.start(queue: .main)
        listener = l
    }

    private func accept(_ c: NWConnection) {
        connection?.cancel()
        pictures?.cancel()
        connection = c
        deck.reconnect()
        (waiting, history, known, cue) = ([], [], [], nil)
        session += 1
        lastSound = Date()
        connected = true
        c.start(queue: .main)
        receive(c)
        signs = []
        askForPicture(c)
    }

    /// 1초에 한 장씩만 달라고 한다. 앞 장을 다 읽어야 다음 장을 부르므로 밀리지 않는다.
    private func askForPicture(_ c: NWConnection) {
        pictures = Task { [weak self] in
            while let self, !Task.isCancelled, self.connection === c {
                if self.readsSigns, !self.deck.scanning { break }
                try? await Task.sleep(for: .seconds(1))
            }
            guard !Task.isCancelled, self?.connection === c else { return }
            c.send(content: Wire.pictureRequest, completion: .idempotent)
        }
    }

    private func look(_ data: Data, _ c: NWConnection) {
        pictures = Task { [weak self] in
            let begun = Date()
            await self?.readSigns(data)
            try? await Task.sleep(for: .seconds(max(0.1, 1 - Date().timeIntervalSince(begun))))
            guard !Task.isCancelled else { return }
            self?.askForPicture(c)
        }
    }

    private func readSigns(_ data: Data) async {
        guard readsSigns, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { set([]); return }
        // 세로 화면에는 앱의 단추와 댓글이 섞인다. 켰을 때만 읽는다.
        let language = language
        let seen = image.width > image.height || readsPortrait
            ? await Task.detached { (try? ScreenReader.read(image, language: language, background: true, subtitles: false)) ?? [] }.value : []
        // 우리 자막창의 원문 줄이나, 영상에 이미 박힌 대사 자막은 뺀다.
        let said = ([cue] + history.suffix(4)).compactMap { $0?.source }
        let texts = seen.filter { !ScreenReader.isSpoken($0, in: said) }
        func shown() -> [Cue] { texts.compactMap { t in known.last { ScreenReader.similar($0.source, t) } } }
        set(shown())
        let new = texts.filter { t in !known.contains { ScreenReader.similar($0.source, t) } }
        guard !new.isEmpty, let write else { return }
        let korean = await write(new, history)
        guard !Task.isCancelled, readsSigns else { return }
        known = Array((known + zip(new, korean).map { Cue(start: 0, end: 0, source: $0, text: $1) }).suffix(40))
        set(shown())
    }

    private func set(_ s: [Cue]) {
        if signs != s { signs = s; render() }
    }

    private func receive(_ c: NWConnection) {
        read(c, Wire.headerSize) { [weak self] head in
            guard let self, let (kind, size) = Wire.header(head) else { self?.drop(c); return }
            guard size > 0 else {
                if kind == .picture { self.look(Data(), c) }
                self.receive(c)
                return
            }
            self.read(c, size) { [weak self] body in
                guard let self else { return }
                switch kind {
                case .sound: self.hear(body)
                case .picture: self.look(body, c)
                }
                self.receive(c)
            }
        }
    }

    private func read(_ c: NWConnection, _ count: Int, _ then: @escaping @MainActor (Data) -> Void) {
        c.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                guard let self, self.connection === c else { return }
                if let data, data.count == count { then(data) } else { self.drop(c) }
            }
        }
    }

    private func drop(_ c: NWConnection) {
        guard connection === c else { return }
        c.cancel()
        connection = nil
        connected = false
        pictures?.cancel()
        set([])
    }

    private func hear(_ data: Data) {
        let bytes = [UInt8](data)
        let samples = stride(from: 0, to: bytes.count - 1, by: 2).map { i in
            Float(Int16(bitPattern: UInt16(bytes[i]) | UInt16(bytes[i + 1]) << 8)) / 32_768
        }
        if samples.contains(where: { abs($0) > 0.002 }) { lastSound = Date() }
        for p in deck.hear(samples) { queue?.yield(p) }
    }

    func stop() {
        clock?.invalidate()
        ticker?.invalidate()
        deck.stop()
        queue?.finish()
        work?.cancel()
        polish?.cancel()
        listener?.cancel()
        connection?.cancel()
        pictures?.cancel()
        keepAlive.stop()
        pip?.stopPictureInPicture()
        connected = false
    }
}

extension LiveModel: AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in pipActive = true }
    }
    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ c: AVPictureInPictureController) {
        Task { @MainActor in pipActive = false }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        Task { @MainActor in problem = "PIP창을 열지 못했습니다. (\(error.localizedDescription))" }
    }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, setPlaying playing: Bool) {}
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_ c: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }
    nonisolated func pictureInPictureControllerIsPlaybackPaused(_ c: AVPictureInPictureController) -> Bool { false }
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) {}
    nonisolated func pictureInPictureController(_ c: AVPictureInPictureController, skipByInterval i: CMTime, completion: @escaping () -> Void) { completion() }
}
