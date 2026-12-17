// DayMap.swift — a long recording as its conversations, solo talk and silence (docs/superpowers/specs/
// 2026-12-09-day-map-design.md, section 1).
//
// Seen on 8 Dec 2026: one take of 7 h 12 min held three conversations, a short one, two long stretches of the
// owner talking to coding assistants, and lunch. "Was this two meetings?" (`TwoMeetingsSplit`) offers one gap,
// so it cut once, at lunch, and each half mixed a meeting with hours of dictation. Measured on that day and on
// 4 and 7 Dec: silence does not separate such a day (75 quiet gaps of a minute or more, 20 of them over four
// minutes), but how densely people talk does. Conversations had 78-96% of their seconds active, solo
// stretches 3-35%. Of the 14 blocks this rule found on the three days, 12 were conversations by their
// transcripts; the 2 wrong ones were dense dictation that only the transcript exposes (one voice, no
// questions), and one short conversation (7 min, 25% active) was missed. So this rule proposes; the owner
// and the second look after transcription decide.
//
// Pure, like `TwoMeetingsSplit`: input is the once-a-second microphone + system-audio RMS that
// `TwoMeetingsDetector` already collects. Nothing here reads a clock, a file or the audio device.
//
// The rule (`Policy`), and why:
//  1. A take under `minDuration` (60 min) has no map.
//  2. A second is ACTIVE when either channel is over its threshold; thresholds per channel as
//     `TwoMeetingsSplit` rule 4 (`channelThreshold`). No channel with speech = no map. A second nobody
//     measured is active: unknown is never quiet, so it is never where a cut goes.
//  3. DENSITY = share of active seconds in a centred `window` (5 min). A conversation opens where density
//     reaches `open` (50%) and closes where it falls to `close` (25%): two thresholds, so a block does not
//     flicker at a lull.
//  4. A block's edges are then moved to where the talk really starts and stops: outwards over active
//     seconds, at most half a window, until `edgeQuiet` (20 s) without sound. A centred window reaches 50%
//     up to a minute after a conversation began, and that first minute belongs to it.
//  5. Two blocks less than `shortSolo` (2 min) apart are one conversation, and then a conversation lasts at
//     least `minConversation` (5 min): joined first, dropped second.
//  6. Outside conversations: a quiet stretch of `silenceGap` (10 min) or more is SILENCE (a noise of at most
//     `maxBlip` (2 s) does not end it while 80% of it is quiet, as `TwoMeetingsSplit` rule 5); what is left is
//     SOLO when it has `minActive` (20) active seconds, else silence. A solo stretch under `shortSolo`
//     (2 min) beside a conversation is part of that conversation.
//  7. PARTS are what gets cut: one per conversation, one per run of solo. Silence is never a part: it stays
//     with the part before it (the pipeline's `TrailingSilence` trims a silent tail), a silence at the very
//     start with the part after it.
//  8. A CUT goes only in a quiet second, and never inside a conversation: in the longest quiet run within
//     `cutZone` (60 s) of the boundary on the side that is not a conversation, `TwoMeetingsSplit.keepSilence`
//     (10 s) before that run ends (half-way in a shorter run). No quiet second there = no cut: the two parts
//     become one, with the kind of the longer.
//  9. Every part keeps `minPart` (30 s, the `NewMeetingMarks` minimum); a shorter one joins the part before.
// 10. The parts cover the take from 0 to its end with no hole and no overlap.
//
// The numbers were set on three days of one owner and are fields of `Policy` for that reason.

import Foundation

public enum DayMap {

    public enum Kind: String, Codable, Equatable, Sendable { case conversation, solo, silence }

    /// What the rule saw, for drawing: contiguous, covering the take.
    public struct Block: Equatable, Sendable {
        public var kind: Kind
        public var start: Double
        public var end: Double
        public var length: Double { end - start }
        public init(kind: Kind, start: Double, end: Double) { self.kind = kind; self.start = start; self.end = end }
    }

    /// What gets cut: a conversation (its own recording) or solo talk (goes into the day log).
    public struct Part: Equatable, Sendable {
        /// `.conversation` or `.solo`, never `.silence`.
        public var kind: Kind
        public var start: Double
        public var end: Double
        /// Seconds of silence blocks inside this part.
        public var silence: Double
        public var length: Double { end - start }
        public var range: ClosedRange<Double> { start...end }
        public init(kind: Kind, start: Double, end: Double, silence: Double = 0) {
            self.kind = kind; self.start = start; self.end = end; self.silence = silence
        }
    }

    public struct Policy: Equatable, Sendable {
        public var minDuration: TimeInterval = 3600
        public var window: TimeInterval = 300
        public var open = 0.5
        public var close = 0.25
        public var edgeQuiet: TimeInterval = 20
        public var minConversation: TimeInterval = 300
        public var silenceGap: TimeInterval = 600
        public var minActive: TimeInterval = 20
        public var shortSolo: TimeInterval = 120
        public var maxBlip: TimeInterval = 2
        public var minQuietShare = 0.8
        public var cutZone: TimeInterval = 60
        public var minPart: TimeInterval = NewMeetingMarks.minPartSeconds
        public var gate: Float = StereoBalancer.noiseGate
        public var minRange: Float = 4
        public init() {}
    }

    public struct Map: Equatable, Sendable {
        /// Recording time covered by the samples.
        public var duration: Double
        public var blocks: [Block]
        public var parts: [Part]

        public init(duration: Double, blocks: [Block], parts: [Part]) {
            self.duration = duration; self.blocks = blocks; self.parts = parts
        }

        /// Ascending cut points, seconds from the start. N cuts = N + 1 parts.
        public var cuts: [Double] { parts.dropFirst().map(\.start) }

        /// Worth showing: there is something to cut.
        public var hasChoice: Bool { parts.count >= 2 }

        /// The owner's correction: part `index` is the other kind.
        public func relabelling(_ index: Int, as kind: Kind) -> Map {
            guard parts.indices.contains(index), kind != .silence else { return self }
            var copy = self
            copy.parts[index].kind = kind
            return copy
        }

        /// The owner's correction: part `index` and the one before it are one part, with the kind of the longer.
        public func mergingWithPrevious(_ index: Int) -> Map {
            guard index > 0, parts.indices.contains(index) else { return self }
            var copy = self
            let a = parts[index - 1], b = parts[index]
            copy.parts[index - 1] = Part(kind: a.length >= b.length ? a.kind : b.kind, start: a.start, end: b.end,
                                         silence: a.silence + b.silence)
            copy.parts.remove(at: index)
            return copy
        }

        /// The files to write: each conversation alone, in order, and one day log holding every solo range.
        public var outputs: [Output] {
            var result = parts.filter { $0.kind == .conversation }.map { Output(kind: .conversation, ranges: [$0.range]) }
            let solo = parts.filter { $0.kind == .solo }.map(\.range)
            if !solo.isEmpty { result.append(Output(kind: .solo, ranges: solo)) }
            return result.sorted { $0.start < $1.start }
        }

        /// Numbers only, for the activity log.
        public var logLine: String {
            let c = parts.filter { $0.kind == .conversation }, s = parts.filter { $0.kind == .solo }
            func minutes(_ p: [Part]) -> Int { Int((p.reduce(0) { $0 + $1.length - $1.silence } / 60).rounded()) }
            return "Day map of a recording of \(TwoMeetingsSplit.clock(duration)): \(c.count) conversation(s), "
                + "\(minutes(c)) min; \(s.count) solo stretch(es), \(minutes(s)) min; \(cuts.count) cut(s)"
        }
    }

    /// One file of the cut: the ranges of the take it receives, in order.
    public struct Output: Equatable, Sendable {
        public var kind: Kind
        public var ranges: [ClosedRange<Double>]
        public var start: Double { ranges.first?.lowerBound ?? 0 }
        public var seconds: Double { ranges.reduce(0) { $0 + ($1.upperBound - $1.lowerBound) } }
        public init(kind: Kind, ranges: [ClosedRange<Double>]) { self.kind = kind; self.ranges = ranges }
    }

    // MARK: The rule

    public static func map(samples: [TwoMeetingsSplit.Sample], policy: Policy = .init()) -> Map? {
        let duration = samples.reduce(0) { $0 + $1.seconds }
        guard duration >= policy.minDuration, let active = activity(samples, duration: duration, policy: policy) else {
            return nil
        }
        let n = active.count
        var prefix = [Int](repeating: 0, count: n + 1)
        for i in 0..<n { prefix[i + 1] = prefix[i] + (active[i] ? 1 : 0) }
        func activeCount(_ a: Int, _ b: Int) -> Int { prefix[min(n, max(a, b))] - prefix[max(0, min(a, n))] }

        let conversations = conversationSpans(active: active, activeCount: activeCount, policy: policy)

        // Rule 6: what lies between conversations.
        var blocks: [Block] = []
        var cursor = 0
        for c in conversations {
            blocks += rest(from: cursor, to: c.lowerBound, active: active, activeCount: activeCount, policy: policy)
            blocks.append(Block(kind: .conversation, start: Double(c.lowerBound), end: Double(c.upperBound)))
            cursor = c.upperBound
        }
        blocks += rest(from: cursor, to: n, active: active, activeCount: activeCount, policy: policy)
        blocks = absorbingShortSolo(merged(blocks), policy: policy)
        guard !blocks.isEmpty else { return nil }
        blocks[blocks.count - 1].end = duration   // the fraction of a second after the last whole one

        let parts = cutParts(blocks: blocks, active: active, duration: duration, policy: policy)
        return Map(duration: duration, blocks: blocks, parts: parts)
    }

    /// Rule 2: one flag per whole second of the take, or nil when no channel carries speech.
    static func activity(_ samples: [TwoMeetingsSplit.Sample], duration: Double, policy: Policy) -> [Bool]? {
        let mic = TwoMeetingsSplit.channelThreshold(samples, gate: policy.gate, minRange: policy.minRange, \.mic)
        let system = TwoMeetingsSplit.channelThreshold(samples, gate: policy.gate, minRange: policy.minRange, \.system)
        guard mic != nil || system != nil else { return nil }
        let n = Int(duration.rounded(.down))
        var active = [Bool](repeating: true, count: n)
        var t = 0.0, index = 0
        for second in 0..<n {
            let middle = Double(second) + 0.5
            while index < samples.count - 1, t + samples[index].seconds <= middle {
                t += samples[index].seconds
                index += 1
            }
            let s = samples[index]
            let quiet = s.measured && (mic.map { s.mic < $0 } ?? true) && (system.map { s.system < $0 } ?? true)
            active[second] = !quiet
        }
        return active
    }

    /// Rules 3-5: half-open second ranges of the conversations, ascending, not touching.
    private static func conversationSpans(active: [Bool], activeCount: (Int, Int) -> Int,
                                          policy: Policy) -> [Range<Int>] {
        let n = active.count, half = max(1, Int(policy.window / 2)), edgeQuiet = max(1, Int(policy.edgeQuiet))
        func density(_ i: Int) -> Double {
            let a = max(0, i - half), b = min(n, i + half)
            return b > a ? Double(activeCount(a, b)) / Double(b - a) : 0
        }
        var raw: [Range<Int>] = []
        var openedAt: Int?
        for i in 0..<n {
            let d = density(i)
            if openedAt == nil, d >= policy.open { openedAt = i }
            else if let s = openedAt, d <= policy.close { raw.append(s..<i); openedAt = nil }
        }
        if let s = openedAt { raw.append(s..<n) }

        var spans: [Range<Int>] = []
        for (k, span) in raw.enumerated() {
            guard let first = span.first(where: { active[$0] }), let last = span.last(where: { active[$0] }) else { continue }
            // Rule 4: outwards over talk, until `edgeQuiet` without sound, at most half a window.
            let floor = max(spans.last?.upperBound ?? 0, first - half)
            let ceiling = min(k + 1 < raw.count ? raw[k + 1].lowerBound : n, last + 1 + half)
            var start = first, quiet = 0, i = first - 1
            while i >= floor, quiet < edgeQuiet {
                if active[i] { start = i; quiet = 0 } else { quiet += 1 }
                i -= 1
            }
            var end = last + 1
            quiet = 0; i = last + 1
            while i < ceiling, quiet < edgeQuiet {
                if active[i] { end = i + 1; quiet = 0 } else { quiet += 1 }
                i += 1
            }
            // Two blocks a short lull apart are one conversation; joined BEFORE the short ones are dropped
            // (the order pyannote's `Binarize` uses), so two halves of four minutes are not both lost.
            if let i = spans.indices.last, Double(start - spans[i].upperBound) < policy.shortSolo {
                spans[i] = spans[i].lowerBound..<max(end, spans[i].upperBound)
            } else if end > start {
                spans.append(start..<end)
            }
        }
        return spans.filter { Double($0.count) >= policy.minConversation }
    }

    /// Rule 6 for one stretch outside conversations.
    private static func rest(from: Int, to: Int, active: [Bool], activeCount: (Int, Int) -> Int,
                             policy: Policy) -> [Block] {
        guard to > from else { return [] }
        // Quiet runs, joined across short noises while the joined stretch stays quiet enough.
        var silences: [Range<Int>] = []
        let runs = quietRuns(from: from, to: to, active: active)
        var i = 0
        while i < runs.count {
            var j = i, quiet = runs[i].count
            while j + 1 < runs.count, Double(runs[j + 1].lowerBound - runs[j].upperBound) <= policy.maxBlip {
                let joined = runs[j + 1].upperBound - runs[i].lowerBound
                guard Double(quiet + runs[j + 1].count) >= policy.minQuietShare * Double(joined) else { break }
                j += 1
                quiet += runs[j].count
            }
            let stretch = runs[i].lowerBound..<runs[j].upperBound
            if Double(stretch.count) >= policy.silenceGap { silences.append(stretch) }
            i = j + 1
        }
        var blocks: [Block] = []
        var cursor = from
        func other(_ a: Int, _ b: Int) {
            guard b > a else { return }
            let kind: Kind = Double(activeCount(a, b)) >= policy.minActive ? .solo : .silence
            blocks.append(Block(kind: kind, start: Double(a), end: Double(b)))
        }
        for s in silences {
            other(cursor, s.lowerBound)
            blocks.append(Block(kind: .silence, start: Double(s.lowerBound), end: Double(s.upperBound)))
            cursor = s.upperBound
        }
        other(cursor, to)
        return blocks
    }

    private static func quietRuns(from: Int, to: Int, active: [Bool]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start: Int?
        for i in max(0, from)..<min(active.count, max(from, to)) {
            if !active[i] { if start == nil { start = i } }
            else if let s = start { runs.append(s..<i); start = nil }
        }
        if let s = start { runs.append(s..<min(active.count, to)) }
        return runs
    }

    private static func merged(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        for b in blocks where b.end > b.start {
            if let i = result.indices.last, result[i].kind == b.kind { result[i].end = b.end } else { result.append(b) }
        }
        return result
    }

    /// Rule 6, last sentence.
    private static func absorbingShortSolo(_ blocks: [Block], policy: Policy) -> [Block] {
        var result = blocks
        for i in result.indices where result[i].kind == .solo && result[i].length < policy.shortSolo {
            let before = i > 0 && result[i - 1].kind == .conversation
            let after = i + 1 < result.count && result[i + 1].kind == .conversation
            if before || after { result[i].kind = .conversation }
        }
        return merged(result)
    }

    /// Rules 7-10.
    private static func cutParts(blocks: [Block], active: [Bool], duration: Double, policy: Policy) -> [Part] {
        // Rule 7: nominal parts; a silence goes with the part before it.
        struct Draft { var kind: Kind; var start: Double; var end: Double; var silence: Double
                       var firstSound: Double; var boundaryAfterSilence: Bool
                       /// Silence after this part's own sound (a leading silence of the take is not one).
                       var trailingSilence = 0.0 }
        var drafts: [Draft] = []
        var leadingSilence = 0.0
        for b in blocks {
            if b.kind == .silence {
                if let i = drafts.indices.last { drafts[i].end = b.end; drafts[i].silence += b.length; drafts[i].trailingSilence += b.length }
                else { leadingSilence += b.length }
                continue
            }
            if let i = drafts.indices.last, drafts[i].kind == .solo, b.kind == .solo {
                drafts[i].end = b.end
                continue
            }
            let afterSilence = drafts.last.map { $0.trailingSilence > 0 && $0.end == b.start } ?? false
            drafts.append(Draft(kind: b.kind, start: drafts.isEmpty ? 0 : b.start, end: b.end,
                                silence: drafts.isEmpty ? leadingSilence : 0, firstSound: b.start,
                                boundaryAfterSilence: afterSilence))
        }
        guard !drafts.isEmpty else { return [Part(kind: .solo, start: 0, end: duration, silence: leadingSilence)] }
        drafts[drafts.count - 1].end = duration

        // Rule 8: one cut per boundary, or none.
        var parts = [Part(kind: drafts[0].kind, start: 0, end: drafts[0].end, silence: drafts[0].silence)]
        func join(_ d: Draft) {
            let i = parts.count - 1
            let longer = parts[i].length >= d.end - d.start ? parts[i].kind : d.kind
            parts[i] = Part(kind: longer, start: parts[i].start, end: d.end, silence: parts[i].silence + d.silence)
        }
        for k in 1..<max(1, drafts.count) {
            let left = drafts[k - 1], right = drafts[k]
            let boundary = right.firstSound
            // The side that is a conversation is closed to the cut; a silence between its sound and the boundary is
            // open. A silence at the START of the take is not one: it once opened the conversation's last minute.
            let leftOpen = left.kind != .conversation || right.boundaryAfterSilence || left.trailingSilence > 0
            let lo = leftOpen ? max(boundary - policy.cutZone, parts[parts.count - 1].start) : boundary
            let hi = right.kind != .conversation ? min(boundary + policy.cutZone, right.end) : boundary
            let zone = quietRuns(from: Int(lo.rounded(.down)), to: Int(hi.rounded(.up)), active: active)
            // A run that touches the zone is taken whole: it cannot reach into a conversation, whose edges are sound.
            let whole = zone.map { wholeRun($0, active: active) }
            guard let run = whole.max(by: { $0.count < $1.count }) else { join(right); continue }
            let cut = Double(run.upperBound) - min(TwoMeetingsSplit.keepSilence, Double(run.count) / 2)
            // Belt and braces for "never inside a conversation": whatever the zone, a cut in a conversation block is no cut.
            guard !blocks.contains(where: { $0.kind == .conversation && cut > $0.start && cut < $0.end }) else { join(right); continue }
            let i = parts.count - 1
            // Rule 9.
            guard cut - parts[i].start >= policy.minPart, right.end - cut >= policy.minPart else { join(right); continue }
            parts[i].end = cut
            parts.append(Part(kind: right.kind, start: cut, end: right.end, silence: right.silence))
        }
        return parts
    }

    private static func wholeRun(_ run: Range<Int>, active: [Bool]) -> Range<Int> {
        var a = run.lowerBound, b = run.upperBound
        while a > 0, !active[a - 1] { a -= 1 }
        while b < active.count, !active[b] { b += 1 }
        return a..<b
    }

    // MARK: The window's words

    /// "10:06-10:29" for a part of a take that began at `takeStart`.
    public static func clockRange(_ part: Part, takeStart: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm"
        return f.string(from: takeStart.addingTimeInterval(part.start)) + "-"
            + f.string(from: takeStart.addingTimeInterval(part.end))
    }

    public static func minutes(_ seconds: Double) -> String { "\(max(1, Int((seconds / 60).rounded()))) min" }
}
