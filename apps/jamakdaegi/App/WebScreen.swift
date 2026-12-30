import SwiftUI
import WebKit

private struct Page: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ v: WKWebView, context: Context) {}
}

/// 자막대기 안에서 유튜브와 웹사이트를 연다.
struct WebScreen: View {
    let start: String
    let language: VideoLanguage
    var demo: ((WebModel) -> Void)?

    @Environment(KoreanWriter.self) private var writer
    @Environment(\.dismiss) private var dismiss
    @State private var model = WebModel()
    @State private var typed = ""
    @State private var showStyle = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { model.page.goBack() } label: { Image(systemName: "chevron.left").frame(width: 40, height: 48) }.accessibilityLabel("뒤로")
                TextField("주소 또는 찾을 말", text: $typed)
                    .font(.pretendard(15)).padding(.horizontal, 12).frame(height: 40).background(Color.paper)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).focused($typing)
                    .onSubmit { model.open(typed) }
                Button("닫기") { dismiss() }.font(.pretendard(16)).frame(width: 56, height: 48)
            }
            .padding(.horizontal, 8).background(Color.ruler)
            Page(view: model.page)
            VStack(spacing: 12) {
                if let p = model.problem ?? writer.broker.problem {
                    Text(p).font(.pretendard(14)).frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 14) {
                    Text(state).font(.pretendard(14)).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Button("작은 창") { model.small() }.disabled(!model.hasVideo)
                    Button("자막 모양") { showStyle.toggle() }
                }
                .font(.pretendard(15)).frame(minHeight: 44)
                if showStyle { StylePanel(style: $model.style, web: true) }
            }
            .padding(.horizontal, 16).padding(.vertical, 4).background(Color.ruler)
        }
        .background(Color.ruler.ignoresSafeArea())
        .foregroundStyle(Color.ink).tint(.ink)
        .preferredColorScheme(.light)
        .onChange(of: model.address) { _, a in if !typing { typed = a } }
        .task {
            if let demo { demo(model); return }
            writer.begin()
            writer.broker.prepare(language)
            if writer.useWon { await writer.loadRates() }
            model.start(language: language, engine: { try await Listeners.make(language) },
                        write: { await writer.writeNamed($0, history: $1) }, fresh: { writer.begin() })
            model.open(start.isEmpty ? "https://m.youtube.com" : start)
        }
        .onDisappear { model.close() }
    }

    private var state: String {
        guard model.hasVideo else { return "영상을 틀면 자막을 준비합니다" }
        if model.holding { return "앞부분을 미리 옮기는 중" }
        let from = switch model.source { case .none: "소리를 기다리는 중"; case .caption: "자막 파일을 옮김"; case .sound: "소리를 미리 들음" }
        return writer.usedBy.isEmpty ? from : "\(from), \(writer.usedBy)"
    }
}
