import XCTest
@testable import DistavoCore

/// `ScheduledRecordingEnd`: how a recording that the schedule started ends (docs/scheduled-recording.md).
/// Fake clock throughout; nothing here reads a clock, a calendar or the microphone.
final class ScheduledRecordingEndTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)   // the scheduled end
    func end(started: TimeInterval = -1800) -> ScheduledRecordingEnd {
        ScheduledRecordingEnd(occurrenceKey: "a@2026-12-07", safeTitle: "Standup", scheduledEnd: t0,
                              recordingStart: t0.addingTimeInterval(started))
    }

    // MARK: when the call ends (the existing CallEndStop path, armed for this recording only)

    func testCallEndArmedOnlyForARecordingTheScheduleStartedWithTheCallEndBehaviour() {
        let on = ScheduleConfig(enabled: true, stopBehaviour: .whenCallEnds)
        XCTAssertTrue(ScheduledRecordingEnd.callEndArmed(startedBySchedule: true, schedule: on))
        XCTAssertFalse(ScheduledRecordingEnd.callEndArmed(startedBySchedule: false, schedule: on),
                       "a recording started by hand is never touched")
        XCTAssertFalse(ScheduledRecordingEnd.callEndArmed(
            startedBySchedule: true, schedule: ScheduleConfig(enabled: true, stopBehaviour: .askAtScheduledEnd)))
        XCTAssertFalse(ScheduledRecordingEnd.callEndArmed(
            startedBySchedule: true, schedule: ScheduleConfig(enabled: false, stopBehaviour: .whenCallEnds)),
                       "feature switched off: inert")
    }

    func testTheCallEndPathStopsOnlyAfterACallWasSeenAndReleased() {
        // The same machine the recorder feeds (`CallEndStop.policy()`): never the calendar end alone.
        var policy = CallEndStop.policy()
        for s in stride(from: 0.0, through: 4000, by: 30) {   // past any scheduled end, no call ever seen
            XCTAssertNil(policy.observe(now: s, callActive: false))
        }
        var p2 = CallEndStop.policy()
        for s in stride(from: 0.0, through: 120, by: 30) { XCTAssertNil(p2.observe(now: s, callActive: true)) }
        XCTAssertNil(p2.observe(now: 150, callActive: false))
        XCTAssertEqual(p2.observe(now: 210, callActive: false), .stop)
    }

    // MARK: which recordings the schedule owns, and which call may stop them (review of 5 Dec 2026)

    func cand(link: Bool = true) -> RecordCandidate {
        RecordCandidate(eventID: "a", seriesID: nil, occurrenceKey: "a@2026-12-07", safeTitle: "Standup",
                        start: t0.addingTimeInterval(-1800), scheduledEnd: t0, hasCallLink: link,
                        plan: .remind, stopBehaviour: .whenCallEnds)
    }

    func testOnlyAMeetingWithACallLinkInItsTimeArmsTheCallEndStop() {
        let now = t0.addingTimeInterval(-600)
        XCTAssertTrue(ScheduledRecordingEnd.armsCallEnd(candidate: cand(), now: now))
        XCTAssertFalse(ScheduledRecordingEnd.armsCallEnd(candidate: cand(link: false), now: now), "in person: never")
        XCTAssertFalse(ScheduledRecordingEnd.armsCallEnd(candidate: nil, now: now), "no candidate found: a hand-started recording")
        XCTAssertFalse(ScheduledRecordingEnd.armsCallEnd(candidate: cand(), now: t0), "a stale reminder's Record button")
        XCTAssertFalse(ScheduledRecordingEnd.armsCallEnd(candidate: cand(), now: t0.addingTimeInterval(60)))
    }

    func testOwnsIsACandidateStillInItsTime() {
        XCTAssertTrue(ScheduledRecordingEnd.owns(candidate: cand(link: false), now: t0.addingTimeInterval(-1)))
        XCTAssertFalse(ScheduledRecordingEnd.owns(candidate: cand(), now: t0))
        XCTAssertFalse(ScheduledRecordingEnd.owns(candidate: nil, now: t0.addingTimeInterval(-1)))
    }

    /// Feeds `ScheduledCallSignal` and the recorder's call-end policy once per `step` seconds, like the 1 s tick.
    func run(_ signal: inout ScheduledCallSignal, _ policy: inout MeetingEndPolicy, from: Double, to: Double,
             capturing: Set<String>) -> MeetingEndPolicy.Event? {
        var last: MeetingEndPolicy.Event?
        for s in stride(from: from, through: to, by: 1) {
            let call = signal.callActive(capturing: capturing, config: MeetingDetectionConfig())
            if let e = policy.observe(now: s, callActive: call) { last = e; break }
        }
        return last
    }

    func testBackToBackMeetingsTheEarlierCallEndingDoesNotStopTheNextRecording() {
        let zoom = "us.zoom.xos"
        // B's recording starts while A's Zoom call still holds the microphone.
        var signal = ScheduledCallSignal(capturingAtStart: [zoom], config: MeetingDetectionConfig())
        var policy = CallEndStop.policy()
        XCTAssertNil(run(&signal, &policy, from: 0, to: 120, capturing: [zoom]), "A's call is ignored while it runs")
        XCTAssertNil(run(&signal, &policy, from: 121, to: 400, capturing: []), "A ended at +2 min: B keeps recording")
        // B's own call: seen for 90 s, then released -> stop (60 s grace).
        XCTAssertNil(run(&signal, &policy, from: 401, to: 500, capturing: [zoom]))
        XCTAssertEqual(run(&signal, &policy, from: 501, to: 600, capturing: []), .stop, "B's own call ended: it stops")
    }

    func testACallThatDidNotHoldTheMicrophoneAtTheStartCountsFromTheFirstSecond() {
        var signal = ScheduledCallSignal(capturingAtStart: [], config: MeetingDetectionConfig())
        var policy = CallEndStop.policy()
        XCTAssertNil(run(&signal, &policy, from: 0, to: 100, capturing: ["us.zoom.xos"]))
        XCTAssertEqual(run(&signal, &policy, from: 101, to: 200, capturing: []), .stop)
    }

    func testOnlyListedCallAppsAreRememberedAtTheStartAndAnUnreadableStateIsNoSignal() {
        var signal = ScheduledCallSignal(capturingAtStart: ["com.example.dictation", "us.zoom.xos"],
                                         config: MeetingDetectionConfig())
        XCTAssertNil(signal.callActive(capturing: nil, config: MeetingDetectionConfig()))
        XCTAssertEqual(signal.callActive(capturing: ["us.zoom.xos"], config: MeetingDetectionConfig()), false, "ignored")
        XCTAssertNil(signal.callActive(capturing: nil, config: MeetingDetectionConfig()), "unreadable never releases it")
        XCTAssertEqual(signal.callActive(capturing: ["us.zoom.xos", "com.example.dictation"], config: MeetingDetectionConfig()), false)
        XCTAssertEqual(signal.callActive(capturing: [], config: MeetingDetectionConfig()), false)
        XCTAssertEqual(signal.callActive(capturing: ["us.zoom.xos"], config: MeetingDetectionConfig()), true, "released once: counts")
    }

    // MARK: ask at the scheduled end

    func testNothingBeforeTheScheduledEnd() {
        var e = end()
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(-1), behaviour: .askAtScheduledEnd))
    }

    func testOneAskAtTheEndAndOneMoreThirtyMinutesLaterThenNever() {
        var e = end()
        XCTAssertEqual(e.observe(now: t0, behaviour: .askAtScheduledEnd), .ask(second: false))
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(30), behaviour: .askAtScheduledEnd), "once")
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(1799), behaviour: .askAtScheduledEnd))
        XCTAssertEqual(e.observe(now: t0.addingTimeInterval(1800), behaviour: .askAtScheduledEnd), .ask(second: true))
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(1830), behaviour: .askAtScheduledEnd))
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(86_400), behaviour: .askAtScheduledEnd), "never again")
    }

    func testTheSecondAskCountsFromTheFirstAskNotFromTheEnd() {
        // A Mac that slept through the end: the first ask comes on wake, the second 30 minutes after THAT.
        var e = end()
        let wake = t0.addingTimeInterval(3600)
        XCTAssertEqual(e.observe(now: wake, behaviour: .askAtScheduledEnd), .ask(second: false))
        XCTAssertNil(e.observe(now: wake.addingTimeInterval(1799), behaviour: .askAtScheduledEnd))
        XCTAssertEqual(e.observe(now: wake.addingTimeInterval(1800), behaviour: .askAtScheduledEnd), .ask(second: true))
    }

    func testARecordingStartedAfterTheScheduledEndIsNeverAsked() {
        var e = end(started: 60)
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(120), behaviour: .askAtScheduledEnd))
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(4000), behaviour: .askAtScheduledEnd))
    }

    func testTheCallEndBehaviourNeverAsksAndTheCalendarEndNeverStops() {
        var e = end()
        XCTAssertNil(e.observe(now: t0, behaviour: .whenCallEnds))
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(7200), behaviour: .whenCallEnds))
    }

    func testSwitchingToAskAtEndLaterStillAsksOnceThePastEndIsReached() {
        var e = end()
        XCTAssertNil(e.observe(now: t0.addingTimeInterval(-60), behaviour: .whenCallEnds))
        XCTAssertEqual(e.observe(now: t0, behaviour: .askAtScheduledEnd), .ask(second: false))
    }

    func testTheAskTextUsesOnlyTheSafeTitle() {
        XCTAssertEqual(ScheduledRecordingEnd.askBody(safeTitle: "Standup"), "Standup was due to end. Still recording.")
        XCTAssertEqual(ScheduledRecordingEnd.askBody(safeTitle: MeetingSchedule.safeTitle("  \n ")),
                       "Meeting was due to end. Still recording.")
    }

    func testTheEndOfAScheduledRecordingBuiltFromACandidate() {
        let c = RecordCandidate(eventID: "a", seriesID: nil, occurrenceKey: "a@2026-12-07", safeTitle: "Standup",
                                start: t0.addingTimeInterval(-1800), scheduledEnd: t0, hasCallLink: true,
                                plan: .record, stopBehaviour: .askAtScheduledEnd)
        let e = ScheduledRecordingEnd(candidate: c, recordingStart: t0.addingTimeInterval(-1790))
        XCTAssertEqual(e.occurrenceKey, "a@2026-12-07")
        XCTAssertEqual(e.scheduledEnd, t0)
        XCTAssertEqual(e.safeTitle, "Standup")
    }
}
