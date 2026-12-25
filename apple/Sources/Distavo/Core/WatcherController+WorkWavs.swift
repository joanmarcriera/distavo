import Foundation
import DistavoCore

// Transcription copies (`storage.remove_work_wavs`, `WorkWavCleanup`): controller side.
//
// Both entry points run with the scan lock held, so no recording is converted or transcribed while a copy is
// looked at or removed: the automatic one is called by `scanOnce` (which holds the lock; it must not take it
// again), at most once an hour and never while a recording is running or being asked about; the Settings button
// takes the lock itself and runs once whatever the key says. The file work is off the main actor and awaited
// before the lock is given back. The log gets numbers only, and an automatic pass that removed nothing says
// nothing.
extension WatcherController {

    private static let workWavInterval: TimeInterval = 3600

    /// After a processing pass, under `scanOnce`'s lock.
    func removeWorkWavsAfterPass() async {
        guard config.storage.removeWorkWavs, !capture.ownerBusy else { return }
        if let last = lastWorkWavPass, Date().timeIntervalSince(last) < Self.workWavInterval { return }
        lastWorkWavPass = Date()
        await cleanWorkWavs(askedFor: false)
    }

    /// Settings > General, "Free X GB".
    func freeWorkWavs() {
        guard !workWavBusy else { return }
        workWavBusy = true
        Task { [weak self] in
            guard let self else { return }
            await self.runExclusivePass(onlyIf: { true }) { await self.cleanWorkWavs(askedFor: true) }
            self.workWavBusy = false
        }
    }

    /// Count what is there, for the Settings line. Reads only.
    func refreshWorkWavPlan() async {
        let (work, recordings) = workWavFolders()
        let queued = queueModel.unfinishedBases(recordingsDir: recordings)
        workWavPlan = await Task.detached(priority: .utility) {
            WorkWavCleanup.plan(workDir: work, recordingsDir: recordings, queued: queued, now: Date())
        }.value
    }

    private func cleanWorkWavs(askedFor: Bool) async {
        let (work, recordings) = workWavFolders()
        let queued = queueModel.unfinishedBases(recordingsDir: recordings)
        let (line, outcome, left) = await Task.detached(priority: .utility) {
            let plan = WorkWavCleanup.plan(workDir: work, recordingsDir: recordings, queued: queued, now: Date())
            let outcome = WorkWavCleanup.run(plan, workDir: work)
            let left = WorkWavCleanup.plan(workDir: work, recordingsDir: recordings, queued: queued, now: Date())
            return (WorkWavCleanup.logLine(plan: plan, outcome: outcome), outcome, left)
        }.value
        if askedFor || outcome.removed > 0 || outcome.failed > 0 { log(line) }
        workWavPlan = left
    }

    private func workWavFolders() -> (work: URL, recordings: URL) {
        (Config.resolvePath(config.workDir), Config.resolvePath(config.recordingsDir))
    }
}
