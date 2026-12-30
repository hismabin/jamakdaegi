import Foundation

struct SpeechSegment {
    let start: Double       // 말이 시작된 시각 (영상 기준 초)
    let end: Double
    let audioStart: Double  // pcm 첫 샘플의 시각. 첫 자음이 잘리지 않게 말보다 조금 앞선다
    let pcm: [Float]
}

/// 소리를 "말 한 덩어리"씩 자른다. 16kHz 모노를 20ms 단위로 음량만 본다.
final class Segmenter {
    static let rate = 16_000
    static let frame = 320
    private static let sec = Double(frame) / Double(rate)

    private struct Open {
        var first: Int
        var start: Int
        var frames: [(samples: [Float], rms: Float)]
        var loud = 1
        var quiet = 0
        var lastLoud: Int
    }

    private let base: Double
    private let maxFrames: Int
    private var carry: [Float] = []
    private var index = 0
    private var level: Float = 0
    private var pre: [(samples: [Float], rms: Float)] = []
    private var open: Open?

    private let hasty: Bool

    /// hasty: 실시간. 말이 잠깐만 끊겨도 바로 내준다.
    init(base: Double = 0, maxSeconds: Double = 7, hasty: Bool = false) {
        self.base = base
        self.hasty = hasty
        maxFrames = Int(maxSeconds / Self.sec)
    }

    /// 이 시각 앞에는 아직 처리하지 않은 말이 없다.
    var settledUntil: Double { time(open?.start ?? index) }

    func push(_ samples: [Float]) -> [SpeechSegment] {
        carry += samples
        var done: [SpeechSegment] = []
        var at = 0
        while carry.count - at >= Self.frame {
            if let s = step(Array(carry[at..<at + Self.frame])) { done.append(s) }
            at += Self.frame
        }
        carry.removeFirst(at)
        return done
    }

    func flush() -> SpeechSegment? {
        guard let o = open else { return nil }
        let s = close(o, cut: o.frames.count)
        open = nil
        return s
    }

    private func time(_ i: Int) -> Double { base + Double(i) * Self.sec }

    private func step(_ samples: [Float]) -> SpeechSegment? {
        let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        level = max(rms, level * 0.99)
        let loud = rms > max(0.005, level * 0.12)
        let i = index
        index += 1

        guard var o = open else {
            if loud {
                let frames = pre + [(samples, rms)]
                open = Open(first: i - frames.count + 1, start: i, frames: frames, lastLoud: i)
                pre = []
            } else {
                pre.append((samples, rms))
                if pre.count > 10 { pre.removeFirst() }
            }
            return nil
        }
        open = nil // 배열 복사를 피한다
        o.frames.append((samples, rms))
        if loud { o.loud += 1; o.quiet = 0; o.lastLoud = i } else { o.quiet += 1 }

        // 짧은 말은 조금 더 기다려 뒷말과 붙인다. 너무 토막 나면 번역이 어색해진다.
        let length = Double(o.frames.count) * Self.sec
        if Double(o.quiet) * Self.sec >= (hasty ? (length < 1.5 ? 0.45 : 0.3) : (length < 2.2 ? 0.7 : 0.4)) {
            return close(o, cut: o.frames.count)
        }
        if o.frames.count >= maxFrames { return close(o, cut: quietestCut(o)) }
        open = o
        return nil
    }

    /// 쉼 없이 이어지면 마지막 2.5초 안에서 가장 조용한 곳을 자른다.
    private func quietestCut(_ o: Open) -> Int {
        let f = o.frames
        let range = max(1, f.count - 125)..<(f.count - 2)
        return range.min { a, b in
            f[a - 1].rms + f[a].rms + f[a + 1].rms < f[b - 1].rms + f[b].rms + f[b + 1].rms
        } ?? f.count
    }

    private func close(_ o: Open, cut: Int) -> SpeechSegment? {
        let rest = Array(o.frames[cut...])
        if !rest.isEmpty {
            let first = index - rest.count
            open = Open(first: first, start: first, frames: rest, loud: rest.count, lastLoud: index - 1)
        }
        guard Double(o.loud) * Self.sec >= 0.16 else { return nil } // 딸깍 소리 같은 것
        return SpeechSegment(
            start: time(o.start),
            end: time(min(o.lastLoud + 1, o.first + cut)),
            audioStart: time(o.first),
            pcm: o.frames[..<cut].flatMap(\.samples)
        )
    }
}
