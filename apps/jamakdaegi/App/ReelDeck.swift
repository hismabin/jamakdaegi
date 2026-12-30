import Foundation

/// 다른 앱 영상을 미리 빨리 틀어 '훑어' 두면, 다시 볼 때 소리로 지금 자리를 찾아 자막을 제때 띄운다.
/// 훑지 않고 그냥 본 것은 기록하지 않는다. 배경음악이 같은 다른 화를 아는 소리로 착각해 옛 자막을 띄우기 때문이다.
@MainActor @Observable
final class ReelDeck {
    static let shared = ReelDeck()
    struct Piece { let reel: Reel; let segment: SpeechSegment; let born = Date(); let scanning: Bool }

    private(set) var scanning = false
    private(set) var watching = false
    private(set) var minutes = 0.0          // 이번에 훑은 길이(분)
    private(set) var count = 0
    private(set) var translated = 0.0       // 이번 것 중 옮겨 둔 길이(분)
    private(set) var kept = 0.0             // 저장해 둔 전체 길이(분)
    var speed = UserDefaults.standard.object(forKey: "scanSpeed") as? Double ?? 1.5 { didSet { UserDefaults.standard.set(speed, forKey: "scanSpeed") } }
    /// 화면을 거쳐 오느라 늦은 만큼 자막을 당긴다.
    var lead = UserDefaults.standard.object(forKey: "lead") as? Double ?? 0.15 { didSet { UserDefaults.standard.set(lead, forKey: "lead") } }

    @ObservationIgnored private(set) var reels: [Reel] = []
    @ObservationIgnored private(set) var current: Reel?          // 지금 기록하는 것
    @ObservationIgnored private var place: (reel: Reel, at: Double, total: Int)?  // total번째 소리가 at초다
    @ObservationIgnored private var shape = SoundShape(speed: 1)
    @ObservationIgnored private var segmenter = Segmenter(maxSeconds: 4)
    @ObservationIgnored private var recent: [Float] = []
    @ObservationIgnored private var total = 0
    @ObservationIgnored private var arrived = Date()
    @ObservationIgnored private var misses = 0
    @ObservationIgnored private var guess: (reel: Reel, offset: Double)?   // 한 번 맞은 자리. 두 번 이어서 맞아야 믿는다
    @ObservationIgnored private var looking = false
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var saved = Date()
    @ObservationIgnored private var translating: Task<Void, Never>?
    @ObservationIgnored private let file: URL?
    private static let rate = Double(Segmenter.rate)

    init(file: URL? = URL.applicationSupportDirectory.appending(path: "reels.plist")) {
        self.file = file
        if let file, let d = try? Data(contentsOf: file), let r = try? PropertyListDecoder().decode([Reel].self, from: d) { reels = r.filter(\.scanned) }
        tally()
    }

    // MARK: 시작과 끝

    func start(write: @escaping ([String], [Cue]) async -> [String]) {
        translating = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if await !self.writeNext(write) { try? await Task.sleep(for: .milliseconds(200)) }
            }
        }
    }

    func stop() {
        translating?.cancel()
        closeReel()
        save()
    }

    func startScan() {
        closeReel()
        place = nil
        watching = false
        scanning = true
        (minutes, translated, count) = (0, 0, 0)
    }
    func endScan() { scanning = false; closeReel() }

    func clear() {
        closeReel()
        place = nil
        watching = false
        reels = []
        dirty = true
        save()
    }

    /// 소리 통로가 새로 이어졌다.
    func reconnect() { closeReel(); place = nil; guess = nil; watching = false; recent = [] }

    // MARK: 소리

    /// 받아쓸 말 덩어리를 돌려준다. 아는 자리를 보는 중이면 받아쓸 것이 없다.
    func hear(_ samples: [Float]) -> [Piece] {
        total += samples.count
        arrived = Date()
        recent = Array((recent + samples).suffix(Int(5 * Self.rate)))
        guard !watching else { return [] }
        let reel = current ?? openReel()
        if reel.scanned {
            reel.shape += shape.push(samples)
            dirty = true
        }
        let found = segmenter.push(samples)
        return found.map { Piece(reel: reel, segment: $0, scanning: scanning) }
    }

    func add(_ heard: [Phrase], _ reel: Reel) {
        guard reel.scanned else { return }
        let s = reel.speed
        let new = heard.map { Phrase(text: $0.text, start: $0.start * s, end: $0.end * s) }
        reel.heard += new.filter { reel.open || $0.start < reel.length } // 잘라 낸 끝부분의 말은 버린다
        dirty = true
    }

    private func openReel() -> Reel {
        let r = Reel(speed: scanning ? speed : 1, scanned: scanning)
        if scanning { reels.append(r) }
        current = r
        shape = SoundShape(speed: r.speed)
        segmenter = scanning ? Segmenter() : Segmenter(maxSeconds: 4, hasty: true)
        return r
    }

    private func closeReel() {
        guard let r = current else { return }
        current = nil
        r.open = false
        if r.length < 8 { reels.removeAll { $0 === r } }
        while reels.reduce(0, { $0 + $1.length }) > 8 * 3600, reels.count > 1 { reels.removeFirst() }
        tally()
    }

    // MARK: 지금 자리

    /// 지금 보는 곳. 영상을 멈춰 소리가 끊기면 시각도 멈춘다.
    var now: (reel: Reel, t: Double)? {
        guard watching, let p = place else { return nil }
        return (p.reel, p.at + Double(total - p.total) / Self.rate + min(0.3, Date().timeIntervalSince(arrived)))
    }
    /// 자리가 의심스러우면 틀린 자막보다 빈 창이 낫다.
    var cue: Cue? { misses >= 2 ? nil : now.flatMap { $0.reel.cue(at: $0.t + lead) } }

    /// 0.5초마다 부른다.
    func look() async {
        tally()
        if Date().timeIntervalSince(saved) > 60 { save() }
        guard !looking, Date().timeIntervalSince(arrived) < 1 else { return }
        looking = true
        defer { looking = false }
        let loud = recent.suffix(Int(3 * Self.rate))
        guard loud.count == Int(3 * Self.rate), (loud.reduce(0) { $0 + $1 * $1 } / Float(loud.count)).squareRoot() > 0.002 else { return }

        let end = total
        if let n = now { // 짐작한 자리 근처가 맞는지
            let from = max(0, n.t - 3 - 2 - Double(misses) * 0.7), to = min(n.reel.length, n.t + 1.5)
            if let hit = await match([(n.reel, from, to)], seconds: 3), hit.score > 0.6 {
                misses = 0
                place = (hit.reel, hit.t, end)
                return
            }
            misses += 1
            if misses < 2 { return }
        }
        let places = reels.map { r -> (Reel, Double, Double) in (r, 0, r === current && r.speed < 1.2 ? r.length - 12 : r.length) }.filter { $0.2 > 5 }
        if recent.count >= Int(5 * Self.rate), let hit = await match(places, seconds: 5), hit.score > 0.72, hit.score - hit.second > 0.06 {
            let offset = hit.t - Double(end) / Self.rate
            guard let g = guess, g.reel === hit.reel, abs(g.offset - offset) < 0.3 else { guess = (hit.reel, offset); return }
            guess = nil
            if let c = current {
                // 다시 보기 시작한 뒤에 덧붙은 부분은 기록이 아니다.
                if c === hit.reel { c.trim(to: c.length - 10 * c.speed) }
                closeReel()
            }
            (misses, scanning, watching) = (0, false, true)
            place = (hit.reel, hit.t, end)
        } else {
            guess = nil
            if watching, misses > 4 { // 훑지 않은 곳으로 넘어갔다
                watching = false
                place = nil
            }
        }
    }

    private func match(_ places: [(Reel, Double, Double)], seconds: Double) async -> (reel: Reel, t: Double, score: Float, second: Float)? {
        let query = Array(recent.suffix(Int(seconds * Self.rate)))
        let b = SoundShape.bands
        let parts = places.map { r, from, to in
            let a = Int(from / SoundShape.step), z = min(r.shape.count / b, Int(to / SoundShape.step))
            return (a, a < z ? r.shape[a * b..<z * b] : [])
        }
        let hits = await Task.detached { () -> [(Int, Int, Float, Float)] in
            let q = SoundShape(speed: 1).push(query)
            return parts.enumerated().compactMap { i, p in SoundShape.find(q, in: p.1).map { (i, p.0 + $0.at, $0.score, $0.second) } }
        }.value
        // 같은 영상을 두 번 훑었으면 새 기록을 고른다. 한 기록 안에서 비슷한 곳(주제가 등)이 여럿이면 second가 높다.
        guard let top = hits.map(\.2).max(), let best = hits.last(where: { $0.2 > top - 0.06 }) else { return nil }
        let reel = places[best.0].0
        // 빨리 튼 소리는 창 하나가 더 긴 시간을 덮는다. 그 차이를 바로잡는다.
        let t = Double(best.1) * SoundShape.step + 0.032 * (reel.speed - 1) + seconds
        return (reel, t, best.2, best.3)
    }

    // MARK: 번역

    private func writeNext(_ write: ([String], [Cue]) async -> [String]) async -> Bool {
        if !watching, !scanning, current != nil, Date().timeIntervalSince(arrived) < 2 { return false } // 바로 번역하는 중에는 비켜 준다
        var jobs: [(Reel, Double)] = []
        if let n = now { jobs.append((n.reel, n.t)) }
        jobs += reels.reversed().map { ($0, 0) }
        for (r, from) in jobs {
            let lines = r.lines
            guard let first = lines.indices.first(where: { r.cues[$0] == nil && lines[$0].end > from }) else { continue }
            let batch = (first..<min(first + 6, lines.count)).prefix { r.cues[$0] == nil && lines[$0].start - lines[first].start < 30 }
            if r.open, first + 8 > lines.count, Date().timeIntervalSince(arrived) < 2 { continue } // 뒷말이 더 모이면 옮긴다
            let history = (max(0, first - 8)..<first).compactMap { r.cues[$0] }
            let korean = await write(batch.map { lines[$0].text }, history)
            guard !Task.isCancelled else { return true }
            for (i, k) in zip(batch, korean) where i < r.lines.count {
                let p = lines[i]
                var end = max(p.end + 0.2, p.start + 1.2)
                if i + 1 < lines.count { end = min(end, max(lines[i + 1].start, p.start + 0.3)) }
                r.cues[i] = Cue(start: p.start, end: end, source: p.text, text: k)
            }
            dirty = true
            return true
        }
        return false
    }

    // MARK: 저장과 알림

    private func tally() {
        kept = reels.reduce(0) { $0 + $1.length } / 60
        guard let r = current ?? now?.reel ?? reels.last else { return }
        (minutes, count, translated) = (r.length / 60, r.lines.count, r.translatedUntil / 60)
    }

    var note: String? {
        guard scanning, let r = current else { return scanning ? "훑을 준비가 됐습니다. 영상을 \(speed.formatted())배속으로 트세요" : nil }
        func clock(_ m: Double) -> String { "\(Int(m))분 \(Int(m * 60) % 60)초" }
        return "훑는 중 \(clock(minutes)), 대사 \(count)줄\n번역 \(clock(min(translated, minutes)))까지"
    }

    private func save() {
        saved = Date()
        guard dirty, let file else { return }
        dirty = false
        let coder = PropertyListEncoder()
        coder.outputFormat = .binary
        guard let d = try? coder.encode(reels) else { return }
        Task.detached { try? d.write(to: file, options: .atomic) }
    }
}
