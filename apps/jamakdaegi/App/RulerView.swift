import SwiftUI

/// 노란 자. 빨간 선이 지금 보는 순간이고, 오른쪽 검은 칸이 미리 준비된 자막이다. 밀면 그 시각으로 간다.
struct RulerView: View {
    var now: Double
    var cues: [Cue]
    var readyUntil: Double
    var seek: ((Double) -> Void)?
    @State private var origin: Double?

    private let points = 34.0 // 1초의 폭
    private let back = 70.0

    var body: some View {
        Canvas { g, size in
            g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.ruler))
            func x(_ t: Double) -> Double { (t - now) * points + back }
            let last = now + (size.width - back) / points
            var k = max(0, Int((now - back / points) * 5))
            while Double(k) / 5 <= last {
                let major = k % 5 == 0
                g.fill(Path(CGRect(x: x(Double(k) / 5), y: 0, width: major ? 2 : 1, height: major ? 20 : 10)), with: .color(.ink))
                if k % 10 == 0 {
                    g.draw(Text(verbatim: "\(k / 5)").font(.pretendard(13)).foregroundStyle(Color.ink),
                           at: CGPoint(x: x(Double(k) / 5) + 6, y: 20), anchor: .leading)
                }
                k += 1
            }
            let top = 34.0, height = size.height - top - 10
            for c in cues where c.end > now - 4 && c.start < last {
                let rect = CGRect(x: x(c.start), y: top, width: max(3, (c.end - c.start) * points - 3), height: height)
                g.fill(Path(rect), with: .color(.ink))
                g.drawLayer { l in
                    l.clip(to: Path(rect.insetBy(dx: 6, dy: 0)))
                    l.draw(Text(c.text).font(.pretendard(14)).foregroundStyle(Color.paper),
                           at: CGPoint(x: rect.minX + 9, y: rect.midY), anchor: .leading)
                }
            }
            if readyUntil < last { // 아직 듣지 않은 부분은 빗금
                let area = CGRect(x: x(readyUntil), y: top, width: size.width, height: height)
                g.drawLayer { l in
                    l.clip(to: Path(area))
                    var d = area.minX - height
                    while d < size.width {
                        l.stroke(Path { $0.move(to: .init(x: d, y: area.maxY)); $0.addLine(to: .init(x: d + height, y: top)) }, with: .color(.ink), lineWidth: 1)
                        d += 9
                    }
                }
            }
            g.fill(Path(CGRect(x: back - 1.5, y: 0, width: 3, height: size.height)), with: .color(.needle))
        }
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { v in
                let start = origin ?? now
                origin = start
                seek?(start - v.translation.width / points)
            }
            .onEnded { _ in origin = nil })
        .accessibilityElement()
        .accessibilityLabel("재생 위치")
        .accessibilityValue("\(Int(now))초")
        .accessibilityAdjustableAction { seek?(now + ($0 == .increment ? 10 : -10)) }
    }
}
