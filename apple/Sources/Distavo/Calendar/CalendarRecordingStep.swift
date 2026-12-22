import Foundation
import DistavoCore

/// What happens to a finished built-in recording when a calendar event matches
/// (Vikunja #2946). Called by `MeetingCaptureController.stop` while the take is
/// still a `.part` (invisible to the folder scanner), so the sidecar move and the
/// rename are complete before processing can possibly start. Everything decided
/// here is pure DistavoCore logic; this file only does the file-system steps and
/// reads the calendar through `CalendarEventProviding`.
enum CalendarRecordingStep {

    /// Whether a lookup is worth waiting for: feature on and access already granted
    /// (this never prompts).
    static func wantsLookup(config: Config,
                            provider: CalendarEventProviding = EventKitCalendarProvider.shared) -> Bool {
        config.calendar.enabled && provider.access == .granted
    }

    /// The event overlapping `[start, now]`, or nil when nothing qualifies or the
    /// store does not answer within `timeout` seconds.
    static func lookup(start: Date, config: Config, timeout: TimeInterval = 3,
                       provider: CalendarEventProviding = EventKitCalendarProvider.shared) async -> CalendarMatch? {
        let end = Date()
        let found = await candidates(start: start, config: config, timeout: timeout, provider: provider)
        return match(start: start, end: end, candidates: found, config: config)
    }

    /// The events around `[start, now]`; none when the store does not answer within `timeout` seconds (a slow
    /// Exchange/CalDAV account must never hang Stop: the recording then keeps its name). The EventKit call runs off
    /// the main thread.
    static func candidates(start: Date, config: Config, timeout: TimeInterval = 3,
                           provider: CalendarEventProviding = EventKitCalendarProvider.shared) async -> [CalendarCandidate] {
        guard wantsLookup(config: config, provider: provider) else { return [] }
        let end = Date()
        return await withCheckedContinuation { (cont: CheckedContinuation<[CalendarCandidate], Never>) in
            let once = Once(cont)
            DispatchQueue.global(qos: .userInitiated).async {
                once.resume(provider.candidates(from: start, to: end))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.resume([]) }
        }
    }

    static func match(start: Date, end: Date, candidates: [CalendarCandidate], config: Config) -> CalendarMatch? {
        CalendarMatcher.best(recordingStart: start, recordingEnd: end, candidates: candidates,
                             calendarIDs: config.calendar.calendars, ownerName: config.noteOwner)
    }

    /// Resumes a continuation exactly once, whichever of lookup / timeout comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<[CalendarCandidate], Never>?
        init(_ cont: CheckedContinuation<[CalendarCandidate], Never>) { self.cont = cont }
        func resume(_ value: [CalendarCandidate]) {
            lock.lock(); let c = cont; cont = nil; lock.unlock()
            c?.resume(returning: value)
        }
    }

    /// Persist the match and optionally rename the recording and move its sidecars. Returns the
    /// URL the finished recording will have (the original when not renamed or
    /// when anything failed, in which case everything stays under the old name).
    @MainActor
    static func apply(_ match: CalendarMatch, recording: URL, start: Date, config: Config,
                      recordingsDir: URL, log: (String) -> Void) -> URL {
        let workDir = Config.resolvePath(config.workDir)
        let notesDir = Config.resolvePath(config.notesDir)
        var final = recording
        var base = DistavoState.baseFor(recordingsDir: recordingsDir, path: recording)
        do { try CalendarMatchStore.save(match, workDir: workDir, base: base) }
        catch { log("Could not save the calendar match for \(recording.lastPathComponent): \(error.localizedDescription)") }

        if config.calendar.renameRecordings {
            if let renamed = CalendarRename.prepare(
                recording: recording, match: match, recordingStart: start,
                recordingsDir: recordingsDir, workDir: workDir, notesDir: notesDir) {
                final = renamed
                base = DistavoState.baseFor(recordingsDir: recordingsDir, path: renamed)
                log("Recording named after calendar event: \(renamed.lastPathComponent)")
            } else {
                log("Calendar event \"\(match.title)\" matched, but the recording keeps its name (no usable or free name)")
            }
        }

        // The attendees are never written to the speaker hints here: that field is the
        // owner's own statement. Unconfirmed names reach the prompt in their own
        // untrusted-data block; names the owner sees and keeps in the window below
        // become speaker hints through the window itself.
        log("Calendar event matched: \"\(match.title)\" (\(match.attendees.count) attendees)")
        return final
    }

    /// After the speakers window: keep only the attendees the owner left in the
    /// participants (Skip or blank = none), so processing does not re-add names
    /// the owner removed, and mark the list owner-confirmed. The match keeps its title.
    @MainActor
    static func pruneAttendees(recording: URL, recordingsDir: URL, config: Config) {
        let workDir = Config.resolvePath(config.workDir)
        let base = DistavoState.baseFor(recordingsDir: recordingsDir, path: recording)
        guard var match = CalendarMatchStore.load(workDir: workDir, base: base), !match.attendees.isEmpty else { return }
        let kept = CalendarAttendees.mentioned(
            in: SpeakerHints.load(workDir: workDir, base: base)?.participants, attendees: match.attendees)
        match.attendees = kept
        match.attendeesConfirmed = true
        try? CalendarMatchStore.save(match, workDir: workDir, base: base)
    }
}
