import Foundation
import NaturalLanguage

/// 영상에 나온 사람 이름과 한글 표기. 한 번 정한 표기는 그 영상이 끝날 때까지 바꾸지 않는다.
struct NameBook {
    private(set) var korean: [String: String] = [:]   // 소리 열쇠 → 한글 표기
    private var tried: Set<String> = []

    /// 표기를 아직 정하지 않은 이름. 철자만 다른 이름은 많이 나온 철자 하나로 묶는다.
    /// guesses는 이름인지 확실하지 않은 낱말도 넣는다. AI가 한 번 더 가려낼 때만 쓴다.
    mutating func unknown(in lines: [String], guesses: Bool) -> [String] {
        var count: [String: [String: Int]] = [:]
        for name in Self.find(lines) + (guesses ? Self.guess(lines) : []) { count[Self.key(name), default: [:]][name, default: 0] += 1 }
        let new = count.filter { korean[$0.key] == nil && !tried.contains($0.key) }
        tried.formUnion(new.keys)
        return new.values.compactMap { $0.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key }.sorted()
    }

    mutating func set(_ name: String, _ spelling: String) {
        let clean = spelling.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, clean.count <= 12, clean.allSatisfy({ ("가"..."힣").contains($0) || $0 == " " }) else { return }
        if korean[Self.key(name)] == nil { korean[Self.key(name)] = clean }
    }

    /// 이 대사에 나오는 이름과 표기
    func used(in line: String) -> [(name: String, korean: String)] {
        guard !korean.isEmpty else { return [] }
        var out: [(String, String)] = []
        for w in Self.words(line) where w.first?.isUppercase == true || !w.allSatisfy(\.isASCII) {
            if let k = korean[Self.key(w)], !out.contains(where: { $0.1 == k }) { out.append((w, k)) }
        }
        for (key, k) in korean where !key.allSatisfy(\.isASCII) && line.contains(key) && !out.contains(where: { $0.1 == k }) { out.append((key, k)) }
        return out
    }

    /// 번역이 정한 표기를 쓰지 않았으면, 소리가 비슷한 낱말을 찾아 바꾼다.
    func enforce(_ text: String, source: String) -> String {
        var out = text
        for (name, k) in used(in: source) where !out.contains(k) {
            if let r = out.range(of: name, options: .caseInsensitive) { // 번역기가 원어로 남긴 경우
                out = Self.replace(out, r, k)
                continue
            }
            let want = Self.jamo(k)
            var best: (score: Double, range: Range<String.Index>)?
            for word in out.split(whereSeparator: { !("가"..."힣").contains($0) }) {
                for n in max(2, k.count - 1)...(k.count + 2) where n <= word.count {
                    let end = word.index(word.startIndex, offsetBy: n)
                    let score = Self.likeness(Self.jamo(String(word[..<end])), want)
                    if score > max(0.6, best?.score ?? 0) { best = (score, word.startIndex..<end) }
                }
            }
            if let best { out = Self.replace(out, best.range, k) }
        }
        return out
    }

    // MARK: 이름 찾기

    static func find(_ lines: [String]) -> [String] {
        let text = lines.joined(separator: "\n")
        var out: [String] = []
        let tagger = NLTagger(tagSchemes: [.nameType])
        for line in lines { // 언어가 섞여도 흔들리지 않게 한 줄씩 본다
            tagger.string = line
            tagger.enumerateTags(in: line.startIndex..<line.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, r in
                if tag == .personalName { out += words(String(line[r])) } // 성과 이름을 따로 통일한다
                return true
            }
        }
        for m in text.matches(of: /\b(?:Mr|Mrs|Ms|Dr|Miss)\.? ([A-Z][a-z]+)/) { out.append(String(m.1)) }
        // 일본어는 부르는 말 앞의 한자나 가타카나를 이름으로 본다.
        for m in text.matches(of: /([\p{Han}]{1,4}|[ァ-ヶー]{2,8})(?:さん|くん|君|ちゃん|様|先輩)/) { out.append(String(m.1)) }
        let titles: Set<String> = ["Mr", "Mrs", "Ms", "Dr", "Miss", "Sir"]
        return out.filter { $0.count >= 2 && !titles.contains($0) }
    }

    /// 문장 중간에서도 대문자로 적히고, 소문자로는 한 번도 안 나온 낱말. 땅 이름 따위도 섞인다.
    static func guess(_ lines: [String]) -> [String] {
        let all = lines.flatMap(words)
        let lower = Set(all.filter { $0.first?.isLowercase == true })
        func isCapital(_ w: String) -> Bool {
            w.count >= 3 && w.allSatisfy(\.isASCII) && !w.contains("'") && !w.contains("’")
                && w.first?.isUppercase == true && w.dropFirst().contains(where: \.isLowercase) && !lower.contains(w.lowercased())
        }
        var middle: Set<String> = []
        for line in lines {
            for sentence in line.split(whereSeparator: { ".?!".contains($0) }) {
                middle.formUnion(words(String(sentence)).dropFirst().filter(isCapital).map(key))
            }
        }
        return all.filter { isCapital($0) && middle.contains(key($0)) }
    }

    static func words(_ s: String) -> [String] {
        s.replacing(/['’]s\b/, with: "").split { !($0.isLetter || $0 == "-" || $0 == "'" || $0 == "’") }.map(String.init)
    }

    /// 소리가 같으면 같은 열쇠가 된다. Marcus = Markus, Sara = Sarah. Erin과 Erik은 다르다.
    static func key(_ name: String) -> String {
        guard name.allSatisfy(\.isASCII) else { return name }
        var s = name.lowercased().filter(\.isLetter)
        for (a, b) in [("ph", "f"), ("ck", "k"), ("sch", "sh"), ("ch", "$"), ("sh", "#"), ("th", "t"), ("c", "k"), ("z", "s"), ("y", "i"), ("h", ""), ("$", "ch"), ("#", "sh")] {
            s = s.replacingOccurrences(of: a, with: b)
        }
        var out = ""
        for c in s where c != out.last { out.append(c) }
        return out
    }

    // MARK: 한글 비교

    static func jamo(_ s: String) -> [UInt32] {
        s.unicodeScalars.flatMap { u -> [UInt32] in
            guard (0xAC00...0xD7A3).contains(u.value) else { return [u.value] }
            let i = u.value - 0xAC00
            return i % 28 == 0 ? [1000 + i / 588, 2000 + i % 588 / 28] : [1000 + i / 588, 2000 + i % 588 / 28, 3000 + i % 28]
        }
    }

    private static func likeness(_ a: [UInt32], _ b: [UInt32]) -> Double {
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var diagonal = row[0]
            row[0] = i + 1
            for (j, y) in b.enumerated() {
                let next = min(row[j + 1] + 1, row[j] + 1, diagonal + (x == y ? 0 : 1))
                diagonal = row[j + 1]
                row[j + 1] = next
            }
        }
        return 1 - Double(row[b.count]) / Double(max(a.count, b.count, 1))
    }

    /// 바꾼 뒤 받침이 달라지면 조사도 맞춘다.
    private static func replace(_ s: String, _ r: Range<String.Index>, _ k: String) -> String {
        var rest = String(s[r.upperBound...])
        let closed = k.unicodeScalars.last.map { ($0.value - 0xAC00) % 28 != 0 } ?? false
        for (withEnd, without) in [("은", "는"), ("이", "가"), ("을", "를"), ("과", "와")] {
            let (now, other) = closed ? (withEnd, without) : (without, withEnd)
            let after = rest.dropFirst().first
            if rest.hasPrefix(other), after == nil || after == " " || after?.isPunctuation == true { rest = now + rest.dropFirst(); break }
        }
        return s[..<r.lowerBound] + k + rest
    }
}
