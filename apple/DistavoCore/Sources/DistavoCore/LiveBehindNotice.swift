// LiveBehindNotice.swift — when the Live Assist panel says the live text is behind. Spec: docs/live-assist.md,
// "The panel".
//
// Fed once a second with the total seconds of audio live text never showed in this attachment: what the recorder
// could not hand over (`LiveAudioRing.droppedFrames`) plus what the decoder skipped to catch up
// (`Stats.skippedSeconds`). Both only grow, so the line follows their GROWTH, not their value:
//  - it shows when `threshold` (1 s) or more was lost in one episode (losses no more than `episodeGap`, 10 s,
//    apart). A single block dropped because the ring's lock was busy is not "behind", however many there are over
//    a day;
//  - it stays for `quietSeconds` (60) after the last loss of such an episode, then goes;
//  - a total that went DOWN is a new set of counters;
//  - a decode that hangs skips nothing until it returns, so `stallSeconds` (30) of AUDIO with no decode finished
//    is behind too, for as long as that lasts. The widest hop is 24 s (`LiveWindowPlanner`), so a healthy
//    transcriber never gets there. Audio that does not move (nothing is being heard) is not behind.
// Pure; the clock is passed in. A non-finite input changes nothing. The recording is never affected: the live side
// drops, the file does not.

public struct LiveBehindNotice: Equatable, Sendable {
    public static let line = "Live text is behind; the recording is complete and will be transcribed in full."
    public static let threshold = 1.0
    public static let episodeGap = 10.0
    public static let quietSeconds = 60.0
    public static let stallSeconds = 30.0

    private var seen = 0.0
    /// The total when the current episode began.
    private var episodeStart = 0.0
    private var lastLoss = -Double.infinity
    private var until = -Double.infinity
    private var decodesSeen = -1
    /// Seconds of audio heard when the last decode finished.
    private var heardAtDecode = 0.0

    public init() {}

    /// True = show the line now. `decodes` = decodes finished so far, `heardSeconds` = audio handed to them.
    public mutating func observe(lostSeconds: Double, now: Double, decodes: Int = 0,
                                 heardSeconds: Double = 0) -> Bool {
        guard lostSeconds.isFinite, now.isFinite, heardSeconds.isFinite else { return false }
        if decodes != decodesSeen {
            decodesSeen = decodes
            heardAtDecode = heardSeconds
        }
        if lostSeconds < seen {
            seen = 0
            episodeStart = 0
        }
        if lostSeconds > seen {
            if now - lastLoss > Self.episodeGap { episodeStart = seen }
            seen = lostSeconds
            lastLoss = now
            if seen - episodeStart >= Self.threshold { until = now + Self.quietSeconds }
        }
        return now < until || heardSeconds - heardAtDecode >= Self.stallSeconds
    }
}
