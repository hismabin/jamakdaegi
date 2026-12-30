import Foundation

/// 유럽중앙은행이 평일마다 공시하는 환율. 키가 필요 없다. 하루 한 번 받고, 못 받으면 마지막에 받은 것을 쓴다.
struct ExchangeRates: Codable, Equatable {
    var date: String
    var perEuro: [String: Double]
    var fetched: Date?

    func won(_ code: String) -> Double? {
        guard let krw = perEuro["KRW"], let c = code == "EUR" ? 1 : perEuro[code], c > 0 else { return nil }
        return krw / c
    }

    private static let key = "rates"
    static var saved: ExchangeRates? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    static func current() async -> ExchangeRates? {
        let old = saved
        if let t = old?.fetched, Date().timeIntervalSince(t) < 12 * 3600 { return old }
        struct Answer: Decodable { let date: String; let rates: [String: Double] }
        var request = URLRequest(url: URL(string: "https://api.frankfurter.dev/v1/latest")!)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let a = try? JSONDecoder().decode(Answer.self, from: data), a.rates["KRW"] != nil else { return old }
        let new = ExchangeRates(date: a.date, perEuro: a.rates, fetched: Date())
        UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: key)
        return new
    }
}

/// 한국어 자막 속 외국 돈을 원화로 바꾼다. 계산은 AI에게 맡기지 않는다.
enum Money {
    private static let names: [(name: String, code: String, scale: Double)] = [
        ("호주 달러", "AUD", 1), ("캐나다 달러", "CAD", 1), ("홍콩 달러", "HKD", 1), ("싱가포르 달러", "SGD", 1), ("뉴질랜드 달러", "NZD", 1),
        ("미국 달러", "USD", 1), ("달러", "USD", 1), ("센트", "USD", 0.01), ("유로", "EUR", 1), ("파운드", "GBP", 1),
        ("엔", "JPY", 1), ("위안", "CNY", 1), ("바트", "THB", 1), ("페소", "MXN", 1), ("루피", "INR", 1),
    ]
    private static let symbols = ["$": "USD", "€": "EUR", "£": "GBP", "¥": "JPY"]
    private static let digits: [Character: Double] = ["일": 1, "이": 2, "삼": 3, "사": 4, "오": 5, "육": 6, "칠": 7, "팔": 8, "구": 9]
    private static let small: [Character: Double] = ["십": 10, "백": 100, "천": 1000]
    private static let large: [Character: Double] = ["만": 1e4, "억": 1e8, "조": 1e12]
    private static let number = "[0-9일이삼사오육칠팔구십백천만억조][0-9,.일이삼사오육칠팔구십백천만억조 ]*?"

    static func toWon(_ korean: String, source: String, rates: ExchangeRates?) -> String {
        guard let rates else { return korean }
        let list = names.map(\.name).joined(separator: "|")
        // 앞이 한글이면(예: "나이 오 달러"의 '이') 숫자의 시작으로 보지 않는다.
        let pattern = "(?<![가-힣0-9.,])(약 )?(?:([$€£¥]) ?(\(number))(?![0-9,.일이삼사오육칠팔구십백천만억조])|(\(number)) ?(\(list))(?!벌|진|트|화))(이라|이다|를|을|가|이|는|은|로|와|과|랑|라|나|다|야|였|예요)?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return korean }
        let text = korean as NSString
        var out = korean
        for m in regex.matches(in: korean, range: NSRange(location: 0, length: text.length)).reversed() {
            func part(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : text.substring(with: m.range(at: i)) }
            let raw = part(3) ?? part(4) ?? ""
            var code = part(2).flatMap { symbols[$0] } ?? ""
            var scale = 1.0
            let name = part(5)
            if let n = names.first(where: { $0.name == name }) { (code, scale) = (n.code, n.scale) }
            if name == "파운드", !isSterling(source) { continue } // 몸무게일 수 있다
            if raw == "이" { continue } // "이 달러"는 2달러가 아니라 this일 때가 많다
            guard let amount = value(raw), amount > 0, let rate = rates.won(code) else { continue }
            let tail = part(6) ?? ""
            let endsInVowel = ["달러", "유로", "파운드", "바트", "센트", "페소", "루피"].contains { (name ?? "").hasSuffix($0) }
            let gap = part(2) != nil && raw.hasSuffix(" ") ? " " : ""
            out = (out as NSString).replacingCharacters(in: m.range, with: "약 " + write(amount * scale * rate) + (endsInVowel ? particle(tail) : tail) + gap)
        }
        return out
    }

    private static func isSterling(_ s: String) -> Bool {
        let s = s.lowercased()
        return s.contains("£") || ["quid", "sterling", "pay", "paid", "cost", "price", "buy", "bought", "sell", "sold", "spent", "worth", "money", "owe"].contains { s.contains($0) }
    }

    /// "5백만", "1억 2,000만", "오십", "3.5" 를 숫자로 읽는다. 읽을 수 없으면 nil.
    static func value(_ raw: String) -> Double? {
        var total = 0.0, section = 0.0, current: Double?, plain = ""
        func take() -> Bool {
            guard !plain.isEmpty else { return true }
            guard let v = Double(plain) else { return false }
            current = v
            plain = ""
            return true
        }
        for ch in raw where ch != "," && ch != " " {
            if ch.isASCII { plain.append(ch); continue }
            guard take() else { return nil }
            if let d = digits[ch] { current = d }
            else if let u = small[ch] { section += (current ?? 1) * u; current = nil }
            else if let u = large[ch] {
                let v = section + (current ?? 0)
                total += (v == 0 ? 1 : v) * u
                section = 0
                current = nil
            } else { return nil }
        }
        guard take() else { return nil }
        return total + section + (current ?? 0)
    }

    /// 앞 두 자리만 남긴다. 환율은 매일 바뀌므로 끝자리까지 적으면 오히려 틀린 정보다.
    static func write(_ won: Double) -> String {
        guard won >= 1 else { return "1원" }
        let unit = pow(10, max(0, floor(log10(won)) - 1))
        var rest = (won / unit).rounded() * unit
        var parts: [String] = []
        for (size, name) in [(1e12, "조"), (1e8, "억"), (1e4, "만")] where rest >= size {
            let n = (rest / size).rounded(.down)
            parts.append(comma(n) + name)
            rest -= n * size
        }
        if rest >= 1 { parts.append(comma(rest)) }
        return parts.joined(separator: " ") + (parts.last?.last?.isNumber == true ? "원" : " 원")
    }
    private static func comma(_ v: Double) -> String { Int(v).formatted(.number.grouping(.automatic).locale(Locale(identifier: "ko_KR"))) }

    /// '달러'는 받침이 없고 '원'은 있어서 조사를 바꿔야 한다.
    private static func particle(_ p: String) -> String {
        ["를": "을", "가": "이", "는": "은", "로": "으로", "와": "과", "랑": "이랑", "라": "이라", "나": "이나", "다": "이다", "야": "이야", "였": "이었", "예요": "이에요"][p] ?? p
    }
}
