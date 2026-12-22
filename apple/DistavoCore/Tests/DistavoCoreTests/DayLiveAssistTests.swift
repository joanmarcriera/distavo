import XCTest
@testable import DistavoCore

/// Live assist in day mode (spec 2026-12-22): when the live model runs (`DayLiveActivity`) and when a call app
/// sets a new-meeting mark (`DayCallMarks`). Every clock here is made up.
final class DayLiveAssistTests: XCTestCase {

    // MARK: When the live model runs

    private func run(_ a: inout DayLiveActivity, _ seconds: ClosedRange<Int>, panel: Bool, call: Bool?) -> [Bool] {
        seconds.map { a.observe(now: Double($0), panelOpen: panel, callActive: call) }
    }

    func testIdleWithNoPanelAndNoCall() {
        var a = DayLiveActivity()
        XCTAssertFalse(run(&a, 0...300, panel: false, call: false).contains(true))
    }

    func testThePanelOrACallActivatesAtOnce() {
        var a = DayLiveActivity()
        XCTAssertTrue(a.observe(now: 1, panelOpen: true, callActive: false))
        var b = DayLiveActivity()
        XCTAssertTrue(b.observe(now: 1, panelOpen: false, callActive: true))
    }

    func testStaysActiveForSixtySecondsAfterBothStop() {
        var a = DayLiveActivity()
        _ = a.observe(now: 10, panelOpen: false, callActive: true)
        XCTAssertFalse(run(&a, 11...69, panel: false, call: false).contains(false), "under a minute since the call")
        XCTAssertTrue(a.observe(now: 70.9, panelOpen: false, callActive: false))
        XCTAssertFalse(a.observe(now: 71, panelOpen: false, callActive: false), "60 s after the first quiet tick")
    }

    func testComingBackWithinTheMinuteRestartsTheCount() {
        var a = DayLiveActivity()
        _ = a.observe(now: 0, panelOpen: true, callActive: false)
        _ = run(&a, 1...50, panel: false, call: false)
        XCTAssertTrue(a.observe(now: 51, panelOpen: true, callActive: false))
        XCTAssertFalse(run(&a, 52...111, panel: false, call: false).contains(false))
        XCTAssertFalse(a.observe(now: 112, panelOpen: false, callActive: false))
    }

    func testAnUnreadableCallSignalIsNotACall() {
        var a = DayLiveActivity()
        XCTAssertFalse(a.observe(now: 0, panelOpen: false, callActive: nil))
        _ = a.observe(now: 1, panelOpen: false, callActive: true)
        XCTAssertFalse(run(&a, 2...62, panel: false, call: nil).last!)
    }

    // MARK: Marks from the call app

    /// One observation a second; returns the marks with the second they were reported at.
    private func observe(_ m: inout DayCallMarks, _ seconds: ClosedRange<Int>, call: Bool?) -> [(Int, DayCallMarks.Mark)] {
        seconds.compactMap { s in m.observe(now: Double(s), callActive: call).map { (s, $0) } }
    }

    func testACallAlreadyRunningWhenTheDayStartsIsNoMark() {
        var m = DayCallMarks()
        XCTAssertTrue(observe(&m, 0...600, call: true).isEmpty)
    }

    func testACallStartingAfterThirtyQuietSecondsIsAMarkThen() {
        var m = DayCallMarks()
        XCTAssertTrue(observe(&m, 0...99, call: false).isEmpty)
        XCTAssertEqual(m.observe(now: 100, callActive: true), .init(kind: .callStarted, at: 100))
        XCTAssertTrue(observe(&m, 101...200, call: true).isEmpty, "one call, one start mark")
    }

    func testACallStartingSoonerThanThirtySecondsIsNoMark() {
        var m = DayCallMarks()
        _ = observe(&m, 0...28, call: false)
        XCTAssertNil(m.observe(now: 29, callActive: true))
    }

    func testTheEndMarkComesAfterTheGraceAndPointsAtTheRelease() {
        var m = DayCallMarks()
        _ = observe(&m, 0...99, call: false)
        _ = observe(&m, 100...399, call: true)
        let marks = observe(&m, 400...600, call: false)
        XCTAssertEqual(marks.map(\.0), [460], "reported once, \(Int(DayCallMarks.releaseGrace)) s after the release")
        XCTAssertEqual(marks.first?.1, .init(kind: .callEnded, at: 400))
    }

    func testAShortDropOutOfACallMarksNothing() {
        var m = DayCallMarks()
        _ = observe(&m, 0...99, call: false)
        _ = observe(&m, 100...199, call: true)
        XCTAssertTrue(observe(&m, 200...224, call: false).isEmpty)
        XCTAssertNil(m.observe(now: 225, callActive: true), "back after 25 s: the same meeting")
        XCTAssertTrue(observe(&m, 226...400, call: true).isEmpty, "and the pending end is forgotten")
    }

    func testBackToBackCallsFortyFiveSecondsApartAreOneMarkAtTheSecond() {
        var m = DayCallMarks()
        _ = observe(&m, 0...99, call: false)
        _ = observe(&m, 100...199, call: true)
        XCTAssertTrue(observe(&m, 200...244, call: false).isEmpty)
        XCTAssertEqual(m.observe(now: 245, callActive: true), .init(kind: .callStarted, at: 245))
        XCTAssertTrue(observe(&m, 246...400, call: true).isEmpty)
    }

    func testAnUnreadableSignalHoldsTheState() {
        var m = DayCallMarks()
        _ = observe(&m, 0...99, call: false)
        _ = observe(&m, 100...199, call: true)
        XCTAssertTrue(observe(&m, 200...800, call: nil).isEmpty, "not known to be released")
        XCTAssertTrue(observe(&m, 801...900, call: true).isEmpty, "and still the same call")
    }

    func testAnUnreadableTickDuringTheGraceNeitherEndsNorRestartsIt() {
        var m = DayCallMarks()
        _ = observe(&m, 0...99, call: false)
        _ = observe(&m, 100...199, call: true)
        _ = observe(&m, 200...229, call: false)
        XCTAssertTrue(observe(&m, 230...300, call: nil).isEmpty)
        XCTAssertEqual(m.observe(now: 301, callActive: false), .init(kind: .callEnded, at: 200))
    }

    func testMarksAreTurnedIntoTimesOfTheRunningTake() {
        let mark = DayCallMarks.Mark(kind: .callEnded, at: 1_000)
        XCTAssertEqual(mark.elapsed(takeStartedAt: 400), 600)
        XCTAssertNil(mark.elapsed(takeStartedAt: 1_001), "the release belongs to the take before this one")
    }
}
