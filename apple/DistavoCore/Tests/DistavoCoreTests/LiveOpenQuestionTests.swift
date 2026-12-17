// LiveOpenQuestionTests - `live_assist.open_question`: the last question the other side asked, pinned until it is
// answered, replaced or too old. Pure rules (`LiveOpenQuestion`), fed the final, de-echoed lines.
import XCTest
@testable import DistavoCore

final class LiveOpenQuestionTests: XCTestCase {
    private func them(_ s: Double, _ e: Double, _ t: String) -> LiveTranscriptLine { .init(start: s, end: e, text: t, side: .them) }
    private func me(_ s: Double, _ e: Double, _ t: String) -> LiveTranscriptLine { .init(start: s, end: e, text: t, side: .me) }

    private let q1 = "Could you walk me through the pricing for the whole team?"
    private let eightWords = "yes of course we can send the quote"      // 8 words

    // MARK: What is a question

    func testAQuestionOfTheOtherSideIsPinnedWithItsTime() throws {
        let p = try XCTUnwrap(LiveOpenQuestion.current(lines: [them(10, 14, q1)], now: 20))
        XCTAssertEqual(p.text, q1)
        XCTAssertEqual(p.start, 10)
        XCTAssertEqual(p.label, "[00:10] They asked: \(q1)")
    }

    func testTheRuleIsTheQuestionsAskedRule() {
        let table: [(String, Bool)] = [
            ("What is it?", false),                                    // under 4 words
            ("Could you walk me through it?", true),
            ("We will do it on Friday.", false),                      // no "?"
            ("They will be in the contract, right?", false),          // a statement with a tag
            ("Do you have the budget, right?", true),                 // opens like a question
            ("What is the budget for this? Thanks anyway.", false),   // the line does not end in a question
            ("Thanks for that. What would the price be for ten users?", true),
            ("¿Puedes enviarnos el presupuesto esta semana?", true),
            ("Quan podeu enviar-nos el pressupost?", true),
            ("", false), ("   ", false), ("?", false),
        ]
        for (text, expected) in table {
            let p = LiveOpenQuestion.current(lines: [them(0, 3, text)], now: 5)
            XCTAssertEqual(p != nil, expected, text)
        }
    }

    func testOnlyTheLastSentenceOfALineIsPinned() throws {
        let p = try XCTUnwrap(LiveOpenQuestion.current(lines: [them(0, 6, "Thanks for that. What would the price be for ten users?")], now: 6))
        XCTAssertEqual(p.text, "What would the price be for ten users?")
        let es = try XCTUnwrap(LiveOpenQuestion.current(lines: [them(0, 6, "Vale, ¿puedes enviarnos el presupuesto esta semana?")], now: 6))
        XCTAssertEqual(es.text, "¿puedes enviarnos el presupuesto esta semana?")
    }

    func testOnlyTheOtherSideAsks() {
        XCTAssertNil(LiveOpenQuestion.current(lines: [me(0, 3, q1)], now: 5), "my own question is not pinned")
        XCTAssertNil(LiveOpenQuestion.current(lines: [LiveTranscriptLine(start: 0, end: 3, text: q1, side: .unknown)], now: 5),
                     "a mixed (single-stream) line has no side: never a question from them")
    }

    // MARK: Answered, replaced, old

    func testAnsweredAfterEightWordsOfMineInTotal() throws {
        let asked = them(10, 14, q1)
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [asked, me(15, 17, "yes of course we can send")], now: 18), "6 words: still open")
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [asked, me(15, 17, "yes of course we can send the")], now: 18), "7 words")
        let seven = [asked, me(15, 16, "yes of course"), me(17, 18, "we can send the")]
        XCTAssertNotNil(LiveOpenQuestion.current(lines: seven, now: 19), "7 words in two lines: still open")
        let eight = [asked, me(15, 16, "yes of course"), me(17, 19, "we can send the quote")]
        XCTAssertNil(LiveOpenQuestion.current(lines: eight, now: 20), "8 words in total: answered")
        XCTAssertNil(LiveOpenQuestion.current(lines: [asked, me(15, 19, eightWords)], now: 20))
    }

    func testWhatIsSaidBeforeOrDuringTheQuestionDoesNotAnswerIt() {
        let asked = them(10, 14, q1)
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [me(2, 9, eightWords), asked], now: 15), "said before it was asked")
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [asked, me(5, 12.4, eightWords)], now: 15), "ended more than 1.5 s before the question ended")
        XCTAssertNil(LiveOpenQuestion.current(lines: [asked, me(12, 13, eightWords)], now: 15), "a quick answer overlapping the question counts")
        XCTAssertNil(LiveOpenQuestion.current(lines: [asked, me(14, 16, eightWords)], now: 17), "starting as it ends counts")
    }

    func testTheOtherSideSpeakingDoesNotAnswerIt() {
        let lines = [them(10, 14, q1), them(15, 20, "Take your time, there is no hurry at all on this one.")]
        XCTAssertNotNil(LiveOpenQuestion.current(lines: lines, now: 21))
    }

    func testANewerQuestionReplacesTheOlderOneAnsweredOrNot() throws {
        let second = "And when could we start the pilot?"
        let p = try XCTUnwrap(LiveOpenQuestion.current(lines: [them(10, 14, q1), them(30, 33, second)], now: 34))
        XCTAssertEqual(p.text, second)
        // The first was answered, the second is open: the second.
        let answeredFirst = [them(10, 14, q1), me(15, 20, eightWords), them(30, 33, second)]
        XCTAssertEqual(LiveOpenQuestion.current(lines: answeredFirst, now: 34)?.text, second)
        // The newest is answered: nothing, an older unanswered one does not come back.
        let both = [them(10, 14, q1), them(30, 33, second), me(34, 40, eightWords)]
        XCTAssertNil(LiveOpenQuestion.current(lines: both, now: 41))
        // My words between the two questions belong to the first.
        let between = [them(10, 14, q1), me(15, 20, eightWords), them(30, 33, second)]
        XCTAssertNotNil(LiveOpenQuestion.current(lines: between, now: 34))
    }

    func testItExpiresAfterTwoMinutes() {
        let lines = [them(10, 14, q1)]
        XCTAssertNotNil(LiveOpenQuestion.current(lines: lines, now: 130), "exactly 120 s after it was asked")
        XCTAssertNil(LiveOpenQuestion.current(lines: lines, now: 130.5))
        XCTAssertNotNil(LiveOpenQuestion.current(lines: lines, now: 3), "a clock before the line does not expire it")
    }

    func testAnUnusableNowFallsBackToTheEndOfTheLog() {
        let lines = [them(10, 14, q1)]
        for bad in [Double.nan, .infinity, -.infinity] {
            XCTAssertNotNil(LiveOpenQuestion.current(lines: lines, now: bad), "\(bad)")
        }
        XCTAssertNil(LiveOpenQuestion.current(lines: lines + [me(300, 301, "okay")], now: .nan), "300 s after the question")
    }

    // MARK: Lag (final lines arrive about 10 s late)

    func testAQuestionIsPinnedOnlyWhenItsLineBecomesFinalAndAQuickAnswerMayArriveWithIt() {
        // Asked at 10-14; its line becomes final about 10 s later (clock 24).
        XCTAssertNil(LiveOpenQuestion.current(lines: [], now: 20))
        XCTAssertEqual(LiveOpenQuestion.current(lines: [them(10, 14, q1)], now: 24)?.start, 10)
        // The owner answered at once (14.5-20); both lines become final in the same update: never pinned.
        XCTAssertNil(LiveOpenQuestion.current(lines: [them(10, 14, q1), me(14.5, 20, eightWords)], now: 26))
        // The answer's line is final 8 s after the question's: pinned in between, closed after.
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [them(10, 14, q1)], now: 24))
        XCTAssertNil(LiveOpenQuestion.current(lines: [them(10, 14, q1), me(14.5, 20, eightWords)], now: 32))
    }

    func testAnOverlappedQuickAnswerCountsOnceItIsFinal() {
        let lines = [them(10, 14, q1), me(13, 18, eightWords)]
        XCTAssertNil(LiveOpenQuestion.current(lines: lines, now: 30))
    }

    func testTentativeLinesAreNotRead() {
        let asked = them(10, 14, q1), answer = me(14.5, 20, eightWords)
        XCTAssertNotNil(LiveOpenQuestion.current(lines: [asked, answer], now: 25, isTentative: { $0.side == .me }),
                        "a tentative answer does not close it")
        XCTAssertNil(LiveOpenQuestion.current(lines: [asked, answer], now: 25, isTentative: { $0.side == .them }),
                     "a tentative question is not pinned")
    }

    // MARK: Cost

    func testOnlyTheLastTwoMinutesAreLookedAt() {
        var lines: [LiveTranscriptLine] = []
        for i in 0..<8_000 {
            let start = Double(i) * 1.35
            let themSide = i % 2 == 0
            lines.append(LiveTranscriptLine(start: start, end: start + 1, text: themSide ? "okay that is fine" : "yes we can do that",
                                            side: themSide ? .them : .me))
        }
        let now = 8_000 * 1.35
        XCTAssertLessThan(LiveOpenQuestion.recent(lines, from: now - 120).count, 100, "about 90 lines, not 8 000")
        XCTAssertEqual(LiveOpenQuestion.recent(lines, from: -1).count, 8_000)
        XCTAssertEqual(LiveOpenQuestion.recent(lines, from: 1e9).count, 0)
        XCTAssertNil(LiveOpenQuestion.current(lines: lines, now: now))
    }

    // MARK: The echo filter is respected (through the feed)

    private func line(_ s: Double, _ e: Double, _ t: String, _ side: LiveAudioSide, final: Bool = true) -> LiveTextLine {
        LiveTextLine(start: s, end: e, text: t, side: side, isFinal: final)
    }

    func testAnEchoOfTheirQuestionIsNotMyAnswer() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, q1, .system)]))
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(14.5, 18, q1, .microphone)]))
        XCTAssertEqual(feed.rawLog.lines.count, 2)
        XCTAssertEqual(feed.finalLines.map(\.side), [.them], "the echo is hidden")
        XCTAssertNotNil(LiveOpenQuestion.current(lines: feed.finalLines, now: 19),
                        "the echo repeats the question in 8 or more words, and must not close it")
        XCTAssertNotNil(LiveOpenQuestion.current(lines: feed.log.lines, now: 19, isTentative: feed.isTentative),
                        "the way the app reads it")
        XCTAssertNil(LiveOpenQuestion.current(lines: feed.rawLog.lines, now: 19), "the raw log would have: that is why the feed's view is used")
    }

    func testATentativeQuestionIsNotPinnedUntilItIsFinal() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, q1, .system, final: false)]))
        XCTAssertNil(LiveOpenQuestion.current(lines: feed.log.lines, now: 15, isTentative: feed.isTentative))
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, q1, .system, final: true)]))
        XCTAssertNotNil(LiveOpenQuestion.current(lines: feed.finalLines, now: 15))
    }

    // MARK: Robustness (seeded)

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testRandomInputNeverCrashesAndTheResultIsAlwaysLegal() {
        var rng = SplitMix(state: 0x0BE0_0E57)
        let vocab = ["could", "you", "send", "the", "price", "list", "?", "okay", "yes", "¿qué", "hora", "es?", "right?", ".", "walk"]
        let odd: [Double] = [.nan, .infinity, -.infinity, -5, 1e300, 0]
        var pinned = 0
        for _ in 0..<500 {
            var lines: [LiveTranscriptLine] = []
            for _ in 0..<Int.random(in: 0...30, using: &rng) {
                let useOdd = Int.random(in: 0..<8, using: &rng) == 0
                let start = useOdd ? odd.randomElement(using: &rng)! : Double.random(in: 0...400, using: &rng)
                let end = useOdd ? odd.randomElement(using: &rng)! : start + Double.random(in: 0...8, using: &rng)
                var text = (0..<Int.random(in: 0...12, using: &rng)).map { _ in vocab.randomElement(using: &rng)! }.joined(separator: " ")
                if Int.random(in: 0..<40, using: &rng) == 0 { text = String(repeating: "could you send the price? ", count: 2_000) }
                let side: LiveSide = [.me, .them, .them, .unknown].randomElement(using: &rng)!
                lines.append(LiveTranscriptLine(start: start, end: end, text: text, side: side))
            }
            let now = Bool.random(using: &rng) ? Double.random(in: 0...500, using: &rng) : odd.randomElement(using: &rng)!
            lines = lines.filter { $0.start.isFinite }.sorted { $0.start < $1.start }
            guard let p = LiveOpenQuestion.current(lines: lines, now: now) else { continue }
            pinned += 1
            XCTAssertTrue(p.start.isFinite)
            XCTAssertTrue(lines.contains { $0.side == .them && $0.start == p.start }, "a pinned question is a line of the other side")
            XCTAssertLessThanOrEqual(p.text.count, QuestionsAsked.maxQuoteCharacters)
            XCTAssertTrue(p.text.hasSuffix("?") || p.text.hasSuffix("…"))
        }
        XCTAssertGreaterThan(pinned, 30, "the generator must pin something, or the property proves nothing")
    }
}
