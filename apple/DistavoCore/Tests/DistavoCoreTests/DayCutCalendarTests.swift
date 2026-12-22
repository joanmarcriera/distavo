import XCTest
@testable import DistavoCore

/// A day take cut into parts is matched with the calendar part by part. Events are invented.
final class DayCutCalendarTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    private func event(_ title: String, from: Double, to: Double) -> CalendarCandidate {
        CalendarCandidate(title: title, start: start.addingTimeInterval(from), end: start.addingTimeInterval(to),
                          calendarID: "c")
    }

    private func titles(_ plan: SplitPlan, _ events: [CalendarCandidate]) -> [String?] {
        CalendarMatcher.bestPerPart(recordingStart: start, ranges: plan.ranges, candidates: events).map { $0?.title }
    }

    func testThePlanKnowsEachPartsRange() {
        XCTAssertEqual(SplitPlan(cuts: [600, 1_500], duration: 3_000).ranges, [0...600, 600...1_500, 1_500...3_000])
    }

    func testEachPartGetsItsOwnEvent() {
        let plan = SplitPlan(cuts: [1_800], duration: 3_600)
        let matches = CalendarMatcher.bestPerPart(
            recordingStart: start, ranges: plan.ranges,
            candidates: [event("Stand-up", from: 0, to: 1_800), event("Planning", from: 1_800, to: 3_600)])
        XCTAssertEqual(matches.map { $0?.title }, ["Stand-up", "Planning"])
        XCTAssertEqual(matches[1]?.recordingStart, start.addingTimeInterval(1_800))
    }

    func testAPartWithoutAnEventGetsNone() {
        let plan = SplitPlan(cuts: [1_800], duration: 3_600)
        XCTAssertEqual(titles(plan, [event("Planning", from: 1_800, to: 3_600)]), [nil, "Planning"])
    }

    func testAPartIsNeverGivenAnEventThatMostlyOverlapsAnother() {
        // Alone for 25 minutes, then the call: the hour-long event started while the owner was still alone.
        let plan = SplitPlan(cuts: [1_500], duration: 3_300)
        let call = event("Review", from: 0, to: 3_600)
        XCTAssertEqual(CalendarMatcher.best(recordingStart: start, recordingEnd: start.addingTimeInterval(1_500),
                                            candidates: [call])?.title, "Review", "the rule alone would give it")
        XCTAssertEqual(titles(plan, [call]), [nil, "Review"])
    }
}
