#if DEBUG
import SwiftUI

/// 자동 빌드에서 화면을 찍어 보기 위한 입구. 배포판(Release)에는 들어가지 않는다.
struct Demo: View {
    let name: String
    static var current: Demo? { ProcessInfo.processInfo.environment["DEMO"].map(Demo.init) }

    private var video: URL { URL(filePath: ProcessInfo.processInfo.environment["DEMO_VIDEO"] ?? "") }
    private let cues = [
        Cue(start: 2, end: 5, source: "I can't believe you sold the car without asking me.", text: "나한테 묻지도 않고 차를 팔다니 믿을 수가 없어."),
        Cue(start: 5.96, end: 8.9, source: "It was my car, and honestly we needed the money.", text: "내 차였고, 솔직히 우린 돈이 필요했어."),
        Cue(start: 9.85, end: 12.4, source: "We needed the money? Then where did it go?", text: "돈이 필요했다고? 그럼 그 돈은 어디 갔는데?"),
    ]
    private let signs = [Cue(start: 5, end: 11, source: "SOLD - $4,500", text: "판매 완료, 약 650만 원")]
    /// 유튜브가 자막을 받는 모양을 흉내 낸다.
    static func captionFile(_ cues: [Cue]) -> String {
        let events = cues.map { ["tStartMs": $0.start * 1000, "dDurationMs": ($0.end - $0.start) * 1000, "segs": [["utf8": $0.source]]] as [String: Any] }
        let file = try! JSONSerialization.data(withJSONObject: ["events": events])
        return "<script>fetch('data:application/json;base64,\(file.base64EncodedString())#timedtext?lang=en')</script>"
    }

    /// 요즘 영상 사이트처럼, 소리와 영상을 토막토막 앞서 받아 트는 페이지
    static func site(_ file: Data) -> String {
        """
        <meta name=viewport content="width=device-width"><body style="margin:0;background:#222"><video id=v playsinline muted style="width:100%;margin-top:40px"></video>
        <script>
        const bytes = Uint8Array.from(atob("\(file.base64EncodedString())"), c => c.charCodeAt(0));
        const M = window.ManagedMediaSource || window.MediaSource, m = new M(), v = document.getElementById('v');
        v.disableRemotePlayback = true; v.src = URL.createObjectURL(m);
        m.addEventListener('sourceopen', async () => {
          const sb = m.addSourceBuffer('video/mp4; codecs="avc1.64001f,mp4a.40.2"');
          for (let i = 0; i < bytes.length; i += 30011) { // 조각 경계와 상관없이 잘라 보낸다
            await new Promise(r => { sb.addEventListener('updateend', r, {once: true}); sb.appendBuffer(bytes.slice(i, i + 30011)); });
            await new Promise(r => setTimeout(r, 250));
          }
          m.endOfStream();
        }, {once: true});
        v.play().catch(e => document.title = 'play ' + e);
        </script>
        """
    }

    var body: some View {
        switch name {
        case "player":
            PlayerView(url: video, language: .en, demo: (cues, signs, 7))
        case "live": LiveView(language: .en, demo: (cues[1], signs))
        case "web", "full":
            WebScreen(start: "", language: .en) { m in
                let file = try! Data(contentsOf: URL(filePath: ProcessInfo.processInfo.environment["DEMO_STREAM"] ?? ""))
                m.start(language: .en, engine: { try await Listeners.make(.en) },
                        write: { l, _ in l.map { s in cues.first { $0.source == s }?.text ?? s } }, fresh: {})
                // 자막이 떠 있어야 할 7초에 세우고, 자막의 상태를 화면에 적는다.
                let full = name == "full"
                let js = """
                <pre id=d style="color:#fff;font-size:12px;white-space:pre-wrap"></pre><script>
                let went = false;
                setInterval(() => {
                  const v = document.querySelector('video'), k = v.textTracks[0];
                  if (v.currentTime > 7) v.pause();
                  if (\(full) && v.currentTime > 6 && !went) { went = true; try { v.webkitEnterFullscreen() } catch (e) { d.textContent = e } }
                  d.textContent = JSON.stringify({t: v.currentTime, full: v.webkitDisplayingFullscreen, kind: k && k.kind, mode: k && k.mode, all: k && k.cues && k.cues.length,
                    on: k && k.activeCues && [...k.activeCues].map(c => c.text), css: (document.getElementById('jm-style') || {}).textContent});
                }, 50);
                </script>
                """
                m.page.loadHTMLString(Self.site(file) + Self.captionFile(cues) + js, baseURL: URL(string: "https://example.com/watch?v=demo"))
            }
        default: HomeView().environment(ModelStore(builtIn: true))
        }
    }
}
#endif
