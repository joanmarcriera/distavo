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

    // MARK: Sleeping in a silent room (2026-12-24)

    /// A made-up day: one observation a second, the cutter's quiet limits fixed at 0.004.
    private struct Room {
        var rule = DayLiveSleep()
        var now = 0.0
        var events: [(at: Int, event: DayLiveSleep.Event)] = []

        /// `level` is the microphone's; `system` the call side's.
        mutating func run(_ seconds: Int, level: Float = 0.001, system: Float = 0.001, active: Bool = true,
                          panel: Bool = true, call: Bool? = false, listening: Bool = true) {
            for _ in 0..<seconds {
                now += 1
                let e = rule.observe(now: now, active: active, panelOpen: panel, callActive: call, listening: listening,
                                     mic: level, system: system, micLimit: 0.004, systemLimit: 0.004)
                if e != .none { events.append((Int(now), e)) }
            }
        }

        /// Seconds from now until the next event while `level` goes on, or nil within `limit`.
        mutating func untilEvent(level: Float, limit: Int = 2_000) -> Int? {
            let before = events.count, start = Int(now)
            for _ in 0..<limit {
                run(1, level: level)
                if events.count > before { return Int(now) - start }
            }
            return nil
        }
    }

    /// Asleep after five silent minutes, with the event list cleared.
    private func sleeping() -> Room {
        var r = Room()
        r.run(302)
        XCTAssertTrue(r.rule.isAsleep)
        r.events = []
        return r
    }

    func testFiveMinutesWithoutAWordPutsItToSleep() {
        var r = Room()
        r.run(300)   // the first observation starts the clock
        XCTAssertFalse(r.rule.isAsleep)
        r.run(1)
        XCTAssertTrue(r.rule.isAsleep)
        XCTAssertEqual(r.events.map(\.event), [.slept(silentFor: 300, nextWakeAfter: 0)])
    }

    func testAWordRestartsTheFiveMinutes() {
        var r = Room()
        r.run(200)
        r.rule.heardWord()
        r.run(299)
        XCTAssertFalse(r.rule.isAsleep)
        r.run(1)
        XCTAssertTrue(r.rule.isAsleep)
    }

    func testTheClockRunsOnlyWhileTheModelListens() {
        var r = Room()
        r.run(1_000, listening: false)   // loading, blocked, failed or paused by the owner
        XCTAssertFalse(r.rule.isAsleep)
        r.run(200)
        r.run(30, listening: false)      // a take change
        r.run(99)
        XCTAssertFalse(r.rule.isAsleep, "the wait adds up across a take change")
        r.run(1)
        XCTAssertTrue(r.rule.isAsleep)
    }

    func testATickAfterALongGapCountsNothing() {
        var r = Room()
        r.run(100)
        r.now += 3_600   // the Mac was asleep
        r.run(100)
        XCTAssertFalse(r.rule.isAsleep)
    }

    func testMoreThanTwoSecondsOfSoundOnEitherSideWakesIt() {
        var r = sleeping()
        r.run(2, level: 0.02); r.run(1)
        r.run(2, level: 0.02); r.run(1)
        XCTAssertTrue(r.rule.isAsleep, "blips of two seconds are not a run")
        r.run(3, level: 0.02)
        XCTAssertFalse(r.rule.isAsleep)
        XCTAssertEqual(r.events.map(\.event), [.woke(.sound)])

        var other = sleeping()
        other.run(3, system: 0.004)
        XCTAssertFalse(other.rule.isAsleep, "the limit itself is not quiet, as in the cutter")
    }

    func testSoundUnderTheLimitOrUnmeasuredDoesNotWakeIt() {
        var r = sleeping()
        r.run(60, level: 0.0039)
        r.run(2, level: 0.02); r.run(1, level: .nan); r.run(2, level: 0.02)
        XCTAssertTrue(r.rule.isAsleep)
        r.now += 10
        r.run(2, level: 0.02)
        XCTAssertTrue(r.rule.isAsleep, "a gap ends the run")
    }

    func testAWakeWithoutAWordSleepsAgainAndEachNextWakeWaitsLonger() {
        var r = sleeping()
        XCTAssertEqual(r.untilEvent(level: 0.02), 3, "the first wake needs no wait")
        for wait in [60, 120, 240, 480, 600, 600] {
            XCTAssertEqual(r.untilEvent(level: 0.02), 60, "no word within a minute")
            XCTAssertEqual(r.events.last?.event, .slept(silentFor: 60, nextWakeAfter: TimeInterval(wait)))
            XCTAssertEqual(r.untilEvent(level: 0.02), wait, "sound all along, and it waits \(wait) s")
            XCTAssertEqual(r.events.last?.event, .woke(.sound))
        }
    }

    func testAWordResetsTheBackOffAndGivesTheFullFiveMinutes() {
        var r = sleeping()
        _ = r.untilEvent(level: 0.02); _ = r.untilEvent(level: 0.02)   // one failed wake
        XCTAssertEqual(r.untilEvent(level: 0.02), 60)
        r.run(20, level: 0.02)
        r.rule.heardWord()
        XCTAssertEqual(r.untilEvent(level: 0.001), 300)
        XCTAssertEqual(r.events.last?.event, .slept(silentFor: 300, nextWakeAfter: 0))
    }

    /// Asleep in the longest back-off.
    private func backedOff() -> Room {
        var r = sleeping()
        for _ in 0..<12 { _ = r.untilEvent(level: 0.02) }
        XCTAssertTrue(r.rule.isAsleep)
        r.events = []
        return r
    }

    func testACallWakesItAtOnceAndResetsTheBackOff() {
        var r = backedOff()
        r.run(1, call: true)
        XCTAssertFalse(r.rule.isAsleep)
        XCTAssertEqual(r.events.map(\.event), [.woke(.call)])
        r.run(1_000, call: true)
        XCTAssertFalse(r.rule.isAsleep, "never asleep while a call app holds the microphone")
        r.run(299, call: false)
        XCTAssertFalse(r.rule.isAsleep, "five minutes from the end of the call")
        r.run(1, call: false)
        XCTAssertEqual(r.events.last?.event, .slept(silentFor: 300, nextWakeAfter: 0))
    }

    func testReopeningThePanelWakesIt() {
        var r = backedOff()
        r.run(30, panel: false)
        XCTAssertTrue(r.rule.isAsleep, "closing the panel does not wake it")
        r.run(5, level: 0.02, panel: false)
        XCTAssertTrue(r.rule.isAsleep, "nor does sound once the panel is closed")
        r.run(1)
        XCTAssertEqual(r.events.map(\.event), [.woke(.you)])
        XCTAssertFalse(r.rule.isAsleep)
    }

    func testTheOwnersButtonWakesItAtOnce() {
        var r = backedOff()
        XCTAssertEqual(r.rule.wake(), .woke(.you))
        XCTAssertFalse(r.rule.isAsleep)
        r.run(299)
        XCTAssertFalse(r.rule.isAsleep)
        r.run(2)
        XCTAssertEqual(r.events.last?.event, .slept(silentFor: 300, nextWakeAfter: 0), "the back-off is reset")
        var awake = Room()
        awake.run(10)
        XCTAssertEqual(awake.rule.wake(), .none)
    }

    func testInactivityForgetsEverything() {
        var r = backedOff()
        r.run(1, active: false, panel: false)
        XCTAssertEqual(r.rule, DayLiveSleep())
    }

    func testWithNoPanelItNeverSleeps() {
        var r = Room()
        r.run(1_000, panel: false, call: nil)   // the minute after a call, however long it were
        XCTAssertFalse(r.rule.isAsleep)
    }

    func testAnUpdateHasWordsOnlyWithALetterOrADigit() {
        func update(_ texts: [String], final: Bool = false) -> LiveTextUpdate {
            LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: texts.map {
                LiveTextLine(start: 0, end: 1, text: $0, side: .microphone, isFinal: final)
            })
        }
        XCTAssertFalse(update([]).hasWords)
        XCTAssertFalse(update([".", " \u{2026} "], final: true).hasWords)
        XCTAssertTrue(update(["yes"]).hasWords, "a tentative line counts")
        XCTAssertTrue(update([".", "42"], final: true).hasWords)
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
