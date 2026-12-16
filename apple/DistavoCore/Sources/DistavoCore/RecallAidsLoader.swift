// RecallAidsLoader.swift — reads what is on disk for ONE recording and hands it to `DeferredQuestionContext`
// (Vikunja #4021, the late "who was there?" form: Ask Me Later reminder, "N meetings need names", dropped file).
//
// Only the recording's own sidecars are read, keyed by `base`: `.ask-later.json`, `.calendar.json`,
// `.scratchpad.json`, `.bookmarks.json`, `.segments.json`. Nothing is written, logged or sent; the result is for a
// window. A sidecar that is missing is simply absent: a recording still waiting in the queue has no
// `.segments.json` yet, and the form then shows the time and calendar part alone.
//
// WHEN the recording started is shown only with evidence (`PipelineDeps.recordingStart` rules the file system's
// creation date out by design, #2946), best first: the Ask Me Later entry's `meetingStart`, the matched event's
// `recordingStart`, then `evidenceStart` (the caller's `Pipeline.recordingStartEvidenceSync`: the recorder's own
// file name or the media container's date). The event's own start is not the recording's start. With none of them
// there is no time line, only the length. Length: the audio's, else the end of the last transcript segment.
// The call app is not stored per recording today, so `callApp` is whatever the caller knows (nil = not shown).
import Foundation

public enum RecallAidsLoader {
    public static func load(workDir: URL, base: String, evidenceStart: Date?, audioSeconds: Double?,
                            callApp: String?, timeZone: TimeZone) -> DeferredQuestionContext {
        let calendar = CalendarMatchStore.load(workDir: workDir, base: base)
        let segments = TranscriptSegments.load(workDir: workDir, base: base)?.segments ?? []
        let duration = audioSeconds ?? segments.map(\.end).max()
        let start = AskLaterPolicy.load(workDir: workDir, base: base)?.meetingStart
            ?? calendar?.recordingStart ?? evidenceStart
        var context = DeferredQuestionContext.build(
            callApp: callApp, recordingStart: start, durationSeconds: duration, timeZone: timeZone,
            calendar: calendar,
            scratchpad: ScratchpadNotes.load(workDir: workDir, base: base),
            bookmarks: RecordingBookmarks.load(workDir: workDir, base: base),
            segments: segments, audioSeconds: audioSeconds)
        // A clip that starts at or after the end of the audio cannot be played (stale transcript, shorter file).
        if let audioSeconds {
            context.speakers = context.speakers.compactMap { s in
                var s = s
                s.lines = s.lines.filter { $0.clipStart < audioSeconds }
                return s.lines.isEmpty ? nil : s
            }
        }
        return context
    }

    /// True for a file that is there and whose bytes are on this Mac. A missing file, and an iCloud "dataless"
    /// placeholder (reading it would start a download), are false: such a recording gets text and no play button.
    public static func isMaterialised(_ url: URL) -> Bool {
        var st = stat()
        guard stat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return false }
        return st.st_flags & 0x4000_0000 == 0   // SF_DATALESS
    }
}
