// RecordingWriteMonitor.swift - pure policy for write errors on the built-in recorder (Vikunja #7048).
//
// The recorder's real-time callback wrote with `try? file.write(from:)`: a full disk (or an unplugged
// volume) dropped audio silently for the rest of the meeting. Now the recorder feeds this monitor one
// event per buffer (success or failure, and how many seconds of audio the buffer holds); it is plain
// integer and double arithmetic, so it is safe on the audio queue (no allocation, no lock, no log).
// Once a second the controller asks `stopDue` and `takeLogLine()`.
//
// Rule (decided 2026-12-06):
//  - the recording is stopped, through the normal stop path, when failed writes IN A ROW cover
//    `stopAfterSeconds` (3 s) of audio. A full disk fails every buffer, so 3 s is certain evidence; a
//    stall of one second (a sleeping external drive, a sync client holding the file) does not end a
//    meeting, and at most 3 s more than strictly necessary is lost.
//  - one failed write followed by good ones stops nothing; it is logged once per recording, numbers only
//    (the file name or folder never goes into the line).
//  - a good write breaks the run, but `stopDue` never withdraws itself once set: the take is already
//    being ended.
//  - non-finite or negative durations count as a failed write of zero seconds, so garbage can neither
//    crash nor, by itself, stop a recording.

import Foundation

public struct RecordingWriteMonitor: Equatable, Sendable {
    /// Audio that failed to be written in a row before the recording is stopped.
    public static let stopAfterSeconds: Double = 3

    /// Failed writes so far, in total.
    public private(set) var failedWrites = 0
    /// Seconds of audio those writes carried, in total (what the file is missing).
    public private(set) var failedSeconds: Double = 0
    /// Seconds of audio in the current run of failed writes (reset by a good write).
    public private(set) var runSeconds: Double = 0
    /// The run reached `stopAfterSeconds`; stays true.
    public private(set) var stopDue = false
    private var logged = false

    public init() {}

    /// One write, on the recorder's queue. `seconds` = frames / sample rate of the buffer.
    public mutating func record(success: Bool, seconds: Double) {
        if success {
            runSeconds = 0
            return
        }
        let s = (seconds.isFinite && seconds > 0) ? seconds : 0
        failedWrites += 1
        failedSeconds += s
        runSeconds += s
        if runSeconds >= Self.stopAfterSeconds { stopDue = true }
    }

    /// The one line for the activity log, returned the first time it is asked after a failed write and
    /// never again for this recording. nil while every write has succeeded.
    public mutating func takeLogLine() -> String? {
        guard failedWrites > 0, !logged else { return nil }
        logged = true
        return "Warning: " + summary
    }

    /// Numbers only: how much audio could not be written so far.
    public var summary: String {
        let seconds = String(format: "%.1f", failedSeconds)
        return "\(failedWrites) audio writes failed (\(seconds) s of audio not saved)"
    }
}
