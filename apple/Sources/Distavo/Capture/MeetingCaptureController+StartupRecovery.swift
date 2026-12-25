import DistavoCore
import Foundation

/// One Distavo per data folder takes recordings (`InstanceLock`), and start-up recovery only touches what nobody is
/// recording (`StartupRecovery` says when, `OrphanPartRecovery.sweep` says what).
extension MeetingCaptureController {
    /// Take or confirm the lock of the data folder in use now. The first time it is ours, the unfinished
    /// recordings there are listed (`StartupRecovery.observe`): at launch, or at a start before the recorder
    /// has made its file.
    private func holdInstanceLock() -> InstanceLock.State {
        let state = instanceLock.acquire(workDir: Config.resolvePath(configProvider().workDir))
        startupRecovery.observe(lock: state) { OrphanPartRecovery.found(in: folderProvider()) }
        return state
    }

    /// Asked by every start: true when another Distavo holds the lock. A start the owner asked for always says why;
    /// an automatic one only once per notice period.
    func refusedByAnotherDistavo(automatic: Bool) -> Bool {
        guard holdInstanceLock().refusesRecording else { return false }
        log("Recording not started: another Distavo uses this data folder")
        let now = ProcessInfo.processInfo.systemUptime
        if !automatic || RecordingStartCheck.noticeDue(refused: true, last: lastInstanceNoticeAt, now: now) {
            lastInstanceNoticeAt = now
            notify(InstanceLock.refusalTitle, InstanceLock.refusalText)
        }
        return true
    }

    /// One step of the start-up recovery, at launch (`WatcherController.runAfterLaunch`) and after each wait; it
    /// schedules the next itself until done.
    func stepStartupRecovery() {
        guard #available(macOS 14.4, *) else { return }
        follow(startupRecovery.next(lock: holdInstanceLock(), busy: ownerBusy || dayMapHold.cutting))
    }

    private func follow(_ decision: StartupRecovery.Decision) {
        if let line = decision.log { log(line) }
        switch decision.step {
        case .done:
            break
        case .wait(let seconds):
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                self?.stepStartupRecovery()
            }
        case .sweep:
            sweepUnfinishedRecordings()
        }
    }

    /// In the background: balancing a long take is slow.
    private func sweepUnfinishedRecordings() {
        guard #available(macOS 14.4, *), let found = startupRecovery.found else { return }
        Task.detached(priority: .utility) { [weak self] in
            let sweep = MeetingRecorder.recoverOrphanedRecordings(found)
            await self?.finishSweep(sweep)
        }
    }

    private func finishSweep(_ sweep: OrphanPartRecovery.Sweep) {
        announceRecovered(sweep.recovered)
        follow(startupRecovery.swept(stillBeingWritten: sweep.stillBeingWritten))
    }

    private func announceRecovered(_ recovered: [URL]) {
        for url in recovered {
            log("Recovered interrupted meeting recording: \(url.lastPathComponent)")
            // The people typed in Quick Notes before the crash are still the answer to "who was there".
            let config = configProvider()
            let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
            if let people = ScratchpadNotes.load(workDir: Config.resolvePath(config.workDir), base: base)?.cleanPeople {
                keepTypedPeople(people, for: url, config: config)
            }
        }
    }
}
