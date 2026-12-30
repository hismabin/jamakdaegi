import Accelerate

/// 빨리 튼 말을 높낮이는 그대로 두고 천천히 늘린다. 빠른 말에서는 받아쓰기가 글자를 빠뜨리기 때문이다.
enum Stretch {
    static func slow(_ s: SpeechSegment, by k: Double) -> SpeechSegment {
        guard k > 1.01 else { return s }
        let a = s.audioStart
        return SpeechSegment(start: a + (s.start - a) * k, end: a + (s.end - a) * k, audioStart: a, pcm: slow(s.pcm, by: k))
    }

    /// 소리를 짧게 잘라, 앞 조각과 물결이 가장 잘 이어지는 자리를 골라 겹쳐 붙인다.
    static func slow(_ x: [Float], by k: Double) -> [Float] {
        let n = 480, half = n / 2, reach = 160
        guard x.count > n * 2 else { return x }
        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        let pad = x + [Float](repeating: 0, count: n + reach + half)
        var out = [Float](repeating: 0, count: Int(Double(x.count) * k) + n)
        for i in 0..<n { out[i] = i < half ? pad[i] : pad[i] * window[i] }
        var before = 0, o = half
        var score = [Float](repeating: 0, count: reach * 2 + 1)
        while o + n < out.count {
            let a = Int(Double(o) / k)
            if a + n > x.count { break }
            let low = max(0, a - reach), count = a + reach - low + 1
            pad.withUnsafeBufferPointer { p in
                vDSP_conv(p.baseAddress! + low, 1, p.baseAddress! + before + half, 1, &score, 1, vDSP_Length(count), vDSP_Length(n))
                var energy: Float = 0
                vDSP_svesq(p.baseAddress! + low, 1, &energy, vDSP_Length(n))
                for i in 0..<count {
                    score[i] /= max(energy, 1e-6).squareRoot()
                    energy += p[low + i + n] * p[low + i + n] - p[low + i] * p[low + i]
                }
            }
            before = low + Int(vDSP.indexOfMaximum(score[0..<count]).0)
            for i in 0..<n { out[o + i] += pad[before + i] * window[i] }
            o += half
        }
        return Array(out[..<o])
    }
}
