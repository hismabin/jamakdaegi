import Foundation
import Speech

enum VideoLanguage: String, CaseIterable, Identifiable {
    case en, ja, zh
    var id: String { rawValue }
    var name: String { ["en": "영어", "ja": "일본어", "zh": "중국어"][rawValue]! }
    var region: String { ["en": "en-US", "ja": "ja-JP", "zh": "zh-CN"][rawValue]! }
}

/// 이 아이폰에서 되는 가장 좋은 받아쓰기를 고른다.
enum Listeners {
    /// 내장 받아쓰기를 쓸 수 있으면 240MB 파일을 받지 않아도 된다.
    static var builtIn: Bool {
        if #available(iOS 26, *) { return SpeechTranscriber.isAvailable }
        return false
    }
    static func make(_ language: VideoLanguage) async throws -> Listener {
        if #available(iOS 26, *) {
            do { if let l = try await AppleListener.make(language.region) { return l } } catch {
                // 예비 파일이 있으면 그것으로 계속한다.
                if !ModelStore.downloaded { throw error }
            }
        }
        return try SpeechEngine(models: ModelStore.folder, language: language)
    }
}

/// 내장 받아쓰기가 없는 아이폰에서 쓰는 받아쓰기(SenseVoice). 폰 안에서 돌고 인터넷을 쓰지 않는다.
actor SpeechEngine: Listener {
    struct LoadError: LocalizedError {
        var errorDescription: String? { "받아쓰기를 시작하지 못했습니다. 첫 화면 맨 아래에서 예비 받아쓰기 파일을 받아 주세요." }
    }

    private let recognizer: OpaquePointer

    init(models: URL, language: VideoLanguage) throws {
        var held: [UnsafeMutablePointer<CChar>] = []
        func c(_ s: String) -> UnsafePointer<CChar> {
            let p = strdup(s)!
            held.append(p)
            return UnsafePointer(p)
        }
        defer { held.forEach { free($0) } }

        var config = SherpaOnnxOfflineRecognizerConfig()
        config.feat_config.sample_rate = Int32(Segmenter.rate)
        config.feat_config.feature_dim = 80
        config.model_config.tokens = c(models.appending(path: "tokens.txt").path)
        config.model_config.num_threads = 2
        config.model_config.provider = c("cpu")
        config.model_config.sense_voice.model = c(models.appending(path: "speech.onnx").path)
        config.model_config.sense_voice.language = c(language.rawValue)
        config.model_config.sense_voice.use_itn = 1
        config.decoding_method = c("greedy_search")
        guard let r = SherpaOnnxCreateOfflineRecognizer(&config) else { throw LoadError() }
        recognizer = r
    }

    deinit { SherpaOnnxDestroyOfflineRecognizer(recognizer) }

    func listen(_ s: SpeechSegment) -> [Phrase] {
        guard let stream = SherpaOnnxCreateOfflineStream(recognizer) else { return [] }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        SherpaOnnxAcceptWaveformOffline(stream, Int32(Segmenter.rate), s.pcm, Int32(s.pcm.count))
        SherpaOnnxDecodeOfflineStream(recognizer, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return [] }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }

        let r = result.pointee
        guard let tokens = r.tokens_arr, let times = r.timestamps else { return [] }
        let n = Int(r.count)
        return splitPhrases(
            // 이 모델은 영어를 모두 대문자로 적는다.
            tokens: (0..<n).map { (tokens[$0].map { String(cString: $0) } ?? "").lowercased() },
            times: (0..<n).map { s.audioStart + Double(times[$0]) },
            end: s.end
        ).startingWithSound(s)
    }
}
