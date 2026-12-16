// VoiceRecordQuality.swift — is what a day heard of one voice enough to remember it well? (docs/superpowers/
// specs/2026-12-09-day-map-design.md, amendment part C.)
//
// After a day's conversations are transcribed, "Check Voices Across These Conversations" finds the same voice
// in several of them (`VoiceReview.group`). Before the owner ticks "Remember this voice", this says whether
// the day's samples make a good voice record, with the numbers, in one plain sentence (`Verdict.line`, no names).
// Nothing is stored here or anywhere because of it: it only informs the tick. Pure and dependency-free.
//
// The input is ONE voice: one `Sample` per conversation (the voice's seconds of speech in that conversation
// and its voice embedding there). The three bars (`Policy`), and where they come from:
//  - speech in at least `minConversations` (2) conversations: omi's "recurring voice" appears only when a
//    candidate has entries from two different conversations, and it keeps one contribution per conversation;
//  - at least `minSecondsEach` (30 s) in each: omi lets a cluster teach only from 30 s of evidence;
//  - every pair of per-conversation samples at `minPairSimilarity` (0.65) cosine similarity or more: omi
//    refuses to enrol when any two clips are more than 0.35 apart (a cosine DISTANCE, `MAX_DISTANCE`; 0.65
//    similarity is the same bar). If any pair is under it the samples may be two people, and nothing should be
//    averaged into one voice.
// FluidAudio's own bars are looser and of another kind: it assigns a segment to a known speaker below a
// distance of 0.65 (a similarity of only 0.35: its 0.65 is a distance, ours a similarity, so the two numbers
// must not be read as the same bar), updates a speaker below 0.45, and enrols from a finished diarisation
// (`cleanEmbeddingsBySpeaker`) with at least 2 chunks, 4 s of clean speech and every chunk within 0.5 of the
// medoid. Ours are stricter, taken from omi, because a stored voice is biometric data and a wrong one is
// worse than none.
// THESE ARE OTHER PROJECTS' NUMBERS, set for other embedding models than ours (omi's own comment calls its
// table an operating point for its model). They are NOT yet checked on the owner's recordings: until they
// are, treat the verdict as advice, not as a measurement. Our own matching bar (0.60 similarity, 0.10 margin,
// `VoiceProfileStore`) was checked on synthetic voices and on 15 recordings without ground truth.
//
// Rules (each pinned by `VoiceRecordQualityTests`):
//  - A sample whose vector is empty, all zero, has a non-finite component (`VoiceProfileStore.normalised` says
//    no), or has a different length from the others (the most common length wins, ties by first seen) is
//    IGNORED and counted in `ignored`: it is not a conversation and sets no minimum. Two samples of one
//    conversation (`base`) count once, the one with more seconds, and the other is counted in `ignored` too.
//  - Seconds that are not finite or are negative count as none.
//  - Similarity is `VoiceProfileStore.cosine` of the normalised vectors, over every pair. The comparison with
//    the bar allows 1e-6 for the Float arithmetic, and the sentence shows the lowest value rounded DOWN to
//    two decimals, so it never reads as the bar it failed.
//  - Level: `.inconsistent` when any pair is under the bar (this comes first: shortness may be only a thin
//    record, a disagreement may be two people); `.thin` when there are fewer conversations than asked or any
//    has fewer seconds than asked; `.good` otherwise. Zero usable samples is `.thin`.
//  - `leastSeconds` is the shortest usable sample (0 with none); `lowestPairSimilarity` is nil with fewer than
//    two usable samples.

import Foundation

public enum VoiceRecordQuality {

    /// What one conversation heard of the voice.
    public struct Sample: Equatable, Sendable {
        /// The conversation (its recording base name). Never put in a sentence.
        public var base: String
        /// Seconds of this voice's speech in that conversation.
        public var seconds: Double
        public var embedding: [Float]
        public init(base: String, seconds: Double, embedding: [Float]) {
            self.base = base; self.seconds = seconds; self.embedding = embedding
        }
    }

    public struct Policy: Equatable, Sendable {
        public var minConversations = 2
        public var minSecondsEach: Double = 30
        public var minPairSimilarity: Double = 0.65
        public init() {}
    }

    public enum Level: String, Equatable, Sendable { case good, thin, inconsistent }

    public struct Verdict: Equatable, Sendable {
        public var level: Level
        /// Usable conversations.
        public var conversations: Int
        /// The shortest usable sample, 0 with none.
        public var leastSeconds: Double
        public var lowestPairSimilarity: Double?
        /// Samples left out: unusable vectors, other lengths, second samples of one conversation.
        public var ignored: Int
        /// One plain sentence with the numbers and no names.
        public var line: String
    }

    // MARK: Assessing

    public static func assess(_ samples: [Sample], policy: Policy = Policy()) -> Verdict {
        struct Usable { var base: String; var seconds: Double; var unit: [Float] }
        var usable: [Usable] = []
        for s in samples {
            guard let unit = VoiceProfileStore.normalised(s.embedding) else { continue }
            usable.append(Usable(base: s.base, seconds: s.seconds.isFinite && s.seconds > 0 ? s.seconds : 0, unit: unit))
        }
        // One embedding length: the most common, ties by first seen.
        var lengths: [Int: Int] = [:]
        for u in usable { lengths[u.unit.count, default: 0] += 1 }
        if let top = lengths.values.max(), let first = usable.first(where: { lengths[$0.unit.count] == top }) {
            usable = usable.filter { $0.unit.count == first.unit.count }
        }
        // One sample per conversation: the one with more seconds.
        var kept: [Usable] = []
        for u in usable {
            if let i = kept.firstIndex(where: { $0.base == u.base }) {
                if u.seconds > kept[i].seconds { kept[i] = u }
            } else {
                kept.append(u)
            }
        }
        let ignored = samples.count - kept.count

        var lowest: Double?
        for i in kept.indices {
            for j in kept.indices where j > i {
                let sim = Double(VoiceProfileStore.cosine(kept[i].unit, kept[j].unit))
                lowest = min(lowest ?? sim, sim)
            }
        }
        let least = kept.map(\.seconds).min() ?? 0
        let slack = 1e-6
        let count = kept.count

        let level: Level
        if let low = lowest, low < policy.minPairSimilarity - slack {
            level = .inconsistent
        } else if count < policy.minConversations || count == 0 || least < policy.minSecondsEach {
            level = .thin
        } else {
            level = .good
        }
        let line = sentence(level: level, count: count, least: least, lowest: lowest, policy: policy)
        return Verdict(level: level, conversations: count, leastSeconds: least, lowestPairSimilarity: lowest,
                       ignored: ignored, line: line)
    }

    // MARK: The sentence

    private static func sentence(level: Level, count: Int, least: Double, lowest: Double?, policy: Policy) -> String {
        let seconds = Int(least.rounded(.down))
        let heard = count == 1 ? "one conversation" : "\(count) conversations"
        switch level {
        case .inconsistent:
            return "The samples disagree (lowest \(twoDecimals(lowest ?? 0))): these may be two people."
        case .good:
            let each = count == 1 ? "at least \(seconds) s" : "at least \(seconds) s in each"
            let agree = lowest.map { ", samples agree (lowest \(twoDecimals($0)))" } ?? ""
            return "Heard in \(heard), \(each)\(agree): a good voice record."
        case .thin:
            if count == 0 { return "No usable voice sample: nothing to remember yet." }
            if count < policy.minConversations {
                if count == 1 { return "Heard in one conversation only: a guess until it is heard again." }
                return "Heard in \(count) conversations, fewer than the \(policy.minConversations) asked: a guess until it is heard again."
            }
            return "Heard in \(heard), but only \(seconds) s in the shortest "
                + "(\(Int(policy.minSecondsEach.rounded(.down))) s asked): a thin voice record."
        }
    }

    /// Rounded DOWN to two decimals ("0.6495" is "0.64"), with the Float noise of the cosine absorbed.
    private static func twoDecimals(_ x: Double) -> String {
        let hundredths = (max(-1, min(1, x)) * 100 + 1e-4).rounded(.down)
        return String(format: "%.2f", hundredths / 100)
    }
}
