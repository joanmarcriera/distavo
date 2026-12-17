// DayMapNote.swift — what a recording cut by the day map says in its note (docs/superpowers/specs/
// 2026-12-09-day-map-design.md, section 3).
//
// A day log is several solo stretches of one take joined into one recording: a reader of its note must be
// told so, with the clock times, because nothing else in the note says that the audio is not continuous.
// One footer line, built only from `<base>.daylog.json`; a recording without that sidecar gets nothing, so
// its note is byte-identical to before. Pure: the time zone is injected (a cached formatter froze the zone
// once and made results depend on test order).
//
// The design asked for a clock-time heading per stretch inside the note's body. That needs the summary to
// keep the order and the borders of the stretches, which a model does not promise; the footer line says the
// same without depending on it.

import Foundation

public extension DayLogRecord {

    /// Most stretches named one by one; a longer day gives the first ones and a count.
    static let footerStretchLimit = 8

    /// "Day log: 3 solo stretches of one recording joined (10:29-12:56, 13:58-16:25, 17:01-17:17)." or, when
    /// the take's start is not known, the lengths alone. nil when there is no stretch.
    func footerNote(timeZone: TimeZone = .current) -> String? {
        guard !stretches.isEmpty else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        let shown = stretches.prefix(Self.footerStretchLimit).map { stretch -> String in
            guard let start = clockStart(of: stretch) else { return DayMap.minutes(stretch.length) }
            return formatter.string(from: start) + "-" + formatter.string(from: start.addingTimeInterval(stretch.length))
        }
        let more = stretches.count - shown.count
        let list = shown.joined(separator: ", ") + (more > 0 ? ", and \(more) more" : "")
        let what = stretches.count == 1 ? "1 solo stretch of a longer recording" : "\(stretches.count) solo stretches of one recording joined"
        return "Day log: \(what) (\(list))."
    }
}

/// The second look (`DayMapSecondLook`) as footer lines of a note, for a recording the day map cut.
public enum DayMapNotes {

    /// Lines to add to the note's footer, or none: for a recording without `<base>.daymap.json`, without a
    /// timed transcript, or with nothing to say. Never moves or relabels anything.
    public static func secondLook(workDir: URL, base: String, segments: [TranscriptSegments.Segment],
                                  timeZone: TimeZone = .current) -> [String] {
        guard !segments.isEmpty, let record = DayMapRecord.load(workDir: workDir, base: base),
              record.kind != .silence else { return [] }
        var stretches: [DayMapSecondLook.Stretch]?
        if record.kind == .solo, let log = DayLogRecord.load(workDir: workDir, base: base) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB_POSIX")
            formatter.timeZone = timeZone
            formatter.dateFormat = "HH:mm:ss"
            stretches = log.stretches.map { s in
                .init(offset: s.offset, length: s.length,
                      clockLabel: log.clockStart(of: s).map(formatter.string(from:)) ?? "")
            }
        }
        return DayMapSecondLook.judge(kind: record.kind, segments: segments, dayLog: stretches).map(\.noteLine)
    }
}
