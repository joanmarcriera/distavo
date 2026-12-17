// LiveEchoFilterTests - the owner's microphone hearing the other side through the speakers: which "me" lines are
// an echo of a "them" line (LiveEchoFilter), and how the live-assist feed hides them (LiveAssistFeed).
import XCTest
@testable import DistavoCore

final class LiveEchoFilterTests: XCTestCase {
    private func me(_ s: Double, _ e: Double, _ t: String) -> LiveTranscriptLine {
        LiveTranscriptLine(start: s, end: e, text: t, side: .me)
    }
    private func them(_ s: Double, _ e: Double, _ t: String) -> LiveTranscriptLine {
        LiveTranscriptLine(start: s, end: e, text: t, side: .them)
    }
    private func texts(_ lines: [LiveTranscriptLine]) -> [String] { lines.map(\.text) }

    private let sentence = "so the pilot price is eleven thousand pounds for the first year"

    // MARK: The decision

    func testTheDoubledCaseHidesTheMeLine() {
        let lines = [them(10, 14, sentence), me(11, 15, sentence)]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: lines), [1])
        XCTAssertEqual(texts(LiveEchoFilter.filtered(lines)), [sentence])
    }

    func testCaseAndPunctuationDoNotMatter() {
        let lines = [them(10, 14, sentence), me(11, 15, "So, the pilot price is ELEVEN thousand pounds -- for the first year!")]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: lines), [1])
    }

    func testAPartialEchoIsHidden() {
        // The microphone caught only the tail of what the other side said.
        let lines = [them(10, 14, sentence), me(12, 14.5, "eleven thousand pounds for the first year")]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: lines), [1])
    }

    func testAMistranscribedWordStillCountsAsAnEcho() {
        // 5 of the 6 words match: 0.83 >= 0.8.
        let lines = [them(10, 13, "the pilot price is eleven thousand"), me(11, 14, "the pilot rice is eleven thousand")]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: lines), [1])
        // 3 of 5 match: 0.6, not an echo.
        let other = [them(10, 13, "the pilot price is eleven"), me(11, 14, "a pilot rice is seven")]
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: other).isEmpty)
    }

    func testRealOverlapTalkIsKept() {
        // Both talk at once, saying different things.
        let lines = [them(10, 14, sentence), me(10.5, 13, "sorry can I jump in for a second")]
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: lines).isEmpty)
        XCTAssertEqual(LiveEchoFilter.filtered(lines).count, 2)
    }

    func testTheOwnerSayingSomethingOnTopIsKept() {
        // The echo plus four own words: 4 of 10 words are extra, 40% >= 30%.
        let lines = [them(10, 13, "the pilot price is eleven thousand"),
                     me(11, 15, "the pilot price is eleven thousand which is too high")]
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: lines).isEmpty)
        // Two own words on 10: 20% extra, still an echo.
        let small = [them(10, 13, "the pilot price is eleven thousand pounds for the year"),
                     me(11, 15, "the pilot price is eleven thousand pounds for the year yes ok")]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: small), [1])
    }

    func testExactlyThirtyPercentExtraIsKept() {
        // 7 words match, 3 extra of 10 = 30%: kept.
        let lines = [them(10, 13, "one two three four five six seven"),
                     me(11, 14, "one two three four five six seven eight nine ten")]
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: lines).isEmpty)
    }

    func testShortLinesAreNeverEchoes() {
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: [them(10, 11, "yes exactly"), me(10.5, 11.5, "yes exactly")]).isEmpty)
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: [them(10, 11, "yes that is right"), me(10.5, 11.5, "that is")]).isEmpty)
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: [them(10, 11, "yes that is right"), me(10.5, 11.5, "that is right")]), [1])
    }

    func testTheTimeWindow() {
        // Within 3 s after the end: echo. Beyond: not.
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: [them(10, 13, sentence), me(15.9, 18, sentence)]), [1])
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: [them(10, 13, sentence), me(16.5, 19, sentence)]).isEmpty)
    }

    func testTheOwnerSayingItBeforeTheOtherSideIsKept() {
        // An echo cannot come before its source: the owner said it first, the other side repeated it later.
        let lines = [me(10, 12, sentence), them(13, 15, sentence)]
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: lines).isEmpty)
    }

    func testAThemLineSplitInTwoStillMatchesOneMeLine() {
        let lines = [them(10, 12, "so the pilot price is"), them(12, 14, "eleven thousand pounds for the first year"),
                     me(11, 15, sentence)]
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: lines), [2])
    }

    func testAThemLineIsNeverHiddenAndUnknownIsLeftAlone() {
        let lines = [me(10, 14, sentence), them(10.5, 14, sentence),
                     LiveTranscriptLine(start: 10, end: 14, text: sentence, side: .unknown)]
        let echoes = LiveEchoFilter.echoIndices(in: lines)
        for i in echoes { XCTAssertEqual(lines[i].side, .me) }
        XCTAssertFalse(echoes.contains(1))
        XCTAssertFalse(echoes.contains(2))
    }

    func testCatalanWithAccents() {
        let them1 = them(20, 24, "Què en penseu de la proposta d'ahir? Això és més car del previst")
        // The microphone version: no accents, other case, different punctuation.
        let echo = me(21, 25, "que en penseu de la proposta d ahir aixo es mes car del previst")
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: [them1, echo]), [1])
        // The owner answers in Catalan with different words: kept.
        let answer = me(22, 25, "Doncs jo la veig força bé, però cal revisar el preu")
        XCTAssertTrue(LiveEchoFilter.echoIndices(in: [them1, answer]).isEmpty)
        // Words that differ ONLY by their accent are the same word here.
        XCTAssertEqual(LiveEchoFilter.echoIndices(in: [them(5, 8, "ja és la hora de tancar"), me(6, 9, "ja es la hora de tancar")]), [1])
    }

    func testSimilarityIsLcsOverTheShorterLine() {
        XCTAssertEqual(LiveEchoFilter.similarity(["a", "b", "c", "d"], ["a", "x", "b", "d", "y"]), 3.0 / 4.0, accuracy: 1e-9)
        XCTAssertEqual(LiveEchoFilter.similarity([], ["a"]), 0)
        XCTAssertEqual(LiveEchoFilter.words("Això, ÉS l'Anna!"), ["aixo", "es", "l", "anna"])
    }

    func testFilteredKeepsOrderAndEverythingElse() {
        let lines = [them(1, 2, "hello there everybody"), me(3, 4, "thanks for joining all"),
                     them(5, 8, sentence), me(6, 9, sentence), them(12, 13, "next question please")]
        XCTAssertEqual(texts(LiveEchoFilter.filtered(lines)),
                       ["hello there everybody", "thanks for joining all", sentence, "next question please"])
    }

    // MARK: Properties (seeded)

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

    private func randomLines(_ rng: inout SplitMix) -> [LiveTranscriptLine] {
        let vocab = ["the", "price", "pilot", "eleven", "thousand", "què", "això", "més", "ok", "yes", "we", "can", "send", "it", "by", "Friday"]
        var out: [LiveTranscriptLine] = []
        var phrases: [String] = []
        for _ in 0..<Int.random(in: 0...40, using: &rng) {
            let start = Double.random(in: 0...120, using: &rng)
            let end = start + Double.random(in: 0...6, using: &rng)
            let side: LiveSide = [.me, .me, .them, .them, .unknown].randomElement(using: &rng)!
            var text: String
            if let reuse = phrases.randomElement(using: &rng), Bool.random(using: &rng) {
                // Often an exact or partly changed copy of an earlier phrase: plenty of echoes.
                var w = reuse.split(separator: " ").map(String.init)
                if Bool.random(using: &rng), !w.isEmpty { w[Int.random(in: 0..<w.count, using: &rng)] = "zzz" }
                text = w.joined(separator: " ")
            } else {
                text = (0..<Int.random(in: 1...9, using: &rng)).map { _ in vocab.randomElement(using: &rng)! }.joined(separator: " ")
            }
            phrases.append(text)
            out.append(LiveTranscriptLine(start: start, end: end, text: text, side: side))
        }
        return out.sorted { $0.start < $1.start }
    }

    func testPropertyThemIsNeverHiddenAndHidingIsIdempotent() {
        var rng = SplitMix(state: 0xD157_A7E0)
        var hid = 0
        for _ in 0..<400 {
            let lines = randomLines(&rng)
            let echoes = LiveEchoFilter.echoIndices(in: lines)
            hid += echoes.count
            for i in echoes { XCTAssertEqual(lines[i].side, .me, "only a me line can be hidden") }
            let once = LiveEchoFilter.filtered(lines)
            XCTAssertEqual(once.count, lines.count - echoes.count)
            XCTAssertEqual(LiveEchoFilter.filtered(once), once, "hiding twice changes nothing")
            XCTAssertEqual(once.filter { $0.side == .them }.count, lines.filter { $0.side == .them }.count)
            // A me line's fate does not depend on the other me lines.
            for (i, l) in lines.enumerated() where l.side == .me {
                let alone = lines.filter { $0.side != .me } + [l]
                XCTAssertEqual(LiveEchoFilter.echoIndices(in: alone.sorted { $0.start < $1.start })
                                .map { alone.sorted { $0.start < $1.start }[$0] }.contains(l),
                               echoes.contains(i))
            }
        }
        XCTAssertGreaterThan(hid, 20, "the generator must produce echoes, or the property proves nothing")
    }

    // MARK: The feed

    private func line(_ s: Double, _ e: Double, _ t: String, _ side: LiveAudioSide, final: Bool) -> LiveTextLine {
        LiveTextLine(start: s, end: e, text: t, side: side, isFinal: final)
    }

    func testTheFeedHidesTheEchoFromLogTailAndNewlyFinal() {
        var feed = LiveAssistFeed()
        let r1 = feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, sentence, .system, final: true)]))
        XCTAssertEqual(texts(r1), [sentence])
        let r2 = feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(11, 15, sentence, .microphone, final: true)]))
        XCTAssertTrue(r2.isEmpty, "an echo never reaches the cue-card matcher")
        XCTAssertEqual(feed.log.lines.map(\.side), [.them])
        XCTAssertEqual(feed.tail(10).map(\.side), [.them])
        XCTAssertEqual(feed.log.plainText(from: 0, to: 100), sentence)
        XCTAssertEqual(feed.rawLog.lines.count, 2)
    }

    func testAnEchoIsJudgedAgainWhenItsLineIsRevised() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, sentence, .system, final: true)]))
        // The tentative microphone text first looks like the echo ...
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(11, 15, sentence, .microphone, final: false)]))
        XCTAssertEqual(feed.log.lines.map(\.side), [.them])
        // ... then it is revised: the owner said something more, so it comes back.
        let more = sentence + " which is far too much for us"
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(11, 17, more, .microphone, final: false)]))
        XCTAssertEqual(feed.log.lines.map(\.side), [.them, .me])
        XCTAssertEqual(feed.log.lines.last?.text, more)
        XCTAssertTrue(feed.isTentative(feed.log.lines[1]))
        // And back: revised to the plain echo again, it disappears again.
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(11, 15, sentence, .microphone, final: true)]))
        XCTAssertEqual(feed.log.lines.map(\.side), [.them])
    }

    func testARevisedThemLineBringsAnOldMeLineBack() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, sentence, .system, final: false)]))
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(11, 15, sentence, .microphone, final: true)]))
        XCTAssertEqual(feed.log.lines.count, 1)
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, "good morning to all of you", .system, final: false)]))
        XCTAssertEqual(feed.log.lines.map(\.side), [.them, .me], "no echo of this text any more")
    }

    func testTheFeedKeepsRealTalkOnBothSides() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(10, 14, sentence, .system, final: true)]))
        let r = feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0,
                                          lines: [line(12, 15, "can you send the contract today please", .microphone, final: true)]))
        XCTAssertEqual(feed.log.lines.map(\.side), [.them, .me])
        XCTAssertEqual(r.count, 1)
    }
}
