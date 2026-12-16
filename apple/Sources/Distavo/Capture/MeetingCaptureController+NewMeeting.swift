import Foundation
import DistavoCore

/// "Mark New Meeting" (`NewMeetingMarks`, `recording.new_meeting_marker`, Vikunja #6668): the controller side.
/// The policy is all in DistavoCore; this wires the menu item and the optional hotkey to it, turns the marks into
/// a `SplitPlan` at Stop, and releases everything when the recording ends. The cutting itself goes through the
/// existing two-meetings path (`finishAsTwo` / `finishHalves` in `MeetingCaptureController.swift`).
///
/// With the option off none of this runs: no marks, no hotkey, no menu item, no log line.
extension MeetingCaptureController {

    /// The menu offers "Mark New Meeting" now: a recording is running, the option is on, and it is not day mode
    /// (a day take is cut by `DaySessionCutter`; there is no meeting to mark).
    var newMeetingMarkerAvailable: Bool {
        isRecording && !isDayMode && configProvider().recording.newMeetingMarker
    }

    /// A recording started: reset the marks and, with the option on, register the hotkey (if asked for).
    func beginNewMeetingMarks() {
        newMeetingMarks.end()
        syncNewMeetingMarkCount()
        let options = configProvider().recording
        guard options.newMeetingMarker, !isDayMode else { return }
        let choice = hotkeyChoice(options)
        let failure = newMeetingMarks.begin(
            startUptime: capStartUptime, hotkey: choice.spec,
            onPress: { [weak self] in self?.markNewMeeting() })
        reportHotkey(registration: failure, clash: choice.clash)
    }

    /// The shortcut to register, or why none: a clash with another of Distavo's shortcuts is said before
    /// registering, like the record shortcut's.
    private func hotkeyChoice(_ options: RecordingOptions) -> (spec: HotkeySpec?, clash: String?) {
        guard options.newMeetingHotkeyEnabled else { return (nil, nil) }
        if let clash = options.newMeetingHotkeyProblem { return (nil, clash) }
        return (options.newMeetingHotkey, nil)
    }

    /// Settings reads the problem from UserDefaults (as for the key-moment shortcut). The owner is told once per
    /// change of the shortcut settings, not at every recording start or settings save while it stays the same.
    private func reportHotkey(registration: String?, clash: String?) {
        if let clash { UserDefaults.standard.set(clash, forKey: NewMeetingMarkModel.hotkeyErrorKey) }
        let problem = clash ?? registration
        guard let problem else { newMeetingMarks.lastNotifiedProblem = nil; return }
        guard problem != newMeetingMarks.lastNotifiedProblem else { return }
        newMeetingMarks.lastNotifiedProblem = problem
        log(problem); notify("New-meeting shortcut unavailable", problem)
    }

    /// Settings changed. With the option on: start the marker for the running recording (or re-register its
    /// hotkey). With it off (or in day mode) the owner can add no more marks and the hotkey is released, but the
    /// marks already set are KEPT and honoured at Stop: they were an explicit wish, a cut is lossless, and a
    /// Settings save must not silently undo them.
    func applyNewMeetingMarkerConfig() {
        guard isRecording else { return }
        let options = configProvider().recording
        if !options.newMeetingMarker || isDayMode {
            guard newMeetingMarks.isRunning else { return }
            newMeetingMarks.updateHotkey(nil)
            log("New-meeting marker switched off during the recording: \(newMeetingMarks.count) mark(s) kept")
            return
        }
        if !newMeetingMarks.isRunning { beginNewMeetingMarks(); return }
        let choice = hotkeyChoice(options)
        reportHotkey(registration: newMeetingMarks.updateHotkey(choice.spec), clash: choice.clash)
    }

    /// "Mark New Meeting" (menu / hotkey): the next meeting began now. The recording goes on untouched.
    func markNewMeeting() {
        guard newMeetingMarkerAvailable,
              let elapsed = newMeetingMarks.mark(atUptime: ProcessInfo.processInfo.systemUptime) else { return }
        syncNewMeetingMarkCount()
        log("New-meeting mark \(newMeetingMarks.count) at \(TwoMeetingsSplit.clock(elapsed))")
        keyMoments.cue()   // silent: the menu-bar icon flips, nothing that a microphone could pick up
    }

    /// "Remove Last New-Meeting Mark": a wrong click is undone. Works whenever a mark exists, also after the
    /// option was switched off mid-recording.
    func removeLastNewMeetingMark() {
        guard isRecording, newMeetingMarks.removeLast() != nil else { return }
        syncNewMeetingMarkCount()
        log("New-meeting mark removed: \(newMeetingMarks.count) left")
    }

    /// At Stop, before the recorder is stopped: the plan the marks give, nil when the take is saved as one.
    /// A plan with at least one surviving mark also replaces the "Was this two meetings?" question.
    ///
    /// Quit and a disk that cannot be written are the two stops that save as one: cutting copies the take (the
    /// process is about to exit; a full disk has no room for the copy), and the take stays a `.part` that
    /// start-up recovery saves whole, where Notes > Split Recording… can still cut it. Every other stop (manual,
    /// call end, silence, length limit) honours the marks: a mark is the owner's explicit wish and the cut is safe.
    /// (`finishAsTwo` still checks the free space before the first cut.)
    func newMeetingStopPlan(quitting: Bool, storage: Bool) -> SplitPlan? {
        let set = newMeetingMarks.count
        guard set > 0 else { return nil }
        if quitting || storage {
            log("\(set) new-meeting mark\(set == 1 ? "" : "s") set, none used: \(quitting ? "Distavo is quitting" : "the disk could not be written"), saved as one")
            return nil
        }
        let plan = newMeetingMarks.marks.plan(duration: twoMeetings.elapsed, samples: twoMeetings.samples)
        log(plan.logLine(marksSet: set))
        return plan.cuts.isEmpty ? nil : plan
    }

    /// The recording ended or was thrown away: no marks, no hotkey.
    func endNewMeetingMarks() {
        newMeetingMarks.end()
        syncNewMeetingMarkCount()
    }
}
