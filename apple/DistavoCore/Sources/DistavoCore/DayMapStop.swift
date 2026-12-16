// DayMapStop.swift — what the app asks of the day map at Stop, and the words and rows of its window
// (docs/superpowers/specs/2026-12-09-day-map-design.md, section 2 and amendment A).
//
// `DayMap` says where a long take could be cut and `DayMapCut` writes the files. This is the part between
// them and the window, kept pure so it is tested without a recorder, a window or a disk: whether the map is
// offered at all, how each output is named, the rows of the proposal, the status of a cut part, who-was-there
// text, and a day rebuilt from the `.daymap.json` records of its parts. The app target only renders it.
//
// 1. OFFERED. Only when `recording.day_map` is on, somebody ended the recording (a manual stop or the end of the
//    call: `AskLaterPolicy.countsAsNextCall`; not silence, the length cap, a quit, a day-mode session or a
//    storage stop, which `stop()` reports as silence), the owner's own marks have not already made a plan
//    (they win, as for "Was this two meetings?"), and the map has something to cut (`hasChoice`). With the
//    option off the answer is always no and nothing else here is reached.
// 2. NAMES. Each output is named by its own start in the take, `takeStart + output.start`; the app turns that
//    into a free recorder file name (a second later if the name is taken: the first output starts where the
//    take starts, and the take's own `.part` holds that name until the cut is done).
// 3. ROWS. One per part the owner can still change: clock range, kind, length and, when a part holds a minute
//    or more of silence, how much. "Cut and Save" needs at least two files (`canCut`): a map the owner has
//    turned into one day log would copy the whole take to itself.
// 4. STATUS of a cut part comes from three facts the app reads cheaply (a note exists, the `.processing`
//    marker, the `.failed` marker): a note that exists wins over a stale marker, a failure over a running one.
// 5. WHO WAS THERE. Typed names are one tidy line (control and bidirectional characters removed, capped); they
//    replace only the "Other participants:" part of a saved participants line, so the owner's role and the
//    in-person line stay. An empty field saves nothing (`LateAnswer.merged` keeps what is saved: a cleared
//    field cannot remove names).
// 6. A DAY from its records: the newest take that has records, its parts in time order (a day log is one part
//    with every stretch in its minutes and the span of its first to its last stretch as its clock range).
//
// Numbers and fixed words only reach the activity log (`failureLine`): never a file name, a name or a system
// error text, which can carry a path.

import Foundation

public enum DayMapStop {

    /// The panel waits this long for an answer, then the recording is saved as one (no question asked: nobody
    /// is there to answer it, and it would stop the tick of a recording started meanwhile).
    public static let unansweredSeconds: TimeInterval = 600

    /// Most characters of the "who was there" field.
    public static let namesLimit = 300

    /// A silence of at least this many seconds in a part is said in its row.
    public static let silenceNoteSeconds = 60.0

    // MARK: Whether to offer

    public static func offers(dayMapOn: Bool, stop: AskLaterPolicy.StopKind, hasMarksPlan: Bool, map: DayMap.Map?) -> Bool {
        guard dayMapOn, AskLaterPolicy.countsAsNextCall(stop), !hasMarksPlan else { return false }
        // Two parts of the same kind give ONE file (the day log joins solo stretches): nothing to cut, so no window.
        return map.map(canCut) == true
    }

    // MARK: Names

    /// When each output begins on the clock, in the order of `outputs`.
    public static func starts(takeStart: Date, outputs: [DayMap.Output]) -> [Date] {
        outputs.map { takeStart.addingTimeInterval($0.start) }
    }

    // MARK: Rows of the proposal

    public struct Row: Equatable, Identifiable, Sendable {
        /// Index of the part in `Map.parts`: what `relabelling` and `mergingWithPrevious` take.
        public var index: Int
        public var kind: DayMap.Kind
        /// "10:06-10:29".
        public var clock: String
        /// "23 min".
        public var minutes: String
        /// "includes 21 min of silence", when the part holds a minute or more.
        public var silenceNote: String?
        public var id: Int { index }
        public var kindTitle: String { DayMapStop.kindTitle(kind) }
    }

    public static func kindTitle(_ kind: DayMap.Kind) -> String {
        switch kind {
        case .conversation: return "Conversation"
        case .solo: return "Day log"
        case .silence: return "Leave out"
        }
    }

    public static func rows(map: DayMap.Map, takeStart: Date, timeZone: TimeZone = .current) -> [Row] {
        map.parts.enumerated().map { index, part in
            Row(index: index, kind: part.kind,
                clock: DayMap.clockRange(part, takeStart: takeStart, timeZone: timeZone),
                minutes: DayMapStop.length(part.length),
                silenceNote: part.silence >= silenceNoteSeconds ? "includes \(DayMap.minutes(part.silence)) of silence" : nil)
        }
    }

    /// One coloured stretch of the timeline.
    public struct Band: Equatable, Sendable {
        public var kind: DayMap.Kind
        public var start: Double
        public var end: Double
    }

    /// The timeline: one band per block the rule saw, in the colour of what the owner has made of it. A silence
    /// stays a silence; a conversation or solo block takes the kind of the part it lies in, so a re-labelled or
    /// merged row recolours its bands (`Map.relabelling` and `mergingWithPrevious` change the parts, not the blocks).
    public static func bands(map: DayMap.Map) -> [Band] {
        map.blocks.map { block in
            guard block.kind != .silence else { return Band(kind: .silence, start: block.start, end: block.end) }
            let middle = (block.start + block.end) / 2
            let part = map.parts.last(where: { $0.start <= middle }) ?? map.parts.first
            return Band(kind: part?.kind ?? block.kind, start: block.start, end: block.end)
        }
    }

    /// There are at least two files to make.
    public static func canCut(_ map: DayMap.Map) -> Bool { map.outputs.count >= 2 }

    /// "26 min", "2 h 24 min", "3 h": a length as the window says it (never "144 min").
    public static func length(_ seconds: Double) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        guard minutes >= 60 else { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    /// Seconds from the start of the take at which each whole clock hour falls, with its label ("11:00").
    public static func hourTicks(takeStart: Date, duration: Double, timeZone: TimeZone = .current) -> [(offset: Double, label: String)] {
        guard duration > 0 else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        var ticks: [(Double, String)] = []
        guard var hour = calendar.nextDate(after: takeStart, matching: DateComponents(minute: 0, second: 0),
                                           matchingPolicy: .nextTime) else { return [] }
        while hour.timeIntervalSince(takeStart) < duration, ticks.count < 48 {
            ticks.append((hour.timeIntervalSince(takeStart), formatter.string(from: hour)))
            hour = hour.addingTimeInterval(3600)
        }
        return ticks
    }

    /// "2 conversations and a day log": what "Cut and Save" would make.
    public static func summary(_ map: DayMap.Map) -> String {
        let outputs = map.outputs
        return filesPhrase(conversations: outputs.filter { $0.kind == .conversation }.count,
                           dayLog: outputs.contains { $0.kind == .solo })
    }

    static func filesPhrase(conversations: Int, dayLog: Bool) -> String {
        var parts: [String] = []
        if conversations > 0 { parts.append("\(conversations) conversation\(conversations == 1 ? "" : "s")") }
        if dayLog { parts.append("a day log") }
        return parts.isEmpty ? "nothing" : parts.joined(separator: " and ")
    }

    // MARK: Status of a cut part

    public enum PartStatus: String, Equatable, Sendable { case waiting, transcribing, noteWritten, failed }

    public static func status(noteExists: Bool, processing: Bool, failed: Bool) -> PartStatus {
        if noteExists { return .noteWritten }
        if failed { return .failed }
        return processing ? .transcribing : .waiting
    }

    public static func statusLine(_ status: PartStatus) -> String {
        switch status {
        case .waiting: return "Waiting"
        case .transcribing: return "Transcribing"
        case .noteWritten: return "Note written"
        case .failed: return "Failed"
        }
    }

    // MARK: Words

    /// The one notification of a cut: "Saved as 3 conversations and a day log".
    public static func savedNotice(conversations: Int, dayLog: Bool) -> (title: String, body: String) {
        ("Saved as " + filesPhrase(conversations: conversations, dayLog: dayLog),
         "Distavo will transcribe them one after the other. The Day Map window in the menu shows how far each one is "
         + "and lets you say who was in each conversation.")
    }

    /// A short reason for the log, never the system's own text (it can carry a path).
    public static func failureReason(_ error: Error) -> String {
        if error is CancellationError { return "cancelled" }
        switch error as? DayMapCut.CutError {
        case .countMismatch?: return "file names and parts differ"
        case .nameTaken?: return "a file name was taken"
        case .clockMismatch?: return "the file and the clock differ"
        case .rangesDoNotCover?: return "the parts do not cover the take"
        case .framesMissing?: return "frames were missing"
        case .publishFailed?: return "the parts could not be published"
        case .takeNotRemoved?: return "the recording could not be replaced"
        case nil: return "a write failed"
        }
    }

    /// "Day map of a recording of 7:12:00: not cut (no room); saved as one".
    public static func failureLine(duration: Double, reason: String) -> String {
        "Day map of a recording of \(TwoMeetingsSplit.clock(duration)): not cut (\(reason)); saved as one"
    }

    // MARK: Who was there

    /// What the field starts with: the people of a saved participants line.
    public static func namesField(from participants: String?) -> String {
        SpeakerSuggestions.others(in: participants)
    }

    /// Names typed in the field as one line of comma-separated names. Control, format and bidirectional
    /// characters go; line breaks and commas separate; capped at `namesLimit`.
    public static func cleanNames(_ text: String) -> String {
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse]
        let separated = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: ",")
        let kept = String(String.UnicodeScalarView(separated.unicodeScalars.filter { $0 == "," || !bad.contains($0.properties.generalCategory) }))
        let items = kept.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let line = items.joined(separator: ", ")
        return line.count > namesLimit ? String(line.prefix(namesLimit)) : line
    }

    /// The participants line to save when the owner typed `names` for a recording whose saved line is `existing`:
    /// the saved role / in-person part stays, the "Other participants:" tail becomes the names. nil = nothing to save.
    public static func participantsLine(existing: String?, names: String) -> String? {
        let clean = cleanNames(names)
        guard !clean.isEmpty else { return nil }
        let marker = "Other participants:"
        var prefix = existing ?? ""
        if let at = prefix.range(of: marker, options: .caseInsensitive) { prefix = String(prefix[..<at.lowerBound]) }
        prefix = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.isEmpty { return "\(marker) \(clean)" }
        return prefix + (prefix.hasSuffix(".") ? " " : ". ") + "\(marker) \(clean)"
    }

    // MARK: A day rebuilt from its records

    /// A `.daymap.json` as read from the work folder.
    public struct StoredRecord: Sendable {
        public var base: String
        public var record: DayMapRecord
        /// When the file was last written: the order of takes whose start is not known.
        public var modified: Date
        public init(base: String, record: DayMapRecord, modified: Date) {
            self.base = base; self.record = record; self.modified = modified
        }
    }

    public struct DayPart: Equatable, Identifiable, Sendable {
        public var base: String
        public var kind: DayMap.Kind
        /// Seconds into the take where the part begins.
        public var start: Double
        /// "10:06-10:29", or "0:00-23:00" (time into the take) when the take's start is not known.
        public var clock: String
        /// "23 min": what the part holds (the stretches of a day log, not the time between them).
        public var minutes: String
        public var id: String { base }
        public var kindTitle: String { DayMapStop.kindTitle(kind) }
        /// Only a conversation has people to name.
        public var asksWhoWasThere: Bool { kind == .conversation }
    }

    public struct Day: Equatable, Sendable {
        public var take: String
        public var takeStart: Date?
        public var parts: [DayPart]
    }

    /// The day of the newest take that has records: by the take's start, else by the newest file.
    public static func day(from stored: [StoredRecord], timeZone: TimeZone = .current) -> Day? {
        guard !stored.isEmpty else { return nil }
        let byTake = Dictionary(grouping: stored, by: { $0.record.take })
        func newest(_ items: [StoredRecord]) -> Date {
            items.map { $0.record.takeStart ?? $0.modified }.max() ?? .distantPast
        }
        guard let take = byTake.keys.max(by: { (newest(byTake[$0]!), $0) < (newest(byTake[$1]!), $1) }),
              let items = byTake[take] else { return nil }
        let takeStart = items.compactMap { $0.record.takeStart }.max()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"

        let parts: [DayPart] = items.compactMap { item in
            guard let first = item.record.ranges.first, let last = item.record.ranges.last else { return nil }
            let seconds = item.record.ranges.reduce(0) { $0 + ($1.end - $1.start) }
            let clock: String
            if let takeStart {
                clock = formatter.string(from: takeStart.addingTimeInterval(first.start)) + "-"
                    + formatter.string(from: takeStart.addingTimeInterval(last.end))
            } else {
                clock = TwoMeetingsSplit.clock(first.start) + "-" + TwoMeetingsSplit.clock(last.end)
            }
            return DayPart(base: item.base, kind: item.record.kind, start: first.start, clock: clock,
                           minutes: DayMapStop.length(seconds))
        }.sorted { ($0.start, $0.base) < ($1.start, $1.base) }
        guard !parts.isEmpty else { return nil }
        return Day(take: take, takeStart: takeStart, parts: parts)
    }
}
