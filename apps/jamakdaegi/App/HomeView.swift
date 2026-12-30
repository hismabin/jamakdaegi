import CoreTransferable
import PhotosUI
import SwiftUI

struct Movie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try Movie(url: copyIn($0.file)) }
    }
    /// 고른 영상을 앱 안의 임시 자리에 복사한다. 이전에 연 영상은 비운다. 원본은 그대로 둔다.
    static func copyIn(_ source: URL) throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: "opened")
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }
}

struct Opened: Identifiable { let id = UUID(); let url: URL }

struct HomeView: View {
    @Environment(ModelStore.self) private var models
    @Environment(KoreanWriter.self) private var writer
    @AppStorage("signs") private var signs = true
    @AppStorage("language") private var language = VideoLanguage.en
    @State private var picked: PhotosPickerItem?
    @State private var browsing = false
    @State private var loading = false
    @State private var opened: Opened?
    @State private var live = false
    @State private var web = false
    @State private var typed = ""
    @State private var googleKey = ""
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("자막대기").font(.pretendard(76)).tracking(-4).minimumScaleFactor(0.6).lineLimit(1)
                    Text("번역이 늦으면 영상이 기다립니다.\n그래서 말과 자막이 같이 나옵니다.").font(.pretendard(18)).lineSpacing(5)
                }
                .padding(.horizontal, 24).padding(.top, 36)

                RulerView(now: 3, cues: Self.sample, readyUntil: 9.2)
                    .frame(height: 104)
                    .overlay(alignment: .top) { Rectangle().fill(Color.ink).frame(height: 3) }
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.ink).frame(height: 3) }
                    .padding(.vertical, 28)
                    .allowsHitTesting(false).accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 22) {
                    if models.ready { ready } else { setup }
                    if let problem { notice(problem) }
                }
                .padding(.horizontal, 24).padding(.bottom, 40)
            }
        }
        .background(Color.ruler)
        .foregroundStyle(Color.ink)
        .preferredColorScheme(.light)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task {
                loading = true
                defer { loading = false }
                do {
                    guard let m = try await item.loadTransferable(type: Movie.self) else { return }
                    opened = Opened(url: m.url)
                } catch { problem = "영상을 가져오지 못했습니다. (\(error.localizedDescription))" }
            }
        }
        .fileImporter(isPresented: $browsing, allowedContentTypes: [.movie, .audiovisualContent]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do { opened = Opened(url: try Movie.copyIn(url)) } catch { problem = "파일을 열지 못했습니다. (\(error.localizedDescription))" }
        }
        .fullScreenCover(item: $opened) { PlayerView(url: $0.url, language: language) }
        .fullScreenCover(isPresented: $web) { WebScreen(start: typed, language: language) }
        .fullScreenCover(isPresented: $live) { LiveView(language: language) }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("처음 한 번, 받아쓰기 파일 240MB를 받습니다. 와이파이에서 받으세요. 그다음부터 이용료도 사용량 제한도 없습니다.")
                .font(.pretendard(16)).lineSpacing(5)
            if let p = models.progress {
                ProgressView(value: min(1, p)) { Text("\(Int(min(1, p) * 100))% 받는 중").font(.pretendard(15)).monospacedDigit() }.tint(.ink)
            } else {
                bigButton("받기") { Task { await models.download() } }
            }
            if let e = models.error { notice(e) }
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 22) {
            choice("영상에서 쓰는 말") {
                Picker("영상에서 쓰는 말", selection: $language) { ForEach(VideoLanguage.allCases) { Text($0.name).tag($0) } }
            }
            VStack(alignment: .leading, spacing: 6) {
                @Bindable var writer = writer
                Toggle("AI가 문맥을 읽고 번역", isOn: $writer.useAI).font(.pretendard(17)).tint(.ink)
                if writer.useAI { brain }
                Toggle("화면 속 글자도 번역 (노란 글씨)", isOn: $signs).font(.pretendard(17)).tint(.ink)
                Toggle("돈 액수를 원화로 표기", isOn: $writer.useWon).font(.pretendard(17)).tint(.ink)
                if writer.useWon {
                    Text(writer.rateNote).font(.pretendard(14)).lineSpacing(3).task { await writer.loadRates() }
                }
            }
            PhotosPicker(selection: $picked, matching: .videos, preferredItemEncoding: .current) {
                bigLabel(loading ? "영상을 여는 중" : "사진 앱에서 영상 열기")
            }.disabled(loading)
            Button("파일 앱에서 열기") { browsing = true }.font(.pretendard(17)).underline().frame(minHeight: 44)
            Rectangle().fill(Color.ink).frame(height: 2)
            VStack(alignment: .leading, spacing: 8) {
                Text("유튜브와 웹사이트").font(.pretendard(20))
                Text("여기서 열면 앞부분을 미리 듣고 자막을 맞춥니다.").font(.pretendard(15)).lineSpacing(4)
                TextField("주소를 붙여넣거나 찾을 말", text: $typed)
                    .font(.pretendard(17)).padding(.horizontal, 14).frame(minHeight: 52).background(Color.paper)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit { web = true }
                bigButton(typed.isEmpty ? "유튜브 열기" : "열기") { web = true }
            }
            Rectangle().fill(Color.ink).frame(height: 2)
            VStack(alignment: .leading, spacing: 8) {
                Text("넷플릭스 같은 다른 앱").font(.pretendard(20))
                Text("자막만 작은 창으로 띄웁니다.").font(.pretendard(15)).lineSpacing(4)
                Button("자막창 띄우기") { live = true }.font(.pretendard(17)).underline().frame(minHeight: 44)
            }
            if !models.hasFiles {
                VStack(alignment: .leading, spacing: 8) {
                    Text("받아쓰기가 시작되지 않으면 예비 파일(240MB)을 받으세요.").font(.pretendard(14)).lineSpacing(3)
                    if let p = models.progress {
                        Text("\(Int(min(1, p) * 100))% 받는 중").font(.pretendard(15)).monospacedDigit()
                    } else {
                        Button("예비 파일 받기") { Task { await models.download() } }.font(.pretendard(15)).underline().frame(minHeight: 44)
                    }
                    if let e = models.error { notice(e) }
                }
            }
        }
    }

    /// 번역 AI의 상태와 말투
    @ViewBuilder private var brain: some View {
        @Bindable var writer = writer
        google
        if writer.files.hasFiles {
            if writer.resting {
                notice("지난번에 번역 AI를 켜다가 앱이 꺼져서 쉬고 있습니다. 다른 앱을 모두 닫고 다시 켜 보세요.")
                Button("번역 AI 다시 켜기") { writer.resting = false }.font(.pretendard(15)).underline().frame(minHeight: 44)
            }
            choice("말투") {
                Picker("말투", selection: $writer.talk) {
                    Text("알아서").tag(TalkKind?.none)
                    Text("혼자 말하는 영상").tag(TalkKind?.some(.talk))
                    Text("드라마, 대화").tag(TalkKind?.some(.scene))
                }
            }.padding(.vertical, 6)
        } else {
            Text("자연스러운 번역에는 번역 AI(2.8GB)가 필요합니다. 한 번만 받으면 인터넷 없이 무료로 씁니다. 와이파이에서 이 화면을 켜 두세요. 중간에 멈춰도 받은 데서부터 이어집니다.")
                .font(.pretendard(14)).lineSpacing(4)
            if let p = writer.files.progress {
                ProgressView(value: min(1, p)) {
                    Text(p < 1 ? "2,841MB 중 \(Int(min(1, p) * 2841).formatted())MB 받음" : "받은 파일을 확인하는 중").font(.pretendard(15)).monospacedDigit()
                }.tint(.ink)
            } else {
                bigButton("번역 AI 받기") { Task { await writer.files.download() } }
            }
            if let e = writer.files.error { notice(e) }
        }
    }

    /// 구글 무료 모델. 키를 넣은 사람만 쓴다.
    @ViewBuilder private var google: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("구글 무료 모델로 번역").font(.pretendard(17))
            if writer.cloud.hasKey {
                Text("켜져 있습니다. 받아쓴 대사 글이 구글로 갑니다. 막히거나 인터넷이 없으면 폰 안에서 번역합니다.").font(.pretendard(14)).lineSpacing(4)
                Button("키 지우고 끄기") { writer.cloud.save("") }.font(.pretendard(15)).underline().frame(minHeight: 44)
            } else {
                Text("번역이 가장 자연스럽고 빠릅니다. 무료 키를 한 번 만들어 붙여넣으세요. 켜면 받아쓴 대사 글이 구글로 가고, 구글이 서비스 개선에 쓸 수 있습니다. 소리와 화면은 보내지 않습니다. 하루 사용량이 차면 폰 안에서 번역합니다.")
                    .font(.pretendard(14)).lineSpacing(4)
                Link("구글에서 무료 키 만들기", destination: URL(string: "https://aistudio.google.com/apikey")!).font(.pretendard(15)).underline().frame(minHeight: 44)
                SecureField("키 붙여넣기", text: $googleKey)
                    .font(.pretendard(17)).padding(.horizontal, 14).frame(minHeight: 52).background(Color.paper)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                    .onSubmit { writer.cloud.save(googleKey); googleKey = "" }
                if !googleKey.isEmpty { bigButton("이 키로 켜기") { writer.cloud.save(googleKey); googleKey = "" } }
            }
            if let n = writer.cloud.note { notice(n) }
        }.padding(.vertical, 6)
    }

    private func choice(_ title: String, @ViewBuilder _ picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.pretendard(15))
            picker().pickerStyle(.segmented)
        }
    }
    private func bigLabel(_ t: String) -> some View {
        Text(t).font(.pretendard(20)).foregroundStyle(Color.paper).frame(maxWidth: .infinity, minHeight: 64).background(Color.ink)
    }
    private func bigButton(_ t: String, _ act: @escaping () -> Void) -> some View { Button(action: act) { bigLabel(t) } }
    private func notice(_ t: String) -> some View {
        Text(t).font(.pretendard(15)).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Color.paper)
    }

    private static let sample = [
        Cue(start: 1.4, end: 2.7, source: "", text: "어디 갔었어?"),
        Cue(start: 3, end: 5.6, source: "", text: "말이 나올 때 자막도 뜹니다"),
        Cue(start: 6, end: 9, source: "", text: "문맥을 읽고 옮깁니다"),
    ]
}
