import AVFoundation
import Network
import ReplayKit

/// 화면 기록 기능으로 다른 앱의 소리와, 앱이 달라고 할 때만 화면 한 장을 자막대기 앱에 넘긴다.
/// 모두 폰 안에서만 오가고 저장하지 않는다.
class SampleHandler: RPBroadcastSampleHandler {
    private let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Wire.port)!, using: .tcp)
    private let out = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private let drawing = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var wantsPicture = false

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting, .failed:
                self?.finishBroadcastWithError(NSError(domain: "Jamakdaegi", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "자막대기 앱을 먼저 열고 '다른 앱 자막' 화면에서 시작해 주세요.",
                ]))
            default: break
            }
        }
        connection.start(queue: .global(qos: .userInitiated))
        waitForRequest()
    }

    private func waitForRequest() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] data, _, done, error in
            guard let self else { return }
            if data?.isEmpty == false { self.lock.withLock { self.wantsPicture = true } }
            if !done, error == nil { self.waitForRequest() }
        }
    }

    private func sendPicture(_ buffer: CMSampleBuffer) {
        guard lock.withLock({ wantsPicture }), let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
        lock.withLock { wantsPicture = false }
        let raw = CMGetAttachment(buffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
        let orientation = raw.flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
        autoreleasepool {
            // 만들지 못해도 빈 장을 보내야 앱이 다음 장을 달라고 한다.
            let body = Wire.jpeg(pixels, orientation, drawing) ?? Data()
            connection.send(content: Wire.pack(.picture, body), completion: .idempotent)
        }
    }

    override func broadcastFinished() { connection.cancel() }

    override func processSampleBuffer(_ buffer: CMSampleBuffer, with type: RPSampleBufferType) {
        if type == .video { return sendPicture(buffer) }
        guard type == .audioApp, let desc = CMSampleBufferGetFormatDescription(buffer) else { return }
        let format = AVAudioFormat(cmAudioFormatDescription: desc)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(buffer))
        guard frames > 0, let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(buffer, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList) == noErr else { return }
        if converter?.inputFormat != format { converter = AVAudioConverter(from: format, to: out) }
        let capacity = AVAudioFrameCount(Double(frames) * 16_000 / format.sampleRate) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: out, frameCapacity: capacity) else { return }
        var given = false
        converter.convert(to: output, error: nil) { _, status in
            status.pointee = given ? .noDataNow : .haveData
            defer { given = true }
            return given ? nil : input
        }
        guard output.frameLength > 0, let p = output.int16ChannelData?[0] else { return }
        connection.send(content: Wire.pack(.sound, Data(bytes: p, count: Int(output.frameLength) * 2)), completion: .idempotent)
    }
}
