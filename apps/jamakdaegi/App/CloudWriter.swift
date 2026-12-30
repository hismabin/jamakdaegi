import Foundation
import Security

/// 구글의 큰 무료 모델에 번역을 맡긴다. 사용자가 자기 무료 키를 넣었을 때만 쓰고, 막히면 폰 안 AI로 돌아간다.
/// 보내는 것은 받아쓴 대사 글뿐이다. 소리와 화면은 보내지 않는다.
@MainActor @Observable
final class CloudWriter {
    private(set) var hasKey = CloudWriter.key != nil
    private(set) var note: String?
    @ObservationIgnored private var restUntil: [String: Date] = [:]
    /// 실제로 보내 보니 맨 앞 모델이 0.5초 안팎으로 가장 빠르고 덜 막혔다. 하루 사용량은 모델마다 따로 센다.
    static let models = ["gemini-3.1-flash-lite", "gemini-3.5-flash-lite", "gemma-4-26b-a4b-it"]

    func save(_ text: String) {
        let k = text.trimmingCharacters(in: .whitespacesAndNewlines)
        Self.key = k.isEmpty ? nil : k
        hasKey = Self.key != nil
        note = nil
        restUntil = [:]
    }

    /// 번역하지 못하면 nil. 기다리게 하지 않으려고 seconds 안에 못 받으면 넘어간다.
    func answer(system: String?, _ turns: [(String, String)], seconds: Double) async -> String? {
        guard let key = Self.key else { return nil }
        let until = Date() + seconds
        for model in Self.models where (restUntil[model] ?? .distantPast) < Date() {
            let left = until.timeIntervalSinceNow
            guard left > 0.5, !Task.isCancelled else { return nil }
            var r = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
            r.httpMethod = "POST"
            r.timeoutInterval = min(left, seconds / 2)
            r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = Self.body(system: system, turns)
            guard let (data, response) = try? await URLSession.shared.data(for: r), let http = response as? HTTPURLResponse else { continue } // 늦으면 다음 모델에 맡긴다
            if http.statusCode == 200, let text = Self.text(data) { note = nil; return text }
            switch http.statusCode {
            case 429: restUntil[model] = Date() + 60; note = "구글 무료 사용량이 찼습니다. 풀릴 때까지 폰 안 AI로 번역합니다."
            case 400, 401, 403: restUntil[model] = Date() + 600; note = "구글이 키를 받아 주지 않았습니다. 키를 다시 확인해 주세요."
            case 404: restUntil[model] = Date() + 3600 // 없어진 모델
            default: restUntil[model] = Date() + 20 // 붐빌 때(503)
            }
        }
        return nil
    }

    nonisolated static func body(system: String?, _ turns: [(String, String)]) -> Data {
        func part(_ t: String) -> [String: Any] { ["parts": [["text": t]]] }
        var contents: [[String: Any]] = []
        for (i, t) in turns.enumerated() {
            contents.append(part(t.0).merging(["role": "user"]) { $1 })
            if i < turns.count - 1 { contents.append(part(t.1).merging(["role": "model"]) { $1 }) }
        }
        var all: [String: Any] = ["contents": contents, "generationConfig": ["temperature": 0.4, "thinkingConfig": ["thinkingLevel": "minimal"]]]
        if let system { all["systemInstruction"] = part(system) }
        return (try? JSONSerialization.data(withJSONObject: all)) ?? Data()
    }

    nonisolated static func text(_ data: Data) -> String? {
        struct Answer: Decodable {
            struct Candidate: Decodable { let content: Content? }
            struct Content: Decodable { let parts: [Part]? }
            struct Part: Decodable { let text: String?; let thought: Bool? }
            let candidates: [Candidate]?
        }
        let parts = (try? JSONDecoder().decode(Answer.self, from: data))?.candidates?.first?.content?.parts ?? []
        let t = parts.filter { $0.thought != true }.compactMap(\.text).joined()
        return t.isEmpty ? nil : t
    }

    /// 키는 아이폰 키체인에만 둔다.
    private static let place: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "jamakdaegi.google"]
    private static var key: String? {
        get {
            var out: AnyObject?
            let q = place.merging([kSecReturnData as String: true]) { $1 }
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
            return String(data: d, encoding: .utf8)
        }
        set {
            SecItemDelete(place as CFDictionary)
            guard let newValue else { return }
            SecItemAdd(place.merging([kSecValueData as String: Data(newValue.utf8),
                                      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }
}
