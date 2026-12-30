import AVFoundation

/// 영상의 소리를 재생보다 앞서 읽어 자막을 만들어 둔다.
enum FilePipeline {
    struct NoAudio: LocalizedError { var errorDescription: String? { "이 영상에는 소리가 없습니다." } }

    static func run(
        asset: AVAsset, from: Double, engine: Listener, store: CaptionStore,
        write: @escaping ([String], [Cue]) async -> [String],
        progress: @escaping (Double) async -> Void
    ) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw NoAudio() }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Segmenter.rate, AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: from, preferredTimescale: 600), duration: .positiveInfinity)
        guard reader.startReading() else { throw reader.error ?? NoAudio() }
        defer { reader.cancelReading() }

        // 대사 몇 줄을 모아 한꺼번에 맡긴다. 뒤에 나올 말까지 읽어야 번역이 자연스럽다.
        var pending: [Phrase] = []
        var history: [Cue] = []
        func flush() async {
            guard !pending.isEmpty else { return }
            let texts = await write(pending.map(\.text), history)
            if Task.isCancelled { return }
            let cues = zip(pending, texts).map { Cue(start: $0.start, end: $0.end, source: $0.text, text: $1) }
            store.add(cues)
            history = Array((history + cues).suffix(6))
            pending = []
        }
        func handle(_ s: SpeechSegment) async {
            for p in await engine.listen(s) {
                pending.append(p)
                // 첫 화면은 빨리 뜨도록 두 줄만 모은다.
                if pending.count >= (history.isEmpty ? 2 : 6) || p.end - pending[0].start > 18 { await flush() }
            }
        }

        var segmenter: Segmenter?
        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            guard status == noErr else { continue }
            let seg = segmenter ?? Segmenter(base: CMSampleBufferGetPresentationTimeStamp(buffer).seconds)
            segmenter = seg
            for s in seg.push(samples) { await handle(s) }
            // 한동안 조용하면 장면이 바뀐 것으로 보고 모은 것을 바로 맡긴다.
            if let last = pending.last, seg.settledUntil - last.end > 3 { await flush() }
            await progress(min(seg.settledUntil, pending.first?.start ?? .infinity))
            // 10분 넘게 앞서가면 쉰다. 다 안 볼 영상에 배터리를 쓰지 않게.
            while seg.settledUntil - store.playhead > 600 { try await Task.sleep(for: .seconds(2)) }
        }
        if reader.status == .failed { throw reader.error ?? NoAudio() }
        if let s = segmenter?.flush() { await handle(s) }
        await flush()
        try Task.checkCancellation()
        await progress(.infinity)
    }
}
