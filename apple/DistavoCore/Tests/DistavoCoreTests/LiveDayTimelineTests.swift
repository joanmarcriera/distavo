import XCTest
@testable import DistavoCore

/// One live text over a whole day (`LiveDayTimeline`): the clock its lines are on, the dividing lines between
/// meetings, and what Catch me up and Ask read. Every time and word here is invented.
final class LiveDayTimelineTests: XCTestCase {

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ day: Int, _ h: Int, _ m: Int, _ s: Int = 0) -> Date {
        utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m, second: s))!
    }

    private func timeline() -> LiveDayTimeline { LiveDayTimeline(startedAt: date(22, 9, 0), calendar: utc) }

    private func line(_ t: Double, _ text: String, _ side: LiveSide = .them) -> LiveTranscriptLine {
        LiveTranscriptLine(start: t, end: t + 2, text: text, side: side)
    }

    private func log(_ lines: [LiveTranscriptLine]) -> LiveTranscriptLog {
        var l = LiveTranscriptLog()
        lines.forEach { l.append($0) }
        return l
    }

    private func update(_ start: Double, _ text: String, final: Bool = true, replaceFrom: Double = 0) -> LiveTextUpdate {
        LiveTextUpdate(side: .system, replaceFrom: replaceFrom,
                       lines: [LiveTextLine(start: start, end: start + 2, text: text, side: .system, isFinal: final)])
    }

    // MARK: The clock

    func testSecondsAreTheClockOfTheDayItStartedAndKeepGrowingPastMidnight() {
        let t = timeline()
        XCTAssertEqual(t.seconds(for: date(22, 9, 0)), 9 * 3600)
        XCTAssertEqual(LiveTime.label(t.seconds(for: date(22, 14, 32, 5))), "14:32:05")
        XCTAssertEqual(t.seconds(for: date(23, 0, 10)), 24 * 3600 + 600)
    }

    func testAnAttachmentNeverStartsBeforeTheTextAlreadyThere() {
        let t = timeline()
        XCTAssertEqual(t.offset(at: date(22, 10, 0), after: LiveTranscriptLog()), 36_000)
        let ahead = log([line(36_100, "already there")])
        XCTAssertGreaterThan(t.offset(at: date(22, 10, 0), after: ahead), 36_102, "a clock set back")
    }

    // MARK: A new transcriber starts again at zero

    func testShiftedTimesKeepTheEarlierTextAndReportTheNewLines() {
        var feed = LiveAssistFeed()
        XCTAssertEqual(feed.apply(update(5, "first meeting").shifted(by: 36_000)).map(\.text), ["first meeting"])
        feed.detach()
        // The next transcriber: its own times start at 0 and its update says "replace everything from 0".
        let new = feed.apply(update(1, "second meeting").shifted(by: 40_000))
        XCTAssertEqual(new.map(\.text), ["second meeting"], "reported although its own start is earlier than 5")
        XCTAssertEqual(feed.log.lines.map(\.text), ["first meeting", "second meeting"])
        XCTAssertEqual(feed.log.lines.map(\.start), [36_005, 40_001])
    }

    func testDetachStopsTheDimmingOfTheLastLines() {
        var feed = LiveAssistFeed()
        feed.apply(update(5, "still being revised", final: false))
        XCTAssertTrue(feed.isTentative(feed.log.lines[0]))
        feed.detach()
        XCTAssertFalse(feed.isTentative(feed.log.lines[0]))
    }

    // MARK: Dividers

    private func kinds(_ rows: [LiveDayTimeline.Row]) -> [String] {
        rows.map { row in
            switch row {
            case .line(let l): return l.text
            case .divider(let d): return "| " + d.label
            }
        }
    }

    func testDividersSitBetweenTheMeetingsWithTheClockTime() {
        var t = timeline()
        let lines = [line(36_000, "one"), line(36_300, "two")]
        t.meetingChanged(at: 36_120, source: .mark)
        XCTAssertEqual(kinds(t.rows(lines)), ["one", "| 10:02 \u{00B7} New meeting", "two"])
    }

    func testNoTextNoRowsAndDividersWithNothingBetweenThemShowOnlyTheLast() {
        var t = timeline()
        t.meetingChanged(at: 33_000, source: .takeChange)
        XCTAssertTrue(t.rows([]).isEmpty)
        t.meetingChanged(at: 37_000, source: .mark)
        t.meetingChanged(at: 39_000, source: .takeChange)
        XCTAssertEqual(kinds(t.rows([line(36_000, "one"), line(40_000, "two")])),
                       ["one", "| 10:50 \u{00B7} New meeting", "two"])
    }

    func testTextThatArrivesLateStillSortsBeforeItsDivider() {
        var t = timeline()
        t.meetingChanged(at: 36_120, source: .mark)
        XCTAssertEqual(kinds(t.rows([line(36_118, "last words")])), ["last words", "| 10:02 \u{00B7} New meeting"])
    }

    func testABackDatedDividerIsPutInItsPlace() {
        var t = timeline()
        t.meetingChanged(at: 38_000, source: .mark)
        t.meetingChanged(at: 37_000, source: .mark)
        XCTAssertEqual(t.dividers.map(\.at), [37_000, 38_000])
    }

    func testRemovingTheLastMarkLeavesTakeChangesAlone() {
        var t = timeline()
        t.meetingChanged(at: 36_000, source: .takeChange)
        t.meetingChanged(at: 37_000, source: .mark)
        t.meetingChanged(at: 38_000, source: .takeChange)
        t.removeLastMark()
        XCTAssertEqual(t.dividers.map(\.at), [36_000, 38_000])
        t.removeLastMark()
        XCTAssertEqual(t.dividers.count, 2, "nothing left that came from a mark")
    }

    // MARK: Catch me up and Ask

    func testTheCurrentMeetingIsTheTextSinceTheLastDivider() {
        var t = timeline()
        let all = log([line(36_000, "old"), line(36_300, "new")])
        XCTAssertEqual(t.currentLog(all), all, "no divider yet: everything")
        t.meetingChanged(at: 36_120, source: .mark)
        XCTAssertEqual(t.currentLog(all).lines.map(\.text), ["new"])
        t.meetingChanged(at: 36_900, source: .takeChange)
        XCTAssertTrue(t.currentLog(all).lines.isEmpty)
    }
}
