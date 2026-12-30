import Foundation

struct Phrase: Equatable, Codable {
    var text: String
    var start: Double
    var end: Double
}

/// 받아쓴 글자와 글자별 시각을 문장 단위로 묶는다.
func splitPhrases(tokens: [String], times: [Double], end: Double) -> [Phrase] {
    let stops: Set<Character> = [".", "?", "!", "。", "？", "！"]
    let marks = stops.union([",", "、", "，"])
    var out: [Phrase] = []
    var text = ""
    var start = 0.0

    func finish(at t: Double) {
        let clean = text.trimmingCharacters(in: .whitespaces)
        if clean.contains(where: { $0.isLetter || $0.isNumber }) {
            out.append(Phrase(text: clean, start: start, end: t))
        }
        text = ""
    }
    for (i, token) in zip(tokens, times).enumerated() {
        let (piece, t) = token
        let isMark = piece.allSatisfy { marks.contains($0) || $0.isWhitespace }
        // 글자 사이가 0.7초 넘게 비면 문장이 끝난 것으로 본다.
        if !text.isEmpty, !isMark, i > 0, t - times[i - 1] > 0.7 { finish(at: times[i - 1] + 0.4) }
        if text.isEmpty { start = t }
        text += piece
        // 3.5 같은 숫자 안의 점에서는 자르지 않는다.
        let nextIsDigit = i + 1 < tokens.count && tokens[i + 1].first?.isNumber == true
        if let last = piece.last(where: { !$0.isWhitespace }), stops.contains(last), !nextIsDigit {
            finish(at: i + 1 < times.count ? times[i + 1] : end)
        }
    }
    finish(at: end)
    return out
}
