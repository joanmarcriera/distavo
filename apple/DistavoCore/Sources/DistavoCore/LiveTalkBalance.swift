// LiveTalkBalance.swift — `live_assist.talk_balance`: one quiet line in the Live Assist panel with the owner's share
// of the talk and how long the owner has been talking without the other side taking a turn. Spec:
// docs/live-assist.md. Deterministic, no model.
//
//     You 62% · them 38% (last 10 min; whole call: you 55%) · you have been talking for 2:10
//
// Input: the lines of the live log sorted by start, with the echo already removed (`LiveAssistFeed.log.lines`), the
// feed's `isTentative`, and the clock of the recording (`now`, seconds). An echo of the other side is not the
// owner's speech because it is not in the input.
//
// LAG, honestly. Final lines reach the log a median 8 s (p95 about 12 s) after they end
// (`docs/live-transcript-spike.md`). Shares and the other side's last sentence therefore use FINAL lines only. For
// "am I still talking" the TIMES (never the text) of my tentative lines are used too, and the grace is 15 s.
//
// Rules (each pinned by `LiveTalkBalanceTests`):
//  - SPEECH TIME of a side is the union of its final lines' [start, end] intervals (overlapping lines of one side
//    count once; the two sides are never merged: people talking over each other each keep their time). A line with a
//    non-finite start or blank text is ignored, a bad end becomes the start (a zero-length line adds nothing), times
//    are clamped to 0...`maxSeconds` (100 h), and the `.unknown` side counts for nobody.
//  - SHARE: you / (you + them), in whole percent, `them` = 100 - you, so the two always add up to 100. Two shares: the
//    whole call, and the last `windowSeconds` (10 min) before `now` (to the second). The window is the one shown once
//    the call is longer than the window and the window holds at least `minSpeechSeconds` of speech; otherwise the
//    whole call is shown and no window is mentioned. Both are in the `Reading`.
//  - NOTHING under `minSpeechSeconds` (60 s) of speech in total (whole call): the answer is nil, never "0%".
//  - MONOLOGUE: the other side's last FINAL line of at least `interjectionWords` (3) words ends at the ANCHOR ("yeah"
//    in the middle of my talk does not reset it). It runs from the start of my first line (final or tentative) that
//    starts at or after the anchor (the start of the call when they never spoke) to `now`, but only while I am still
//    talking: when my last line (final or tentative) ended more than `graceSeconds` (15 s) before `now`, I have
//    stopped and it is 0. Pauses inside it count (the other side did not speak). `now` non-finite = the end of the log.
//  - The text shows the monologue from `showMonologueFromSeconds` (30 s). `isOver` is true when it has reached the
//    limit (`live_assist.monologue_seconds`, default 150, clamped to 30...900; a non-finite limit is the default).
//    Over the limit changes only a colour in the panel: no sound, no notification, no popup.
//
// COST (`Tracker`). The panel asks once a second; the call may be hours long. The tracker keeps running totals for
// the lines that started more than `settleSeconds` (30 s) ago and no later than the first tentative line (shares by
// side, a second-by-second speech bucket for the window, the monologue state), and each update visits only the lines
// after that mark. If the lines before the mark are no longer what was folded (the log gained or lost a line there, for
// instance an echo found late) the tracker folds again from the start, which is the only time it reads the whole call.
// `linesVisited` counts the lines read, for the test that bounds it.

import Foundation

public enum LiveTalkBalance {
    public static let minSpeechSeconds = 60.0
    public static let windowSeconds = 600.0
    public static let interjectionWords = 3
    public static let graceSeconds = 15.0
    public static let showMonologueFromSeconds = 30.0
    public static let settleSeconds = 30.0
    public static let maxSeconds = 360_000.0
    public static let defaultLimit = 150.0
    public static let limitRange = 30.0...900.0

    public enum Basis: Equatable, Sendable { case wholeCall, lastTenMinutes }

    public struct Reading: Equatable, Sendable {
        /// The share shown (`basis`), whole percent; `youPercent + themPercent == 100`.
        public var youPercent: Int
        public var themPercent: Int
        public var basis: Basis
        public var wholeYouPercent: Int
        public var wholeThemPercent: Int
        /// 0 when I am not in a monologue.
        public var monologueSeconds: Double
        public var isOver: Bool

        /// The one line of the panel.
        public var text: String {
            var s = "You \(youPercent)% · them \(themPercent)%"
            if basis == .lastTenMinutes { s += " (last 10 min; whole call: you \(wholeYouPercent)%)" }
            if monologueSeconds >= LiveTalkBalance.showMonologueFromSeconds {
                s += " · you have been talking for \(LiveTalkBalance.duration(monologueSeconds))"
            }
            return s
        }
    }

    /// A length of time as "2:10" (minutes without padding), "1:02:05" from one hour.
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let s = Int(min(seconds.rounded(.down), Double(LiveTime.maxSeconds)))
        let (h, m, sec) = (s / 3600, (s % 3600) / 60, s % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    public static func clampedLimit(_ seconds: Double) -> Double {
        guard seconds.isFinite else { return defaultLimit }
        return min(max(seconds, limitRange.lowerBound), limitRange.upperBound)
    }

    /// All final lines at once (any order); a fresh `Tracker` does the work.
    public static func reading(lines: [LiveTranscriptLine], now: Double, monologueLimit: Double = defaultLimit) -> Reading? {
        var tracker = Tracker()
        let sorted = lines.filter { $0.start.isFinite }.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        return tracker.reading(lines: sorted, now: now, monologueLimit: monologueLimit)
    }

    // MARK: Incremental tracker

    public struct Tracker: Sendable {
        /// Lines read so far, over the tracker's life (a work counter for tests).
        public private(set) var linesVisited = 0

        private struct Side: Sendable {
            var coveredTo = -Double.infinity
            var total = 0.0
            var seconds: [Double] = []          // speech per whole second, from the settled lines
        }
        private struct Monologue: Sendable {
            var anchor = -Double.infinity       // end of the other side's last line of 3+ words
            var first: Double?                  // start of my first line at or after the anchor
            var lastEnd = -Double.infinity      // end of my latest line at or after the anchor
        }

        private var me = Side(), them = Side()
        private var mono = Monologue()
        private var lastEnd = 0.0
        private var foldedCount = 0
        private var boundary = -Double.infinity

        public init() {}

        private static func words(_ l: LiveTranscriptLine) -> Int { ConversationTurns.wordCount(l.text) }

        /// First index whose start is at or after `value` (`lines` sorted by start).
        private static func lowerBound(_ lines: [LiveTranscriptLine], _ value: Double) -> Int {
            var lo = 0, hi = lines.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if lines[mid].start >= value { hi = mid } else { lo = mid + 1 }
            }
            return lo
        }

        private static func span(_ l: LiveTranscriptLine) -> (Double, Double)? {
            guard l.start.isFinite, l.start < LiveTalkBalance.maxSeconds else { return nil }
            let s = max(0, l.start)
            let e = l.end.isFinite ? min(max(l.end, s), LiveTalkBalance.maxSeconds) : s
            return (s, e)
        }

        /// Add [from, to) of speech to `side`, whole seconds as buckets.
        private static func add(_ side: inout Side, from: Double, to: Double) {
            guard to > from else { return }
            side.total += to - from
            var s = Int(from.rounded(.down))
            let last = Int(to.rounded(.down))
            if side.seconds.count <= last { side.seconds += [Double](repeating: 0, count: last + 1 - side.seconds.count) }
            while s <= last {
                let a = max(from, Double(s)), b = min(to, Double(s + 1))
                if b > a { side.seconds[s] += b - a }
                s += 1
            }
        }

        /// Speech of `side`'s settled buckets in the whole seconds [from, to).
        private static func settledSpeech(_ side: Side, from: Double, to: Double) -> Double {
            guard to > from, !side.seconds.isEmpty else { return 0 }
            let lo = max(0, Int(from.rounded(.up))), hi = min(side.seconds.count, Int(to.rounded(.down)))
            guard hi > lo else { return 0 }
            return side.seconds[lo..<hi].reduce(0, +)
        }

        /// Streams one final or tentative line into the monologue state (lines arrive in start order).
        private static func feed(_ m: inout Monologue, _ l: LiveTranscriptLine, end: Double, final: Bool) {
            switch l.side {
            case .them:
                guard final, words(l) >= LiveTalkBalance.interjectionWords, end > m.anchor else { return }
                m.anchor = end; m.first = nil; m.lastEnd = -.infinity
            case .me:
                guard l.start >= m.anchor else { return }
                m.first = min(m.first ?? l.start, l.start)
                m.lastEnd = max(m.lastEnd, end)
            case .unknown: break
            }
        }

        private mutating func fold(_ l: LiveTranscriptLine) {
            linesVisited += 1
            guard let (s, e) = Self.span(l), Self.words(l) > 0 else { return }
            lastEnd = max(lastEnd, e)
            switch l.side {
            case .me:
                let from = max(s, me.coveredTo)
                if e > from { Self.add(&me, from: from, to: e) }
                me.coveredTo = max(me.coveredTo, e)
            case .them:
                let from = max(s, them.coveredTo)
                if e > from { Self.add(&them, from: from, to: e) }
                them.coveredTo = max(them.coveredTo, e)
            case .unknown: break
            }
            Self.feed(&mono, l, end: e, final: true)
        }

        private mutating func reset() {
            self = Tracker(keeping: linesVisited)
        }

        private init(keeping visited: Int) { linesVisited = visited }

        public mutating func reading(lines: [LiveTranscriptLine], isTentative: (LiveTranscriptLine) -> Bool = { _ in false },
                                     now: Double, monologueLimit: Double = LiveTalkBalance.defaultLimit) -> Reading? {
            // The folded prefix must still be the prefix of the log; if not (a line was added or removed in it), start over.
            if Self.lowerBound(lines, boundary) != foldedCount { reset() }
            let settleBefore = (now.isFinite ? now : (lines.last.map { $0.end.isFinite ? max($0.end, $0.start) : $0.start } ?? 0))
                - LiveTalkBalance.settleSeconds
            // Fold only final lines, up to the first tentative one.
            var newBoundary = settleBefore
            var i = foldedCount
            while i < lines.count, lines[i].start < settleBefore {
                linesVisited += 1
                if isTentative(lines[i]) { newBoundary = lines[i].start; break }
                i += 1
            }
            if newBoundary > boundary {
                let end = Self.lowerBound(lines, newBoundary)
                for j in foldedCount..<max(foldedCount, end) { fold(lines[j]) }
                foldedCount = max(foldedCount, end)
                boundary = newBoundary
            }

            // The tail: everything after the folded lines, read each time.
            var tMe = me, tThem = them
            var tail = mono
            var tailLast = lastEnd
            var tailMeSecs: [(Double, Double)] = [], tailThemSecs: [(Double, Double)] = []
            var idx = foldedCount
            while idx < lines.count {
                let l = lines[idx]
                idx += 1
                linesVisited += 1
                guard let (s, e) = Self.span(l), Self.words(l) > 0 else { continue }
                tailLast = max(tailLast, e)
                let final = !isTentative(l)
                if final {
                    switch l.side {
                    case .me:
                        let from = max(s, tMe.coveredTo)
                        if e > from { tailMeSecs.append((from, e)) }
                        tMe.coveredTo = max(tMe.coveredTo, e)
                    case .them:
                        let from = max(s, tThem.coveredTo)
                        if e > from { tailThemSecs.append((from, e)) }
                        tThem.coveredTo = max(tThem.coveredTo, e)
                    case .unknown: break
                    }
                }
                // My tentative lines count for the monologue (their times only); theirs never do.
                if final || l.side == .me { Self.feed(&tail, l, end: e, final: final) }
            }
            let clock = now.isFinite ? now : tailLast

            func sum(_ spans: [(Double, Double)]) -> Double { spans.reduce(0) { $0 + ($1.1 - $1.0) } }
            let wholeMe = me.total + sum(tailMeSecs), wholeThem = them.total + sum(tailThemSecs)
            guard wholeMe + wholeThem >= LiveTalkBalance.minSpeechSeconds else { return nil }
            let wholeYou = Self.percent(wholeMe, of: wholeMe + wholeThem)

            var youPercent = wholeYou
            var basis = Basis.wholeCall
            if clock > LiveTalkBalance.windowSeconds {
                let from = clock - LiveTalkBalance.windowSeconds
                func clipped(_ spans: [(Double, Double)]) -> Double {
                    spans.reduce(0) { $0 + max(0, min($1.1, clock) - max($1.0, from)) }
                }
                let m = Self.settledSpeech(me, from: from, to: clock) + clipped(tailMeSecs)
                let t = Self.settledSpeech(them, from: from, to: clock) + clipped(tailThemSecs)
                if m + t >= LiveTalkBalance.minSpeechSeconds { youPercent = Self.percent(m, of: m + t); basis = .lastTenMinutes }
            }

            var monologue = 0.0
            if let first = tail.first, clock - tail.lastEnd <= LiveTalkBalance.graceSeconds {
                let length = max(clock, tail.lastEnd) - first
                if length.isFinite, length > 0 { monologue = length }
            }
            return Reading(youPercent: youPercent, themPercent: 100 - youPercent, basis: basis,
                           wholeYouPercent: wholeYou, wholeThemPercent: 100 - wholeYou,
                           monologueSeconds: monologue,
                           isOver: monologue > 0 && monologue >= LiveTalkBalance.clampedLimit(monologueLimit))
        }

        private static func percent(_ part: Double, of whole: Double) -> Int {
            guard whole > 0, part.isFinite else { return 0 }
            return min(100, max(0, Int((part / whole * 100).rounded())))
        }
    }
}
