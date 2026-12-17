// RecordingStartCheck.swift - the free-space floor when a recording starts (Vikunja #6670).
//
// A recording on a nearly full disk used to start and then lose its audio part-way (see
// `RecordingWriteMonitor` for what happens when that occurs mid-take). This is the earlier, kinder check:
// the controller reads the free space of the recordings folder's volume
// (`RecordingStorage.freeBytes`) and asks `evaluate`. Pure; the app does the reading and the posting.
//
// Floors, in minutes of recording the volume still holds in the chosen format:
//  - hard, under `hardFloorMinutes` (10): the take would certainly fail within minutes, so it does not
//    start and the owner is told why. 10 minutes is Full 230 MB / Compact 115 MB: enough for a short call,
//    and a take that small would still need room to be balanced and transcribed.
//  - soft, under one hour (or under the longest-recording cap when that is shorter): the take starts and
//    one notice says how long it can run. The cap is `recording.max_duration_hours` (0 = off).
//  - free space unknown (nil, negative, a sandbox that cannot read the volume) = start, silently. A read
//    problem must never be in the way of a meeting.
// Automatic starts (the schedule, day mode, a shortcut) use the same check; they only ever post a
// notification, never a modal question, and `noticeDue` keeps a retry loop or a day of takes from
// repeating the same notice.

import Foundation

public enum RecordingStartCheck {
    public enum Verdict: Equatable, Sendable {
        case ok
        /// Starts, with one notice: about this many minutes fit before the disk is full.
        case low(minutesLeft: Int)
        /// Does not start: only this many minutes fit.
        case refuse(minutesLeft: Int)
    }

    public static let hardFloorMinutes = 10
    public static let softFloorMinutes = 60

    /// - Parameters:
    ///   - freeBytes: free space on the recordings volume, nil = unknown.
    ///   - bytesPerHour: of the chosen format (`RecordingStorageFormat.bytesPerHour`).
    ///   - capHours: `recording.max_duration_hours`, 0 = no cap.
    public static func evaluate(freeBytes: Int64?, bytesPerHour: Int, capHours: Int) -> Verdict {
        guard let free = freeBytes, free >= 0, bytesPerHour > 0 else { return .ok }
        let minutes = Int((Double(free) / Double(bytesPerHour) * 60).rounded(.down))
        if minutes < hardFloorMinutes { return .refuse(minutesLeft: minutes) }
        let soft = capHours > 0 ? min(softFloorMinutes, capHours * 60) : softFloorMinutes
        if minutes < soft { return .low(minutesLeft: minutes) }
        return .ok
    }

    public struct Text: Equatable, Sendable {
        public let title: String
        public let body: String
    }

    private static let compactHint = " Choosing Compact (16-bit) in Settings, Recording, halves what a recording takes."

    public static func refuseText(minutesLeft: Int, format: RecordingStorageFormat) -> Text {
        Text(title: "Not enough disk space to record",
             body: "Only about \(minutesLeft) minutes of recording fit on the disk that holds your recordings, "
                 + "so Distavo did not start. Free some space, then start again."
                 + (format == .full ? compactHint : ""))
    }

    public static func lowText(minutesLeft: Int, format: RecordingStorageFormat) -> Text {
        Text(title: "Disk space is low",
             body: "Recording started, but only about \(minutesLeft) minutes fit on the disk that holds your "
                 + "recordings. If it fills up Distavo stops the recording and keeps what it has."
                 + (format == .full ? compactHint : ""))
    }

    /// A refusal is repeated at most every 2 minutes (the day-mode retry loop tries three times 10 s apart),
    /// the softer notice at most every hour. `last` and `now` are monotonic (uptime) seconds; a `last` in
    /// the future (the clock the caller used went back) never silences the notice for good.
    public static func noticeDue(refused: Bool, last: TimeInterval?, now: TimeInterval) -> Bool {
        guard let last, last <= now else { return true }
        return now - last > (refused ? 120 : 3600)
    }
}
