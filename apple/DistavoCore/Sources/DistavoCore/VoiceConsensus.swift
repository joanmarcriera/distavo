// VoiceConsensus.swift — one voice sample out of several short stretches, or "this is not one voice".
//
// Why: on 2026-12-16 the owner's own recordings showed two faults of the old rule (the mean of the longest
// turns, up to 30 s). (1) The longest turn of a speaker is often mostly silence (measured: 126 s with 9 words,
// 895 s with 6), so the sample was one of room noise: the owner scored 0.28 against their own voice in a
// meeting where 24 other stretches score 0.94. (2) A label that holds several people still gave a mean, which
// could be named or remembered as one of them. `VoiceSampler` now takes many short stretches spread over the
// recording; this file joins them.
//
// Rule: the stretch that most others agree with (cosine >= `agreement`) is the centre; the sample is the mean
// of the stretches that agree with it. With `minToJudge` stretches or more, fewer than `minShare` agreeing
// means the label is more than one voice (or noise): there is no sample. Checked on 86 of the owner's
// recordings (286 labels): the same name as before for 109 labels, 17 more speakers named, one existing name
// contradicted, 37 labels refused, nearly all in recordings whose parts were joined by talk time. The names
// compared with were mostly voice guesses, so that is agreement, not proven accuracy.
//
// The engine returns an EMPTY vector for a label that was refused: `VoiceProfileStore.normalised` rejects it,
// so it is never matched, remembered, grouped or joined, and `VoiceRecognition.relabel` can tell "several
// voices" from "no sample". Pure.

import Foundation

extension String {
    /// Words in the text, also in scripts written without spaces (Thai, Japanese, Chinese).
    var spokenWordCount: Int {
        var n = 0
        enumerateSubstrings(in: startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in n += 1 }
        return n
    }
}

public enum VoiceConsensus {
    /// Two stretches of one person rarely score under this; two people rarely over it.
    public static let agreement: Float = 0.45
    public static let minShare = 0.6
    /// Under this many stretches there is too little to say "several voices".
    public static let minToJudge = 4

    public enum Outcome: Equatable, Sendable {
        case voice([Float])
        case severalVoices
        case none
    }

    public static func combine(_ stretches: [[Float]]) -> Outcome {
        let units = stretches.compactMap(VoiceProfileStore.normalised)
        guard let width = units.first?.count else { return .none }
        let same = units.filter { $0.count == width }
        var best: [Int] = [], bestSum: Float = -.infinity
        for a in same.indices {
            let scores = same.map { VoiceProfileStore.cosine(same[a], $0) }
            let agree = same.indices.filter { $0 == a || scores[$0] >= agreement }
            let sum = agree.reduce(Float(0)) { $0 + scores[$1] }
            if agree.count > best.count || (agree.count == best.count && sum > bestSum) { best = agree; bestSum = sum }
        }
        if same.count >= minToJudge, Double(best.count) / Double(same.count) < minShare { return .severalVoices }
        var mean = [Float](repeating: 0, count: width)
        for i in best { for k in 0..<width { mean[k] += same[i][k] } }
        return VoiceProfileStore.normalised(mean).map(Outcome.voice) ?? .none
    }

    /// The footer line of a note in which some labels were refused; nil when none were.
    public static func footerNote(labels: [String]) -> String? {
        guard !labels.isEmpty else { return nil }
        let many = labels.count > 1
        return labels.sorted().joined(separator: ", ") + (many ? " each sound" : " sounds")
            + " like more than one person, so no remembered name was given (Move to Speaker in the transcript window can separate them)."
    }
}
