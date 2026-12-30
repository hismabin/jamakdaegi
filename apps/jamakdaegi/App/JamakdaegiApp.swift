import SwiftUI
import Translation

@main
struct JamakdaegiApp: App {
    @State private var writer = KoreanWriter()
    @State private var models = ModelStore(builtIn: Listeners.builtIn)

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if let demo = Demo.current { demo } else { HomeView() }
                #else
                HomeView()
                #endif
            }
            .environment(writer)
            .environment(models)
            .translationTask(writer.broker.configuration) { session in await writer.broker.serve(session) }
        }
    }
}

extension Color {
    static let ruler = Color(red: 0.961, green: 0.773, blue: 0.094)
    static let ink = Color(red: 0.090, green: 0.082, blue: 0.059)
    static let paper = Color(red: 1.0, green: 0.965, blue: 0.839)
    static let needle = Color(red: 0.843, green: 0.149, blue: 0.118)
}

extension Font {
    static func pretendard(_ size: CGFloat) -> Font { .custom("Pretendard-Bold", size: size) }
}
