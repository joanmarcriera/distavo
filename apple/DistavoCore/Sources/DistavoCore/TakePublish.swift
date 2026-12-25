import Foundation

/// Turns a finished take (`<name>.wav.part`) into the recording (`<name>.wav`).
///
/// Rule: a `.wav` is only ever removed while its `.part` is still there to take its place. A `.part` that has gone
/// was finalised by somebody else (another Distavo's start-up recovery, a build without the instance lock), and the
/// `.wav` beside it is then the only copy of the meeting.
public enum TakePublish {
    /// Balance mic vs system-audio loudness and move `part` to its final name. If balancing fails, deliver the raw
    /// recording. Returns whether the recording now exists under `url`.
    @discardableResult
    public static func publish(part: URL, to url: URL,
                               balance: (URL, URL) throws -> Void = { try StereoBalancer.balance(from: $0, to: $1) }) -> Bool {
        do {
            try balance(part, url)
            // A long silent tail (after an auto-stop) is cut so Whisper has nothing to invent over (#2677).
            // Best effort: on any failure the balanced recording stays exactly as it is.
            _ = try? TrailingSilence.trim(url)
            return true
        } catch {
            guard FileManager.default.fileExists(atPath: part.path) else {
                return FileManager.default.fileExists(atPath: url.path)
            }
            try? FileManager.default.removeItem(at: url)
            do {
                try FileManager.default.moveItem(at: part, to: url)
                return true
            } catch {
                return false   // the audio is still in `part` (recovered at the next launch)
            }
        }
    }
}
