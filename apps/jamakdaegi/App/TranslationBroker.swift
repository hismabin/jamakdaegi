import Foundation
import Translation

/// 아이폰 기본 번역기(무료, 폰 안에서 동작)에 문장을 차례로 맡긴다.
/// 번역 세션은 화면(View)만 만들 수 있어서, 화면과 처리 과정을 이 줄이 이어 준다.
@MainActor @Observable
final class TranslationBroker {
    private(set) var configuration: TranslationSession.Configuration?
    private(set) var problem: String?
    @ObservationIgnored private var waiting: [(String, CheckedContinuation<String, Error>)] = []
    @ObservationIgnored private var wake: CheckedContinuation<Void, Never>?

    func prepare(_ language: VideoLanguage) {
        let source = Locale.Language(identifier: language == .zh ? "zh-Hans" : language.rawValue)
        if configuration?.source != source {
            configuration = .init(source: source, target: Locale.Language(identifier: "ko"))
        }
    }

    func translate(_ text: String) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            waiting.append((text, c))
            ring()
        }
    }

    func serve(_ session: TranslationSession) async {
        do {
            try await session.prepareTranslation()
            problem = nil
        } catch {
            problem = "번역 언어팩을 받지 못해 원문으로 보여 줍니다."
        }
        while !Task.isCancelled {
            if waiting.isEmpty {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { wake = $0 }
                } onCancel: {
                    Task { @MainActor in self.ring() }
                }
                continue
            }
            let (text, c) = waiting.removeFirst()
            do { c.resume(returning: try await session.translate(text).targetText) } catch { c.resume(throwing: error) }
        }
    }

    private func ring() {
        wake?.resume()
        wake = nil
    }
}
