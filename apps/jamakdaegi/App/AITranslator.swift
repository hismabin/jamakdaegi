import Foundation
import FoundationModels

/// 아이폰에 내장된 AI(Apple Intelligence)로 앞뒤 대사를 함께 읽고 의역한다. 무료이고 인터넷을 쓰지 않는다.
@available(iOS 26, *)
enum AITranslator {
    struct BadAnswer: Error {}

    private static var model: SystemLanguageModel { SystemLanguageModel(guardrails: .permissiveContentTransformations) }

    /// nil이면 쓸 수 있다.
    static var obstacle: String? {
        switch model.availability {
        case .available:
            return model.supportsLocale(Locale(identifier: "ko_KR")) ? nil : "이 아이폰의 AI가 아직 한국어를 지원하지 않아 기본 번역을 씁니다."
        case .unavailable(.deviceNotEligible):
            return "이 아이폰은 내장 AI가 없는 기종이라 기본 번역을 씁니다."
        case .unavailable(.appleIntelligenceNotEnabled):
            return "설정에서 Apple Intelligence를 켜면 AI 번역을 씁니다. 지금은 기본 번역입니다."
        case .unavailable:
            return "아이폰이 AI를 준비하는 중이라 지금은 기본 번역을 씁니다."
        }
    }

    static func translate(_ lines: [String], history: [Cue], names: [String] = [], kind: TalkKind = .scene) async throws -> [String] {
        var turns = AIPrompt.turns(lines, history: history, names: names, kind: kind)
        let last = turns.removeLast().0
        let shown = turns.map { "대사:\n\($0.0)\n자막:\n\($0.1)" }.joined(separator: "\n\n")
        return try await ask(AIPrompt.instructions(kind, chinese: AIPrompt.isChinese(lines)), "\(shown)\n\n대사:\n\(last)\n자막:", count: lines.count)
    }

    static func spell(_ names: [String]) async throws -> [String] {
        try await ask(AIPrompt.spelling, AIPrompt.numbered(names), count: names.count)
    }

    /// 매번 새로 시작한다. 앞 대사는 프롬프트에 넣어 주므로 기억이 넘칠 일이 없다.
    private static func ask(_ instructions: String, _ prompt: String, count: Int) async throws -> [String] {
        let session = LanguageModelSession(model: model, instructions: instructions)
        let answer = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.4)).content }
            group.addTask { try await Task.sleep(for: .seconds(15)); throw BadAnswer() }
            defer { group.cancelAll() }
            return try await group.next()!
        }
        guard let out = AIPrompt.parse(answer, count: count) else { throw BadAnswer() }
        return out
    }
}

/// 번역을 맡는 창구. 내려받은 번역 AI → 아이폰 내장 AI → 기본 번역 → 원문 차례로 물러난다.
@MainActor @Observable
final class KoreanWriter {
    let broker = TranslationBroker()
    let files = ModelStore(ModelStore.gemma)
    let cloud = CloudWriter()
    /// 말투. nil이면 대사를 보고 스스로 고른다.
    var talk: TalkKind? = UserDefaults.standard.string(forKey: "talk").flatMap(TalkKind.init) {
        didSet { UserDefaults.standard.set(talk?.rawValue, forKey: "talk") }
    }
    /// 지난번에 번역 AI를 켜다가 앱이 꺼졌으면 쉰다.
    var resting = LocalWriter.died { didSet { LocalWriter.died = resting } }
    /// 마지막 자막을 누가 옮겼는지. 화면에 보여 주어 번역이 나쁠 때 까닭을 알 수 있게 한다.
    private(set) var usedBy = ""
    @ObservationIgnored private var local: LocalWriter?
    @ObservationIgnored private var guessed: (kind: TalkKind, lines: Int)?
    @ObservationIgnored private var heard: [String] = []

    private var localWriter: LocalWriter? {
        guard useAI, files.hasFiles, !resting else { return nil }
        if local == nil { local = LocalWriter(path: ModelStore.folder.appending(path: ModelStore.gemma[0].name).path) }
        return local
    }
    var useAI = UserDefaults.standard.object(forKey: "useAI") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useAI, forKey: "useAI") }
    }
    var useWon = UserDefaults.standard.object(forKey: "useWon") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useWon, forKey: "useWon") }
    }
    private(set) var rates = ExchangeRates.saved
    private(set) var byAI = 0
    private(set) var byBasic = 0

    var obstacle: String? {
        if #available(iOS 26, *) { return AITranslator.obstacle }
        return "AI 번역은 iOS 26부터 됩니다. 지금은 기본 번역을 씁니다."
    }

    @ObservationIgnored private var book = NameBook()

    /// 새 영상을 열 때 부른다. 이름 표기는 영상마다 새로 정한다.
    func begin() {
        book = NameBook()
        guessed = nil
        heard = []
        usedBy = ""
        (byAI, byBasic) = (0, 0)
    }

    /// 처음 나온 이름의 표기를 정하고, 그 뒤로는 계속 같은 표기로 옮긴다.
    func writeNamed(_ lines: [String], history: [Cue]) async -> [String] {
        await study(lines)
        return await write(lines, history: history)
    }

    /// 실시간 자막의 다듬기. 이름 표기를 정하는 일은 자막을 내준 뒤에 해서 기다리지 않게 한다.
    func writeLive(_ lines: [String], history: [Cue]) async -> [String] {
        let out = await write(lines, history: history)
        Task { await study(lines) }
        return out
    }

    private func study(_ lines: [String]) async {
        var ai = false
        if useAI, #available(iOS 26, *) { ai = AITranslator.obstacle == nil }
        let writer = localWriter
        let new = book.unknown(in: lines, guesses: ai || writer != nil)
        for start in stride(from: 0, to: new.count, by: 20) {
            let names = Array(new[start..<min(start + 20, new.count)])
            if let writer {
                let prompt = AIPrompt.gemma(system: AIPrompt.spelling, [(AIPrompt.numbered(names), "")])
                guard let out = try? await writer.answer(prompt, limit: names.count * 16 + 8), let k = AIPrompt.parse(out, count: names.count) else { continue }
                for (n, k) in zip(names, k) { book.set(n, k) }
            } else if ai {
                guard #available(iOS 26, *), let out = try? await AITranslator.spell(names) else { continue }
                for (n, k) in zip(names, out) { book.set(n, k) }
            } else {
                for n in names { if let k = try? await broker.translate(n) { book.set(n, k) } }
            }
        }
    }

    func loadRates() async { rates = await ExchangeRates.current() }

    var rateNote: String {
        guard let rates, let usd = rates.won("USD") else { return "환율을 아직 받지 못했습니다. 받기 전에는 원래 통화로 보여 줍니다." }
        return "1달러 = \(Int(usd.rounded()).formatted())원 (유럽중앙은행 공시, \(rates.date))"
    }

    func write(_ lines: [String], history: [Cue]) async -> [String] {
        var korean = await translate(lines, history: history)
        korean = zip(korean, lines).map { book.enforce($0, source: $1) }
        guard useWon else { return korean }
        return zip(korean, lines).map { Money.toWon($0, source: $1, rates: rates) }
    }

    private func translate(_ lines: [String], history: [Cue]) async -> [String] {
        let names = Set(lines.flatMap { book.used(in: $0).map { "\($0.name) = \($0.korean)" } }).sorted()
        if useAI, cloud.hasKey {
            let kind = talk ?? guessed?.kind ?? .scene
            if let answer = await cloud.answer(system: AIPrompt.instructions(kind, chinese: AIPrompt.isChinese(lines)), AIPrompt.turns(lines, history: history, names: names, kind: kind), seconds: lines.count > 2 ? 10 : 5),
               let out = AIPrompt.parse(answer, count: lines.count), !AIPrompt.repeats(out, lines, history: history, kind: kind) {
                byAI += lines.count
                usedBy = "구글 무료 모델"
                return out
            }
            if Task.isCancelled { return lines }
        }
        if let writer = localWriter {
            let kind = await kind(lines, writer)
            let prompt = AIPrompt.gemma(system: AIPrompt.instructions(kind, chinese: AIPrompt.isChinese(lines)), AIPrompt.turns(lines, history: history, names: names, kind: kind))
            if let answer = try? await writer.answer(prompt, limit: lines.count * 90 + 40), let out = AIPrompt.parse(answer, count: lines.count), !AIPrompt.repeats(out, lines, history: history, kind: kind) {
                byAI += lines.count
                usedBy = "번역 AI"
                return out
            }
            if Task.isCancelled { return lines }
        }
        if useAI, #available(iOS 26, *), AITranslator.obstacle == nil,
           let out = try? await AITranslator.translate(lines, history: history, names: names, kind: talk ?? .scene),
           !AIPrompt.repeats(out, lines, history: history, kind: talk ?? .scene) {
            byAI += lines.count
            usedBy = "아이폰 내장 AI"
            return out
        }
        var out: [String] = []
        for l in lines { out.append((try? await broker.translate(l)) ?? l) }
        byBasic += lines.count
        usedBy = "기본 번역"
        return out
    }

    /// 처음 몇 줄로 고르고, 열두 줄쯤 모이면 한 번만 다시 본다.
    private func kind(_ lines: [String], _ writer: LocalWriter) async -> TalkKind {
        if let talk { return talk }
        if heard.count < 12 { heard += lines }
        if let g = guessed, g.lines >= 12 || heard.count < 12 { return g.kind }
        let prompt = AIPrompt.gemma(system: nil, [(AIPrompt.asksKind + "\n\n" + heard.joined(separator: "\n"), "")])
        let answer = (try? await writer.answer(prompt, limit: 3)) ?? ""
        let kind: TalkKind = answer.contains("A") ? .talk : .scene
        guessed = (kind, heard.count)
        return kind
    }
}
