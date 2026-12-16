import XCTest
@testable import DistavoCore

/// Two limits of the scheduled recording closed on 5 Dec 2026 (docs/scheduled-recording.md):
///  - notifications not allowed: nothing is lost, nothing starts unseen, the meeting is a menu line ("Now: ...");
///  - one notification per call: the schedule's reminder and Meeting detection's own banner never both appear, and
///    the owner is NEVER left without a prompt (review of 5 Dec 2026: an offer is delayed or shown as a menu item,
///    never consumed).
/// Fake clock, injectable time zone, like `ScheduleTickerTests`.
final class ScheduleTickerOffersTests: XCTestCase {
    let tz = TimeZone(identifier: "Europe/London")!
    func at(_ h: Int, _ m: Int = 0, _ s: Int = 0, day: Int = 26) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        return cal.date(from: DateComponents(year: 2026, month: 10, day: day, hour: h, minute: m, second: s))!
    }
    func cand(_ id: String, _ h: Int, plan: RecordPlan = .remind, link: Bool = true) -> RecordCandidate {
        RecordCandidate(eventID: id, seriesID: nil, occurrenceKey: id + "@2026-10-26", safeTitle: "T " + id,
                        start: at(h), scheduledEnd: at(h + 1), hasCallLink: link, plan: plan, stopBehaviour: .whenCallEnds)
    }
    func input(_ now: Date, _ cs: [RecordCandidate], allowed: Bool = true, recording: Bool = false,
               detection: Bool = false, call: Bool = false, pending: Bool = false) -> ScheduleTicker.Input {
        .init(now: now, timeZone: tz, enabled: true, digestAtMinute: 8 * 60, candidates: cs,
              isRecording: recording, isPaused: false, detectionOn: detection, callActive: call,
              notificationsAllowed: allowed, detectionOfferPending: pending)
    }

    // MARK: notifications not allowed

    func testNoDigestAndNotMarkedShownWithoutNotifications() {
        var t = ScheduleTicker()
        let cs = [cand("a", 14)]
        XCTAssertEqual(t.tick(input(at(8, 1), cs, allowed: false)), [])
        XCTAssertNil(t.lastDigestDay, "a digest nobody could see is not 'shown'")
        XCTAssertEqual(t.tick(input(at(10, 0), cs, allowed: true)), [.digest("You have 1 meeting today")],
                       "allowed later the same day: it shows then")
    }

    func testAnAutomaticStartNeverHappensWithoutNotificationsAndBecomesAMenuLine() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 0), cs, allowed: false)), [], "an invisible recording is not acceptable")
        XCTAssertEqual(t.menuItem(candidates: cs, now: at(9, 0))?.occurrenceKey, "a@2026-10-26")
        XCTAssertEqual(t.tick(input(at(9, 1), cs, allowed: false)), [], "decided once")
        XCTAssertEqual(t.menuItem(candidates: cs, now: at(9, 59, 59))?.safeTitle, "T a", "for as long as the reminder is valid")
        XCTAssertNil(t.menuItem(candidates: cs, now: at(10, 0)), "the meeting is over")
    }

    func testAReminderWithoutNotificationsBecomesAMenuLineAndIsHandled() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertNil(t.menuItem(candidates: cs, now: at(8, 30)), "not offered yet")
        XCTAssertEqual(t.tick(input(at(8, 59), cs, allowed: false)), [])
        XCTAssertTrue(t.handled.contains("a@2026-10-26"))
        XCTAssertNotNil(t.menuItem(candidates: cs, now: at(8, 59)))
    }

    func testAReminderThatWasShownLeavesTheMenuLineWhileTheMeetingIsOnAndNotRecorded() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs)), [.remind(cs[0])])
        XCTAssertEqual(t.menuItem(candidates: cs, now: at(9, 10))?.occurrenceKey, "a@2026-10-26")
        XCTAssertNil(t.menuItem(candidates: cs, now: at(10, 5)))
    }

    func testARemindedMeetingThatIsThenRecordedLeavesNoMenuLine() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(8, 59), cs))
        _ = t.tick(input(at(9, 1), cs, recording: true))
        XCTAssertNil(t.menuItem(candidates: cs, now: at(9, 1)), "recorded: nothing left to offer")
        XCTAssertEqual(t.tick(input(at(9, 3), cs)), [], "stopped early after a reminder: no nagging")
        XCTAssertNil(t.menuItem(candidates: cs, now: at(9, 3)))
    }

    func testARecordingStoppedEarlyGivesOneReminderAndALineUnlessSkipped() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        var cs = [cand("a", 9, plan: .record)]
        _ = t.tick(input(at(9, 0), cs, recording: true))
        XCTAssertEqual(t.tick(input(at(9, 3), cs)), [.remind(cs[0])])
        XCTAssertNotNil(t.menuItem(candidates: cs, now: at(9, 3)))
        cs[0].plan = .skip
        XCTAssertNil(t.menuItem(candidates: cs, now: at(9, 3)), "skipped in the window: no line")
    }

    func testAMeetingRecordedForFiveMinutesLeavesNoMenuLine() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(8, 59), cs))
        for m in 0...6 { _ = t.tick(input(at(9, m), cs, recording: true)) }
        XCTAssertNil(t.menuItem(candidates: cs, now: at(9, 10)))
    }

    func testPlanChangedForgetsTheOfferAndTheReminderTime() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(8, 59), cs))
        XCTAssertNotNil(t.remindedAt["a@2026-10-26"])
        t.planChanged("a@2026-10-26")
        XCTAssertNil(t.menuItem(candidates: cs, now: at(9, 0)))
        XCTAssertNil(t.remindedAt["a@2026-10-26"], "a reminder that was withdrawn must not hold back a detection banner")
    }

    func testTheNewStateSurvivesEncodingAndAnOldShapeDecodesToEmpty() throws {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        _ = t.tick(input(at(8, 59), [cand("a", 9)]))
        let back = try JSONDecoder().decode(ScheduleTicker.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        XCTAssertFalse(back.offered.isEmpty)
        XCTAssertFalse(back.remindedAt.isEmpty)
        let old = #"{"lastDigestDay":"2026-10-26","handled":["a@2026-10-26"],"recordingSeen":{},"remindInstead":[]}"#
        let decoded = try JSONDecoder().decode(ScheduleTicker.self, from: Data(old.utf8))
        XCTAssertEqual(decoded.handled, ["a@2026-10-26"])
        XCTAssertTrue(decoded.offered.isEmpty)
        XCTAssertTrue(decoded.remindedAt.isEmpty)
        let wrong = #"{"offered":"x","remindedAt":[1,2]}"#
        XCTAssertEqual(try JSONDecoder().decode(ScheduleTicker.self, from: Data(wrong.utf8)), ScheduleTicker())
    }

    func testOldDaysAreForgotten() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-25", offered: ["x@2026-10-25"],
                               remindedAt: ["x@2026-10-25": at(9, day: 25)])
        _ = t.tick(input(at(8, 1), []))
        XCTAssertTrue(t.offered.isEmpty)
        XCTAssertTrue(t.remindedAt.isEmpty)
    }

    // MARK: one notification per call: the schedule's reminder yields only to a detection offer that is pending NOW

    func testAReminderIsDroppedWhileDetectionsOfferIsPendingButTheMenuLineStays() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs, pending: true)), [], "detection's banner is up: not a second one")
        XCTAssertTrue(t.handled.contains("a@2026-10-26"))
        XCTAssertNotNil(t.menuItem(candidates: cs, now: at(9, 0)), "the owner keeps 'Now: ... Record'")
        XCTAssertNil(t.remindedAt["a@2026-10-26"], "no reminder was posted: it must not hold back detection's banner")
    }

    func testAReminderIsDroppedWhilePendingEvenWithoutNotifications() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs, allowed: false, pending: true)), [])
        XCTAssertNotNil(t.menuItem(candidates: cs, now: at(9, 0)))
    }

    func testNotNowOnAnAdHocCallThenTheMeetingsReminderIsPosted() {
        // 8:56 an ad-hoc call is offered (pending); the owner presses "Not now" (no longer pending) before 8:59.
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 56), cs, pending: true)), [], "nothing is due yet")
        XCTAssertEqual(t.tick(input(at(8, 59), cs, pending: false)), [.remind(cs[0])], "declined: the reminder is posted")
    }

    func testAMeetingWithoutACallLinkIsStillRemindedWhileADetectionOfferIsPending() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, link: false)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs, pending: true)), [.remind(cs[0])])
    }

    func testAnAutomaticStartIsNotHeldBackByAPendingDetectionOffer() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, plan: .record)]
        XCTAssertEqual(t.tick(input(at(9, 0), cs, pending: true)), [.start(cs[0])])
    }

    // MARK: one notification per call: detection's BANNER yields only to a reminder that WAS posted, for a call-link meeting

    func testTheBannerIsHeldBackForFiveMinutesAfterAPostedReminderOnly() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs)), [.remind(cs[0])])
        XCTAssertTrue(t.holdsBackDetectionBanner(candidates: cs, now: at(9, 3, 59)), "4 min 59 s after the reminder")
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(9, 4)), "5 min: the banner is shown")
    }

    func testTheCallJoinedOneThreeAndSevenMinutesAfterTheStartLeavesTheOwnerAPrompt() {
        // The reminder is posted at 8:59 (start - 60 s). Detection's offer then always has its menu item (the app
        // never skips it) and its banner is held back only inside the 5 minutes after the reminder.
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(8, 59), cs))
        for (minute, banner) in [(1, false), (3, false), (5, true), (7, true)] {
            XCTAssertNotNil(t.menuItem(candidates: cs, now: at(9, minute)), "the menu line is there at +\(minute)")
            XCTAssertEqual(!t.holdsBackDetectionBanner(candidates: cs, now: at(9, minute)), banner,
                           "banner shown at +\(minute): \(banner)")
        }
    }

    func testABannerIsNeverHeldBackForAReminderThatHasNotBeenPosted() {
        let t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9)]
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(8, 58, 30)))
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(8, 59, 30)), "due, the tick has not run")
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(9, 0, 5)))
    }

    func testAnInPersonMeetingRemindedThenAnUnrelatedCallStillGetsItsBanner() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        let cs = [cand("a", 9, link: false)]
        XCTAssertEqual(t.tick(input(at(8, 59), cs)), [.remind(cs[0])])
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(9, 2)), "no call link: detection's offer is never touched")
    }

    func testTheBannerIsNotHeldBackWithoutARemindMeetingOrAfterItsEnd() {
        var t = ScheduleTicker(lastDigestDay: "2026-10-26")
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: [], now: at(9, 0)))
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: [cand("a", 9, plan: .record)], now: at(9, 0)),
                       "an automatic recording is not a reminder")
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: [cand("a", 9, plan: .skip)], now: at(9, 0)))
        let cs = [cand("a", 9)]
        _ = t.tick(input(at(8, 59), cs, pending: true))   // dropped for detection's pending offer: never posted
        XCTAssertFalse(t.holdsBackDetectionBanner(candidates: cs, now: at(9, 1)))
        var u = ScheduleTicker(lastDigestDay: "2026-10-26")
        let ds = [cand("d", 9)]
        _ = u.tick(input(at(8, 59), ds))
        XCTAssertFalse(u.holdsBackDetectionBanner(candidates: ds, now: at(10, 0)), "the meeting is over")
    }
}
