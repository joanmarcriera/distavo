// NewMeetingMarks.swift — "Mark New Meeting" while a built-in recording runs (Vikunja #6668 part a).
//
// The owner goes from one call straight into the next without stopping the recorder; one file then holds two
// meetings and the note mixes them. `TwoMeetingsSplit` asks at Stop when it heard a long quiet gap, and Notes >
// Split Recording… cuts afterwards, but a back-to-back call has no gap. This lets the owner say so: a menu item
// (and an optional global hotkey) drops a mark at the elapsed time, and at Stop the held-back `.part` is cut at
// the marks.
//
// Pure, like `TwoMeetingsDetector`: the recorder controller passes the elapsed time of the same monotonic tick
// clock it feeds `TwoMeetingsDetector` with; nothing here reads a clock or the audio device. The recording itself
// is untouched while it runs: one file, no gap, no change to the IO path. Off unless `recording.new_meeting_marker`
// is on (off on decode and for fresh installs); with it off there is no menu item, no hotkey and no sidecar.
//
// Rules, and why:
//  1. A mark is a time, nothing else. Marks live in memory during the recording. They are NOT written to disk:
//     a crash leaves the `.part` that start-up recovery saves as one recording (nothing is lost; Notes > Split
//     Recording… still works), and a sidecar would be recovery machinery for a rare case.
//  2. A second press within `minPressGap` (2 s) of the previous mark is a double press, not a second mark, and a
//     mark earlier than the last one is refused (the clock only runs forward). At most `maxMarks`.
//  3. "Remove Last New-Meeting Mark" takes back the latest one (a wrong click must be undoable).
//  4. At Stop `plan` decides which marks survive. N marks give N+1 parts. A part under `minPartSeconds` (30 s)
//     is not a meeting: the mark that would make it is dropped (the earlier of two close marks stays, and a mark
//     with under 30 s left after it goes), and so is a mark past the end of the recording. This is decided on
//     the marks as pressed, before any snapping. Every drop is a number in one log line, never text.
//  5. The cut is the mark's own time (the owner pressed it between meetings). Only when there is a clearly quiet
//     second within `snapSeconds` (10 s) either side of it does the cut move there (the middle of that second):
//     the quietest of the measured seconds, the nearer one on a tie, and only when its level is at most 40% of the
//     median of that window, so a window of continuous talk never moves the cut. The levels are the ones
//     `TwoMeetingsDetector` already collected (the larger of microphone and system RMS). Snapping is clamped so
//     that every part keeps its 30 s (the previous cut + 30 s, the next mark - 30 s, the end - 30 s); a mark is
//     never dropped because of where snapping would have put it.
//  6. The files side reuses `TwoMeetingsSplit.splitPart` (cut one `.part` in two, sample exact, refused when the
//     file and the tick clock differ by more than `maxClockDrift`) once per mark, last mark first so the tail
//     being copied is the shortest, and `TwoMeetingsSplit.routeSidecars` once per mark in the same order (Quick
//     Notes lines and key moments re-timed into the part their time falls in). There is no second cutting
//     implementation. Every cut is lossless on its own, so if cut k fails the cuts already made stay and the
//     rest of the take stays whole in the first part: `cutParts` says how many were made and `keepingLast`
//     turns that into the plan that matches the files.
//
// `SplitPlan` is shared with the quiet-gap question (`TwoMeetingsSplit.Suggestion.plan`): both end at the same
// cut / route / ask-per-part path in the recorder controller.

import Foundation

public struct NewMeetingMarks: Equatable, Sendable {
    /// A part shorter than this is not a meeting (rule 4).
    public static let minPartSeconds = 30.0
    /// Presses closer together than this are one mark (rule 2).
    public static let minPressGap = 2.0
    /// How far either side of a mark the quietest second is looked for (rule 5).
    public static let snapSeconds = 10.0
    public static let maxMarks = 20
    /// A second is "clearly quiet" when its level is at most this share of the window's median (rule 5).
    static let quietShare: Float = 0.4

    /// Elapsed seconds, ascending.
    public private(set) var times: [Double]

    public init(times: [Double] = []) { self.times = times }

    public var count: Int { times.count }

    /// Adds a mark at `elapsed` seconds. False when it was refused (rule 2).
    @discardableResult
    public mutating func add(at elapsed: Double) -> Bool {
        guard elapsed.isFinite, elapsed >= 0, times.count < Self.maxMarks else { return false }
        if let last = times.last, elapsed < last || elapsed - last < Self.minPressGap { return false }
        times.append(elapsed)
        return true
    }

    /// Takes the latest mark back (rule 3).
    @discardableResult
    public mutating func removeLast() -> Double? { times.popLast() }

    // MARK: Menu wording

    public static let markTitle = "Mark New Meeting"
    /// nil while no mark is set (the item is not shown).
    public static func removeTitle(count: Int) -> String? {
        count > 0 ? "Remove Last New-Meeting Mark (\(count) set)" : nil
    }

    // MARK: At Stop

    /// Which marks survive for a recording `duration` seconds long, and where each cut falls (rules 4 and 5).
    /// `samples` are the levels `TwoMeetingsDetector` collected; without them the cuts are the marks' own times.
    public func plan(duration: Double, samples: [TwoMeetingsSplit.Sample] = []) -> SplitPlan {
        // Rule 4 on the marks as pressed: which survive does not depend on where snapping would put them.
        var kept: [Double] = []
        var dropped: [SplitPlan.Dropped] = []
        for mark in times {
            if mark - (kept.last ?? 0) >= Self.minPartSeconds, duration - mark >= Self.minPartSeconds { kept.append(mark) }
            else { dropped.append(.init(time: mark)) }
        }
        // Rule 5: snapping only moves a cut within what keeps every part at least `minPartSeconds` long. The
        // mark itself is always inside that range (the previous cut is at most this mark minus 30 s, the next
        // mark is at least 30 s later), so a clamp never empties it and never drops a mark.
        var cuts: [Double] = []
        for (i, mark) in kept.enumerated() {
            let lower = (cuts.last ?? 0) + Self.minPartSeconds
            let upper = min(duration, i + 1 < kept.count ? kept[i + 1] : duration) - Self.minPartSeconds
            let at = Self.snapped(mark, samples: samples)
            cuts.append(min(max(at, lower), max(lower, upper)))
        }
        return SplitPlan(cuts: cuts, duration: duration, dropped: dropped)
    }

    /// The middle of the clearly quiet second nearest `mark` within `snapSeconds`, else `mark` itself (rule 5).
    static func snapped(_ mark: Double, samples: [TwoMeetingsSplit.Sample]) -> Double {
        struct Candidate { var middle: Double; var level: Float }
        var candidates: [Candidate] = []
        var end = 0.0
        for s in samples {
            let start = end
            end += s.seconds
            guard end >= mark - snapSeconds else { continue }
            guard start <= mark + snapSeconds else { break }
            guard s.measured, s.mic.isFinite, s.system.isFinite else { continue }
            candidates.append(.init(middle: (start + end) / 2, level: max(s.mic, s.system)))
        }
        let window = candidates.filter { abs($0.middle - mark) <= snapSeconds }
        guard window.count >= 5 else { return mark }
        let sorted = window.map(\.level).sorted()
        let median = sorted[sorted.count / 2]
        guard let best = window.min(by: { ($0.level, abs($0.middle - mark)) < ($1.level, abs($1.middle - mark)) }),
              best.level <= quietShare * median else { return mark }
        return best.middle
    }
}

/// The cuts one recording is split at, however they were found: the owner's marks (`NewMeetingMarks.plan`) or the
/// quiet gap `TwoMeetingsSplit` offered (`TwoMeetingsSplit.Suggestion.plan`).
public struct SplitPlan: Equatable, Sendable {
    public struct Dropped: Equatable, Sendable {
        /// The mark's own time (before any snapping), seconds from the start.
        public var time: Double
        public init(time: Double) { self.time = time }
    }

    /// A caller passed a different number of file names (or bases) than the plan has cuts (or parts).
    public enum PlanError: Error, Equatable { case countMismatch }

    /// Ascending cut points, seconds from the start of the recording. N cuts = N + 1 parts.
    public var cuts: [Double]
    /// Recording time covered, from the tick clock.
    public var duration: Double
    public var dropped: [Dropped]
    /// One heading per part for the speakers question.
    public var headings: [String]

    /// How many of the original parts the first part now holds: 1 normally, more after a failed cut left several
    /// meetings uncut in it (`keepingLast`).
    public var firstPartHolds: Int

    /// Cuts given up because a part would have had no sound (day takes only, `withoutSilentParts`).
    public var droppedSilent = 0

    /// `headings` that do not match the number of parts are replaced by the generated ones: a plan never
    /// indexes past its headings.
    public init(cuts: [Double], duration: Double, dropped: [Dropped] = [], headings: [String]? = nil,
                firstPartHolds: Int = 1) {
        self.cuts = cuts; self.duration = duration; self.dropped = dropped
        self.firstPartHolds = max(1, firstPartHolds)
        if let headings, headings.count == cuts.count + 1 { self.headings = headings }
        else { self.headings = Self.numberedHeadings(cuts: cuts, duration: duration, firstPartHolds: self.firstPartHolds) }
    }

    public var partCount: Int { cuts.count + 1 }

    /// Each part's own stretch, seconds from the start of the recording.
    public var ranges: [ClosedRange<Double>] {
        (0..<partCount).map { i in
            let from = partStart(i)
            return from...max(from, i < cuts.count ? cuts[i] : duration)
        }
    }

    /// Where part `i` starts, seconds from the start of the recording.
    public func partStart(_ i: Int) -> Double { i == 0 ? 0 : cuts[i - 1] }

    /// The two ranges of cut `i` as `TwoMeetingsSplit.splitPart` wants them: at that moment the file ends at the
    /// next cut (the later cuts were made first) or at the end of the recording.
    public func cut(at i: Int) -> RecordingSplit.Cut {
        let at = cuts[i]
        let end = i + 1 < cuts.count ? cuts[i + 1] : max(duration, at)
        return .init(first: 0...at, second: at...end)
    }

    /// The plan that matches the files when only the last `k` cuts were made.
    public func keepingLast(_ k: Int) -> SplitPlan {
        let k = max(0, min(k, cuts.count))
        if k == cuts.count { return self }
        let kept = Array(cuts.suffix(k))
        var plan = SplitPlan(cuts: kept, duration: duration, dropped: dropped,
                             firstPartHolds: firstPartHolds + cuts.count - k)
        plan.droppedSilent = droppedSilent
        return plan
    }

    /// Cuts `part` (a `.wav.part` held back at Stop) at every cut, last first. `secondParts[i]` receives the part
    /// that starts at `cuts[i]`; `part` ends up as the first. Stops at the first failure: `done` is how many cuts
    /// were made, counted from the last one (rule 6; every one of them is lossless on its own).
    public func cutParts(part: URL, secondParts: [URL],
                         steps: TwoMeetingsSplit.FileSteps = .init()) -> (done: Int, error: Error?) {
        guard secondParts.count == cuts.count else { return (0, PlanError.countMismatch) }
        var done = 0
        for i in stride(from: cuts.count - 1, through: 0, by: -1) {
            do { try TwoMeetingsSplit.splitPart(part: part, cut: cut(at: i), secondPart: secondParts[i], steps: steps) }
            catch { return (done, error) }
            done += 1
        }
        return (done, nil)
    }

    /// The part the typed people belong to: the one in which they were last edited (`ScratchpadNotes.peopleAt`),
    /// else the first. Read before `route`, which moves them.
    public func partForTypedPeople(workDir: URL, firstBase: String) -> Int {
        guard let data = try? Data(contentsOf: ScratchpadNotes.url(workDir: workDir, base: firstBase)),
              let at = (try? JSONDecoder().decode(ScratchpadNotes.self, from: data))?.peopleAt else { return 0 }
        return cuts.filter { $0 < Double(at) }.count
    }

    /// Sends what was typed and marked during the recording to the part its time falls in, one cut at a time in
    /// the order the files were cut. `bases[i]` / `sources[i]` belong to part `i` (the recordings-relative path
    /// the key-moment sidecar records). Returns how many typed lines and key moments left the first part.
    @discardableResult
    public func route(workDir: URL, bases: [String], sources: [String?]) throws -> (lines: Int, marks: Int) {
        guard bases.count == partCount, sources.count == partCount else { throw PlanError.countMismatch }
        var moved = (lines: 0, marks: 0)
        for i in stride(from: cuts.count - 1, through: 0, by: -1) {
            let r = try TwoMeetingsSplit.routeSidecars(workDir: workDir, firstBase: bases[0], secondBase: bases[i + 1],
                                                       cut: cut(at: i), secondSource: sources[i + 1])
            moved.lines += r.lines; moved.marks += r.marks
        }
        return moved
    }

    // MARK: Words

    /// "Who was in meeting 2 of 3? (from 10:00 until 1:01:40)".
    /// When the first part holds several meetings (a cut failed), it says so: "meetings 1-3 of 4 (not cut)".
    static func numberedHeadings(cuts: [Double], duration: Double, firstPartHolds: Int = 1) -> [String] {
        let held = max(1, firstPartHolds)
        let n = cuts.count + held
        return (0..<(cuts.count + 1)).map { i in
            let from = i == 0 ? nil : TwoMeetingsSplit.clock(cuts[i - 1])
            let until = i == cuts.count ? nil : TwoMeetingsSplit.clock(cuts[i])
            let when = [from.map { "from \($0)" }, until.map { "until \($0)" }].compactMap { $0 }.joined(separator: " ")
            if i == 0, held > 1 { return "Who was in meetings 1-\(held) of \(n) (not cut)? (\(when))" }
            return "Who was in meeting \(i + held) of \(n)? (\(when))"
        }
    }

    // MARK: Room to cut

    /// Cutting copies what it moves while the original is still there, so the volume needs about the take's size
    /// again (the tail and the head are written before the head replaces the take) plus a margin.
    public static func roomNeeded(partBytes: Int64) -> Int64 {
        max(0, partBytes) + max(0, partBytes) / 10 + 64 * 1024 * 1024
    }

    /// Whether to try cutting. Free space that cannot be read (nil) = try: a read problem must never get in the
    /// way of a recording, as in `RecordingStartCheck`.
    public static func hasRoomToCut(partBytes: Int64, freeBytes: Int64?) -> Bool {
        guard let free = freeBytes, free >= 0 else { return true }
        return free >= roomNeeded(partBytes: partBytes)
    }

    public static let noRoomNotice = (
        title: "Not enough disk space to split the recording",
        body: "The recording is saved as one. Free some space, then use Notes > Split Recording… to cut it where the meetings changed.")

    /// One log line, numbers only.
    public func logLine(marksSet: Int) -> String {
        var why: [String] = []
        if !dropped.isEmpty || droppedSilent == 0 {
            why.append("\(dropped.count) dropped (a part would be under \(Int(NewMeetingMarks.minPartSeconds)) s)")
        }
        if droppedSilent > 0 { why.append("\(droppedSilent) dropped (a part would have no sound)") }
        return "\(marksSet) new-meeting mark\(marksSet == 1 ? "" : "s") set, \(cuts.count) used, "
            + "\(why.joined(separator: ", ")), \(partCount) part\(partCount == 1 ? "" : "s")"
    }

    public static func noticeTitle(parts: Int) -> String {
        parts == 2 ? "Recording split into two meetings" : "Recording split into \(parts) meetings"
    }
}

extension TwoMeetingsSplit.Suggestion {
    /// The quiet gap as a plan of one cut, with the wording the question has always used.
    public var plan: SplitPlan {
        let headings = TwoMeetingsSplit.speakersHeadings(for: self)
        return SplitPlan(cuts: [cut.second.lowerBound], duration: duration, headings: [headings.first, headings.second])
    }
}
