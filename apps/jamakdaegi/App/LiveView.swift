import AVFoundation
import ReplayKit
import SwiftUI

private struct LiveSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer
    let ready: () -> Void
    final class Surface: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.sublayers?.first?.frame = bounds
            CATransaction.commit()
        }
    }
    func makeUIView(context: Context) -> Surface {
        let v = Surface()
        layer.videoGravity = .resizeAspect
        v.layer.addSublayer(layer)
        DispatchQueue.main.async(execute: ready)
        return v
    }
    func updateUIView(_ v: Surface, context: Context) {}
}

/// 아이폰이 정한 '화면 방송 시작' 단추. 누르면 확인 창이 뜬다.
private struct BroadcastButton: UIViewRepresentable {
    /// 사이드로드 도구가 앱 이름표(bundle id)를 바꾸므로, 실제로 깔린 확장에서 읽는다. 확장이 빠진 채 깔렸으면 nil.
    static let extensionID: String? = Bundle.main.builtInPlugInsURL
        .flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) }?
        .first { $0.pathExtension == "appex" }
        .flatMap { Bundle(url: $0)?.bundleIdentifier }

    func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
        let v = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
        v.preferredExtension = Self.extensionID
        v.showsMicrophoneButton = false
        for case let b as UIButton in v.subviews {
            b.tintColor = .white
            b.imageView?.tintColor = .white
            b.setImage(b.image(for: .normal)?.withRenderingMode(.alwaysTemplate), for: .normal)
        }
        return v
    }
    func updateUIView(_ v: RPSystemBroadcastPickerView, context: Context) {}
}

struct LiveView: View {
    let language: VideoLanguage
    var demo: (cue: Cue, signs: [Cue])?
    @AppStorage("signs") private var signs = true
    @AppStorage("signsPortrait") private var portrait = false
    @Environment(KoreanWriter.self) private var writer
    @Environment(\.dismiss) private var dismiss
    @State private var model = LiveModel()
    @State private var problem: String?
    @State private var asking = false
    @State private var scanOpen = false

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("다른 앱 자막").font(.pretendard(34)).tracking(-1)
                    Spacer()
                    Button("닫기") { dismiss() }.font(.pretendard(17)).frame(minWidth: 60, minHeight: 44)
                }
                LiveSurface(layer: model.layer) { model.attachPiP() }
                    .aspectRatio(model.canvas.width / model.canvas.height, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(.black)
                step(1, "빨간 단추를 눌러 방송을 시작합니다. 소리와 화면은 이 폰 안에서만 읽고 바로 버립니다.\(writer.useAI && writer.cloud.hasKey ? " 받아쓴 대사 글만 번역하러 구글로 보냅니다." : "")") {
                    BroadcastButton().frame(width: 56, height: 56).background(Color(red: 0.84, green: 0.14, blue: 0.12))
                    Text(status).font(.pretendard(15))
                }
                step(2, "자막창을 띄우고 보던 앱으로 갑니다. 창은 두 손가락으로 벌려 키웁니다.") {
                    Button { model.togglePiP() } label: {
                        Text(model.pipActive ? "자막창 닫기" : "자막창 띄우기").font(.pretendard(17)).foregroundStyle(Color.paper)
                            .padding(.horizontal, 22).frame(minHeight: 52).background(Color.ink)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("화면 속 글자도 번역 (노란 글씨)", isOn: $signs).font(.pretendard(17)).tint(.ink)
                    if signs {
                        Toggle("세로 화면에서도 읽기", isOn: $portrait).font(.pretendard(17)).tint(.ink)
                        Text("꺼 두면 가로 전체 화면일 때만 읽습니다. 켜면 앱의 단추와 댓글까지 번역될 수 있습니다.").font(.pretendard(14)).lineSpacing(3)
                    }
                }
                StylePanel(style: $model.style, live: true)
                DisclosureGroup(isExpanded: $scanOpen) { scan.padding(.top, 12) } label: {
                    Text("더 맞추고 싶을 때: 미리 훑기").font(.pretendard(17)).frame(minHeight: 44)
                }.tint(.ink)
                if !writer.usedBy.isEmpty { Text("지금 번역: \(writer.usedBy)").font(.pretendard(14)) }
                if let p = problem ?? model.problem ?? writer.broker.problem {
                    Text(p).font(.pretendard(15)).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color.ruler)
                }
            }
            .padding(24)
        }
        .background(Color.paper.ignoresSafeArea())
        .foregroundStyle(Color.ink)
        .preferredColorScheme(.light)
        .task {
            if let demo { model.showDemo(demo.cue, demo.signs); return }
            writer.begin()
            writer.broker.prepare(language)
            if writer.useWon { await writer.loadRates() }
            do {
                let engine = try await Listeners.make(language)
                model.start(language: language, engine: engine) { await writer.writeLive($0, history: $1) }
            } catch { problem = error.localizedDescription }
        }
        .onChange(of: signs, initial: true) { model.readsSigns = signs }
        .onChange(of: portrait, initial: true) { model.readsPortrait = portrait }
        .onDisappear { model.stop() }
    }

    /// 미리 훑기
    private var scan: some View {
        @Bindable var deck = model.deck
        return VStack(alignment: .leading, spacing: 12) {
            Text("하지 않아도 됩니다. 볼 영상을 먼저 빨리 한 번 틀어 둡니다. 그다음 처음부터 보통 속도로 다시 틀면, 소리로 자리를 찾아 자막을 말에 맞춥니다.")
                .font(.pretendard(15)).lineSpacing(4)
            Picker("훑는 속도", selection: $deck.speed) {
                ForEach([1.0, 1.25, 1.5, 2], id: \.self) { Text("\($0.formatted())배").tag($0) }
            }.pickerStyle(.segmented).disabled(deck.scanning)
            Text("보는 앱의 배속과 똑같이 고르세요. 1.5배를 권합니다. 2배는 더 빠르지만 잘못 알아듣는 말이 늘어납니다.")
                .font(.pretendard(14)).lineSpacing(3)
            Button { deck.scanning ? deck.endScan() : deck.startScan() } label: {
                Text(deck.scanning ? "훑기 그만하기" : "훑기 시작").font(.pretendard(17)).foregroundStyle(Color.paper)
                    .padding(.horizontal, 22).frame(minHeight: 52).background(Color.ink)
            }
            if deck.watching { Text("훑어 둔 영상을 알아봤습니다. 자막을 말에 맞추는 중입니다.").font(.pretendard(15)) }
            if let n = deck.note { Text(n).font(.pretendard(15)).monospacedDigit() }
            Stepper("자막 \(deck.lead.formatted(.number.precision(.fractionLength(2))))초 당기기", value: $deck.lead, in: -1...1.5, step: 0.05).font(.pretendard(15)).monospacedDigit()
            if deck.kept >= 0.5, !deck.scanning {
                HStack {
                    Text("훑어 둔 영상 \(Int(deck.kept.rounded()))분").font(.pretendard(15))
                    Spacer()
                    Button("모두 지우기") { asking = true }.font(.pretendard(15)).underline().frame(minHeight: 44)
                }
            }
        }
        .confirmationDialog("훑어 둔 자막을 모두 지울까요?", isPresented: $asking, titleVisibility: .visible) {
            Button("모두 지우기", role: .destructive) { deck.clear() }
        }
    }

    private var status: String {
        if BroadcastButton.extensionID == nil { return "앱이 확장 없이 설치되었습니다. 다시 설치하면서 App Extensions를 남기는 쪽(Keep)을 고르세요." }
        if !model.connected { return "아직 연결되지 않았습니다" }
        return model.silent ? "소리가 들어오지 않습니다. 영상이 멈췄거나 이 앱이 소리를 막아 둔 것입니다." : "소리를 듣고 있습니다"
    }

    private func step(_ n: Int, _ text: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(n). \(text)").font(.pretendard(16)).lineSpacing(5)
            HStack(spacing: 14) { content() }
        }
    }
}
