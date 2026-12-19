// SpeakerColours.swift — one colour per person inside ONE transcript (the transcript window, the day
// window's bands share the palette and the name hash of `SpeakerBands`).
//
// Input: the speaker labels of the transcript in order of first appearance (`TranscriptEditing.speakers`).
// Output: a palette index (0...7, `SpeakerBands.palette`) per label. The app turns an index into a colour and
// swaps black for a readable tone on a dark background; nothing here knows a colour value.
// - A NAMED speaker (anything that is not an engine label `SPEAKER_nn`) ALWAYS gets `stableColourIndex(name)`, in
//   every view and whoever else is in the meeting: a person has one colour everywhere (this window, the Day Board and
//   Voices dots, the day bands). When two names in one transcript hash to the same index they share it: the name label
//   and the row tell them apart, colour is never the only cue. "Marc" and "Marc (me)" hash alike.
// - Unnamed labels take the indexes no named speaker of this transcript holds, lowest first, in order of
//   appearance, so black (7) is the last colour they reach and an unnamed label never sits on a name's colour. They
//   share (in turn) only when there are more of them than free indexes; when names hold all eight, they use the
//   palette in turn.
// - Not people, never given a colour (the caller draws them in the grey of "Others", `othersColourIndex`):
//   blank labels, the engine's `SPEAKER_UNKNOWN`, and "Unlabelled" (the viewer's word for a segment with no
//   speaker).
// - Pure and deterministic: the same labels in the same order give the same result on every launch.
// The Live Assist panel has no speaker identity, only "me" and "the other side": `liveMe` / `liveOther` are two
// fixed palette entries for them (blue and vermillion: not yellow, which is unreadable as text on white, and not
// black).

import Foundation

public enum SpeakerColours {

    public static let liveMe = 4
    public static let liveOther = 5

    /// The viewer's word for a segment with no speaker.
    static let unlabelled = "Unlabelled"

    static func isPerson(_ label: String) -> Bool {
        let l = TranscriptCleaner.normaliseSpace(label)
        return !l.isEmpty && l != "SPEAKER_UNKNOWN" && l != unlabelled
    }

    /// Palette index per label. Keys are the labels as given (trimmed of nothing: callers look them up as
    /// they hold them).
    public static func indexes(labels: [String]) -> [String: Int] {
        var order: [String] = []
        var seen = Set<String>()
        for label in labels where isPerson(label) && seen.insert(label).inserted { order.append(label) }

        let count = SpeakerBands.palette.count
        var out: [String: Int] = [:]
        var held = Set<Int>()
        for label in order where !VoiceRecognition.isLabel(label) {
            let index = SpeakerBands.stableColourIndex(label)
            held.insert(index)
            out[label] = index
        }
        let free = (0..<count).filter { !held.contains($0) }
        var next = 0
        for label in order where VoiceRecognition.isLabel(label) {
            out[label] = free.isEmpty ? next % count : free[next % free.count]
            next += 1
        }
        return out
    }

    /// The index to draw `label` with: its own, else the grey of "Others" (no speaker, unknown, or not in `map`).
    public static func index(of label: String?, in map: [String: Int]) -> Int {
        guard let label, let i = map[label] else { return SpeakerBands.othersColourIndex }
        return i
    }
}
