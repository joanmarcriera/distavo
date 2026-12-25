// WorkWavCleanup.swift — which transcription copies in the work folder may be removed.
//
// `Pipeline.processOne` converts every recording to `<workDir>/<base>.wav` (16 kHz mono) and nothing removed it
// once the note was written, so a year of meetings holds tens of GB of copies of recordings that are still there.
//
// The rule. `<workDir>/<name>.wav` is removed only when ALL of these hold; anything unsure is kept and counted:
//   1. it is a regular top-level file with exactly that name shape: not hidden, not a part of a long recording
//      (`*.part-NN.wav`), not the benchmark fixture;
//   2. `<name>` carries no `.processing`, `.deferred` (even an expired or unreadable one) or `.failed` marker, and
//      is not in the queue;
//   3. `<name>` carries a `.done` or `.tooshort` marker (a note alone is not enough); a `.tooshort` marker counts
//      only while the recording still has the size it was set for;
//   4. exactly ONE recording in the recordings folder has that base; none = the copy may be the last one. The copy
//      of a variant run (`<base>@<suffix>.wav`) is not a recording's base and is always kept;
//   5. that recording is not the copy itself (same file, or a path inside the work folder), and it has not been
//      written since the copy was made (`Pipeline.wavIsFresh`): a newer file under the same name is another take,
//      and the copy may be the only one of the older take;
//   6. the copy is over 24 hours old;
//   7. recording and copy are on this Mac (an iCloud placeholder is never opened: that would download it);
//   8. both lengths are known and differ by at most 1 % of the recording's.
// `plan` only reads; `run` looks again before each removal, because planning opens many audio files and takes a
// while: the markers (another edition may share the folder), that the recording is still on this Mac, and that
// neither the recording nor the copy changed size or date since the plan.
// Numbers only in the log line: never a name.
//
// Who reads `<workDir>/<base>.wav` once a note exists (audited when this was written; add to it if one appears):
//   * `Pipeline.processOne` again (retry, "Process a recording with…", bigger-model re-run): `wavIsFresh` is false
//     for a missing copy, so it is converted again from the recording. Part caches of `LongRecording` are keyed on
//     the copy, but they only exist for a recording with no `.done` marker, which is never touched here.
//   * `BenchmarkRunner` (the app) takes the newest copy as its fixture; with none it synthesises speech.
//   * Nothing else: Regenerate reads the saved transcript; the transcript window, key-moment clips, sales export,
//     Split Recording, Voices / Name Voices and the recall aids all play or cut the recording in the recordings
//     folder; speech-hole recovery and voice sampling run inside `processOne`, on a copy it has just made or
//     found; "Compact recordings" works on the recordings folder; shrinking a recording after its note happens
//     inside `processOne`, before this can run.
// The app runs this under the scan lock.

import AVFoundation
import Foundation

public enum WorkWavCleanup {

    public static let minimumAge: TimeInterval = 24 * 3600
    public static let durationTolerance = 0.01

    /// Why a copy stays. `allCases` is the order they are listed in.
    public enum Keep: String, CaseIterable, Sendable {
        case sourceMissing, notFinished, unfinished, queued, recent, sourceAmbiguous, sourceIsTheCopy, variant
        case changedSince, notDownloaded, lengthUnknown, lengthDiffers

        public var words: String {
            switch self {
            case .sourceMissing: return "recording missing"
            case .notFinished: return "no finished marker"
            case .unfinished: return "pending or failed"
            case .queued: return "queued"
            case .recent: return "under a day old"
            case .sourceAmbiguous: return "two recordings with one name"
            case .sourceIsTheCopy: return "it is the recording"
            case .variant: return "of a second version"
            case .changedSince: return "recording changed since"
            case .notDownloaded: return "not downloaded"
            case .lengthUnknown: return "length unknown"
            case .lengthDiffers: return "length differs"
            }
        }
    }

    public struct Item: Equatable, Sendable {
        public var base: String
        public var url: URL
        public var bytes: Int
        /// The recording the copy was matched with, and both files as the plan saw them (`run` compares).
        public var source: URL
        var sourceStamp: Stamp
        var copyStamp: Stamp
    }

    /// Size and modification date: what `run` compares to see that a file is the one the plan looked at.
    struct Stamp: Equatable, Sendable {
        var size: Int
        var modified: Date

        init?(_ url: URL) {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? Int, let modified = attrs[.modificationDate] as? Date else { return nil }
            self.size = size
            self.modified = modified
        }
    }

    public struct Plan: Equatable, Sendable {
        public var delete: [Item] = []
        /// Every transcription copy found, whether or not it may go.
        public var totalFiles = 0
        public var totalBytes = 0
        public var kept: [Keep: Int] = [:]

        public init() {}

        public var deletableBytes: Int { delete.reduce(0) { $0 + $1.bytes } }

        public var summaryLine: String {
            "Transcription copies: \(totalFiles) file\(totalFiles == 1 ? "" : "s"), \(WorkWavCleanup.size(totalBytes))"
        }
        public var freeButtonTitle: String { "Free \(WorkWavCleanup.size(deletableBytes))" }

        /// What Settings says about the copies that stay; nil when none does.
        public var keptCaption: String? {
            var sentences: [String] = []
            if let n = kept[.sourceMissing] {
                sentences.append("\(n) kept: the recording is no longer there, so the copy may be the only one.")
            }
            let others = Keep.allCases.filter { $0 != .sourceMissing }.compactMap { r in kept[r].map { "\(r.words) \($0)" } }
            if !others.isEmpty { sentences.append("Also kept: \(others.joined(separator: ", ")).") }
            return sentences.isEmpty ? nil : sentences.joined(separator: " ")
        }
    }

    public struct Outcome: Equatable, Sendable {
        public var removed = 0
        public var removedBytes = 0
        /// A marker, the recording or the copy changed between the plan and the removal.
        public var skipped = 0
        public var failed = 0
    }

    /// The two things the plan asks of a file, injectable for tests.
    public struct Probes {
        public var seconds: (URL) -> Double?
        public var isMaterialised: (URL) -> Bool

        public init(seconds: @escaping (URL) -> Double?, isMaterialised: @escaping (URL) -> Bool) {
            self.seconds = seconds
            self.isMaterialised = isMaterialised
        }

        public static var live: Probes {
            Probes(seconds: { url in
                if let s = AudioConverter.durationSeconds(of: url) { return s }
                // A video container `AVAudioFile` cannot open. Synchronous on purpose (see
                // `Pipeline.creationDateMetadata` for the macOS 26 runtime crash with the async load).
                let s = CMTimeGetSeconds(AVURLAsset(url: url).duration)
                return s.isFinite && s > 0 ? s : nil
            }, isMaterialised: { RecallAidsLoader.isMaterialised($0) })
        }
    }

    // MARK: Planning

    /// Reads folders, markers and audio headers; writes and removes nothing.
    public static func plan(workDir: URL, recordingsDir: URL, queued: Set<String>, now: Date,
                            probes: Probes = .live) -> Plan {
        let fm = FileManager.default
        var plan = Plan()
        let names = ((try? fm.contentsOfDirectory(atPath: workDir.path)) ?? []).filter(isCopyName).sorted()
        guard !names.isEmpty else { return plan }
        let marks = markers(workDir: workDir)
        let sources = recordingsByBase(recordingsDir)
        let workPath = workDir.resolvingSymlinksInPath().path + "/"

        for name in names {
            let url = workDir.appendingPathComponent(name)
            // `attributesOfItem` does not follow a symlink: a link or a folder named `.wav` is not a copy.
            guard let attrs = try? fm.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular else { continue }
            let base = String(name.dropLast(4))
            let bytes = (attrs[.size] as? Int) ?? 0
            plan.totalFiles += 1
            plan.totalBytes += bytes

            /// The reason the copy stays, or the recording it may be removed for.
            var matched: (source: URL, sourceStamp: Stamp, copyStamp: Stamp)?
            func reason() -> Keep? {
                if base != LanguageOverride.sourceBase(from: base) { return .variant }
                let mine = marks[base] ?? []
                if !mine.isDisjoint(with: blockingMarkers) { return .unfinished }
                if queued.contains(base) { return .queued }
                if mine.isDisjoint(with: finishedMarkers) { return .notFinished }
                let found = sources[base.lowercased()] ?? []
                guard let source = found.first else { return .sourceMissing }
                guard found.count == 1 else { return .sourceAmbiguous }
                if !mine.contains("done"), !stillTooShort(base: base, source: source, workDir: workDir) {
                    return .unfinished   // the recording was replaced: it is pending again
                }
                let modified = (attrs[.modificationDate] as? Date) ?? now
                if now.timeIntervalSince(modified) <= minimumAge { return .recent }
                if source.resolvingSymlinksInPath().path.hasPrefix(workPath) || sameFile(source, url) {
                    return .sourceIsTheCopy
                }
                if !Pipeline.wavIsFresh(wavPath: url, sourcePath: source) { return .changedSince }
                if !probes.isMaterialised(source) || !probes.isMaterialised(url) { return .notDownloaded }
                // Stamped before the lengths are read, so a write during the read is seen by `run`.
                guard let sourceStamp = Stamp(source), let copyStamp = Stamp(url),
                      let original = probes.seconds(source), original > 0,
                      let copy = probes.seconds(url), copy > 0 else { return .lengthUnknown }
                guard abs(copy - original) <= original * durationTolerance else { return .lengthDiffers }
                matched = (source, sourceStamp, copyStamp)
                return nil
            }

            if let why = reason() {
                plan.kept[why, default: 0] += 1
            } else if let m = matched {
                plan.delete.append(Item(base: base, url: url, bytes: bytes, source: m.source,
                                        sourceStamp: m.sourceStamp, copyStamp: m.copyStamp))
            }
        }
        return plan
    }

    // MARK: Removing

    /// Remove what `plan` named, looking at each base's markers, its recording and its copy again first.
    @discardableResult
    public static func run(_ plan: Plan, workDir: URL, probes: Probes = .live,
                           remove: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) -> Outcome {
        var out = Outcome()
        for item in plan.delete {
            let mine = markers(workDir: workDir)[item.base] ?? []
            guard mine.isDisjoint(with: blockingMarkers), !mine.isDisjoint(with: finishedMarkers),
                  Stamp(item.source) == item.sourceStamp, Stamp(item.url) == item.copyStamp,
                  probes.isMaterialised(item.source) else {
                out.skipped += 1
                continue
            }
            do {
                try remove(item.url)
                out.removed += 1
                out.removedBytes += item.bytes
            } catch { out.failed += 1 }
        }
        return out
    }

    /// The activity log's line: numbers only.
    public static func logLine(plan: Plan, outcome: Outcome) -> String {
        let kept = plan.kept.values.reduce(0, +)
        var line = "Transcription copies: removed \(outcome.removed) (\(size(outcome.removedBytes))), kept \(kept)"
        if kept > 0 {
            line += " (" + Keep.allCases.compactMap { r in plan.kept[r].map { "\(r.words) \($0)" } }
                .joined(separator: ", ") + ")"
        }
        if outcome.skipped > 0 { line += ", changed meanwhile \(outcome.skipped)" }
        if outcome.failed > 0 { line += ", could not remove \(outcome.failed)" }
        return line
    }

    // MARK: Pieces

    static let blockingMarkers: Set<String> = ["processing", "deferred", "failed"]
    static let finishedMarkers: Set<String> = ["done", "tooshort"]

    static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    static func isCopyName(_ name: String) -> Bool {
        name.hasSuffix(".wav") && !name.hasPrefix(".") && name != "benchmark-fixture.wav"
            && name.range(of: #"\.part-\d+\.wav$"#, options: .regularExpression) == nil
    }

    /// `.state` as base -> marker kinds, read in one listing.
    private static func markers(workDir: URL) -> [String: Set<String>] {
        var out: [String: Set<String>] = [:]
        let dir = workDir.appendingPathComponent(".state")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            let ns = name as NSString
            out[ns.deletingPathExtension, default: []].insert(ns.pathExtension)
        }
        return out
    }

    /// Recordings by lower-cased base (the work folder's file system ignores case), found as `iterPending` finds
    /// them; hidden files are not counted as recordings.
    private static func recordingsByBase(_ recordingsDir: URL) -> [String: [URL]] {
        var out: [String: [URL]] = [:]
        guard let walk = FileManager.default.enumerator(
            at: recordingsDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return out }
        for case let url as URL in walk {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  !url.lastPathComponent.hasPrefix("."),
                  supportedExtensions.contains("." + url.pathExtension.lowercased()) else { continue }
            out[DistavoState.baseFor(recordingsDir: recordingsDir, path: url).lowercased(), default: []].append(url)
        }
        return out
    }

    private static func stillTooShort(base: String, source: URL, workDir: URL) -> Bool {
        guard let store = try? DistavoState.Store(stateDir: workDir.appendingPathComponent(".state"),
                                                  notesDir: workDir) else { return false }
        return store.isTooShort(base, currentSize: DistavoState.fileSize(source))
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        var x = stat(), y = stat()
        guard stat(a.path, &x) == 0, stat(b.path, &y) == 0 else { return false }
        return x.st_dev == y.st_dev && x.st_ino == y.st_ino
    }
}
