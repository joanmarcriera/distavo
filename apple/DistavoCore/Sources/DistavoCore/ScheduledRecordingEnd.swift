// ScheduledRecordingEnd.swift — how a recording that the SCHEDULE started ends (docs/scheduled-recording.md).
//
// Pure and fake-clock tested; the app renders what this decides. Two behaviours (`schedule.stop_behaviour`):
//  - `when_call_ends`: no new machine. The recorder's existing call-end stop (`CallEndStop` / `MeetingEndPolicy`,
//    rules 2, 4 and 5 of MeetingEndPolicy.swift) is armed for THIS recording (`callEndArmed`), even when
//    `meeting_detection.stop_when_call_ends` is off. A call that was never seen never stops it (the calendar end
//    never stops anything: a 30-minute slot that runs 45 minutes must not lose its last 15), and a recording the
//    owner started by hand never has the flag.
//  - `ask_at_end`: at the scheduled end ONE question "<safe title> was due to end. Still recording." (Stop / Keep
//    Recording; a plain tap does nothing); one more `secondAskDelay` (30 min) after the first if the recording still
//    runs; never a third. The second ask counts from the first ask, not from the calendar end, so a Mac that slept
//    through the end does not ask twice in a row. A recording that began after the scheduled end is never asked
//    (the owner pressed Record on a late reminder: the meeting was already over). Keep Recording changes nothing.
// The value is the schedule's memory of ONE recording: the app creates it after a schedule-owned start succeeded and
// drops it when that recording ends by any route. Nothing here stops a recording; `.ask` only says "ask now".
import Foundation

public struct ScheduledRecordingEnd: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        /// Post the question; `second` is the repeat 30 minutes after the first.
        case ask(second: Bool)
    }

    /// The second question comes this long after the first one, if the recording still runs.
    public static let secondAskDelay: TimeInterval = 1800

    public let occurrenceKey: String
    /// Sanitised (`MeetingSchedule.safeTitle`): the only title ever shown.
    public let safeTitle: String
    public let scheduledEnd: Date
    /// When this recording started; the app compares it with the running recording's start to be sure it is
    /// still the scheduled one (a later recording started by hand is never this one).
    public let recordingStart: Date
    private var asked = 0
    private var nextAsk: Date?

    public init(occurrenceKey: String, safeTitle: String, scheduledEnd: Date, recordingStart: Date) {
        self.occurrenceKey = occurrenceKey
        self.safeTitle = safeTitle
        self.scheduledEnd = scheduledEnd
        self.recordingStart = recordingStart
    }

    public init(candidate: RecordCandidate, recordingStart: Date) {
        self.init(occurrenceKey: candidate.occurrenceKey, safeTitle: candidate.safeTitle,
                  scheduledEnd: candidate.scheduledEnd, recordingStart: recordingStart)
    }

    /// Whether the recorder's call-end stop is armed for the recording now running. Checked every second by the
    /// recorder, so a change in Settings applies at once.
    public static func callEndArmed(startedBySchedule: Bool, schedule: ScheduleConfig) -> Bool {
        startedBySchedule && schedule.enabled && schedule.stopBehaviour == .whenCallEnds
    }

    /// The candidate a Record press belongs to, when it is a real scheduled recording: found, and still inside its
    /// time. A stale reminder's Record button (the meeting is over) is a recording started by hand.
    public static func owns(candidate: RecordCandidate?, now: Date) -> Bool {
        guard let candidate else { return false }
        return now < candidate.scheduledEnd
    }

    /// Whether the call-end stop is armed for this recording: a meeting with a call link only (an in-person one is
    /// never stopped by a call that happens to be on the Mac), and owned (`owns`).
    public static func armsCallEnd(candidate: RecordCandidate?, now: Date) -> Bool {
        owns(candidate: candidate, now: now) && candidate?.hasCallLink == true
    }

    public static func askBody(safeTitle: String) -> String {
        "\(safeTitle) was due to end. Still recording."
    }

    /// One tick (the app's 30 s schedule tick). `behaviour` is read live from Settings.
    public mutating func observe(now: Date, behaviour: StopBehaviour) -> Event? {
        guard behaviour == .askAtScheduledEnd, recordingStart < scheduledEnd, asked < 2 else { return nil }
        if asked == 0 {
            guard now >= scheduledEnd else { return nil }
            asked = 1
            nextAsk = now.addingTimeInterval(Self.secondAskDelay)
            return .ask(second: false)
        }
        guard let due = nextAsk, now >= due else { return nil }
        asked = 2
        nextAsk = nil
        return .ask(second: true)
    }
}

/// The call signal for a recording the schedule started, so that the PREVIOUS meeting's call cannot stop it (review of
/// 5 Dec 2026: A overruns, B's recording starts while A's call still holds the microphone, A hangs up: B must keep
/// recording). The listed call apps that already hold the microphone when the recording starts are ignored until each
/// has released it once; from then on they count like any other. Pure; `CallEndStop.callActive` does the rest.
public struct ScheduledCallSignal: Equatable, Sendable {
    private var ignored: Set<String>

    /// `capturingAtStart`: the processes capturing the microphone when the scheduled recording began (nil = unreadable).
    public init(capturingAtStart: Set<String>?, config: MeetingDetectionConfig) {
        let policy = MeetingDetectionPolicy(config: config)
        ignored = (capturingAtStart ?? []).filter { policy.listedApp(forCapturing: $0) != nil }
    }

    /// One tick: `CallEndStop.callActive` over what captures now, minus the apps still holding the microphone from
    /// before the recording. An unreadable state is no signal and releases nothing.
    public mutating func callActive(capturing: Set<String>?, config: MeetingDetectionConfig) -> Bool? {
        guard let capturing else { return nil }
        ignored.formIntersection(capturing)
        return CallEndStop.callActive(capturing: capturing.subtracting(ignored), config: config)
    }
}
