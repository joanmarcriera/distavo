// LiveTranscribing.swift — the seam for transcribing WHILE a recording runs (spike: docs/live-transcript-spike.md).
//
// The recorder pushes 16 kHz mono Float samples per side (microphone = the owner, system = the call) and gets back
// lines with start/end seconds since the start of the recording. Lines of the last few seconds may be revised:
// every `LiveTextUpdate` says "for this side, replace every line that starts at or after `replaceFrom` with these".
// The live text is a throwaway aid: the normal pipeline still transcribes the finished file and nothing here
// touches the note.
//
// Names are chosen not to collide with the live-assist lane (`LiveTranscript.swift`, `LiveTranscriptLine`):
// a `LiveTextLine` converts to its line one to one (`side`: `.microphone` = me, `.system` = them,
// `.mixed` = unknown).

import Foundation

/// Where a stream of samples comes from. The recorder writes the microphone on the left channel and the system
/// audio (the other participants) on the right; a mono source (a dropped file, the work WAV) is `.mixed`.
public enum LiveAudioSide: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case microphone
    case system
    case mixed
}

/// One line of live text. `isFinal` = the stitcher will not change it again.
public struct LiveTextLine: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String
    public var side: LiveAudioSide
    public var isFinal: Bool

    public init(start: Double, end: Double, text: String, side: LiveAudioSide, isFinal: Bool) {
        self.start = start; self.end = end; self.text = text; self.side = side; self.isFinal = isFinal
    }
}

/// For `side`, drop every line that starts at or after `replaceFrom`, then add `lines` (in time order).
/// Lines of the other side are never touched by an update.
public struct LiveTextUpdate: Equatable, Sendable {
    public var side: LiveAudioSide
    public var replaceFrom: Double
    public var lines: [LiveTextLine]

    public init(side: LiveAudioSide, replaceFrom: Double, lines: [LiveTextLine]) {
        self.side = side; self.replaceFrom = replaceFrom; self.lines = lines
    }
}

/// A live transcriber: one loaded model for the life of a recording.
///
/// - `push` must never block: it is called from the recorder's audio queue. An implementation copies the samples
///   into a bounded buffer and returns; when decoding falls behind it decodes less often and skips old audio
///   rather than queueing it.
/// - `updates` delivers every update in order, once; it ends after `finish()` or `cancel()`.
/// - `finish()` decodes what is left, delivers the last updates (all lines final) and releases the model.
/// - `cancel()` releases the model without decoding the rest.
public protocol LiveTranscribing: AnyObject, Sendable {
    func push(_ samples: [Float], side: LiveAudioSide)
    var updates: AsyncStream<LiveTextUpdate> { get }
    func finish() async
    func cancel() async
}
