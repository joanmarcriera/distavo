// SpeakerBands.swift — who spoke when, as one lane per speaker, for drawing (docs/superpowers/specs/
// 2026-12-09-day-map-design.md, amendment part B).
//
// The day window shows, for every conversation of a day, a band like the one in Teams' recap: a row per
// speaker with a bar wherever that speaker talks. This file is the arithmetic behind it. Pure and
// dependency-free: timed segments in (`TranscriptSegments.Segment`), lanes of bars and colour numbers out.
// Nothing here draws, reads a file or knows a window; the app target only renders `Bands`.
//
// Products that document such a view (Teams, Gong) use a row per speaker, but none documents how they merge
// or cap, so these are our calls, each pinned by `SpeakerBandsTests`:
// - A segment with no speaker (nil, blank, or the engine's `SPEAKER_UNKNOWN`) is ignored, and so is a segment
//   whose times are not finite, negative, absurd (`TranscriptSegments.sanitised`) or whose end is not after
//   its start. The recording's length, when it is not given, is the end of the last segment that survives
//   those time checks, speaker or not: a trailing stretch nobody could be named for is still recording time.
// - One speaker's segments closer than `joinGap` (1 s; screenpipe joins under 0.75 s) are one bar, and
//   overlapping ones are merged. A gap of exactly `joinGap` is not "closer": two bars.
// - TALK TIME is the union of the speaker's own segment intervals (as `ConversationStats`), not the length of
//   the bars: a joined gap is not talk. SHARE is a lane's talk over the sum of every speaker's talk, so people
//   who talk over each other keep their own time and the shares add up to 1.
// - Lanes are ordered by talk time, longest first; a tie goes to whoever spoke first.
// - At most `maxLanes` lanes (never fewer than 2: a limit of 1 would leave nothing but "Others"). A speaker
//   with under `minTalk` (10 s, as `ConversationStats`) of talk and everyone past `maxLanes - 1` lanes are
//   folded into ONE last lane, "Others": its bars are the merged bars of everyone folded, its talk time is
//   their talk times added up (so the shares still add up to 1). Folding never leaves "Others" alone: when
//   every speaker is under `minTalk` nobody is folded for that reason (the lane limit still applies).
//
// Colours. The palette is Okabe-Ito (eight colours that stay apart for most colour-blind readers); its black is
// kept last, so a window that wants to avoid black on a dark background can skip index 7 first. "Others" is
// always one fixed grey, index 8, outside the eight.
// - A NAMED speaker keeps one colour in every conversation of every day: `stableColourIndex(name)` is FNV-1a 64
//   over the UTF-8 of the name (trimmed, whitespace runs collapsed, a trailing "(me)" dropped as
//   `VoiceRecognition.isOwner` does, NFC, case-folded), modulo 8. Swift's
//   `hashValue` is seeded per process and would give a new colour at every launch, so it is not used; the
//   values are pinned in the tests so the hash can never change silently.
// - What is a name: anything that is not an engine label (`SPEAKER_nn`; the channel-labelled recordings use the
//   same labels, owner `SPEAKER_00`). Only speakers that have a lane count.
// - Two named people on one index: the one with more talk keeps it; the other takes the next index upwards (with
//   wrap-around) that nobody in the conversation holds. A named person's own index is never taken from them by a
//   bumped one (the bumped step in after everyone has their own).
// - Unnamed speakers take the lowest palette indexes that no named speaker in this conversation uses, in lane
//   order. With more unnamed lanes than free indexes the free ones are reused in turn.
//
// `Bands.bins(lane:count:)` is for a recording drawn in fewer pixels than it has seconds (an 8 h take in a
// few hundred): the share of each of `count` equal slices of the whole recording that the lane's bars cover.

import Foundation

public enum SpeakerBands {

    public static let othersLabel = "Others"

    /// Okabe-Ito, black last. A band that must avoid black takes indexes 0-6 first.
    public static let palette: [(name: String, hex: String)] = [
        (name: "orange", hex: "E69F00"),
        (name: "sky blue", hex: "56B4E9"),
        (name: "bluish green", hex: "009E73"),
        (name: "yellow", hex: "F0E442"),
        (name: "blue", hex: "0072B2"),
        (name: "vermillion", hex: "D55E00"),
        (name: "reddish purple", hex: "CC79A7"),
        (name: "black", hex: "000000"),
    ]
    /// The fixed colour index of "Others": one past the palette.
    public static let othersColourIndex = 8
    static let othersColour: (name: String, hex: String) = (name: "grey", hex: "999999")

    /// The colour of an index: a palette entry, else (the index of "Others", or anything out of range) the grey.
    public static func colour(at index: Int) -> (name: String, hex: String) {
        palette.indices.contains(index) ? palette[index] : othersColour
    }

    public struct Lane: Equatable, Sendable {
        /// The speaker's label as the transcript carries it, or "Others".
        public var label: String
        public var talkSeconds: Double
        /// 0...1 of the sum of every speaker's talk time.
        public var share: Double
        /// Disjoint, ascending, in seconds from the start of the recording.
        public var bars: [ClosedRange<Double>]
        /// Index into `palette`, or `othersColourIndex`.
        public var colourIndex: Int
        public var isOthers: Bool
    }

    public struct Bands: Equatable, Sendable {
        /// Seconds the drawing spans.
        public var duration: Double
        public var lanes: [Lane]

        /// For each of `count` equal slices of `0...duration`, the share (0...1) of the slice that lane `lane`'s
        /// bars cover. Empty for a lane that does not exist, a count under 1, or a recording of no length.
        public func bins(lane: Int, count: Int) -> [Double] {
            guard lanes.indices.contains(lane), count >= 1, duration > 0 else { return [] }
            let width = duration / Double(count)
            var out = [Double](repeating: 0, count: count)
            for bar in lanes[lane].bars {
                let first = max(0, min(count - 1, Int((bar.lowerBound / width).rounded(.down))))
                let last = max(0, min(count - 1, Int((bar.upperBound / width).rounded(.down))))
                for i in first...last {
                    let lo = Double(i) * width, hi = lo + width
                    let covered = min(hi, bar.upperBound) - max(lo, bar.lowerBound)
                    if covered > 0 { out[i] += covered / width }
                }
            }
            return out.map { min(1, $0) }
        }
    }

    // MARK: Building

    public static func build(segments: [TranscriptSegments.Segment], duration: Double?, maxLanes: Int = 6,
                             joinGap: Double = 1.0, minTalk: Double = 10) -> Bands {
        let clean = TranscriptSegments(segments: segments).sanitised().segments.filter { $0.end > $0.start }
        let lastEnd = clean.map(\.end).max() ?? 0
        let length: Double
        if let d = duration, d.isFinite, d > 0 { length = max(d, lastEnd) } else { length = lastEnd }

        // Per speaker, in order of first appearance.
        var order: [String] = []
        var spans: [String: [(start: Double, end: Double)]] = [:]
        for s in clean.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }) {
            let label = TranscriptCleaner.normaliseSpace(s.speaker ?? "")
            if label.isEmpty || label == "SPEAKER_UNKNOWN" { continue }
            if spans[label] == nil { order.append(label) }
            spans[label, default: []].append((s.start, s.end))
        }
        guard !order.isEmpty else { return Bands(duration: length, lanes: []) }

        struct Speaker { var label: String; var talk: Double; var first: Int; var spans: [(start: Double, end: Double)] }
        var speakers = order.enumerated().map { i, label in
            Speaker(label: label, talk: union(spans[label]!, gap: 0).reduce(0) { $0 + $1.upperBound - $1.lowerBound },
                    first: i, spans: spans[label]!)
        }
        speakers.sort { $0.talk != $1.talk ? $0.talk > $1.talk : $0.first < $1.first }

        // What stays a lane and what is folded.
        let limit = max(2, maxLanes)
        let loud = speakers.filter { $0.talk >= minTalk }
        let candidates = loud.isEmpty ? speakers : loud
        let quiet = loud.isEmpty ? [] : speakers.filter { $0.talk < minTalk }
        var kept = candidates
        var folded = quiet
        if kept.count + (folded.isEmpty ? 0 : 1) > limit {
            let room = limit - 1
            folded = Array(kept.dropFirst(room)) + folded
            kept = Array(kept.prefix(room))
        }

        let total = speakers.reduce(0) { $0 + $1.talk }
        var lanes: [Lane] = kept.map { sp in
            Lane(label: sp.label, talkSeconds: sp.talk, share: total > 0 ? sp.talk / total : 0,
                 bars: union(sp.spans, gap: joinGap), colourIndex: 0, isOthers: false)
        }
        if !folded.isEmpty {
            let talk = folded.reduce(0) { $0 + $1.talk }
            lanes.append(Lane(label: othersLabel, talkSeconds: talk, share: total > 0 ? talk / total : 0,
                              bars: union(folded.flatMap(\.spans), gap: joinGap), colourIndex: othersColourIndex,
                              isOthers: true))
        }
        assignColours(&lanes)
        return Bands(duration: length, lanes: lanes)
    }

    /// Spans sorted and merged where they overlap or lie closer than `gap` apart.
    static func union(_ spans: [(start: Double, end: Double)], gap: Double) -> [ClosedRange<Double>] {
        var out: [ClosedRange<Double>] = []
        for s in spans.sorted(by: { $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end }) {
            if let last = out.last, s.start - last.upperBound < gap || s.start <= last.upperBound {
                out[out.count - 1] = last.lowerBound...max(last.upperBound, s.end)
            } else {
                out.append(s.start...s.end)
            }
        }
        return out
    }

    // MARK: Colours

    /// 0...7 for a name, the same on every launch and every Mac (see the header).
    public static func stableColourIndex(_ name: String) -> Int {
        var plain = TranscriptCleaner.normaliseSpace(name)
        if plain.lowercased().hasSuffix("(me)") {                // "Marc (me)" is Marc (`VoiceRecognition.isOwner`)
            plain = TranscriptCleaner.normaliseSpace(String(plain.dropLast(4)))
        }
        let key = plain.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: nil)
        return Int(DistavoState.fnv1a64(key) % UInt64(palette.count))
    }

    private static func assignColours(_ lanes: inout [Lane]) {
        let count = palette.count
        let named = lanes.indices.filter { !lanes[$0].isOthers && !VoiceRecognition.isLabel(lanes[$0].label) }
        var held = Set<Int>()
        var lost: [Int] = []
        for i in named {                                   // lane order = most talk first, so it wins a tie
            let want = stableColourIndex(lanes[i].label)
            if held.contains(want) { lost.append(i) } else { held.insert(want); lanes[i].colourIndex = want }
        }
        for i in lost {
            var index = stableColourIndex(lanes[i].label)
            for _ in 0..<count {
                index = (index + 1) % count
                if !held.contains(index) { break }
            }
            held.insert(index)                             // all eight taken: shares the last one tried
            lanes[i].colourIndex = index
        }
        let free = (0..<count).filter { !held.contains($0) }
        var next = 0
        for i in lanes.indices where !lanes[i].isOthers && VoiceRecognition.isLabel(lanes[i].label) {
            lanes[i].colourIndex = free.isEmpty ? next % count : free[next % free.count]
            next += 1
        }
    }
}
