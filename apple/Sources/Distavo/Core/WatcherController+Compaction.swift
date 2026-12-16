import AppKit
import Foundation
import DistavoCore

/// Compaction of existing recordings to ALAC (Vikunja #6670, `RecordingCompaction`), in two modes that share one pass,
/// one status line, one Stop and one task (they never run together; counting, stop rules and the status live in
/// `RecordingCompaction.PassTally`, tested headless): lossless (Settings > Recording > "Compact recordings
/// (lossless)"; the menu suggestion leads there) and the lossy "Convert old recordings to 16-bit…" (Float32 takes only, not in the
/// App Store edition, the originals go to the Bin; its confirmation lives in `CompactRecordingsSection` as a SwiftUI alert, never a modal that
/// would stop the recorder's once-a-second tick; no menu suggestion, no automatic run). Opt-in: it runs only
/// from the owner's click.
/// One file at a time: each file takes the scan lock (`runExclusivePass`) for its own conversion only, so a normal
/// scan, a regenerate or a speaker rename waits at most one file. It never starts while a recording is running or
/// being asked about. Stop, and a recording or question that starts MID-file, set a real cancellation flag that the
/// conversion polls between chunks (`Task.detached` does not inherit cancellation, so the flag is passed in), so the file in
/// hand is abandoned, left untouched, and its temp file removed; the pass then ends. A second click resumes:
/// finished files are recognised by their ALAC content. The log gets numbers only, never a name.
extension WatcherController {
    private static let compactionOfferDismissedKey = "distavo.compactionOffered"
    private static let compactionOfferScanKey = "distavo.compactionOfferScanAt"
    /// A launch looks for something to offer at most this often (the answer is remembered between launches).
    private static let compactionOfferScanDays = 7.0

    var isCompacting: Bool { compactionTask != nil }

    func startCompaction() { beginCompaction(mode: .lossless) }

    #if !EDITION_APPSTORE
    // The lossy "Convert old recordings to 16-bit" is not in the App Store edition until a sandboxed run has proved the
    // Bin (`trashItem` on the bookmarked folder, from a detached task). The lossless button is in every edition.
    func startFloatConversion() { beginCompaction(mode: .floatTo16Bit) }

    /// For the confirmation of "Convert old recordings to 16-bit…": how many finished Float32 takes there are and how
    /// big. Headers only, off the main actor. nil when the folder cannot be read.
    func estimateFloatConversion() async -> RecordingCompaction.FloatTakeEstimate? {
        let folder = Config.resolvePath(config.recordingsDir)
        guard let store = store() else { return nil }
        return await Task.detached(priority: .utility) {
            RecordingCompaction.floatTakeEstimate(RecordingCompaction.candidates(recordingsDir: folder, state: store))
        }.value
    }
    #endif

    private func beginCompaction(mode: RecordingCompaction.Mode) {
        guard compactionTask == nil else { return }
        if mode == .lossless { dismissCompactionOffer() }
        compactionStatus = mode == .lossless ? "Looking for recordings to compact…" : "Looking for 32-bit recordings to convert…"
        compactionTask = Task { [weak self] in
            await self?.runCompaction(mode: mode)
            self?.compactionTask = nil
        }
    }

    func cancelCompaction() {
        compactionTask?.cancel()
    }

    private func runCompaction(mode: RecordingCompaction.Mode) async {
        let folder = Config.resolvePath(config.recordingsDir)
        guard let store = store() else { compactionStatus = nil; return }
        RecordingCompaction.removeLeftoverTemps(in: folder)   // this run's and any older than a day
        defer { RecordingCompaction.removeLeftoverTemps(in: folder) }   // also when the pass ends or is cancelled
        let flag = CompactionFlag()
        // A recording or question that opens mid-file must stop the conversion in hand, not just the next one.
        let watcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if self?.capture.ownerBusy == true { flag.set() }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer { watcher.cancel() }
        // The lossy pass looks only at Float32 takes (headers only, the cost of the estimate), so "n of m" and "left as
        // they were" match the count the owner confirmed. Originals kept beside their recordings by an earlier run are
        // counted at the start of either pass and said (a number; nothing deletes them).
        let (files, leftoverAtStart) = await Task.detached(priority: .utility) { () -> ([URL], Int) in
            let all = RecordingCompaction.candidates(recordingsDir: folder, state: store)
            return (mode == .floatTo16Bit ? all.filter { RecordingCompaction.isFloatTake($0) } : all,
                    RecordingCompaction.leftoverBackups(in: folder))
        }.value
        if leftoverAtStart > 0 {
            log("Recording compaction: \(leftoverAtStart) file(s) beside the recordings are the 32-bit original of a converted "
                + "recording (named \"... (32-bit original).caf\", or a hidden .distavo-original- one); delete them or keep them. "
                + "Nothing deletes them automatically.")
        }
        var tally = RecordingCompaction.PassTally(mode: mode)
        for (index, url) in files.enumerated() {
            if Task.isCancelled || flag.isSet || capture.ownerBusy { tally.markStopped(); break }
            compactionStatus = (mode == .floatTo16Bit ? "Converting recordings to 16-bit: " : "Compacting recordings: ")
                + "\(index + 1) of \(files.count)"
            await refreshDiskLine()   // the watch loop is not what is running now; the same one-a-minute throttle
            var outcome: RecordingCompaction.Outcome = .skipped(.notStable)
            await runExclusivePass(onlyIf: {
                // Re-checked under the lock: the note may have been taken away, or the file may be queued again.
                let base = DistavoState.baseFor(recordingsDir: folder, path: url)
                return !Task.isCancelled && !flag.isSet && !self.capture.ownerBusy
                    && store.isDone(base) && !store.isProcessing(base) && !store.isFailed(base)
            }) {
                outcome = await withTaskCancellationHandler {
                    await Task.detached(priority: .utility) {
                        RecordingCompaction.compact(url, mode: mode, isCancelled: { flag.isSet })
                    }.value
                } onCancel: { flag.set() }
            }
            if tally.record(outcome) { break }
        }
        log(tally.logLine)
        if mode == .floatTo16Bit {
            if tally.noBin > 0 { log("Recording conversion to 16-bit: the Bin could not be used on this volume; the pass stopped, the originals were kept.") }
            if tally.cannotName > 0 {
                log("Recording conversion to 16-bit: the name for an original's copy was taken or could not be created; the pass stopped, the original was kept.")
            }
            if tally.stranded > 0 {
                log("Recording conversion to 16-bit: \(tally.stranded) original(s) could not be moved to the Bin nor swapped back and sit "
                    + "beside the converted recording as \"... (32-bit original).caf\" files; the pass stopped.")
                notifier.notify(title: "A recording needs your attention",
                                body: "An original recording could not be moved to the Bin and is kept beside the converted one in a file ending (32-bit original).caf. Nothing will delete it.")
            }
        }
        if tally.unreopened > 0 {
            log("Recording compaction: \(tally.unreopened) compacted recording(s) could not be reopened straight after the swap; "
                + "they were verified before it, check them in the transcript viewer.")
        }
        // The count from the start: a backup stranded in THIS pass has its own sentence in the status.
        compactionStatus = tally.status(leftoverBackups: leftoverAtStart)
    }

    // MARK: the suggestion (a menu line, never a dialog)

    /// Called once, after the first scan of a launch. Looks for finished 16/24-bit recordings (Float32 takes almost never
    /// qualify) in at most 50 files, newest first, and no more often than every 7 days (`compactionOfferScanKey`
    /// remembers when). A hit becomes `compactionOffer`, shown as a menu line while nobody is recording or answering a
    /// question. Nothing opens, nothing interrupts, and the schedule's timers and a login launch are unaffected.
    func maybeOfferCompaction() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.compactionOfferDismissedKey), MeetingCaptureController.isSupported,
              let store = store() else { return }
        if let last = defaults.object(forKey: Self.compactionOfferScanKey) as? Date,
           Date().timeIntervalSince(last) < Self.compactionOfferScanDays * 86_400 { return }
        let folder = Config.resolvePath(config.recordingsDir)
        Task.detached(priority: .utility) { [weak self] in
            let files = RecordingCompaction.candidates(recordingsDir: folder, state: store)
            let n = RecordingCompaction.countCertainlyConvertible(files)
            await self?.finishOfferScan(count: n)
        }
    }

    private func finishOfferScan(count: Int) {
        UserDefaults.standard.set(Date(), forKey: Self.compactionOfferScanKey)
        compactionOffer = count > 0 ? count : nil
    }

    /// "Hide this suggestion" and every other way the owner has dealt with it (the Settings button, the menu line).
    func dismissCompactionOffer() {
        UserDefaults.standard.set(true, forKey: Self.compactionOfferDismissedKey)
        compactionOffer = nil
    }

    /// The menu line's button: Settings at the Recording pane, where the section is. Nothing is converted by this.
    func showCompactionSettings() {
        dismissCompactionOffer()
        UserDefaults.standard.set(SettingsPane.recording.rawValue, forKey: "settings.selectedPane")
        showSettings()
    }
}

/// Thread-safe "stop now" flag read by the conversion on its own thread.
final class CompactionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}
