import AVFoundation
import Speech

/// 말 한 덩어리를 받아 문장과 시각으로 돌려주는 것.
protocol Listener: Sendable {
    func listen(_ s: SpeechSegment) async -> [Phrase]
}

/// iOS 26 내장 받아쓰기. 폰 안에서 돌고 따로 받을 파일이 없다(언어 파일은 iOS가 관리한다).
@available(iOS 26, macOS 26, *)
struct AppleListener: Listener {
    private let locale: Locale

    /// 이 아이폰에서 쓸 수 없으면 nil.
    static func make(_ identifier: String) async throws -> AppleListener? {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) else { return nil }
        let me = AppleListener(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [me.transcriber()]) {
            try await request.downloadAndInstall()
        }
        return me
    }

    private func transcriber() -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    func listen(_ s: SpeechSegment) async -> [Phrase] {
        do { return try await hear(s) } catch {
            print("LISTEN", error)
            return []
        }
    }

    private func hear(_ s: SpeechSegment) async throws -> [Phrase] {
        let module = transcriber()
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]),
              let buffer = Self.buffer(s.pcm, format) else { return [] }

        let collect = Task {
            var tokens: [String] = [], times: [Double] = []
            for try await r in module.results where r.isFinal {
                for run in r.text.runs {
                    let piece = String(r.text[run.range].characters)
                    if let range = run.audioTimeRange {
                        tokens.append(piece)
                        times.append(s.audioStart + range.start.seconds)
                    } else if !tokens.isEmpty {
                        tokens[tokens.count - 1] += piece
                    }
                }
            }
            return (tokens, times)
        }
        let (stream, input) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input.yield(AnalyzerInput(buffer: buffer))
        input.finish()
        do {
            if let last = try await analyzer.analyzeSequence(stream) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collect.cancel()
            throw error
        }
        let (tokens, times) = try await collect.value
        return splitPhrases(tokens: tokens, times: times, end: s.end).startingWithSound(s)
    }

    private static func buffer(_ pcm: [Float], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(Segmenter.rate), channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(pcm.count)),
              let converter = AVAudioConverter(from: source, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(pcm.count) * format.sampleRate / source.sampleRate) + 1024)
        else { return nil }
        input.frameLength = AVAudioFrameCount(pcm.count)
        pcm.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: pcm.count) }
        var given = false
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : input
        }
        return output.frameLength > 0 ? output : nil
    }
}

extension [Phrase] {
    /// 첫 글자 시각보다 소리가 실제로 커진 순간이 더 정확하다.
    func startingWithSound(_ s: SpeechSegment) -> [Phrase] {
        guard let first, abs(first.start - s.start) < 0.6 else { return self }
        var out = self
        out[0].start = s.start
        return out
    }
}
