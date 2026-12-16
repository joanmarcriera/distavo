// LiveEchoFilter.swift — which "me" lines of the live log are only the room echo of a "them" line. Spec:
// docs/live-assist.md ("Echo suppression").
//
// The recorder keeps two sides: the microphone ("me") and the system audio ("them"). With the call on the
// laptop speakers the microphone also hears the other side, a moment later, so the same sentence is
// transcribed twice: once as "them" and once as "me". Left alone, every line of the panel is doubled, "Catch me
// up" and "Ask" read everything twice, and the owner seems to repeat the other side.
//
// The rule (pure, deterministic, no model). A "me" line is an echo when some "them" line (or the "them" lines
// near it taken together, for a source sentence that the transcriber cut in two) satisfies ALL of:
//  - Time: the two overlap or are at most `maxGapSeconds` (3 s) apart, and the "them" line did not start more
//    than `causalSlackSeconds` (2 s) after the "me" line did: an echo cannot come before what it echoes. The
//    owner repeating a sentence BEFORE the other side says it is the owner talking.
//  - Size: both have at least `minWords` (3) words. Shorter lines ("yes", "right", "ok thanks") are never
//    judged: they are too common to tell an echo from a reply.
//  - Words: the longest common subsequence of their words (case, punctuation and diacritics ignored: "Què" =
//    "que", an apostrophe or a Catalan middle dot is a word boundary) divided by the word count of the SHORTER
//    line is at least `minSimilarity` (0.8). A partial echo (the microphone caught half the sentence) passes.
//  - Nothing on top: the "me" words that are NOT part of that common subsequence are fewer than `maxExtraShare`
//    (30%) of the "me" line's words. The owner who repeats the sentence and adds their own words has talked.
//  The combined "them" text is tried only for a "me" line of 4 words or more, so loose subsequences of several
//  short lines cannot hide a short reply.
//
// Only a "me" line can be hidden. A "them" line and an "unknown" line never are, and a "me" line is never judged
// against another "me" line, so the decision about one line does not depend on the other "me" lines: hiding is
// idempotent. Nothing is stored: the decision is a function of the lines, computed again every time (the live
// feed calls it after each update), so a line the transcriber revises is judged again and can come back.

import Foundation

public enum LiveEchoFilter {
    public static let maxGapSeconds = 3.0
    public static let causalSlackSeconds = 2.0
    public static let minWords = 3
    public static let combinedMinWords = 4
    public static let minSimilarity = 0.8
    public static let maxExtraShare = 0.3

    /// Lowercase words, diacritics folded; everything that is not a letter or a digit separates words.
    public static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map { String($0) }
    }

    /// Length of the longest common subsequence of two word lists.
    static func lcs(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: b.count + 1)
        var cur = prev
        for x in a {
            for (j, y) in b.enumerated() {
                cur[j + 1] = x == y ? prev[j] + 1 : max(prev[j + 1], cur[j])
            }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// Common words (in order) over the word count of the shorter line; 0 when either is empty.
    public static func similarity(_ a: [String], _ b: [String]) -> Double {
        let shorter = min(a.count, b.count)
        guard shorter > 0 else { return 0 }
        return Double(lcs(a, b)) / Double(shorter)
    }

    /// The word-level test (the time test is the caller's).
    static func isEcho(me: [String], of them: [String], minimumMe: Int = minWords) -> Bool {
        guard me.count >= minimumMe, them.count >= minWords else { return false }
        let common = lcs(me, them)
        // Integer arithmetic: no rounding at exactly 0.8 or exactly 30%.
        guard common * 10 >= min(me.count, them.count) * 8 else { return false }
        return (me.count - common) * 10 < me.count * 3
    }

    /// Indices (into `lines`) of the "me" lines that echo a "them" line. `lines` need not be sorted.
    public static func echoIndices(in lines: [LiveTranscriptLine]) -> Set<Int> {
        struct Source { let index: Int; let start: Double; let end: Double; let words: [String] }
        var sources: [Source] = []
        for (i, l) in lines.enumerated() where l.side == .them {
            let w = words(l.text)
            if w.count >= 1 { sources.append(Source(index: i, start: l.start, end: l.end, words: w)) }
        }
        guard !sources.isEmpty else { return [] }
        sources.sort { $0.start < $1.start }
        let longest = sources.map { $0.end - $0.start }.max() ?? 0

        var echoes = Set<Int>()
        for (i, m) in lines.enumerated() where m.side == .me {
            let mine = words(m.text)
            guard mine.count >= minWords else { continue }
            // Candidates start in [m.start - gap - longest, m.start + slack] and end no earlier than m.start - gap.
            let lowest = m.start - maxGapSeconds - longest
            var lo = 0, hi = sources.count
            while lo < hi { let mid = (lo + hi) / 2; if sources[mid].start < lowest { lo = mid + 1 } else { hi = mid } }
            var near: [Source] = []
            var k = lo
            while k < sources.count, sources[k].start <= m.start + causalSlackSeconds {
                let s = sources[k]
                let gap = max(m.start - s.end, s.start - m.end)
                if gap <= maxGapSeconds { near.append(s) }
                k += 1
            }
            if near.contains(where: { isEcho(me: mine, of: $0.words) }) {
                echoes.insert(i)
            } else if near.count > 1,
                      isEcho(me: mine, of: near.flatMap(\.words), minimumMe: combinedMinWords) {
                echoes.insert(i)
            }
        }
        return echoes
    }

    /// `lines` without the echoes, in the same order.
    public static func filtered(_ lines: [LiveTranscriptLine]) -> [LiveTranscriptLine] {
        let echoes = echoIndices(in: lines)
        guard !echoes.isEmpty else { return lines }
        return lines.enumerated().filter { !echoes.contains($0.offset) }.map(\.element)
    }
}
