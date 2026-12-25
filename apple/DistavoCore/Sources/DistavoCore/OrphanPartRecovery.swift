import Foundation

/// What startup recovery does with a leftover `<name>.wav.part` (trust memo
/// row 3), decided from file sizes alone so it can be tested without audio.
///
/// A crash mid-finalise can leave a truncated `<name>.wav` (a 44-byte header,
/// a half-written balanced copy) next to the complete `.part`. The old rule
/// "a `.wav` exists, so the `.part` is a duplicate" then deleted the only
/// complete take. The rule now: never delete the larger file. A `.part`
/// larger than the WAV is promoted over it; a WAV at least as large as the
/// `.part` is kept and the `.part` discarded; when the `.part` cannot be
/// measured both are left alone.
///
/// Sizes say nothing about whether somebody is still recording, so two rules come first:
/// - only what was unfinished when this process first had the data folder to itself (`found`) may be touched, and
///   only while it has not been written to since. Every `.part` this process makes later (its own takes, a take
///   renamed after its meeting, the parts of a cut) is therefore out of reach, however late the sweep runs, and so
///   is a take that a Distavo without the lock was still writing.
/// - a `.part` (or the `.wav` being written beside it) modified in the last 120 s is alive and is not touched. The
///   instance lock (`InstanceLock`, `StartupRecovery`) covers the longer waits; this rule covers what the lock
///   cannot see (the App Store edition's own container, a build from before the lock, a file system without locks).
/// `sweep` is called from `MeetingRecorder.recoverOrphanedRecordings` in the app target.
public enum OrphanPartRecovery: Equatable {
    /// Finalise the `.part` into the WAV name (replacing a smaller WAV).
    case promotePart
    /// The WAV is complete; delete the `.part`.
    case discardPart
    /// Touch nothing.
    case keepBoth

    /// `wavSize` nil = no final WAV on disk; `partSize` nil = unreadable.
    public static func decide(wavSize: Int?, partSize: Int?) -> OrphanPartRecovery {
        guard let partSize else { return .keepBoth }
        guard let wavSize else { return .promotePart }
        return partSize > wavSize ? .promotePart : .discardPart
    }

    /// A file modified this recently may still be being written.
    public static let aliveWindow: TimeInterval = 120

    /// `modified` nil = unreadable, which is unsure, so alive. A date far in the future (the clock was moved
    /// back) does not keep a file alive for hours.
    public static func looksAlive(modified: Date?, now: Date) -> Bool {
        guard let modified else { return true }
        return abs(now.timeIntervalSince(modified)) <= aliveWindow
    }

    public struct Sweep: Equatable {
        /// The final `.wav` of every recording recovered.
        public let recovered: [URL]
        /// How many were left alone because they were written to in the last `aliveWindow`.
        public let stillBeingWritten: Int

        public init(recovered: [URL], stillBeingWritten: Int) {
            self.recovered = recovered
            self.stillBeingWritten = stillBeingWritten
        }
    }

    /// The unfinished recordings seen when this process first had the data folder to itself.
    public struct Found: Equatable, Sendable {
        public let folder: URL
        /// `.wav.part` file name to its modification date then.
        let files: [String: Date]
    }

    private static func modified(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    /// An unreadable folder or date leaves the file out: nothing is recovered that could not be looked at.
    public static func found(in folder: URL) -> Found {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var files: [String: Date] = [:]
        for name in names where name.hasSuffix(".wav.part") {
            files[name] = modified(folder.appendingPathComponent(name))
        }
        return Found(folder: folder, files: files)
    }

    /// Recover the unfinished recordings in `found`. `finalize` turns a `.part` into its `.wav` (audio work, so
    /// the app's).
    public static func sweep(_ found: Found, now: () -> Date = Date.init,
                             finalize: (_ part: URL, _ url: URL) -> Void) -> Sweep {
        let fm = FileManager.default
        var recovered: [URL] = []
        var alive = 0
        for name in found.files.keys.sorted() {
            let part = found.folder.appendingPathComponent(name)
            let url = part.deletingPathExtension()
            // Asked per file: recovering an earlier one can take minutes.
            guard fm.fileExists(atPath: part.path) else { continue }
            let hasWav = fm.fileExists(atPath: url.path)
            if looksAlive(modified: modified(part), now: now())
                || (hasWav && looksAlive(modified: modified(url), now: now())) {
                alive += 1
                continue
            }
            // Written since it was found: somebody had it (or has it, holding it back for a question).
            guard modified(part) == found.files[name] else { continue }
            // Never delete the larger file: a crash mid-finalise can leave a truncated .wav beside the
            // complete .part.
            switch decide(wavSize: DistavoState.fileSize(url), partSize: DistavoState.fileSize(part)) {
            case .keepBoth:
                continue
            case .discardPart:
                try? fm.removeItem(at: part)
                continue
            case .promotePart:
                try? fm.removeItem(at: url)   // the smaller, truncated .wav (if any)
            }
            finalize(part, url)
            if fm.fileExists(atPath: url.path) { recovered.append(url) }
        }
        return Sweep(recovered: recovered, stillBeingWritten: alive)
    }
}
