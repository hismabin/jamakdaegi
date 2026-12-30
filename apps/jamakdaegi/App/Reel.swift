import Foundation

/// 한 번 틀어서 알게 된 구간. 소리의 생김새와, 그 시각에 나온 대사와 번역을 담는다. 시각은 모두 원래 속도 기준이다.
final class Reel: Codable {
    var speed = 1.0
    var scanned = false             // 사용자가 '훑기'로 만든 기록. 이것만 저장하고 다시 쓴다
    var shape: [Float] = []
    var heard: [Phrase] = []        // 들은 대사
    var cues: [Int: Cue] = [:]
    var open = true                 // 아직 틀고 있다

    private enum CodingKeys: CodingKey { case speed, scanned, shape, heard, cues }

    init(speed: Double, scanned: Bool) { (self.speed, self.scanned) = (speed, scanned) }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        speed = try c.decode(Double.self, forKey: .speed)
        scanned = try c.decodeIfPresent(Bool.self, forKey: .scanned) ?? (speed > 1)
        shape = try c.decode(Data.self, forKey: .shape).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        heard = try c.decode([Phrase].self, forKey: .heard)
        cues = try c.decode([Int: Cue].self, forKey: .cues)
        open = false
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(speed, forKey: .speed)
        try c.encode(scanned, forKey: .scanned)
        try c.encode(shape.withUnsafeBytes { Data($0) }, forKey: .shape)
        try c.encode(heard, forKey: .heard)
        try c.encode(cues, forKey: .cues)
    }

    var length: Double { Double(shape.count / SoundShape.bands) * SoundShape.step }
    var lines: [Phrase] { heard }
    /// 이 시각까지는 옮겨 두었다.
    var translatedUntil: Double { lines.indices.first { cues[$0] == nil }.map { lines[$0].start } ?? length }

    func cue(at t: Double) -> Cue? {
        cues.values.filter { $0.start <= t && t < $0.end }.max { $0.start < $1.start }
    }

    /// 다시 보기가 시작된 뒤에 잘못 덧붙은 끝부분을 버린다.
    func trim(to t: Double) {
        shape.removeLast(max(0, shape.count - max(0, Int(t / SoundShape.step)) * SoundShape.bands))
        heard.removeAll { $0.start > t }
        cues = cues.filter { $0.key < lines.count }
    }
}
