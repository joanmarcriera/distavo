// LiveTranscriptCopy.swift — the text the Live Assist panel's Copy buttons put on the clipboard. Spec:
// docs/live-assist.md, "Copy".
//
//  - One line per live line, "[mm:ss] them: text". A line is named exactly where the panel names it
//    (`LiveRoomMode.isRoom(at:)` of its start): never "me" / "them" from one room, and never a word for a speaker
//    that is not known. `LiveTranscriptLog.render`'s own naming ("unknown:") is not used.
//  - "Last N minutes" is the same stretch Catch me up reads (a non-finite clock = the end of the log).
//  - A Catch me up answer is copied as the panel shows it, one bullet per line.
// Pure. The app writes it to the clipboard only on the owner's click; nothing is stored or logged.

import Foundation

public enum LiveTranscriptCopy {
    public static func text(_ lines: [LiveTranscriptLine], room: LiveRoomMode) -> String {
        lines.map { line in
            let named = !room.isRoom(at: line.start) && line.side != .unknown
            return LiveTranscriptLog.render(line, named: named)
        }.joined(separator: "\n")
    }

    public static func text(_ log: LiveTranscriptLog, room: LiveRoomMode, lastMinutes: Int, now: Double) -> String {
        guard lastMinutes > 0 else { return "" }
        let end = now.isFinite ? now : (log.lastEnd ?? 0)
        return text(log.lines(from: end - Double(lastMinutes) * 60, to: .infinity), room: room)
    }

    public static func bullets(_ lines: [String]) -> String {
        lines.map { "\u{2022} " + $0 }.joined(separator: "\n")
    }
}
