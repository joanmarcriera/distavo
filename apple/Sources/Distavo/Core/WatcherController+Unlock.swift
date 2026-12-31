#if UNLOCK_ENABLED
import DistavoCore
import DistavoUnlock
import Foundation

// The one-time unlock, controller side (docs/unlock-design.md): the pipeline's gate, the notes that are waiting, and the
// windows that explain them. App Store prototype; not compiled by default.
extension WatcherController {

    static func makeUnlockCenter() -> UnlockCenter {
        let support = Config.defaultConfigURL.deletingLastPathComponent()
        return UnlockCenter(store: testHomePurchaseStore() ?? StoreKitPurchaseStore(), fileURL: support.appendingPathComponent("unlock.json"))
    }

    func unlockGate() -> NoteGate {
        let unlock = unlock
        return NoteGate(holdReason: { await unlock.holdReason(for: $0) }, noteWritten: { await unlock.noteWritten($0) })
    }

    var unlockHoldReason: String? { unlock.isHolding ? UnlockText.hold : nil }

    func wireUnlock() {
        unlock.log = { [weak self] in self?.log($0) }
        // The first answer comes after the launch has read the markers; a refund can come at any time.
        unlock.onChange = { [weak self] in
            self?.refreshFailedRecordings()
            Task { await self?.refreshQueue() }
        }
        unlock.onUnlocked = { [weak self] in
            guard let self else { return }
            self.showsUnlockSheet = false
            self.refreshFailedRecordings()
            // A user action (or its approval): runs while watching is paused too. A pass that is running listed its
            // files before the unlock, so one more follows it.
            Task {
                while self.isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
                await self.scanOnce()
                await self.refreshQueue()
            }
        }
        unlock.start()
    }

    /// Waiting notes whose recording was deleted meanwhile: no scan lists them, and the transcript is enough. Called
    /// with the scan lock held.
    func writeWaitingNotesWithoutRecording(config cfg: Config, store: DistavoState.Store) async {
        guard noteHoldReason == nil else { return }
        let recordings = Config.resolvePath(cfg.recordingsDir)
        for base in store.heldBases() where (store.deferredUntil(base) ?? .distantPast) <= Date() {
            guard Self.recordingURL(forBase: base, in: recordings) == nil else { continue }
            handle(await Pipeline.writeHeldNote(base: base, sourcePath: nil, config: cfg, deps: deps))
        }
    }

    /// The first note that has to wait is explained once; after that the menu and the Notes window say it.
    func announceWaitingNote() {
        guard unlock.shouldAnnounceWaiting() else { return }
        notifyUser(title: "Transcribed. The note is waiting",
                   body: "Your \(UnlockRules.freeNotes) free notes are used. The recording and its transcript are saved. "
                       + "Open Notes in the Distavo menu to see how to go on.")
    }

    func showWaitingNotes() {
        refreshFailedRecordings()
        showNotes()
        showsUnlockSheet = true
    }

    func showUnlockSettings() {
        UserDefaults.standard.set(SettingsPane.general.rawValue, forKey: "settings.selectedPane")
        showSettings()
    }
}
#endif
