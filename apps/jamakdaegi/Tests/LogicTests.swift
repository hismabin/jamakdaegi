@testable import Jamakdaegi
import XCTest

final class LogicTests: XCTestCase {
    private func feed(_ parts: [(Double, Float)]) -> [SpeechSegment] {
        let s = Segmenter()
        var out: [SpeechSegment] = []
        for (sec, amp) in parts { out += s.push((0..<Int(sec * 16_000)).map { amp * sin(Float($0)) }) }
        return out + [s.flush()].compactMap { $0 }
    }

    func testFindsStartAndEnd() {
        let s = feed([(1, 0), (3, 0.2), (1, 0), (2.5, 0.2), (1, 0)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].start, 1, accuracy: 0.03)
        XCTAssertEqual(s[0].end, 4, accuracy: 0.03)
        XCTAssertEqual(s[1].start, 5, accuracy: 0.03)
    }

    func testLongSpeechIsCutWithoutGap() {
        let s = feed([(5.5, 0.2), (0.1, 0.05), (5, 0.2), (1, 0)])
        XCTAssertEqual(s.count, 2)
        XCTAssertEqual(s[0].end, s[1].start, accuracy: 0.001)
        XCTAssertEqual(s[0].end, 5.55, accuracy: 0.07)
    }

    func testSettledStopsAtOpenSpeech() {
        let s = Segmenter(base: 10)
        _ = s.push([Float](repeating: 0, count: 16_000))
        XCTAssertEqual(s.settledUntil, 11, accuracy: 0.03)
        _ = s.push((0..<16_000).map { 0.2 * sin(Float($0)) })
        XCTAssertEqual(s.settledUntil, 11, accuracy: 0.03) // 말하는 중이면 그 앞에서 멈춘다
    }

    func testPhrases() {
        let p = splitPhrases(tokens: ["Hi", ".", " It", " is", " 3", ".", "5", "."], times: [1, 1.2, 2, 2.2, 2.4, 2.5, 2.6, 2.8], end: 3.2)
        XCTAssertEqual(p, [Phrase(text: "Hi.", start: 1, end: 2), Phrase(text: "It is 3.5.", start: 2, end: 3.2)])
    }

    func testAIAnswerMustHaveEveryLine() {
        XCTAssertEqual(AIPrompt.parse("1|뭐라고?\n2| \"차를 팔았어?\"", count: 2), ["뭐라고?", "차를 팔았어?"])
        XCTAssertNil(AIPrompt.parse("1|뭐라고?", count: 2))
        XCTAssertNil(AIPrompt.parse("죄송하지만 도와드릴 수 없습니다.", count: 1))
    }

    func testCaptionFileBecomesSentences() throws {
        let auto = #"{"events":[{"tStartMs":0,"dDurationMs":9000},{"tStartMs":1000,"dDurationMs":4000,"segs":[{"utf8":"so"},{"utf8":" in","tOffsetMs":300},{"utf8":" college","tOffsetMs":500}]},{"tStartMs":2900,"aAppend":1,"segs":[{"utf8":"\n"}]},{"tStartMs":4000,"dDurationMs":2000,"segs":[{"utf8":"[Music]"},{"utf8":"which"},{"utf8":" means","tOffsetMs":300}]}]}"#
        let a = try XCTUnwrap(CaptionFile.phrases(auto, auto: true))
        XCTAssertEqual(a.map(\.text), ["so in college", "which means"])
        XCTAssertEqual(a.map(\.start), [1, 4])
        let hand = #"{"events":[{"tStartMs":0,"dDurationMs":2000,"segs":[{"utf8":"So in college,"}]},{"tStartMs":2000,"dDurationMs":2000,"segs":[{"utf8":"I wrote\npapers."}]},{"tStartMs":4100,"dDurationMs":2000,"segs":[{"utf8":"(Laughter)"}]},{"tStartMs":6100,"dDurationMs":2000,"segs":[{"utf8":"Now"}]}]}"#
        XCTAssertEqual(CaptionFile.phrases(hand, auto: false)?.map(\.text), ["So in college, I wrote papers.", "Now"])
        XCTAssertNil(CaptionFile.phrases("", auto: true))
    }

    @MainActor func testAddressOrSearch() {
        XCTAssertEqual(WebModel.url("vimeo.com/1")?.absoluteString, "https://vimeo.com/1")
        XCTAssertEqual(WebModel.url("tim urban")?.host(), "m.youtube.com")
        XCTAssertNil(WebModel.url(" "))
    }

    func testMoneyBecomesWon() {
        let r = ExchangeRates(date: "시험", perEuro: ["KRW": 1600, "USD": 1.25, "JPY": 160, "GBP": 0.8, "CNY": 8]) // 1달러 1,280원
        func won(_ k: String, _ s: String = "") -> String { Money.toWon(k, source: s, rates: r) }
        XCTAssertEqual(won("500달러를 줬어."), "약 64만 원을 줬어.")
        XCTAssertEqual(won("그 집은 5백만 달러야"), "그 집은 약 64억 원이야")
        XCTAssertEqual(won("백만 달러가 생기면"), "약 13억 원이 생기면")
        XCTAssertEqual(won("1억 2,000만 달러"), "약 1,500억 원")
        XCTAssertEqual(won("$4,500에 팔림"), "약 580만 원에 팔림")
        XCTAssertEqual(won("3,000엔이면 돼"), "약 3만 원이면 돼")
        XCTAssertEqual(won("1달러로 뭘 사?"), "약 1,300원으로 뭘 사?")
        XCTAssertEqual(won("20파운드 쪘어", "I gained 20 pounds"), "20파운드 쪘어")
        XCTAssertEqual(won("20파운드 썼어", "I spent 20 pounds"), "약 4만 원 썼어")
        XCTAssertEqual(won("차 세 대 있어. 엔진은 두 개"), "차 세 대 있어. 엔진은 두 개")
        XCTAssertEqual(Money.toWon("500달러", source: "", rates: nil), "500달러")
    }

    func testNamesKeepOneSpelling() {
        XCTAssertEqual(NameBook.key("Marcus"), NameBook.key("Markus"))
        XCTAssertEqual(NameBook.key("Sara"), NameBook.key("Sarah"))
        XCTAssertNotEqual(NameBook.key("Erin"), NameBook.key("Erik"))
        var b = NameBook()
        b.set("Marcus", "마커스")
        b.set("Markus", "마르쿠스") // 뒤늦은 다른 표기는 무시
        b.set("John", "존")
        XCTAssertEqual(b.enforce("마르쿠스가 웃었어.", source: "Markus laughed."), "마커스가 웃었어.")
        XCTAssertEqual(b.enforce("Marcus는 갔어.", source: "Marcus left."), "마커스는 갔어.")
        XCTAssertEqual(b.enforce("걔는 벌써 갔어.", source: "Marcus already left."), "걔는 벌써 갔어.")
        XCTAssertEqual(b.enforce("John는 집에 있어.", source: "John is home."), "존은 집에 있어.")
    }

    func testFindsNamesAcrossVideo() {
        let lines = ["My friend Marcus laughed at me.", "Did Sarah Miller call you yesterday?", "Yesterday Markus told Sarah's mother.", "田中さんはどこ?"]
        var b = NameBook()
        print("RESULT 애플 이름 인식", NameBook.find(lines))
        let found = b.unknown(in: lines, guesses: true)
        XCTAssertFalse(found.contains("Yesterday"))
        print("RESULT 이름", found)
        XCTAssertTrue(found.contains("田中"))
        XCTAssertTrue(found.contains("Sarah"))
        XCTAssertEqual(found.filter { NameBook.key($0) == "markus" }.count, 1)
        XCTAssertTrue(b.unknown(in: lines, guesses: true).isEmpty) // 두 번 묻지 않는다
    }

    func testScreenTextMatching() {
        XCTAssertTrue(ScreenReader.similar("GRAND OPENING", "GRAND 0PENING"))
        XCTAssertFalse(ScreenReader.similar("GRAND OPENING", "CLOSED TODAY"))
        XCTAssertFalse(ScreenReader.worthReading("영업 중", .en))
        let store = CaptionStore(style: CaptionStyle())
        store.add([Cue(start: 5, end: 7, source: "We needed the money.", text: "")])
        XCTAssertTrue(store.isSpoken("WE NEEDED THE MONEY", near: 6))
        XCTAssertFalse(store.isSpoken("SOLD $4,500", near: 6))
    }

    func testLayoutChangesWidthAndHeightSeparately() {
        var style = CaptionStyle()
        style.below = true; style.width = 0.5; style.height = 0.4
        let l = CaptionLayout(video: CGSize(width: 1000, height: 500), style: style)
        XCTAssertEqual(l.canvas, CGSize(width: 1000, height: 700))
        XCTAssertEqual(l.box, CGRect(x: 250, y: 500, width: 500, height: 200))
    }
}
