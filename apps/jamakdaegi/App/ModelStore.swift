import CryptoKit
import Foundation
import UIKit

/// 큰 파일을 처음 한 번만 내려받는다. 그 뒤로는 인터넷 없이 쓴다.
@MainActor @Observable
final class ModelStore {
    struct Item { let name, url, sha: String; let size: Int64 }

    /// 예비 받아쓰기 (약 240MB)
    nonisolated static let speech = [
        Item(name: "speech.onnx",
             url: "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/resolve/main/model.int8.onnx",
             sha: "12ca1a2ae7ecf3e0019ef2822307ee0b5cadc9196569e379b4c4026f8205276d", size: 237_115_547),
        Item(name: "tokens.txt",
             url: "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09/resolve/main/tokens.txt",
             sha: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc", size: 315_894),
    ]
    /// 번역 AI Gemma 4 E2B (Apache-2.0, 약 2.8GB)
    nonisolated static let gemma = [
        Item(name: "gemma.gguf",
             url: "https://huggingface.co/ggml-org/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_0.gguf",
             sha: "8e30dff3ac4c8434c49a7036fa15564bdbb6044e42bf04550bf1a096ad7e6a52", size: 2_841_481_184),
    ]
    private let items: [Item]
    nonisolated static let folder = URL.applicationSupportDirectory.appending(path: "models")

    private(set) var ready = false
    private(set) var hasFiles = false
    nonisolated static var downloaded: Bool { speech.allSatisfy { exists($0) } }
    private(set) var progress: Double?
    private(set) var error: String?

    init(_ items: [Item] = ModelStore.speech, builtIn: Bool = false) {
        self.items = items
        hasFiles = items.allSatisfy { Self.exists($0) }
        ready = builtIn || hasFiles
    }

    nonisolated private static func exists(_ i: Item) -> Bool {
        let a = try? FileManager.default.attributesOfItem(atPath: folder.appending(path: i.name).path)
        return (a?[.size] as? Int64) == i.size
    }

    /// 16MB씩 나눠 받아 파일에 이어 붙인다. 화면이 꺼지거나 앱이 닫혀도 받은 만큼은 남고, 다음에 거기서부터 잇는다.
    func download() async {
        guard progress == nil else { return }
        error = nil
        progress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        defer { progress = nil; UIApplication.shared.isIdleTimerDisabled = false }
        do {
            var folder = Self.folder
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)

            let missing = items.filter { !Self.exists($0) }
            let need = missing.reduce(0) { $0 + $1.size - Self.size(Self.part($1)) }
            let free = try folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? .max
            guard free > need + 300_000_000 else { throw Trouble.space(need + 300_000_000 - free) }

            let total = Double(items.reduce(0) { $0 + $1.size })
            var before = Double(items.filter { Self.exists($0) }.reduce(0) { $0 + $1.size })
            for item in missing {
                try await fetch(item) { self.progress = (before + Double($0)) / total }
                before += Double(item.size)
            }
            ready = true
            hasFiles = true
        } catch is CancellationError {
        } catch {
            self.error = (error as? Trouble)?.text ?? "받다가 멈췄습니다. 받은 만큼은 남아 있으니 다시 누르면 이어집니다. (\(error.localizedDescription))"
        }
    }

    private enum Trouble: Error {
        case space(Int64), server(Int), broken
        var text: String {
            switch self {
            case .space(let n): "아이폰에 빈 자리가 모자랍니다. \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file))를 더 비운 뒤 다시 눌러 주세요."
            case .server(let code): "파일을 주는 곳이 답하지 않습니다. 잠시 뒤에 다시 누르면 이어집니다. (\(code))"
            case .broken: "받은 파일이 원본과 달라 지웠습니다. 다시 눌러 주세요."
            }
        }
    }

    nonisolated private static func part(_ i: Item) -> URL { folder.appending(path: i.name + ".part") }
    nonisolated private static func size(_ u: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.size] as? Int64) ?? 0
    }

    private func fetch(_ item: Item, _ report: (Int64) -> Void) async throws {
        let part = Self.part(item)
        if Self.size(part) > item.size { try FileManager.default.removeItem(at: part) }
        if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
        var have = Self.size(part), failures = 0
        report(have)
        while have < item.size {
            let end = min(have + 16 * 1024 * 1024, item.size) - 1
            var request = URLRequest(url: URL(string: item.url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("bytes=\(have)-\(end)", forHTTPHeaderField: "Range")
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 206, Int64(data.count) == end - have + 1 else { throw Trouble.server(code) }
                try await Self.append(data, to: part, at: have)
                have = end + 1
                failures = 0
                report(have)
            } catch {
                // 저장이 안 되는 것은 기다려도 낫지 않는다. 끊긴 것은 잠시 쉬었다가 잇는다.
                if Task.isCancelled { throw CancellationError() }
                failures += 1
                if failures > 8 || (error as NSError).domain == NSCocoaErrorDomain { throw error }
                try await Task.sleep(for: .seconds(min(10, failures * 2)))
            }
        }
        guard try await Self.sha(part) == item.sha else {
            try? FileManager.default.removeItem(at: part)
            throw Trouble.broken
        }
        let target = Self.folder.appending(path: item.name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: part, to: target)
    }

    nonisolated private static func append(_ data: Data, to file: URL, at offset: Int64) async throws {
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try h.truncate(atOffset: UInt64(offset)) // 쓰다가 꺼졌으면 반쪽 조각을 버린다
        try h.write(contentsOf: data)
    }

    /// 파일이 커서 조금씩 읽어 가며 확인한다. 한꺼번에 읽으면 메모리가 모자란다.
    nonisolated private static func sha(_ file: URL) async throws -> String {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let d = try h.read(upToCount: 4 * 1024 * 1024), !d.isEmpty else { return false }
            hash.update(data: d)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
