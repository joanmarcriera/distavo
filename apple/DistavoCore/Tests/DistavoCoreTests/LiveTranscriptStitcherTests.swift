import XCTest
@testable import DistavoCore

/// Live transcript stitching (`LiveTranscriptStitcher`) and window planning (`LiveWindowPlanner`).
/// Pure: windows of made-up words with times stand in for an engine's decodes.
final class LiveTranscriptStitcherTests: XCTestCase {

    private func w(_ text: String, _ start: Double, _ end: Double) -> LiveWord {
        LiveWord(text: text, start: start, end: end)
    }

    private func decode(_ start: Double, _ end: Double, _ words: [LiveWord], last: Bool = false) -> LiveWindowDecode {
        LiveWindowDecode(windowStart: start, windowEnd: end, words: words, commitAll: last)
    }

    private func texts(_ lines: [LiveTextLine]) -> [String] { lines.map(\.text) }

    // MARK: overlapping word times (review finding C)

    func testOverlappingWordsAreCommittedOnceAndInOrder() {
        var s = LiveTranscriptStitcher(side: .system, settings: .init(commitMargin: 3))
        let words = [w("alpha", 5, 8), w("beta", 5.5, 6)]
        let first = s.ingest(decode(0, 10, words))              // cut at 7: alpha is tentative, so is beta behind it
        XCTAssertEqual(s.newlyCommitted.map(\.text), [], "nothing after a tentative word is committed")
        XCTAssertEqual(texts(first.lines), ["alpha beta"])
        let last = s.ingest(decode(0, 10, words, last: true))
        XCTAssertEqual(texts(last.lines), ["alpha beta"], "no word twice")
        XCTAssertEqual(last.lines.last?.end ?? 0, 8, accuracy: 1e-9, "a line ends at its latest word end")
        XCTAssertEqual(s.newlyCommitted.map(\.text), ["alpha", "beta"])
    }

    func testNonMonotonicWordTimesNeverDuplicateACommittedWord() {
        var s = LiveTranscriptStitcher(side: .mixed, settings: .init(commitMargin: 3))
        var committed: [String] = []
        for i in 0..<5 {
            let words = [w("a", 5, 8), w("b", 5.5, 6), w("c", 5.6, 5.9)]
            _ = s.ingest(decode(0, 10, words, last: i == 4))
            committed += s.newlyCommitted.map(\.text)
        }
        XCTAssertEqual(committed.sorted(), ["a", "b", "c"])
    }

    // MARK: committed vs tentative

    func testWordsNearTheWindowEndStayTentative() {
        var s = LiveTranscriptStitcher(side: .microphone)
        let u = s.ingest(decode(0, 10, [w("one", 1, 1.5), w("two", 2, 2.5), w("three", 9, 9.5)]))
        // "one two" is committed and "three" starts after a pause, so nothing can join that line any more.
        XCTAssertEqual(u.lines.map(\.isFinal), [true, false])
        XCTAssertEqual(texts(u.lines), ["one two", "three"])
        XCTAssertEqual(s.committedUntil, 10 - s.settings.commitMargin, accuracy: 1e-9)
        XCTAssertEqual(u.side, .microphone)
    }

    func testTentativeWordsAreRevisedByTheNextWindow() {
        var s = LiveTranscriptStitcher(side: .system)
        let first = s.ingest(decode(0, 10, [w("one", 1, 1.5), w("tree", 9, 9.5)]))
        XCTAssertEqual(texts(first.lines), ["one", "tree"])
        XCTAssertEqual(first.lines.map(\.isFinal), [true, false], "a pause follows \"one\": final at once")
        let u = s.ingest(decode(2, 12, [w("one", 1.02, 1.5), w("three", 9, 9.5), w("four", 9.6, 10)]))
        // "one" is final and was sent: never repeated; the tentative "tree" became "three".
        XCTAssertEqual(texts(u.lines), ["three four"])
        XCTAssertEqual(u.lines.map(\.isFinal), [false])
        XCTAssertEqual(u.replaceFrom, 9, accuracy: 1e-9)
    }

    func testAWordStraddlingTheCutIsNotLost() {
        var s = LiveTranscriptStitcher(side: .mixed)
        // cut = 8.5: "long" starts before it and ends after it.
        _ = s.ingest(decode(0, 10, [w("a", 7.6, 7.9), w("long", 8.2, 8.9)]))
        XCTAssertEqual(s.committedUntil, 8.2, accuracy: 1e-9)
        let u = s.ingest(decode(4, 14, [w("long", 8.25, 8.9), w("b", 9.2, 9.4)]))
        XCTAssertEqual(texts(u.lines), ["a long b"])
    }

    func testTheSameWordAtAJoinIsKeptOnce() {
        var s = LiveTranscriptStitcher(side: .mixed)
        _ = s.ingest(decode(0, 10, [w("hello", 8.0, 8.4)]))
        // The next window places the same word a little later, past the cut.
        let u = s.ingest(decode(5, 15, [w("Hello,", 8.45, 8.7), w("world", 9.0, 9.4)]))
        XCTAssertEqual(texts(u.lines), ["hello world"])
    }

    func testTheLastWindowCommitsEverything() {
        var s = LiveTranscriptStitcher(side: .mixed)
        _ = s.ingest(decode(0, 10, [w("a", 8.0, 8.3)]))
        let u = s.ingest(decode(2, 11, [w("b", 8.9, 9.2)], last: true))
        XCTAssertEqual(u.lines.map(\.isFinal), [true])
        XCTAssertEqual(texts(u.lines), ["a b"])
    }

    // MARK: a line is final as soon as nothing can join it

    func testASentenceEndIsFinalWithoutWaitingForTheNextTurn() {
        var s = LiveTranscriptStitcher(side: .system, settings: .init(commitMargin: 3))
        // The other side asks and then listens: no later word of this side ever arrives.
        let u = s.ingest(decode(0, 10, [w("what", 5, 5.2), w("is", 5.3, 5.4), w("the", 5.5, 5.6), w("price?", 5.7, 6.2)]))
        XCTAssertEqual(texts(u.lines), ["what is the price?"])
        XCTAssertEqual(u.lines.map(\.isFinal), [true])
        // Silent windows after it send nothing again.
        XCTAssertTrue(s.ingest(decode(0, 13, [])).lines.isEmpty)
        XCTAssertEqual(s.retainedWordCount, 0)
    }

    func testSilenceAfterALineMakesItFinal() {
        var s = LiveTranscriptStitcher(side: .system, settings: .init(commitMargin: 3))
        let first = s.ingest(decode(0, 8, [w("okay", 4, 4.4), w("so", 4.5, 4.8)]))     // committed up to 5
        XCTAssertEqual(first.lines.map(\.isFinal), [false], "0.2 s of silence: a word may still join")
        let second = s.ingest(decode(0, 11, [w("okay", 4, 4.4), w("so", 4.5, 4.8)]))   // committed up to 8
        XCTAssertEqual(texts(second.lines), ["okay so"])
        XCTAssertEqual(second.lines.map(\.isFinal), [true])
        XCTAssertEqual(second.replaceFrom, 4, accuracy: 1e-9)
    }

    func testALineStaysOpenWhileATentativeWordContinuesIt() {
        var s = LiveTranscriptStitcher(side: .system, settings: .init(commitMargin: 3))
        let u = s.ingest(decode(0, 10, [w("we", 6, 6.3), w("need", 6.4, 6.8), w("more", 7.2, 7.6), w("time", 7.7, 8.1)]))
        XCTAssertEqual(texts(u.lines), ["we need more time"])
        XCTAssertEqual(u.lines.map(\.isFinal), [false])
        var committed: [String] = s.newlyCommitted.map(\.text)
        let last = s.ingest(decode(0, 14, [w("we", 6, 6.3), w("need", 6.4, 6.8), w("more", 7.2, 7.6), w("time", 7.7, 8.1)]))
        committed += s.newlyCommitted.map(\.text)
        XCTAssertEqual(committed, ["we", "need", "more", "time"], "each word once")
        XCTAssertEqual(last.lines.map(\.isFinal), [true])
    }

    func testATentativeWordAfterAGapDoesNotCloseTheLine() {
        var s = LiveTranscriptStitcher(side: .system, settings: .init(commitMargin: 3))
        let first = s.ingest(decode(0, 10, [w("send", 5.9, 6.3), w("the", 6.4, 6.6), w("invoice", 6.6, 6.9), w("tomorrow", 8.2, 8.7)]))
        XCTAssertEqual(first.lines.map(\.isFinal), [false, false], "the next window may still hear words in the gap")
        let second = s.ingest(decode(3, 13, [w("invoice", 6.6, 6.9), w("to", 7.1, 7.3), w("him", 7.4, 7.7), w("tomorrow", 8.2, 8.7)]))
        XCTAssertEqual(texts(second.lines), ["send the invoice to him tomorrow"])
    }

    func testAStraddlingWordPlacedEarlierByTheNextWindowIsKept() {
        var s = LiveTranscriptStitcher(side: .mixed)
        _ = s.ingest(decode(0, 10, [w("a", 7.6, 7.9), w("long", 8.42, 8.55)]))      // cut 8.5: "long" straddles
        XCTAssertEqual(s.committedUntil, 8.42, accuracy: 1e-9)
        var committed = s.newlyCommitted.map(\.text)
        _ = s.ingest(decode(4, 14, [w("long", 8.37, 8.46), w("b", 9.2, 9.4)]))      // midpoint 8.415 < 8.42
        committed += s.newlyCommitted.map(\.text)
        XCTAssertEqual(committed, ["a", "long", "b"])
    }

    // MARK: lines and the replace-from contract

    func testAPauseClosesALineAndAClosedLineIsSentOnce() {
        var s = LiveTranscriptStitcher(side: .microphone)
        let first = s.ingest(decode(0, 4, [w("a", 1, 1.2), w("b", 1.3, 1.5)]))
        XCTAssertEqual(first.lines.map(\.isFinal), [false])
        // A gap longer than `lineGap` before "c": the "a b" line is closed.
        let second = s.ingest(decode(0, 8, [w("c", 5.8, 6.2)]))
        XCTAssertEqual(texts(second.lines), ["a b", "c"])
        XCTAssertEqual(second.lines.map(\.isFinal), [true, false])
        XCTAssertEqual(second.replaceFrom, 1, accuracy: 1e-9)
        let third = s.ingest(decode(2, 10, [w("d", 6.6, 6.9)]))
        // "a b" is final and was sent: the update starts at the open line.
        XCTAssertEqual(texts(third.lines), ["c d"])
        XCTAssertEqual(third.replaceFrom, 5.8, accuracy: 1e-9)
        XCTAssertEqual(third.lines.first?.start ?? -1, 5.8, accuracy: 1e-9)
        XCTAssertEqual(third.lines.first?.end ?? -1, 6.9, accuracy: 1e-9)
    }

    func testALongRunIsCutIntoLinesOfBoundedLength() {
        var s = LiveTranscriptStitcher(side: .mixed, settings: .init(maxLineWords: 3))
        let words = (0..<7).map { w("w\($0)", Double($0) * 0.3, Double($0) * 0.3 + 0.2) }
        let u = s.ingest(decode(0, 10, words, last: true))
        XCTAssertEqual(texts(u.lines), ["w0 w1 w2", "w3 w4 w5", "w6"])
    }

    func testASentenceEndClosesALine() {
        var s = LiveTranscriptStitcher(side: .mixed)
        let u = s.ingest(decode(0, 10, [w("Yes.", 1, 1.2), w("Then", 1.3, 1.5), w("go", 1.6, 1.8)], last: true))
        XCTAssertEqual(texts(u.lines), ["Yes.", "Then go"])
    }

    func testTheStitcherSaysWhichWordsTheLastWindowCommitted() {
        var s = LiveTranscriptStitcher(side: .mixed)
        _ = s.ingest(decode(0, 10, [w("one", 1, 1.5), w("two", 9, 9.5)]))
        XCTAssertEqual(s.newlyCommitted.map(\.text), ["one"])
        _ = s.ingest(decode(2, 12, [w("one", 1, 1.5), w("two", 9, 9.5)]))
        XCTAssertEqual(s.newlyCommitted.map(\.text), ["two"])
        _ = s.ingest(decode(4, 14, []))
        XCTAssertTrue(s.newlyCommitted.isEmpty)
    }

    func testAnEmptyWindowStillAdvancesAndSendsNothingNew() {
        var s = LiveTranscriptStitcher(side: .mixed)
        let u = s.ingest(decode(0, 10, []))
        XCTAssertTrue(u.lines.isEmpty)
        XCTAssertEqual(s.committedUntil, 10 - s.settings.commitMargin, accuracy: 1e-9)
    }

    func testMemoryStaysBoundedOverAnHourOfWindows() {
        var s = LiveTranscriptStitcher(side: .mixed)
        var t = 0.0
        while t < 3600 {
            // one word every 0.5 s, a 2 s pause every 10 s, windows of 10 s every 2 s
            let words = stride(from: max(0, t - 8), to: t + 2, by: 0.5)
                .filter { $0.truncatingRemainder(dividingBy: 10) < 8 }
                .map { w("x", $0, $0 + 0.3) }
            _ = s.ingest(decode(max(0, t - 8), t + 2, words))
            t += 2
        }
        XCTAssertLessThan(s.retainedWordCount, 60)
    }

    // MARK: a word stretched over the silence after it (8 h soak, 2026-12-05)

    func testAWordStretchedOverTheSilenceAfterItIsCommittedWhenItsOwnTimeHasPassed() {
        // The decoder glued the "." it emitted at the end of the audio to "year": start 5, end 11.5 (window end).
        var s = LiveTranscriptStitcher(side: .microphone, settings: .init(commitMargin: 3))
        _ = s.ingest(decode(0, 12, [w("year.", 5, 11.5)]))
        XCTAssertEqual(s.newlyCommitted.map(\.text), ["year."],
                       "a word is decided by the time it started, not by the silence the decoder stretched it over")
        XCTAssertEqual(s.committedUntil, 9, accuracy: 1e-9, "the cut, so the next window does not decode it again")
        XCTAssertLessThanOrEqual(s.settings.maxWordSeconds, 4)
    }

    func testNoWordIsKeptLongerThanTheLongestWordOnALine() {
        var s = LiveTranscriptStitcher(side: .mixed, settings: .init(commitMargin: 3))
        let u = s.ingest(decode(0, 20, [w("end.", 2, 15)], last: true))
        XCTAssertEqual(u.lines.first?.end ?? 0, 2 + s.settings.maxWordSeconds, accuracy: 1e-9)
    }

    /// The engine's own settings and a decoder that behaves as Parakeet did on the synthetic call: the last word of
    /// a sentence takes its end from the next thing heard, the next word or the end of the audio, so after a pause
    /// its end is the window end. Windows are planned and stitched exactly as the engine does.
    func testASentenceEndBeforeALongPauseIsNeverSkippedOrLost() {
        let truth = [w("hello", 1.0, 1.4), w("there.", 1.5, 1.9),
                     w("again", 14.0, 14.4), w("friend.", 14.5, 15.0),
                     w("last.", 35.0, 35.5), w("one.", 35.6, 36.0),
                     w("tail.", 60.0, 60.5)]
        func decodeWindow(_ from: Double, _ to: Double) -> [LiveWord] {
            let heard = truth.filter { $0.start >= from && $0.end <= to }
            return heard.enumerated().map { i, word in
                guard word.text.hasSuffix(".") else { return word }
                let next = i + 1 < heard.count ? heard[i + 1].start : to - 0.36
                return w(word.text, word.start, max(word.end, next))
            }
        }
        var planner = LiveWindowPlanner(settings: .init(hop: 3, minHop: 3, maxHop: 24, maxWindow: 14, leftContext: 6))
        var stitcher = LiveTranscriptStitcher(side: .microphone, settings: .init(commitMargin: 3))
        var committed: [String] = []
        var skipped = 0.0
        var t = 0.0
        while t < 90 {
            t += 0.1
            guard let window = planner.nextWindow(available: t, committedUntil: stitcher.committedUntil) else { continue }
            skipped += window.skippedSeconds
            _ = stitcher.ingest(decode(window.start, window.end, decodeWindow(window.start, window.end)))
            committed += stitcher.newlyCommitted.map(\.text)
        }
        XCTAssertEqual(skipped, 0, accuracy: 1e-9, "decoding was never behind, so nothing may be skipped")
        XCTAssertEqual(committed, truth.map(\.text), "every word committed exactly once, none lost")
    }

    // MARK: window planning

    func testThePlannerWaitsForAHopOfNewAudio() {
        var p = LiveWindowPlanner(settings: .init(hop: 2, minHop: 1, maxHop: 8, maxWindow: 14, leftContext: 4))
        XCTAssertNil(p.nextWindow(available: 1.5, committedUntil: 0))
        let first = p.nextWindow(available: 2.1, committedUntil: 0)
        XCTAssertEqual(first?.start ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(first?.end ?? -1, 2.1, accuracy: 1e-9)
        XCTAssertNil(p.nextWindow(available: 3.0, committedUntil: 0.6))
        let second = p.nextWindow(available: 4.2, committedUntil: 0.6)
        XCTAssertEqual(second?.start ?? -1, 0, accuracy: 1e-9)   // left context reaches back to 0
        XCTAssertEqual(second?.end ?? -1, 4.2, accuracy: 1e-9)
    }

    func testTheWindowStartsLeftContextBeforeTheCommittedTimeAndNeverExceedsTheMaximum() {
        var p = LiveWindowPlanner(settings: .init(hop: 2, minHop: 1, maxHop: 8, maxWindow: 14, leftContext: 4))
        let a = p.nextWindow(available: 30, committedUntil: 26)
        XCTAssertEqual(a?.start ?? -1, 22, accuracy: 1e-9)
        XCTAssertEqual(a?.skippedSeconds ?? -1, 0, accuracy: 1e-9)
        // Fell behind: the committed time is 20 s back. The window keeps the newest 14 s and says what it skipped.
        let b = p.nextWindow(available: 50, committedUntil: 30)
        XCTAssertEqual(b?.start ?? -1, 36, accuracy: 1e-9)
        XCTAssertEqual(b?.end ?? -1, 50, accuracy: 1e-9)
        XCTAssertEqual(b?.skippedSeconds ?? -1, 6, accuracy: 1e-9)
    }

    func testASlowDecodeWidensTheHopAndAFastOneNarrowsItBack() {
        var p = LiveWindowPlanner(settings: .init(hop: 2, minHop: 2, maxHop: 8, maxWindow: 14, leftContext: 4))
        p.recordDecode(seconds: 1.5)      // 75 % of the hop: too slow
        XCTAssertEqual(p.hop, 4, accuracy: 1e-9)
        p.recordDecode(seconds: 5)
        XCTAssertEqual(p.hop, 8, accuracy: 1e-9)
        p.recordDecode(seconds: 30)
        XCTAssertEqual(p.hop, 8, accuracy: 1e-9)  // capped
        p.recordDecode(seconds: 0.5)
        XCTAssertEqual(p.hop, 4, accuracy: 1e-9)
        p.recordDecode(seconds: 0.1)
        p.recordDecode(seconds: 0.1)
        XCTAssertEqual(p.hop, 2, accuracy: 1e-9)  // floor
    }
}
