// LiveTranscript.swift — the text of a call so far, as live assist consumes it. Spec: docs/live-assist.md.
//
// A producer (the live transcription lane) delivers increments: text, which side said it (`.me` = the
// owner's microphone, `.them` = what the Mac plays, `.unknown` = not known), and start/end seconds from the
// start of the recording. The text of the LAST few seconds may be revised later by the producer
// (`revise(from:with:)` replaces every line that starts at or after a time); `settle(upTo:)` says "nothing
// before this second will change any more", and from then on nothing at or before that mark is touched.
//
// Rules, all pure and unit-tested:
//  - Times are sanitised on the way in: a non-finite START drops the line, a negative time becomes 0, an end
//    that is non-finite or before its start becomes the start. Blank text is dropped. The log is always
//    sorted by start (stable for equal starts); in-order appends are O(1).
//  - A new line that starts BEFORE the settled mark is refused (`append` returns false). A revision that
//    starts before the mark is clamped to the mark (the settled part stays as it was), and a revised line
//    that ends at or before the mark is dropped.
//  - PER SIDE (what the live transcriber produces): `revise(side:from:with:)` removes only that side's lines and
//    `settle(side:upTo:)` sets a mark for that side only, so one side's revision or final time never removes or
//    blocks the other side's lines; lines of all sides stay ordered by start. The side-less `revise(from:with:)`
//    and `settle(upTo:)` act on every side (kept for single-stream producers); the live-assist app uses only the
//    per-side calls (`LiveAssistFeed`).
//  - Memory: ALL text of the call is kept (a day of talk is a few hundred kilobytes: 8 hours at one line
//    every 4 seconds is about 7 200 lines of ~100 characters). Two guards exist only against a runaway
//    producer: one line is cut at `maxLineCharacters` (1 000) and the log refuses lines beyond `maxLines`
//    (50 000, about 55 hours at that pace), counting them in `rejectedCount`. Nothing older is ever dropped.
//  - A query range is [from, to): a line is in it when it overlaps, i.e. starts before `to` and ends after
//    `from` (a zero-length line counts when it starts inside). A non-finite `from`, a NaN or -inf `to`, a
//    backward range or `lastSeconds <= 0` give "". `to` = +inf means "to the end". A non-finite `now`
//    means "the end of the log", so a window never reaches into the future whatever the clock does.
//  - One time format for everything live assist prints or parses: `LiveTime` ("mm:ss", "h:mm:ss" from one
//    hour). The rendering is "[mm:ss] them: text"; an unknown side prints "unknown", never "them".

import Foundation

/// Who said it, as far as the capture knows.
public enum LiveSide: String, Codable, Sendable, Equatable {
    case me, them, unknown
}

public struct LiveTranscriptLine: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var side: LiveSide

    public init(start: Double, end: Double, text: String, side: LiveSide = .unknown) {
        self.start = start; self.end = end; self.text = text; self.side = side
    }
}

/// The one time format of live assist: log lines, prompts, citations and their check all go through it.
public enum LiveTime {
    /// 99:59:59, the largest label; anything beyond is garbage and is clamped, not wrapped.
    public static let maxSeconds = 359_999

    /// "mm:ss" under an hour, "h:mm:ss" from one hour. NaN, infinity and negative values give "00:00".
    public static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "00:00" }
        let s = Int(min(seconds.rounded(), Double(maxSeconds)))
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    /// The seconds a label stands for ("5:07", "05:07", "1:05:07"), nil for anything else.
    public static func parse(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var nums: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 5, p.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(p) else { return nil }
            nums.append(n)
        }
        if nums.count == 3 {
            guard nums[1] < 60, nums[2] < 60 else { return nil }
            return Double(nums[0] * 3600 + nums[1] * 60 + nums[2])
        }
        guard nums[1] < 60 else { return nil }
        return Double(nums[0] * 60 + nums[1])
    }
}

public struct LiveTranscriptLog: Equatable, Sendable {
    public static let maxLineCharacters = 1_000
    public static let maxLines = 50_000

    public private(set) var lines: [LiveTranscriptLine] = []
    /// Nothing that starts before this second is changed or added any more.
    public private(set) var settledUntil: Double = 0
    /// Words in all lines (whitespace-separated).
    public private(set) var wordCount: Int = 0
    /// Lines refused because the log was full (`maxLines`): a runaway producer, not a normal day.
    public private(set) var rejectedCount: Int = 0
    /// Largest end time of any line; nil for an empty log.
    public private(set) var lastEnd: Double?

    private let lineLimit: Int
    /// Per-side settled marks (`settle(side:upTo:)`); the log-wide `settledUntil` still applies to every side.
    private var settledBySide: [LiveSide: Double] = [:]

    public init(maxLines: Int = LiveTranscriptLog.maxLines) {
        self.lineLimit = max(0, maxLines)
    }

    // MARK: Writing

    /// Add one line. False when it was dropped (non-finite start, blank text, before the settled mark, or the
    /// log is full).
    @discardableResult
    public mutating func append(_ line: LiveTranscriptLine) -> Bool {
        guard let clean = Self.sanitise(line) else { return false }
        guard clean.start >= settledUntil(side: clean.side) else { return false }
        guard lines.count < lineLimit else { rejectedCount += 1; return false }
        insert(clean)
        return true
    }

    /// Replace every line that starts at or after `time` (but never anything before the settled mark) with
    /// `replacement`. Replacement lines are sanitised, clamped to start no earlier than the effective time,
    /// and dropped when they end before it. False (nothing changed) when `time` is not finite.
    @discardableResult
    public mutating func revise(from time: Double, with replacement: [LiveTranscriptLine]) -> Bool {
        guard time.isFinite else { return false }
        let t = max(time, settledUntil, 0)
        if let cut = lines.firstIndex(where: { $0.start >= t }) {
            for l in lines[cut...] { wordCount -= Self.words(l.text) }
            lines.removeSubrange(cut...)
        }
        for r in replacement {
            guard var clean = Self.sanitise(r) else { continue }
            if clean.start < t {
                if clean.end <= t { continue }
                clean.start = t
            }
            guard lines.count < lineLimit else { rejectedCount += 1; continue }
            insert(clean)
        }
        lastEnd = lines.map(\.end).max()
        return true
    }

    /// Nothing before `seconds` will change any more. Moves forward only; garbage is ignored.
    public mutating func settle(upTo seconds: Double) {
        guard seconds.isFinite, seconds > settledUntil else { return }
        settledUntil = seconds
    }

    // MARK: Per side (what the live transcriber produces: its updates and its final times are per side)

    /// Nothing of `side` that starts before this second changes any more (the larger of the log's own mark and
    /// that side's mark).
    public func settledUntil(side: LiveSide) -> Double { max(settledUntil, settledBySide[side] ?? 0) }

    /// Like `settle(upTo:)` for ONE side: the other sides can still add and revise lines before it.
    public mutating func settle(side: LiveSide, upTo seconds: Double) {
        guard seconds.isFinite, seconds > settledUntil(side: side) else { return }
        settledBySide[side] = seconds
    }

    /// Like `revise(from:with:)`, but only lines of `side` are removed, and every replacement line is put on
    /// `side`. Other sides' lines, whatever their times, are untouched; all lines stay ordered by start.
    @discardableResult
    public mutating func revise(side: LiveSide, from time: Double, with replacement: [LiveTranscriptLine]) -> Bool {
        guard time.isFinite else { return false }
        let t = max(time, settledUntil(side: side), 0)
        let removed = lines.filter { $0.side == side && $0.start >= t }
        if !removed.isEmpty {
            for l in removed { wordCount -= Self.words(l.text) }
            lines.removeAll { $0.side == side && $0.start >= t }
        }
        for r in replacement {
            guard var clean = Self.sanitise(r) else { continue }
            clean.side = side
            if clean.start < t {
                if clean.end <= t { continue }
                clean.start = t
            }
            guard lines.count < lineLimit else { rejectedCount += 1; continue }
            insert(clean)
        }
        lastEnd = lines.map(\.end).max()
        return true
    }

    private mutating func insert(_ line: LiveTranscriptLine) {
        wordCount += Self.words(line.text)
        lastEnd = max(lastEnd ?? line.end, line.end)
        if let last = lines.last, line.start < last.start {
            // Upper bound by start: stable for equal starts.
            var lo = 0, hi = lines.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if lines[mid].start <= line.start { lo = mid + 1 } else { hi = mid }
            }
            lines.insert(line, at: lo)
        } else {
            lines.append(line)
        }
    }

    private static func sanitise(_ line: LiveTranscriptLine) -> LiveTranscriptLine? {
        guard line.start.isFinite else { return nil }
        var text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if text.count > maxLineCharacters {
            text = String(text.prefix(maxLineCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let start = max(0, line.start)
        let end = line.end.isFinite ? max(start, line.end) : start
        return LiveTranscriptLine(start: start, end: end, text: text, side: line.side)
    }

    static func words(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    // MARK: Reading

    /// The lines overlapping [from, to).
    public func lines(from: Double, to: Double) -> [LiveTranscriptLine] {
        guard from.isFinite, !to.isNaN, to > from else { return [] }
        return lines.filter { $0.start < to && ($0.end > from || ($0.end == $0.start && $0.start >= from)) }
    }

    /// "[mm:ss] them: text", one line per transcript line, for the lines in [from, to).
    public func text(from: Double, to: Double) -> String {
        lines(from: from, to: to).map { Self.render($0) }.joined(separator: "\n")
    }

    /// The rendering of the last `lastSeconds` before `now` (`now` non-finite = the end of the log).
    public func text(lastSeconds: Double, now: Double) -> String {
        guard let range = window(lastSeconds: lastSeconds, now: now) else { return "" }
        return text(from: range.from, to: range.to)
    }

    /// The bare words of the lines in [from, to), one space between lines: no times, no sides.
    public func plainText(from: Double, to: Double) -> String {
        lines(from: from, to: to).map(\.text).joined(separator: " ")
    }

    public func plainText(lastSeconds: Double, now: Double) -> String {
        guard let range = window(lastSeconds: lastSeconds, now: now) else { return "" }
        return plainText(from: range.from, to: range.to)
    }

    /// Words in the lines of [from, to).
    public func wordCount(from: Double, to: Double) -> Int {
        lines(from: from, to: to).reduce(0) { $0 + Self.words($1.text) }
    }

    private func window(lastSeconds: Double, now: Double) -> (from: Double, to: Double)? {
        guard lastSeconds.isFinite, lastSeconds > 0 else { return nil }
        let end: Double
        if now.isFinite { end = now } else if let lastEnd { end = lastEnd } else { return nil }
        return (end - lastSeconds, end)
    }

    /// `named: false` leaves the side out (one room: speakers are not told apart).
    public static func render(_ line: LiveTranscriptLine, named: Bool = true) -> String {
        let who = named ? "\(line.side.rawValue): " : ""
        return "[\(LiveTime.label(line.start))] \(who)\(line.text)"
    }
}
