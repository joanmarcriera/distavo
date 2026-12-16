// LiveTalkBalanceTests - `live_assist.talk_balance`: one quiet line with the owner's share of the talk and the
// length of the current monologue. Pure rules (`LiveTalkBalance`), fed the final, de-echoed lines.
import XCTest
@testable import DistavoCore

final class LiveTalkBalanceTests: XCTestCase {
    private func them(_ s: Double, _ e: Double, _ t: String = "that makes sense to me") -> LiveTranscriptLine {
        .init(start: s, end: e, text: t, side: .them)
    }
    private func me(_ s: Double, _ e: Double, _ t: String = "so what I would suggest is this") -> LiveTranscriptLine {
        .init(start: s, end: e, text: t, side: .me)
    }

    // MARK: Share

    func testNothingUnderSixtySecondsOfSpeechInTotal() {
        XCTAssertNil(LiveTalkBalance.reading(lines: [], now: 100))
        XCTAssertNil(LiveTalkBalance.reading(lines: [me(0, 30), them(30, 59.9)], now: 100))
        XCTAssertNotNil(LiveTalkBalance.reading(lines: [me(0, 30), them(30, 60)], now: 100), "exactly 60 s is enough")
        XCTAssertNil(LiveTalkBalance.reading(lines: [me(0, 120)].filter { _ in false }, now: 100))
    }

    func testTheShareIsOfSpeechTimeAndTheTwoAlwaysAddUpTo100() throws {
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 40), them(40, 60), them(70, 100)], now: 110))
        XCTAssertEqual(r.youPercent, 44)    // 40 of 90 s
        XCTAssertEqual(r.themPercent, 56)
        XCTAssertEqual(r.youPercent + r.themPercent, 100)
        for mine in stride(from: 1.0, through: 120, by: 7) {   // 1/3-type shares never leave 99 or 101
            let reading = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, mine), them(200, 320)], now: 330))
            XCTAssertEqual(reading.youPercent + reading.themPercent, 100)
            XCTAssertEqual(reading.wholeYouPercent + reading.wholeThemPercent, 100)
        }
    }

    func testOverlappingLinesOfOneSideAreMergedAndTheOtherSideIsNotMerged() throws {
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 40), me(20, 60), them(0, 60)], now: 70))
        XCTAssertEqual(r.youPercent, 50, "60 s of mine, not 100; they talked over each other and both count")
    }

    func testUnknownSideAndEmptyTextDoNotCount() throws {
        let unknown = LiveTranscriptLine(start: 0, end: 500, text: "mixed audio line here", side: .unknown)
        let empty = LiveTranscriptLine(start: 0, end: 500, text: "   ", side: .them)
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 60), them(60, 120), unknown, empty], now: 130))
        XCTAssertEqual(r.youPercent, 50)
    }

    func testTheLastTenMinutesAndTheWholeCallAreBothKept() throws {
        // Twenty minutes: I talked the first ten, they the last ten.
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 600), them(600, 1200)], now: 1200))
        XCTAssertEqual(r.basis, .lastTenMinutes)
        XCTAssertEqual(r.youPercent, 0)
        XCTAssertEqual(r.themPercent, 100)
        XCTAssertEqual(r.wholeYouPercent, 50)
        XCTAssertEqual(r.wholeThemPercent, 50)
        XCTAssertTrue(r.text.hasPrefix("You 0% · them 100% (last 10 min; whole call: you 50%)"), r.text)
    }

    func testAShortCallHasOneShareAndSaysNothingAboutAWindow() throws {
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 40), them(40, 100)], now: 100))
        XCTAssertEqual(r.basis, .wholeCall)
        XCTAssertEqual(r.text, "You 40% · them 60%")
    }

    func testAQuietWindowFallsBackToTheWholeCall() throws {
        // 20 minutes in, but only 20 s of speech in the last ten minutes: the share of the whole call is shown.
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(0, 100), them(100, 200), me(1190, 1200)], now: 1200))
        XCTAssertEqual(r.basis, .wholeCall)
        XCTAssertEqual(r.youPercent, r.wholeYouPercent)
        XCTAssertFalse(r.text.contains("last 10 min"))
    }

    // MARK: Monologue

    func testTheMonologueRunsFromMyFirstLineAfterTheirLastRealSentence() throws {
        let lines = [them(90, 100, "yes that is right"), me(101, 150), me(152, 200)]
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: lines, now: 205))
        XCTAssertEqual(r.monologueSeconds, 104, accuracy: 0.001)
        XCTAssertFalse(r.isOver, "104 s is under the default 150 s")
        XCTAssertTrue(r.text.hasSuffix("· you have been talking for 1:44"), r.text)
    }

    func testAShortInterjectionDoesNotEndTheMonologueButThreeWordsDo() throws {
        let interjection = [them(0, 60), me(61, 100), them(110, 111, "yeah sure"), me(112, 200)]
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: interjection, now: 203)).monologueSeconds, 142, accuracy: 0.001)
        let real = [them(0, 60), me(61, 100), them(110, 113, "I see your point"), me(114, 200)]
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: real, now: 203)).monologueSeconds, 89, accuracy: 0.001)
    }

    func testNoMonologueOnceIHaveStoppedOrWhenTheyAreTalking() throws {
        let stopped = [them(0, 60), me(61, 200)]
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: stopped, now: 230)).monologueSeconds, 0, "I stopped 30 s ago")
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: stopped, now: 214.9)).monologueSeconds, 153.9, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: stopped, now: 215.5)).monologueSeconds, 0, "15 s grace (the live text lags)")
        let theyTalk = [me(0, 100), them(101, 140)]
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: theyTalk, now: 142)).monologueSeconds, 0)
    }

    func testNobodyElseEverSpokeCountsFromMyFirstLine() throws {
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: [me(10, 70), me(72, 130)], now: 132))
        XCTAssertEqual(r.monologueSeconds, 122, accuracy: 0.001)
    }

    func testTheLimitHighlightsAndNothingElseChanges() throws {
        let lines = [them(0, 10), me(11, 100), me(101, 200)]
        let under = try XCTUnwrap(LiveTalkBalance.reading(lines: lines, now: 201, monologueLimit: 200))
        XCTAssertFalse(under.isOver)
        let over = try XCTUnwrap(LiveTalkBalance.reading(lines: lines, now: 201, monologueLimit: 150))
        XCTAssertTrue(over.isOver)
        XCTAssertEqual(over.text, under.text, "the text is the same: the highlight is colour only")
        XCTAssertEqual(try XCTUnwrap(LiveTalkBalance.reading(lines: lines, now: 201, monologueLimit: 190)).isOver, true)
    }

    func testTheMonologuePartAppearsFromThirtySeconds() throws {
        let short = try XCTUnwrap(LiveTalkBalance.reading(lines: [them(0, 60), me(61, 85)], now: 86))
        XCTAssertFalse(short.text.contains("talking"), short.text)
        let enough = try XCTUnwrap(LiveTalkBalance.reading(lines: [them(0, 60), me(61, 95)], now: 96))
        XCTAssertTrue(enough.text.contains("you have been talking for 0:35"), enough.text)
    }

    func testTheConfiguredLimitIsClamped() {
        XCTAssertEqual(LiveTalkBalance.clampedLimit(150), 150)
        XCTAssertEqual(LiveTalkBalance.clampedLimit(1), 30)
        XCTAssertEqual(LiveTalkBalance.clampedLimit(99_999), 900)
        XCTAssertEqual(LiveTalkBalance.clampedLimit(.nan), 150)
        XCTAssertEqual(LiveTalkBalance.clampedLimit(.infinity), 150)
        // A limit handed straight to `reading` is clamped the same way.
        let lines = [them(0, 10), me(11, 100)]
        XCTAssertEqual(LiveTalkBalance.reading(lines: lines, now: 101, monologueLimit: 1)?.isOver, true)
        XCTAssertEqual(LiveTalkBalance.reading(lines: lines, now: 101, monologueLimit: -4)?.isOver, true, "-4 clamps to 30; 90 s is over it")
    }

    // MARK: Echo (through the feed): hidden lines do not count

    func testAHiddenEchoLineIsNotMySpeech() throws {
        let sentence = "could you walk me through the pricing for the whole team please"
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0,
                                  lines: [LiveTextLine(start: 0, end: 70, text: sentence, side: .system, isFinal: true)]))
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0,
                                  lines: [LiveTextLine(start: 1, end: 71, text: sentence, side: .microphone, isFinal: true)]))
        let r = try XCTUnwrap(LiveTalkBalance.reading(lines: feed.finalLines, now: 72))
        XCTAssertEqual(r.youPercent, 0)
        XCTAssertEqual(r.monologueSeconds, 0)
        let raw = try XCTUnwrap(LiveTalkBalance.reading(lines: feed.rawLog.lines, now: 72))
        XCTAssertGreaterThan(raw.youPercent, 0, "the raw log would have counted the echo")
    }

    // MARK: Lag, and what is read

    func testMyTentativeLinesKeepTheMonologueAliveTimesOnly() throws {
        // The final text of my last 12 s has not arrived: only its tentative lines tell me I am still talking.
        let finals = [them(0, 60, "yes that is right"), me(61, 100)]
        let tentative = me(101, 130, "so what I would suggest is this")
        let none = try XCTUnwrap(LiveTalkBalance.reading(lines: finals, now: 135))
        XCTAssertEqual(none.monologueSeconds, 0, "final text alone ended at 100: 35 s ago")
        var tracker = LiveTalkBalance.Tracker()
        let with = try XCTUnwrap(tracker.reading(lines: finals + [tentative], isTentative: { $0 == tentative }, now: 135))
        XCTAssertEqual(with.monologueSeconds, 74, accuracy: 0.001)
        let later = try XCTUnwrap(tracker.reading(lines: finals + [tentative], isTentative: { $0 == tentative }, now: 140))
        XCTAssertEqual(later.monologueSeconds, 79, accuracy: 0.001, "the tentative line ended at 130: within 15 s")
        XCTAssertEqual(LiveTalkBalance.reading(lines: finals, now: 140)?.monologueSeconds, 0, "without it I seem to have stopped at 100")
        // A tentative line never counts for the shares.
        XCTAssertEqual(with.youPercent, LiveTalkBalance.reading(lines: finals, now: 135)?.youPercent)
    }

    func testATentativeLineOfTheOtherSideDoesNotEndMyMonologue() throws {
        var tracker = LiveTalkBalance.Tracker()
        let finals = [them(0, 60, "yes that is right"), me(61, 100)]
        let theirs = them(101, 105, "I would like to say something")
        let r = try XCTUnwrap(tracker.reading(lines: finals + [theirs], isTentative: { $0 == theirs }, now: 106))
        XCTAssertEqual(r.monologueSeconds, 45, accuracy: 0.001)
    }

    private func call(_ n: Int) -> [LiveTranscriptLine] {
        (0..<n).map { i in
            let side: LiveSide = i % 3 == 2 ? .them : .me
            return LiveTranscriptLine(start: Double(i) * 1.35, end: Double(i) * 1.35 + 1.2, text: "some words said by one side \(i)", side: side)
        }
    }

    func testTheTrackerAgreesWithAFreshReadingAtEveryStep() throws {
        let all = call(1_500)
        var tracker = LiveTalkBalance.Tracker()
        var checked = 0
        for step in stride(from: 40, through: all.count, by: 7) {
            let lines = Array(all.prefix(step))
            let now = lines.last!.end + 9           // text lags: the call clock is ahead of the last final line
            let tentative: (LiveTranscriptLine) -> Bool = { $0.start > now - 20 }
            let inc = tracker.reading(lines: lines, isTentative: tentative, now: now)
            var fresh = LiveTalkBalance.Tracker()
            let ref = fresh.reading(lines: lines, isTentative: tentative, now: now)
            XCTAssertEqual(inc?.wholeYouPercent, ref?.wholeYouPercent, "step \(step)")
            XCTAssertEqual(inc?.youPercent, ref?.youPercent, "step \(step)")
            XCTAssertEqual(inc?.monologueSeconds ?? 0, ref?.monologueSeconds ?? 0, accuracy: 1e-6, "step \(step)")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 100)
    }

    func testTheTrackerAgreesWithTheWholeCallArithmetic() throws {
        // Whole-call share by hand: 1 500 lines of 1.2 s, a third of them theirs, spaced 1.35 s: no overlaps.
        let lines = call(1_500)
        var t = LiveTalkBalance.Tracker()
        let r = try XCTUnwrap(t.reading(lines: lines, now: lines.last!.end + 1))
        let mine = Double(lines.filter { $0.side == .me }.count) * 1.2, theirs = Double(lines.filter { $0.side == .them }.count) * 1.2
        XCTAssertEqual(r.wholeYouPercent, Int((mine / (mine + theirs) * 100).rounded()))
    }

    func testTheWorkPerUpdateIsBoundedOnAThreeHourCall() throws {
        let all = call(8_000)                       // about 3 hours
        var tracker = LiveTalkBalance.Tracker()
        var worst = 0
        var reads = 0
        for step in stride(from: 60, through: all.count, by: 5) {
            let lines = Array(all.prefix(step))
            let now = lines.last!.end + 9
            let before = tracker.linesVisited
            XCTAssertNotNil(tracker.reading(lines: lines, isTentative: { $0.start > now - 20 }, now: now))
            if reads > 5 { worst = max(worst, tracker.linesVisited - before) }
            reads += 1
        }
        XCTAssertLessThan(worst, 200, "each update reads the last half minute or so, not the 8 000 lines (worst \(worst))")
        XCTAssertGreaterThan(reads, 1_000)
    }

    func testALineInsertedBeforeTheFoldedPartMakesTheTrackerStartOver() throws {
        var lines = call(400)
        var t = LiveTalkBalance.Tracker()
        let now = lines.last!.end + 9
        _ = t.reading(lines: lines, now: now)
        let before = t.linesVisited
        // A "me" line found to be an echo late is removed from the middle of the log: the folded prefix changed.
        lines.remove(at: 50)
        let r = try XCTUnwrap(t.reading(lines: lines, now: now))
        XCTAssertGreaterThan(t.linesVisited - before, 300, "folded again from the start")
        var fresh = LiveTalkBalance.Tracker()
        XCTAssertEqual(r, fresh.reading(lines: lines, now: now))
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

    func testRandomInputNeverCrashesAndTheSharesAlwaysAddUpTo100() {
        var rng = SplitMix(state: 0x7A1C_BA1A)
        let odd: [Double] = [.nan, .infinity, -.infinity, -9, 0, 1e-300, 7_000]
        let oddStart: [Double] = [.nan, .infinity, -.infinity, -9, 1e300, 0, 1e-300]
        var shown = 0
        for _ in 0..<600 {
            var lines: [LiveTranscriptLine] = []
            for _ in 0..<Int.random(in: 0...50, using: &rng) {
                let useOdd = Int.random(in: 0..<8, using: &rng) == 0
                let start = useOdd ? oddStart.randomElement(using: &rng)! : Double.random(in: 0...2_000, using: &rng)
                let end = useOdd ? odd.randomElement(using: &rng)! : start + Double.random(in: 0...40, using: &rng)
                let words = Int.random(in: 0...6, using: &rng)
                var text = (0..<words).map { _ in "word" }.joined(separator: " ")
                if Int.random(in: 0..<50, using: &rng) == 0 { text = String(repeating: "word ", count: 20_000) }
                let side: LiveSide = [.me, .them, .unknown].randomElement(using: &rng)!
                lines.append(LiveTranscriptLine(start: start, end: end, text: text, side: side))
            }
            let now = Bool.random(using: &rng) ? Double.random(in: 0...2_500, using: &rng) : odd.randomElement(using: &rng)!
            let limit = Bool.random(using: &rng) ? Double.random(in: 0...2_000, using: &rng) : odd.randomElement(using: &rng)!
            guard let r = LiveTalkBalance.reading(lines: lines, now: now, monologueLimit: limit) else { continue }
            shown += 1
            XCTAssertEqual(r.youPercent + r.themPercent, 100)
            XCTAssertEqual(r.wholeYouPercent + r.wholeThemPercent, 100)
            XCTAssertTrue((0...100).contains(r.youPercent) && (0...100).contains(r.wholeYouPercent))
            XCTAssertTrue(r.monologueSeconds.isFinite && r.monologueSeconds >= 0)
            XCTAssertFalse(r.text.isEmpty)
        }
        XCTAssertGreaterThan(shown, 40, "the generator must produce readings, or the property proves nothing")
    }
}
