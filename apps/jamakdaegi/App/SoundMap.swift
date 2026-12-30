import Accelerate

/// 소리의 생김새. 0.04초마다 16칸의 세기를 적는다. 빨리 튼 소리도 높낮이는 그대로라 원래 속도의 소리와 맞춰 볼 수 있다.
final class SoundShape {
    static let bands = 16
    static let step = 0.04      // 원래 속도로 쳤을 때 한 칸의 길이(초)
    private static let size = 1024
    private static let edges: [Int] = (0...bands).map { Int((150 * pow(5500.0 / 150, Double($0) / Double(bands)) / 15.625).rounded(.up)) }

    private let hop: Double
    private var rest: [Float] = []
    private var next = 0.0
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!

    init(speed: Double) { hop = 16_000 * Self.step / speed }

    func push(_ samples: [Float]) -> [Float] {
        rest += samples
        var out: [Float] = []
        while Int(next) + Self.size <= rest.count {
            out += frame(Int(next))
            next += hop
        }
        let used = min(Int(next), rest.count)
        rest.removeFirst(used)
        next -= Double(used)
        return out
    }

    private func frame(_ at: Int) -> [Float] {
        let x = vDSP.multiply(rest[at..<at + Self.size], window)
        var re = [Float](repeating: 0, count: 512), im = re, power = re
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { i in
                var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, 512) }
                fft.forward(input: z, output: &z)
                vDSP_zvmags(&z, 1, &power, 1, 512)
            }
        }
        return (0..<Self.bands).map { b in log(vDSP.sum(power[Self.edges[b]..<Self.edges[b + 1]]) / 4 + 1e-3) }
    }

    /// 짧은 소리가 긴 기록의 어디쯤인지 찾는다. second는 다른 자리의 최고 점수다.
    static func find(_ q: [Float], in r: ArraySlice<Float>) -> (at: Int, score: Float, second: Float)? {
        let m = q.count / bands, n = r.count / bands - m + 1
        guard m > 10, n > 0 else { return nil }
        var query = q
        for b in 0..<bands {
            var mean: Float = 0
            query.withUnsafeMutableBufferPointer { p in
                vDSP_meanv(p.baseAddress! + b, bands, &mean, vDSP_Length(m))
                var minus = -mean
                vDSP_vsadd(p.baseAddress! + b, bands, &minus, p.baseAddress! + b, bands, vDSP_Length(m))
            }
        }
        let length = vDSP.sumOfSquares(query).squareRoot()
        guard length > 0.01 else { return nil }
        var total = [Float](repeating: 0, count: n), part = total
        var spread = [Double](repeating: 0, count: n)
        r.withUnsafeBufferPointer { ref in
            query.withUnsafeBufferPointer { p in
                for b in 0..<bands {
                    vDSP_conv(ref.baseAddress! + b, bands, p.baseAddress! + b, bands, &part, 1, vDSP_Length(n), vDSP_Length(m))
                    vDSP.add(total, part, result: &total)
                    var sum = 0.0, square = 0.0
                    for i in 0..<m { let v = Double(ref[i * bands + b]); sum += v; square += v * v }
                    for i in 0..<n {
                        spread[i] += square - sum * sum / Double(m)
                        guard i + 1 < n else { break }
                        let old = Double(ref[i * bands + b]), new = Double(ref[(i + m) * bands + b])
                        sum += new - old; square += new * new - old * old
                    }
                }
            }
        }
        for i in 0..<n { total[i] /= length * Float(max(spread[i], 1e-6).squareRoot()) }
        let (at, score) = vDSP.indexOfMaximum(total)
        var second: Float = 0
        for i in 0..<n where abs(i - Int(at)) > 50 { second = max(second, total[i]) }
        return (Int(at), score, second)
    }
}
