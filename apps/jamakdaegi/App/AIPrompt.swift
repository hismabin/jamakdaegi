import Foundation

/// 혼자 시청자에게 말하는 영상인지, 사람들끼리 나누는 대화인지. 말투가 여기서 갈린다.
enum TalkKind: String {
    case talk, scene

    var rule: String {
        switch self {
        case .talk: "시청자에게 하는 말이다. 모든 줄을 부드러운 존댓말(~요, ~죠, ~거든요)로 쓴다. \"다\"로 끝내는 딱딱한 말은 쓰지 않는다."
        case .scene: "가족, 친구, 연인끼리는 반말을 쓴다. sir, ma'am, boss라고 부르는 사람은 끝까지 존댓말을 쓰고, 그 상대는 반말을 쓴다. 한 사람의 말투를 중간에 바꾸지 않는다."
        }
    }
    var examples: [(String, String)] {
        switch self {
        case .talk: [
            ("""
            1|What is up, everybody! It's been a minute.
            2|So a lot of you guys have been asking me about this.
            3|And honestly? I'm not gonna sugarcoat it. This thing is a hot mess.
            """, """
            1|여러분, 안녕하세요! 정말 오랜만이죠.
            2|이거 물어보시는 분들이 진짜 많았는데요.
            3|솔직히요? 돌려 말하지 않을게요. 이거 완전 엉망이에요.
            """),
        ]
        case .scene: [
            ("""
            1|Hey, long time no see. You look beat.
            2|Tell me about it. My boss is riding me like crazy.
            3|Come on, drinks are on me tonight.
            """, """
            1|야, 오랜만이다. 얼굴이 왜 이렇게 상했어?
            2|말도 마. 부장이 아주 사람을 잡아.
            3|가자, 오늘은 내가 살게.
            """),
            ("""
            1|You wanted to see me, sir?
            2|Sit down. You dropped the ball on this one.
            3|I'm sorry, sir. Please let me fix it.
            4|Fine. But this is your last chance.
            """, """
            1|부르셨어요?
            2|앉아. 이번 건은 자네가 망쳤어.
            3|죄송합니다. 제가 꼭 바로잡겠습니다.
            4|좋아. 대신 이번이 마지막이야.
            """),
        ]
        }
    }
}

enum AIPrompt {
    /// 중국 드라마. 영어 본보기로 옮기면 부르는 말과 존댓말이 무너지고 내용을 줄여 버린다.
    static let chineseScene = """
    너는 한국 방송국의 베테랑 드라마 번역가다. 중국 드라마 대사를, 한국 드라마에서 배우가 실제로 할 법한 대사로 옮긴다.
    
    규칙
    - 빠뜨리지 않는다. 원문에 있는 사실, 이유, 부탁, 감정, 숫자, 부르는 말(宿主, 姐姐, 顾总)을 모두 옮긴다. 한 줄에 문장이 셋이면 한국어도 셋이다. 요약하지 않는다.
    - 말은 새로 쓴다. 한자어를 그대로 읽지 말고, 관용구와 욕은 같은 세기의 한국말로 바꾼다.
    - 누가 누구에게 하는 말인지 먼저 파악한다. 부하, 비서, 어린 사람은 윗사람에게 존댓말을 쓰고, 윗사람은 반말을 쓴다. 가족과 연인은 반말이다. 한 사람의 말투를 끝까지 지킨다.
    - 부르는 말은 한국식으로 쓴다. 顾总 → 고 대표님, 夫人 → 사모님, 董事长 → 회장님, 姐姐 → 언니(여자가 부를 때)·누나, 宿主 → 숙주님.
    - 기계가 받아쓴 대사라 틀린 글자가 있을 수 있다. 문맥으로 바로잡되 없는 내용은 만들지 않는다.
    - 돈은 숫자와 원래 통화를 쓴다. 三百万 → 300만 위안.
    - 받은 번호마다 한 줄씩 "번호|대사"만 쓴다. 줄을 합치거나 나누지 않는다.
    """
    static let chineseExamples = [
        ("""
        1|林总，您母亲刚才来过电话，说今晚家里有客人，让您务必早点回去。
        2|又是相亲吧？你跟她说我出差了，三天以后才回来。
        3|这……您上个星期也是这么说的，老夫人已经不信了。
        """, """
        1|임 대표님, 방금 어머님께서 전화하셨는데, 오늘 저녁 집에 손님이 오시니까 꼭 일찍 들어오시랍니다.
        2|또 맞선이지? 나 출장 갔다고 해. 사흘 뒤에나 온다고.
        3|그게... 지난주에도 그렇게 말씀하셔서, 큰사모님이 이제 안 믿으세요.
        """),
        ("""
        1|你还有脸回来？当年是你丢下我们母女俩，跟别人跑了！
        2|小雨，你听妈解释，我当时真的是没有办法。
        3|我没有你这样的妈，拿着你的臭钱给我滚！
        """, """
        1|무슨 낯으로 돌아왔어? 그때 우리 모녀 버리고 딴 사람이랑 도망간 게 누군데!
        2|샤오위, 엄마 말 좀 들어 봐. 그땐 정말 어쩔 수가 없었어.
        3|나한테 당신 같은 엄마 없어. 그 더러운 돈 들고 당장 꺼져!
        """),
    ]
    static func isChinese(_ lines: [String]) -> Bool {
        let all = lines.joined().unicodeScalars
        return all.contains { (0x4E00...0x9FFF).contains($0.value) } && !all.contains { (0x3040...0x30FF).contains($0.value) }
    }

    static func instructions(_ kind: TalkKind, chinese: Bool = false) -> String {
        chinese && kind == .scene ? chineseScene : """
        너는 한국 방송국의 베테랑 자막 번역가다. 외국 영상의 대사를, 한국 사람이 그 자리에서 실제로 할 법한 말로 옮긴다.
        받은 대사를 끝까지 읽고 누가 누구에게 왜 하는 말인지 파악한 다음, 뜻과 감정을 한국말로 새로 쓴다.
        
        규칙
        - 영어 문장 구조를 따라가지 않는다. 관용구, 속어, 농담은 뜻이 같은 한국어 표현으로 바꾼다.
        - 빠뜨리지 않는다. 원문의 사실, 이유, 감정, 숫자, 부르는 말을 모두 옮긴다. 요약하지 않는다.
        - "나는, 너는, 우리는, 그것" 같은 말은 없어도 통할 때만 뺀다. "~할 수 있어, ~하는 것, ~에 대해" 같은 번역투를 피한다.
        - \(kind.rule)
        - 기계가 받아쓴 대사라 틀린 단어나 끊긴 문장이 있다. 문맥으로 바로잡되 없는 내용은 만들지 않는다.
        - 돈은 숫자와 원래 통화 그대로 쓴다. 500 bucks → 500달러.
        - 받은 번호마다 한 줄씩 "번호|자막"만 쓴다. 줄을 합치거나 나누지 않는다.
        """
    }

    static let asksKind = """
    아래는 영상 하나에서 받아쓴 대사다. 어떤 영상인지 고른다.
    A: 한 사람이 시청자나 청중에게 말하는 영상 (유튜브, 리뷰, 강의, 강연, 뉴스, 게임 방송)
    B: 사람들끼리 서로 주고받는 대화 (드라마, 영화, 예능, 일상)
    글자 하나만 답한다.
    """

    static let spelling = """
    사람 이름을 한글로 적는다. 뜻을 옮기지 말고 소리를 외래어 표기법에 맞게 적는다. 예: Marcus → 마커스, Sarah → 세라, 田中 → 다나카.
    사람 이름이 아니면(땅, 나라, 회사, 요일, 보통 낱말) 한글 대신 - 를 적는다. 예: London → -, Monday → -.
    받은 번호마다 한 줄씩 "번호|한글 이름" 꼴로만 답한다.
    """

    static func numbered(_ lines: [String]) -> String {
        lines.enumerated().map { "\($0.offset + 1)|\($0.element)" }.joined(separator: "\n")
    }

    /// 앞에서 옮긴 자막을 '이미 주고받은 말'로 넣어, 말투와 내용이 이어지게 한다.
    static func turns(_ lines: [String], history: [Cue], names: [String], kind: TalkKind) -> [(String, String)] {
        let past = history.suffix(8)
        var out = kind == .scene && isChinese(lines) ? chineseExamples : kind.examples
        if !past.isEmpty { out.append((numbered(past.map(\.source)), numbered(past.map(\.text)))) }
        out.append(((names.isEmpty ? "" : "(이름 표기: " + names.joined(separator: ", ") + ")\n") + numbered(lines), ""))
        return out
    }

    /// Gemma 4가 배운 대화 꼴
    static func gemma(system: String?, _ turns: [(String, String)]) -> String {
        var out = system.map { "<|turn>system\n\($0)<turn|>\n" } ?? ""
        for (i, t) in turns.enumerated() {
            out += "<|turn>user\n\(t.0)<turn|>\n<|turn>model\n"
            if i < turns.count - 1 { out += t.1 + "<turn|>\n" }
        }
        return out
    }

    /// 작은 AI는 가끔 앞에서 옮긴 자막이나 본보기를 그대로 되뇐다. 원문이 다른데 답이 같으면 옛 번역이다.
    static func repeats(_ out: [String], _ lines: [String], history: [Cue], kind: TalkKind) -> Bool {
        let examples = (chineseExamples + kind.examples).flatMap { $0.1.split(separator: "\n").compactMap { $0.split(separator: "|", maxSplits: 1).last.map(String.init) } }
        return zip(out, lines).contains { text, source in
            text.count >= 6 && (examples.contains(text) || history.contains { $0.text == text && $0.source != source })
        }
    }

    /// 번호가 하나라도 빠지면 nil. 자막이 엉뚱한 대사에 붙는 것보다 기본 번역이 낫다.
    static func parse(_ answer: String, count: Int) -> [String]? {
        var found: [Int: String] = [:]
        for line in answer.split(whereSeparator: \.isNewline) {
            guard let m = line.wholeMatch(of: /\s*(\d+)\s*[|.:)]\s*(.+?)\s*/), let n = Int(m.1) else { continue }
            found[n] = String(m.2).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”"))
        }
        let out = (1...max(1, count)).compactMap { found[$0] }.filter { !$0.isEmpty }
        return out.count == count ? out : nil
    }
}
