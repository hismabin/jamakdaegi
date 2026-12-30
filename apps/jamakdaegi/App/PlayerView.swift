import AVKit
import SwiftUI

/// 영상이 나오는 자리. PIP는 아이폰 기본 기능을 그대로 쓴다.
struct VideoSurface: UIViewRepresentable {
    final class Surface: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    let player: AVPlayer
    let ready: (AVPictureInPictureController?) -> Void

    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        let pip = AVPictureInPictureController.isPictureInPictureSupported() ? AVPictureInPictureController(playerLayer: v.playerLayer) : nil
        pip?.canStartPictureInPictureAutomaticallyFromInline = true
        DispatchQueue.main.async { ready(pip) }
        return v
    }
    func updateUIView(_ v: Surface, context: Context) {}
}

struct StylePanel: View {
    @Binding var style: CaptionStyle
    var live = false
    var web = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !live, !web {
                Picker("자막창 자리", selection: $style.below) {
                    Text("영상 위").tag(false)
                    Text("영상 아래").tag(true)
                }.pickerStyle(.segmented)
            }
            row("가로", $style.width, 0.4...1)
            if !web { row("세로", $style.height, live ? 0.1...1 : 0.1...0.7) } // 웹 영상의 자막창 높이는 글에 맞춰진다
            row("글자", $style.font, 0.03...0.13)
            Toggle("원문도 같이 보기", isOn: $style.showSource).font(.pretendard(16)).tint(.ink)
        }
    }

    private func row(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        HStack(spacing: 14) {
            Text(name).font(.pretendard(16)).frame(width: 40, alignment: .leading)
            Slider(value: value, in: range) { Text(name) }.tint(.ink)
        }
    }
}

struct PlayerView: View {
    let url: URL
    let language: VideoLanguage
    var demo: (cues: [Cue], signs: [Cue], at: Double)?

    @Environment(KoreanWriter.self) private var writer
    @Environment(\.dismiss) private var dismiss
    @State private var model: PlayerModel
    @State private var pip: AVPictureInPictureController?

    init(url: URL, language: VideoLanguage, demo: (cues: [Cue], signs: [Cue], at: Double)? = nil) {
        (self.url, self.language, self.demo) = (url, language, demo)
        _model = State(initialValue: PlayerModel(url: url))
    }

    var body: some View {
        @Bindable var model = model
        GeometryReader { geo in
            let wide = geo.size.width > geo.size.height
            VStack(spacing: 0) {
                VideoSurface(player: model.player) { pip = $0 }
                    .aspectRatio(wide ? nil : model.aspect, contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : geo.size.height * 0.5)
                    .background(.black)
                    .overlay(alignment: .topLeading) {
                        if model.holding, model.wants, model.problem == nil {
                            Text("자막을 준비하는 중").font(.pretendard(14)).foregroundStyle(Color.ink)
                                .padding(.horizontal, 10).padding(.vertical, 7).background(Color.ruler).padding(12)
                        }
                    }
                    .onTapGesture { model.togglePlay() }
                if !wide {
                    RulerView(now: model.now, cues: model.cues, readyUntil: model.readyUntil) { model.seek($0) }
                        .frame(height: 92)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            HStack(spacing: 10) {
                                button(model.wants ? "멈춤" : "재생", filled: true) { model.togglePlay() }
                                button("10초 뒤로") { model.seek(model.now - 10) }
                                button("작은 창") { pip?.startPictureInPicture() }.disabled(pip == nil)
                                button("닫기") { dismiss() }
                            }
                            if let p = model.problem ?? writer.broker.problem {
                                Text(p).font(.pretendard(15)).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.ruler)
                            }
                            StylePanel(style: $model.style)
                            if writer.byAI + writer.byBasic > 0 {
                                Text("지금 번역: \(writer.usedBy) (AI \(writer.byAI)줄, 기본 \(writer.byBasic)줄)").font(.pretendard(14)).monospacedDigit()
                            }
                        }
                        .padding(20)
                    }
                }
            }
        }
        .background(Color.paper.ignoresSafeArea())
        .foregroundStyle(Color.ink)
        .preferredColorScheme(.light)
        .task {
            if let demo { await model.openDemo(demo.cues, signs: demo.signs, at: demo.at); return }
            writer.begin()
            writer.broker.prepare(language)
            if writer.useWon { await writer.loadRates() }
            await model.open(
                signs: UserDefaults.standard.object(forKey: "signs") as? Bool ?? true ? language : nil,
                engine: { try await Listeners.make(language) },
                write: { await writer.writeNamed($0, history: $1) }
            )
        }
        .onDisappear { model.close() }
    }

    private func button(_ t: String, filled: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t).font(.pretendard(15)).lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(filled ? Color.paper : Color.ink)
                .background(filled ? Color.ink : .clear)
                .overlay(Rectangle().stroke(Color.ink, lineWidth: 2))
        }
    }
}
