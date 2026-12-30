import CoreImage
import UIKit

struct Cue: Equatable, Identifiable, Codable {
    var id = UUID()
    var start: Double
    var end: Double
    var source: String
    var text: String
}

/// 자막창 모양. 전부 영상 크기에 대한 비율이라 PIP로 작아져도 그대로 줄어든다.
struct CaptionStyle: Codable, Equatable {
    var below = false       // false: 영상 위의 검은 창, true: 영상 아래에 붙인 칸
    var width = 0.9
    var height = 0.24
    var font = 0.062        // 영상 가로에 대한 글자 크기
    var showSource = false

    static func load(_ key: String) -> CaptionStyle {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? .init()
    }
    func save(_ key: String) { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: key) }
}

struct CaptionLayout: Equatable {
    var canvas: CGSize
    var video: CGRect
    var box: CGRect         // 왼쪽 위가 (0,0)

    init(video size: CGSize, style: CaptionStyle) {
        func even(_ v: Double) -> Double { max(2, (v / 2).rounded() * 2) }
        let w = even(size.width), h = even(size.height)
        let boxW = even(w * style.width), boxH = even(h * style.height)
        video = CGRect(x: 0, y: 0, width: w, height: h)
        canvas = CGSize(width: w, height: style.below ? h + boxH : h)
        box = CGRect(x: (w - boxW) / 2, y: style.below ? h : h - boxH - h * 0.04, width: boxW, height: boxH)
    }
}

enum CaptionRenderer {
    static func font(_ size: CGFloat) -> UIFont {
        UIFont(name: "Pretendard-Bold", size: size) ?? .systemFont(ofSize: size, weight: .bold)
    }

    /// 검은 창에 흰 글씨. 글자가 창을 넘치면 맞을 때까지 줄인다. 잘리는 글자가 없어야 한다.
    static func draw(_ cue: Cue?, signs: [Cue] = [], size: CGSize, fontSize: CGFloat, showSource: Bool) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            guard cue != nil || !signs.isEmpty else { return }
            let inner = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.04, dy: size.height * 0.08)
            var points = fontSize
            var text = compose(cue, signs, points, showSource)
            var need = measure(text, inner.width)
            while points > 6, need.height > inner.height || need.width > inner.width {
                points *= 0.93
                text = compose(cue, signs, points, showSource)
                need = measure(text, inner.width)
            }
            text.draw(with: CGRect(x: inner.minX, y: (size.height - need.height) / 2, width: inner.width, height: need.height),
                      options: .usesLineFragmentOrigin, context: nil)
        }.cgImage
    }

    private static func measure(_ t: NSAttributedString, _ width: CGFloat) -> CGSize {
        let r = t.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin, context: nil)
        return CGSize(width: ceil(r.width), height: ceil(r.height))
    }

    /// 화면 글자는 노란색으로 위에, 귀로 들은 대사는 흰색으로 아래에 쓴다.
    private static func compose(_ cue: Cue?, _ signs: [Cue], _ points: CGFloat, _ showSource: Bool) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineBreakStrategy = .hangulWordPriority
        let out = NSMutableAttributedString()
        func line(_ s: String, _ size: CGFloat, _ color: UIColor) {
            out.append(.init(string: (out.length > 0 ? "\n" : "") + s, attributes: [.font: font(size), .foregroundColor: color, .paragraphStyle: p]))
        }
        for s in signs { line(s.text, points * 0.8, signColor) }
        if let cue {
            if showSource, cue.source != cue.text { line(cue.source, points * 0.6, UIColor(white: 0.75, alpha: 1)) }
            line(cue.text, points, .white)
        }
        return out
    }
    static let signColor = UIColor(red: 1, green: 0.82, blue: 0.2, alpha: 1)
}

/// 자막 목록과 모양을 담는다. 영상 합성은 다른 스레드에서 읽으므로 잠금을 쓴다.
final class CaptionStore: @unchecked Sendable {
    private let lock = NSLock()
    private var cues: [Cue] = []
    private var signs: [Cue] = []   // 화면에 나온 글자
    private var _style: CaptionStyle
    private var _playhead = 0.0
    private var cached: (cue: Cue?, signs: [Cue], layout: CaptionLayout, style: CaptionStyle, image: CIImage?)?

    init(style: CaptionStyle) { _style = style }

    var style: CaptionStyle { get { lock.withLock { _style } } set { lock.withLock { _style = newValue } } }
    var playhead: Double { get { lock.withLock { _playhead } } set { lock.withLock { _playhead = newValue } } }
    var all: [Cue] { lock.withLock { cues } }

    func add(_ new: [Cue]) {
        lock.withLock { cues = (cues + new).sorted { $0.start < $1.start } }
    }
    func clear() { lock.withLock { cues = []; signs = [] } }

    func addSign(_ c: Cue) { lock.withLock { signs.append(c) } }
    func trimSign(_ id: UUID, at t: Double) {
        lock.withLock { if let i = signs.firstIndex(where: { $0.id == id }) { signs[i].end = min(signs[i].end, max(t, signs[i].start + 1.5)) } }
    }
    func signs(at t: Double) -> [Cue] { lock.withLock { Array(signs.filter { $0.start <= t + 0.001 && t <= $0.end }.suffix(3)) } }
    func recent(before t: Double) -> [Cue] { lock.withLock { Array(cues.filter { $0.start < t }.suffix(6)) } }
    /// 화면 글자가 그 무렵 대사를 받아 적은 자막인지 본다.
    func isSpoken(_ text: String, near t: Double) -> Bool {
        let said = lock.withLock { cues.filter { abs($0.start - t) < 8 }.map(\.source) }
        return ScreenReader.isSpoken(text, in: said)
    }

    func cue(at t: Double) -> Cue? {
        lock.withLock {
            guard let c = cues.last(where: { $0.start <= t + 0.001 }) else { return nil }
            // 짧은 말은 읽을 시간을 준다. 다음 자막이 오면 바로 비킨다.
            return t <= max(c.end + 0.3, c.start + 1.2) ? c : nil
        }
    }

    /// 영상 한 장면 위(또는 아래)에 그 시각의 자막을 얹는다.
    func compose(_ frame: CIImage, at t: Double) -> CIImage {
        let cue = cue(at: t)
        let signs = signs(at: t)
        let style = style
        let layout = CaptionLayout(video: frame.extent.size, style: style)
        let hit = lock.withLock { cached }
        let image: CIImage?
        if let hit, hit.cue == cue, hit.signs == signs, hit.layout == layout, hit.style == style {
            image = hit.image
        } else {
            // 말이 없을 때는 창도 없앤다.
            image = cue == nil && signs.isEmpty ? nil : CaptionRenderer.draw(
                cue, signs: signs, size: layout.box.size, fontSize: layout.canvas.width * style.font, showSource: style.showSource
            ).map { CIImage(cgImage: $0) }
            lock.withLock { cached = (cue, signs, layout, style, image) }
        }
        let H = layout.canvas.height
        let black = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: layout.canvas))
        var out = frame.transformed(by: .init(translationX: -frame.extent.minX, y: H - layout.video.height - frame.extent.minY))
            .composited(over: black)
        if let image {
            out = image.transformed(by: .init(translationX: layout.box.minX, y: H - layout.box.maxY)).composited(over: out)
        }
        return out.cropped(to: black.extent)
    }
}
