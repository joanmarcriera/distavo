import XCTest
@testable import DistavoCore

/// `ScheduleTicker` (Vikunja #4005/#4006 app half): the once-a-day digest and the at-start actions, as one
/// pure state machine the app's light tick calls. Fake clock, injectable time zone.
final class ScheduleTickerTests: XCTestCase {
    let tz = TimeZone(identifier: "Europe/London")!
    // 2026-10-26 (GMT, after the clock change of 25 Oct)
    func at(_ h: Int, _ m: Int = 0, day: Int = 26) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m))!
    }
    func cand(_ id: String, _ h: Int, plan: RecordPlan = .remind, series: String? = nil) -> RecordCandidate {
        RecordCandidate(eventID: id, seriesID: series, occurrenceKey: id + "@2026-10-26", safeTitle: "T " + id,
                        start: at(h), scheduledEnd: at(h + 1), hasCallLink: true, plan: plan, stopBehaviour: .whenCallEnds)
    }
    func input(_ now: Date, _ cs: [RecordCandidate], enabled: Bool = true, recording: Bool = false,
               paused: Bool = false, detection: Bool = false, call: Bool = false) -> ScheduleTicker.Input {
        .init(now: now, timeZone: tz, enabled: enabled, digestAtMinute: 8 * 60, candidates: cs,
              isRecording: recording, isPaused: paused, detectionOn: detection, callActive: call)
    }

    func testDigestOncePerDayThenReminder() {
        var t = ScheduleTicker()
        let cs = [cand("a", 14)]
        XCTAssertEqual(t.tick(input(at(7, 0), cs)), [], "before the digest time and before the lead: nothing")
        XCTAssertEqual(t.tick(input(at(8, 1), cs)), [.digest("You have 1 meeting today")])
        XCTAssertEqual(t.tick(input(at(8, 2), cs)), [], "never twice the same day")
        XCTAssertEqual(t.tick(input(at(13, 59), cs)), [.remind(cs[0])])
        XCTAssertEqual(t.tick(input(at(14, 0), cs)), [], "handled: a decision is never repeated")
    }

    func testDigestRepeatsNextDay() {
        var t = ScheduleTicker()
        let cs = [cand("a", 14)]
        _ = t.tick(input(at(8, 1), cs))
        XCTAssertEqual(t.lastDigestDay, "2026-10-26")
        let next = RecordCandidate(eventID: "a", seriesID: nil, occurrenceKey: "a@2026-10-27", safeTitle: "T a",
                                   start: at(14, day: 27), scheduledEnd: at(15, day: 27), hasCallLink: true,
                                   plan: .remind, stopBehaviour: .whenCallEnds)
        XCTAssertEqual(t.tick(input(at(8, 1, day: 27), [next])), [.digest("You have 1 meeting today")])
    }

    func testDisabledDoesNothingAndKeepsState() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 0), cs, enabled: false)), [])
        XCTAssertNil(t.lastDigestDay)
        XCTAssertTrue(t.handled.isEmpty)
    }

    func testAutoStartWaitsForCallWhenDetectionOnThenStartsOnce() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9, plan: .record)]
        _ = t.tick(input(at(8, 30), cs))   // the digest
        XCTAssertEqual(t.tick(input(at(9, 0), cs, detection: true, call: false)), [])
        XCTAssertEqual(t.tick(input(at(9, 7), cs, detection: true, call: true)), [.start(cs[0])])
        XCTAssertEqual(t.tick(input(at(9, 8), cs, detection: true, call: true)), [])
    }

    func testAutoStartFallsBackToReminderAfterTenMinutes() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9, plan: .record)]
        _ = t.tick(input(at(8, 30), cs))
        XCTAssertEqual(t.tick(input(at(9, 10), cs, detection: true)), [.remind(cs[0])])
    }

    func testPausedAutoStartBecomesReminderAndNothingWhileRecording() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9, plan: .record)]
        _ = t.tick(input(at(8, 30), cs))
        XCTAssertEqual(t.tick(input(at(9, 0), cs, recording: true)), [], "never while recording")
        XCTAssertTrue(t.handled.isEmpty, "a skipped moment is not 'handled': it may still act after the recording ends")
        XCTAssertEqual(t.tick(input(at(9, 1), cs, paused: true)), [.remind(cs[0])])
    }

    // Review of 5 Dec 2026: the owner records the meeting by hand and stops early; the schedule must not start again.
    func testAMeetingRecordedForFiveMinutesIsSettledAndNeverAutoStarts() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 0), cs, recording: true)), [])
        XCTAssertEqual(t.tick(input(at(9, 4), cs, recording: true)), [])
        XCTAssertEqual(t.tick(input(at(9, 5), cs, recording: true)), [])
        XCTAssertEqual(t.tick(input(at(9, 20), cs)), [], "stopped early: no second recording, no reminder")
        XCTAssertEqual(t.tick(input(at(9, 40), cs)), [])
    }

    func testThePreviousMeetingRunningOverGivesOneReminderNotAStart() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("b", 10, plan: .record)]
        XCTAssertEqual(t.tick(input(at(10, 0), cs, recording: true)), [])
        XCTAssertEqual(t.tick(input(at(10, 2), cs)), [.remind(cs[0])])
        XCTAssertEqual(t.tick(input(at(10, 3), cs)), [], "once")
    }

    func testARecordingBeforeTheMeetingsTimeDoesNotSettleIt() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("b", 10, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 30), cs, recording: true)), [])
        XCTAssertEqual(t.tick(input(at(10, 0), cs)), [.start(cs[0])])
    }

    func testAFailedStartBecomesOneReminder() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 0), cs)), [.start(cs[0])])
        t.startFailed(cs[0].occurrenceKey)
        XCTAssertEqual(t.tick(input(at(9, 1), cs)), [.remind(cs[0])])
        XCTAssertEqual(t.tick(input(at(9, 2), cs)), [])
    }

    func testAPlanChosenAfterTheReminderCountsAgain() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        var cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs)), [.remind(cs[0])])
        cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 2), cs)), [], "without the choice being reported nothing repeats")
        t.planChanged(cs[0].occurrenceKey)
        XCTAssertEqual(t.tick(input(at(9, 3), cs)), [.start(cs[0])])
    }

    func testNewStateSurvivesARoundTripAndOldBlobsDecode() throws {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, plan: .record)]
        _ = t.tick(input(at(9, 0), cs, recording: true))
        t.remindInstead.insert("x@2026-10-26")
        let back = try JSONDecoder().decode(ScheduleTicker.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        let old = try JSONDecoder().decode(ScheduleTicker.self, from: Data(#"{"handled":["a@2026-10-26"]}"#.utf8))
        XCTAssertEqual(old, ScheduleTicker(handled: ["a@2026-10-26"]))
    }

    func testTwoMeetingsAtTheSameTimeBothActOnSuccessiveTicks() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9), cand("b", 9)]
        _ = t.tick(input(at(8, 30), cs))
        XCTAssertEqual(t.tick(input(at(9, 0), cs)), [.remind(cs[0])])
        XCTAssertEqual(t.tick(input(at(9, 0), cs)), [.remind(cs[1])])
        XCTAssertEqual(t.tick(input(at(9, 0), cs)), [])
    }

    func testDigestAndReminderInOneTickAfterWake() {
        var t = ScheduleTicker()
        let cs = [cand("a", 9)]
        let effects = t.tick(input(at(9, 5), cs))   // the Mac woke mid-meeting
        XCTAssertEqual(effects, [.digest("You have 1 meeting today"), .remind(cs[0])])
    }

    func testStateSurvivesACodableRoundTripAndPrunesOldDays() throws {
        var t = ScheduleTicker()
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(9, 0), cs))
        let back = try JSONDecoder().decode(ScheduleTicker.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        var old = back
        old.handled.insert("zzz@2026-10-20")
        _ = old.tick(input(at(8, 30, day: 27), []))
        XCTAssertFalse(old.handled.contains("zzz@2026-10-20"), "keys of earlier days are dropped")
    }

    func testUndecodableStateIsEmpty() {
        let t = try? JSONDecoder().decode(ScheduleTicker.self, from: Data("{\"handled\":7}".utf8))
        XCTAssertEqual(t, ScheduleTicker())
    }
}

/// The window's choices as pure config edits, and the DEBUG-only test event file.
final class ScheduleChoiceTests: XCTestCase {
    let tz = TimeZone(identifier: "Europe/London")!
    func at(_ h: Int, _ m: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: h, minute: m))!
    }
    func cand(_ id: String, series: String?) -> RecordCandidate {
        RecordCandidate(eventID: id, seriesID: series, occurrenceKey: id + "@2026-10-26", safeTitle: "T",
                        start: at(10), scheduledEnd: at(11), hasCallLink: true, plan: .remind, stopBehaviour: .whenCallEnds)
    }

    func testOneOccurrenceChoice() {
        let c = MeetingSchedule.applying(.skip, always: false, occurrenceKey: "a@2026-10-26",
                                         candidates: [cand("a", series: "s")], to: ScheduleConfig(enabled: true))
        XCTAssertEqual(c.occurrenceChoices, ["a@2026-10-26": .skip])
        XCTAssertTrue(c.seriesRules.isEmpty)
    }

    func testAlwaysForSeriesSetsRuleAndClearsTheShadowingChoice() {
        let start = ScheduleConfig(enabled: true, occurrenceChoices: ["a@2026-10-26": .skip])
        let c = MeetingSchedule.applying(.record, always: true, occurrenceKey: "a@2026-10-26",
                                         candidates: [cand("a", series: "s")], to: start)
        XCTAssertEqual(c.seriesRules, ["s": .record])
        XCTAssertNil(c.occurrenceChoices["a@2026-10-26"], "the one-off choice would otherwise win over the new rule")
    }

    func testAlwaysWithoutASeriesFallsBackToThisOccurrence() {
        let c = MeetingSchedule.applying(.record, always: true, occurrenceKey: "a@2026-10-26",
                                         candidates: [cand("a", series: nil)], to: ScheduleConfig(enabled: true))
        XCTAssertEqual(c.occurrenceChoices, ["a@2026-10-26": .record])
        XCTAssertTrue(c.seriesRules.isEmpty)
    }

    func testUnknownKeyChangesNothing() {
        let start = ScheduleConfig(enabled: true)
        XCTAssertEqual(MeetingSchedule.applying(.skip, always: false, occurrenceKey: "nope@2026-10-26",
                                                candidates: [cand("a", series: nil)], to: start), start)
    }

    func testSeriesAvailability() {
        let cs = [cand("a", series: "s"), cand("b", series: nil)]
        XCTAssertTrue(MeetingSchedule.hasSeries(occurrenceKey: "a@2026-10-26", candidates: cs))
        XCTAssertFalse(MeetingSchedule.hasSeries(occurrenceKey: "b@2026-10-26", candidates: cs))
        XCTAssertFalse(MeetingSchedule.hasSeries(occurrenceKey: "x", candidates: cs))
    }

    func testTestEventFileRelativeAndAbsoluteTimes() throws {
        let json = """
        [{"id":"m1","title":"Standup","start_in_minutes":5,"duration_minutes":30,"attendees":3},
         {"id":"m2","series_id":"s","title":"Sync","start":"2026-10-26T14:00:00Z","end":"2026-10-26T15:00:00Z",
          "url":"https://meet.google.com/abc-defg-hij","accepted":true},
         {"id":"bad"}]
        """
        let events = ScheduleTestEvents.decode(Data(json.utf8), now: at(9))
        XCTAssertEqual(events.map(\.id), ["m1", "m2"], "an entry without times is dropped")
        XCTAssertEqual(events[0].start, at(9, 5))
        XCTAssertEqual(events[0].end, at(9, 35))
        XCTAssertEqual(events[0].attendeeCount, 3)
        XCTAssertEqual(events[1].seriesID, "s")
        XCTAssertTrue(MeetingSchedule.hasCallLink(events[1].url))
        XCTAssertEqual(events[1].selfStatus, .accepted)
        XCTAssertTrue(ScheduleTestEvents.decode(Data("nonsense".utf8), now: at(9)).isEmpty)
    }
}
