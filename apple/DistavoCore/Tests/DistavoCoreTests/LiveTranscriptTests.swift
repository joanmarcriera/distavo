// LiveTranscriptTests - the append/revise store and the one time format of live assist.
import XCTest
@testable import DistavoCore

final class LiveTranscriptTests: XCTestCase {
    private func line(_ s: Double, _ e: Double, _ t: String, _ side: LiveSide = .them) -> LiveTranscriptLine {
        LiveTranscriptLine(start: s, end: e, text: t, side: side)
    }

    // MARK: time labels

    func testTimeLabelUnderAndOverAnHour() {
        XCTAssertEqual(LiveTime.label(0), "00:00")
        XCTAssertEqual(LiveTime.label(65.4), "01:05")
        XCTAssertEqual(LiveTime.label(65.6), "01:06")
        XCTAssertEqual(LiveTime.label(3599), "59:59")
        XCTAssertEqual(LiveTime.label(3600), "1:00:00")
        XCTAssertEqual(LiveTime.label(8 * 3600 + 5 * 60 + 7), "8:05:07")
    }

    func testTimeLabelNeverCrashesOnGarbage() {
        XCTAssertEqual(LiveTime.label(-5), "00:00")
        XCTAssertEqual(LiveTime.label(.nan), "00:00")
        XCTAssertEqual(LiveTime.label(.infinity), "00:00")
        XCTAssertEqual(LiveTime.label(-.infinity), "00:00")
        XCTAssertEqual(LiveTime.label(1e300), "99:59:59", "a huge finite time is clamped, not wrapped")
    }

    func testTimeParseAcceptsBothFormsAndRejectsTheRest() {
        XCTAssertEqual(LiveTime.parse("05:07"), 307)
        XCTAssertEqual(LiveTime.parse("5:07"), 307)
        XCTAssertEqual(LiveTime.parse("1:05:07"), 3907)
        XCTAssertNil(LiveTime.parse("05:70"))
        XCTAssertNil(LiveTime.parse("abc"))
        XCTAssertNil(LiveTime.parse(""))
        XCTAssertNil(LiveTime.parse("1:2:3:4"))
        XCTAssertNil(LiveTime.parse("-1:00"))
        XCTAssertNil(LiveTime.parse("99999999999999999999:00"))
    }

    // MARK: append

    func testAppendKeepsOrderAndCountsWords() {
        var log = LiveTranscriptLog()
        XCTAssertTrue(log.append(line(0, 2, "hello there")))
        XCTAssertTrue(log.append(line(2, 5, "how much is it", .me)))
        XCTAssertEqual(log.lines.count, 2)
        XCTAssertEqual(log.wordCount, 6)
        XCTAssertEqual(log.lines[1].side, .me)
        XCTAssertEqual(log.lastEnd, 5)
    }

    func testOutOfOrderAppendIsInsertedByStartTime() {
        var log = LiveTranscriptLog()
        _ = log.append(line(10, 12, "second"))
        _ = log.append(line(0, 2, "first"))
        _ = log.append(line(10, 11, "second b"))
        XCTAssertEqual(log.lines.map(\.text), ["first", "second", "second b"], "stable for equal starts")
    }

    func testAppendSanitisesTimesAndText() {
        var log = LiveTranscriptLog()
        XCTAssertFalse(log.append(line(.nan, 2, "x")), "non-finite start is dropped")
        XCTAssertFalse(log.append(line(.infinity, 2, "x")))
        XCTAssertFalse(log.append(line(0, 2, "   \n\t ")), "blank text is dropped")
        XCTAssertFalse(log.append(line(0, 2, "")))
        XCTAssertTrue(log.append(line(3, .nan, "a")), "bad end becomes the start")
        XCTAssertEqual(log.lines[0].end, 3)
        XCTAssertTrue(log.append(line(4, 1, "b")), "backward end becomes the start")
        XCTAssertEqual(log.lines[1].end, 4)
        XCTAssertTrue(log.append(line(-7, -2, "c")), "negative times clamp to zero")
        XCTAssertEqual(log.lines[0].start, 0)
        XCTAssertEqual(log.lines[0].end, 0)
        XCTAssertTrue(log.append(line(5, 6, "  padded text \n")))
        XCTAssertEqual(log.lines.last?.text, "padded text")
        XCTAssertEqual(log.lines.count, 4)
    }

    func testAppendCapsOneLine() {
        var log = LiveTranscriptLog()
        let huge = String(repeating: "word ", count: 5000)
        XCTAssertTrue(log.append(line(0, 1, huge)))
        XCTAssertLessThanOrEqual(log.lines[0].text.count, LiveTranscriptLog.maxLineCharacters)
        XCTAssertGreaterThan(log.wordCount, 0)
    }

    func testLineCountCapRejectsAndCountsInsteadOfGrowing() {
        var log = LiveTranscriptLog(maxLines: 3)
        for i in 0..<5 { _ = log.append(line(Double(i), Double(i) + 1, "w\(i)")) }
        XCTAssertEqual(log.lines.map(\.text), ["w0", "w1", "w2"])
        XCTAssertEqual(log.rejectedCount, 2)
    }

    func testAnEightHourDayStaysSmall() {
        var log = LiveTranscriptLog()
        // One line every 4 seconds for 8 hours (7200 lines), ~100 characters each.
        let text = String(repeating: "the quick brown fox ", count: 5)
        for i in 0..<7200 { _ = log.append(line(Double(i) * 4, Double(i) * 4 + 3.5, text)) }
        XCTAssertEqual(log.lines.count, 7200)
        XCTAssertEqual(log.wordCount, 7200 * 20)
        XCTAssertEqual(log.rejectedCount, 0)
        XCTAssertEqual(LiveTranscriptLog.maxLines, 50_000)
    }

    // MARK: settle and revise

    func testReviseReplacesLinesFromATimeOn() {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 2, "one"))
        _ = log.append(line(2, 4, "two bad"))
        _ = log.append(line(4, 6, "three bad"))
        XCTAssertTrue(log.revise(from: 2, with: [line(2, 4, "two good"), line(4, 7, "three good words")]))
        XCTAssertEqual(log.lines.map(\.text), ["one", "two good", "three good words"])
        XCTAssertEqual(log.wordCount, 1 + 2 + 3)
    }

    func testReviseWithNothingTruncates() {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 2, "one"))
        _ = log.append(line(2, 4, "two"))
        XCTAssertTrue(log.revise(from: 1, with: []))
        XCTAssertEqual(log.lines.map(\.text), ["one"], "a line starting before the time stays")
        XCTAssertEqual(log.wordCount, 1)
    }

    func testSettledLinesNeverChange() {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 2, "one"))
        _ = log.append(line(2, 4, "two"))
        _ = log.append(line(4, 6, "three"))
        log.settle(upTo: 4)
        XCTAssertEqual(log.settledUntil, 4)
        // A revision starting inside the settled part is clamped to the mark, not rejected.
        XCTAssertTrue(log.revise(from: 0, with: [line(0, 2, "ONE"), line(2, 4, "TWO"), line(4, 6, "THREE")]))
        XCTAssertEqual(log.lines.map(\.text), ["one", "two", "THREE"], "only text at or after the mark is replaced")
    }

    func testAppendBeforeTheSettledMarkIsRefused() {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 2, "one"))
        log.settle(upTo: 5)
        XCTAssertFalse(log.append(line(3, 4, "late")))
        XCTAssertTrue(log.append(line(5, 6, "on the mark")))
        XCTAssertEqual(log.lines.map(\.text), ["one", "on the mark"])
    }

    func testSettleOnlyMovesForwardAndIgnoresGarbage() {
        var log = LiveTranscriptLog()
        log.settle(upTo: 10)
        log.settle(upTo: 4)
        log.settle(upTo: .nan)
        log.settle(upTo: .infinity)
        log.settle(upTo: -3)
        XCTAssertEqual(log.settledUntil, 10)
    }

    func testReviseIgnoresNonFiniteTimeAndSanitisesNewLines() {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 2, "one"))
        XCTAssertFalse(log.revise(from: .nan, with: [line(0, 1, "x")]))
        XCTAssertEqual(log.lines.map(\.text), ["one"])
        XCTAssertTrue(log.revise(from: 1, with: [line(.nan, 3, "bad"), line(5, 4, ""), line(0.5, 2, "early revised")]))
        XCTAssertEqual(log.lines.map(\.text), ["one", "early revised"])
        XCTAssertGreaterThanOrEqual(log.lines[1].start, 1, "a revision cannot land before its own start time")
    }

    // MARK: queries

    private func sample() -> LiveTranscriptLog {
        var log = LiveTranscriptLog()
        _ = log.append(line(0, 10, "welcome everyone", .me))
        _ = log.append(line(10, 70, "what is the price for fifty seats", .them))
        _ = log.append(line(70, 130, "let me check", .me))
        _ = log.append(line(130, 200, "no rush", .unknown))
        return log
    }

    func testRenderingFormat() {
        let log = sample()
        XCTAssertEqual(log.text(from: 0, to: 20),
                       "[00:00] me: welcome everyone\n[00:10] them: what is the price for fifty seats")
        XCTAssertEqual(LiveTranscriptLog.render(line(3725, 3730, "late", .unknown)), "[1:02:05] unknown: late")
    }

    func testTextFromToSelectsOverlappingLines() {
        let log = sample()
        XCTAssertEqual(log.plainText(from: 75, to: 140), "let me check no rush")
        XCTAssertEqual(log.plainText(from: 200, to: 300), "", "a line ending exactly at the window start is out")
        XCTAssertEqual(log.plainText(from: 0, to: 0), "")
        XCTAssertEqual(log.plainText(from: 50, to: 10), "", "backward range is empty, not a crash")
        XCTAssertEqual(log.plainText(from: .nan, to: 10), "")
        XCTAssertEqual(log.plainText(from: 0, to: .infinity), "welcome everyone what is the price for fifty seats let me check no rush",
                       "an infinite end means everything after the start")
    }

    func testTextLastSecondsRelativeToNow() {
        let log = sample()
        XCTAssertEqual(log.plainText(lastSeconds: 100, now: 200), "let me check no rush")
        XCTAssertEqual(log.plainText(lastSeconds: 1000, now: 200).split(separator: " ").count, 14)
        XCTAssertEqual(log.plainText(lastSeconds: 0, now: 200), "")
        XCTAssertEqual(log.plainText(lastSeconds: -4, now: 200), "")
        XCTAssertEqual(log.plainText(lastSeconds: .nan, now: 200), "")
        // A non-finite `now` means "now is the end of the log".
        XCTAssertEqual(log.plainText(lastSeconds: 100, now: .nan), "let me check no rush")
        // A `now` that went backwards never reaches into the future.
        XCTAssertEqual(log.plainText(lastSeconds: 30, now: 20), "welcome everyone what is the price for fifty seats")
        XCTAssertTrue(log.text(lastSeconds: 100, now: 200).hasPrefix("[01:10] me:"))
    }

    func testWordCountOfARange() {
        let log = sample()
        XCTAssertEqual(log.wordCount, 2 + 7 + 3 + 2)
        XCTAssertEqual(log.wordCount(from: 70, to: 200), 5)
        XCTAssertEqual(LiveTranscriptLog().wordCount, 0)
    }

    func testUnicodeAndEmptyLog() {
        var log = LiveTranscriptLog()
        XCTAssertEqual(log.text(lastSeconds: 60, now: 10), "")
        XCTAssertNil(log.lastEnd)
        _ = log.append(line(0, 2, "Quant costa el servei? 👩‍💻 李雷说 hola"))
        XCTAssertEqual(log.wordCount, 7)
        XCTAssertTrue(log.text(from: 0, to: 5).contains("👩‍💻"))
    }

    func testWordCountStaysConsistentThroughRandomOperations() {
        var log = LiveTranscriptLog()
        var state: UInt64 = 42
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(state >> 33)
        }
        for _ in 0..<500 {
            let t = Double(next() % 400)
            switch next() % 4 {
            case 0, 1: _ = log.append(line(t, t + 2, String(repeating: "w ", count: 1 + next() % 5)))
            case 2: _ = log.revise(from: t, with: [line(t, t + 3, "a b c")])
            default: log.settle(upTo: t / 4)
            }
            let recount = log.lines.reduce(0) { $0 + $1.text.split(whereSeparator: { $0.isWhitespace }).count }
            XCTAssertEqual(log.wordCount, recount)
            XCTAssertEqual(log.lines.map(\.start), log.lines.map(\.start).sorted())
            XCTAssertTrue(log.lines.allSatisfy { $0.start >= 0 && $0.end >= $0.start && $0.start.isFinite && $0.end.isFinite })
        }
    }
}
