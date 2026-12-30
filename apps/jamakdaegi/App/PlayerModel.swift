import AVFoundation
import AVKit

/// 자막이 준비되지 않은 곳 앞에서는 영상을 세운다. 그래서 자막이 말보다 늦을 수 없다.
@MainActor @Observable
final class PlayerModel: NSObject {
    let player = AVPlayer()
    private(set) var now = 0.0
    private(set) var duration = 0.0
    private(set) var readyUntil = 0.0
    private(set) var cues: [Cue] = []
    private(set) var wants = true
    private(set) var holding = true
    private(set) var problem: String?
    private(set) var aspect = 16.0 / 9
    var style: CaptionStyle { didSet { styleChanged(from: oldValue) } }

    @ObservationIgnored let store: CaptionStore
    @ObservationIgnored private var asset: AVURLAsset
    @ObservationIgnored private var videoSize = CGSize(width: 1280, height: 720)
    @ObservationIgnored private var composition: AVMutableVideoComposition?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var signs: VideoLanguage?   // nil이면 화면 글자를 읽지 않는다
    @ObservationIgnored private var heardUntil = 0.0
    @ObservationIgnored private var seenUntil = 0.0
    @ObservationIgnored private var coveredFrom = 0.0
    @ObservationIgnored private var ticker: Any?
    @ObservationIgnored private var watch: NSKeyValueObservation?
    @ObservationIgnored private var makeEngine: (() async throws -> Listener)?
    @ObservationIgnored private var engine: Listener?
    @ObservationIgnored private var write: (([String], [Cue]) async -> [String])?

    init(url: URL) {
        let style = CaptionStyle.load("player")
        self.style = style
        store = CaptionStore(style: style)
        asset = AVURLAsset(url: url)
        super.init()
    }

    func open(signs: VideoLanguage?, engine: @escaping () async throws -> Listener, write: @escaping ([String], [Cue]) async -> [String]) async {
        makeEngine = engine
        self.signs = signs
        self.write = write
        guard await prepareVideo() else { return }
        listen(from: 0)
    }

    /// 화면 확인용: 정해진 자막으로 연다.
    func openDemo(_ cues: [Cue], signs: [Cue], at t: Double) async {
        guard await prepareVideo() else { return }
        store.add(cues)
        signs.forEach(store.addSign)
        self.cues = cues
        readyUntil = .infinity
        wants = false
        seek(t)
    }

    private func prepareVideo() async -> Bool {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
            duration = try await asset.load(.duration).seconds
            let store = store
            let c = try await AVMutableVideoComposition.videoComposition(with: asset) { request in
                request.finish(with: store.compose(request.sourceImage, at: request.compositionTime.seconds), context: nil)
            }
            videoSize = c.renderSize
            composition = c
            let item = AVPlayerItem(asset: asset)
            applyLayout(to: item)
            player.replaceCurrentItem(with: item)
        } catch {
            problem = "이 영상은 열 수 없습니다. (\(error.localizedDescription))"
            return false
        }
        ticker = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        // PIP 창의 재생·정지 단추로 바꾼 것도 따라간다.
        watch = player.observe(\.timeControlStatus) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in self?.statusChanged(status) }
        }
        return true
    }

    private func listen(from t: Double) {
        work?.cancel()
        watching?.cancel()
        store.clear()
        cues = []
        coveredFrom = t
        readyUntil = t
        heardUntil = t
        seenUntil = signs == nil ? .infinity : t
        let (asset, store) = (asset, store)
        work = Task { [weak self] in
            do {
                guard let self, let write = self.write else { return }
                if self.engine == nil { self.engine = try await self.makeEngine?() }
                guard let engine = self.engine else { return }
                try await FilePipeline.run(asset: asset, from: t, engine: engine, store: store, write: write) { [weak self] ready in
                    await self?.advance(heard: ready)
                }
            } catch is CancellationError {
            } catch {
                self?.problem = error.localizedDescription
                self?.advance(heard: .infinity)
            }
        }
        guard let signs, let write else { return }
        watching = Task { [weak self] in
            do {
                try await ScreenReader.run(asset: asset, from: t, language: signs, store: store, write: write) { [weak self] ready in
                    await self?.advance(seen: ready)
                }
            } catch is CancellationError {
            } catch { self?.advance(seen: .infinity) }
        }
    }

    private func advance(heard: Double? = nil, seen: Double? = nil) {
        guard !Task.isCancelled else { return }
        if let heard { heardUntil = heard }
        if let seen { seenUntil = seen }
        readyUntil = min(heardUntil, seenUntil)
        cues = store.all
        sync()
    }

    private func tick(_ t: Double) {
        now = t
        store.playhead = t
        sync()
    }

    /// 싱크의 핵심. 멈췄다면 2.5초 분량이 쌓인 뒤 다시 튼다.
    private func sync() {
        let ahead = readyUntil - now
        holding = ahead < (holding ? 2.5 : 0.3)
        let play = wants && !holding
        if play, player.timeControlStatus == .paused, now < duration - 0.05 { player.play() }
        if !play, player.timeControlStatus != .paused { player.pause() }
    }

    private func statusChanged(_ s: AVPlayer.TimeControlStatus) {
        guard s == player.timeControlStatus else { return }
        if s == .playing { wants = true } else if s == .paused, !holding { wants = false }
    }

    func togglePlay() {
        if now >= duration - 0.05 { seek(0) }
        wants.toggle()
        sync()
    }

    func seek(_ t: Double) {
        let t = min(max(0, t), duration)
        now = t
        store.playhead = t
        player.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if write != nil, t < coveredFrom || t > readyUntil + 20 { listen(from: t) }
        sync()
    }

    private func styleChanged(from old: CaptionStyle) {
        guard old != style else { return }
        store.style = style
        style.save("player")
        if let item = player.currentItem { applyLayout(to: item) }
        if player.timeControlStatus == .paused { // 멈춘 화면도 새 모양으로 다시 그린다
            player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private func applyLayout(to item: AVPlayerItem) {
        guard let c = composition?.mutableCopy() as? AVMutableVideoComposition else { return }
        c.renderSize = CaptionLayout(video: videoSize, style: style).canvas
        aspect = c.renderSize.width / c.renderSize.height
        item.videoComposition = c
    }

    func close() {
        work?.cancel()
        watching?.cancel()
        watch = nil
        if let ticker { player.removeTimeObserver(ticker) }
        ticker = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
    }
}
