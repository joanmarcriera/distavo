import Foundation
import AppKit
import DistavoCore

/// "Ask Me Later" for the end-of-recording question (`recording.ask_later`, #4020) and the participants question
/// for files dropped into the watch folder (`notes.ask_participants_for_dropped_files`, #4012).
///
/// Both follow one rule: the recording is NEVER held back. It is processed without names; the form comes as a
/// notification, and an answer that arrives later is applied with `LateAnswer` (the sheets are merged and saved
/// first, then the note is regenerated under the scan lock with a `.prev-` backup). Every decision is pure and
/// lives in DistavoCore (`AskLaterPolicy.tick`, `LateAnswer`, `DroppedFileSheet.offerPlan`); this file renders
/// and wires it.
///
/// No always-on timer: one one-shot timer is armed for the earliest due reminder and none exists while nothing
/// is timed. A reminder never fires during a recording or while a form is open (`ownerBusy`), and a reminder
/// that cannot be shown (notifications off) is not counted. With `recording.ask_later` off nothing here runs
/// for it (no listing, no timer, no reminder): the entries stay on disk untouched until it is switched on again.

/// The few mutable pieces the extension needs (an extension cannot hold stored properties).
@MainActor
final class NamesLaterState {
    var timer: Timer?
    /// Bases already offered this session: the fallback when `markOffered` could not write its marker.
    var offered: Set<String> = []
    /// The prefill computed when the file arrived (before the pipeline touched it), used when the form opens.
    var prefills: [String: DroppedFileSheet.Prefill] = [:]
    /// Answers saved while their recording was being processed: regenerate once the note exists.
    var awaitingNote: Set<String> = []
    /// What the last tick saw of the notification settings; only used to pick the retry delay (every tick and every
    /// offer asks again at that moment).
    var canPresent = true
    /// Reminders counted in memory because their entry could not be saved: they win over the entry on disk.
    var counted: [String: AskLaterEntry] = [:]
    /// When the timer last woke: it never wakes again within `AskLaterPolicy.minimumWakeGap`.
    var lastWake: Date?
}

extension WatcherController {
    private var namesWorkDir: URL { Config.resolvePath(config.workDir) }
    private var askLaterOn: Bool { config.recording.askLater }

    /// Called once at launch from `start()`.
    func wireNamesLater() {
        notifier.onNamesAction = { [weak self] kind, base in self?.openNamesForm(kind: kind, base: base) }
        capture.onRecordingEnded = { [weak self] in self?.askLaterRecordingEnded() }
        capture.onAskLaterSaved = { [weak self] in self?.rearmAskLaterTimer() }
        Task { [weak self] in
            // After the sandbox folders are resolved (`runAfterLaunch`): a recording that is not reachable yet
            // must not look like one that is gone.
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await self?.askLaterLaunchCleanup()
        }
    }

    /// The bases of the recordings in `folder`, or nil when it cannot be listed. Runs off the main actor.
    nonisolated static func recordingBases(in folder: URL) -> Set<String>? {
        guard (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) != nil,
              let en = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        var bases = Set<String>()
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  supportedExtensions.contains("." + url.pathExtension.lowercased()) else { continue }
            bases.insert(DistavoState.baseFor(recordingsDir: folder, path: url))
        }
        return bases
    }

    /// The entries on disk, with reminders counted in memory (a failed save) laid over them.
    private func askLaterEntries() -> [AskLaterEntry] {
        AskLaterPolicy.applying(memory: namesLater.counted, to: AskLaterPolicy.loadAll(workDir: namesWorkDir))
    }

    private func removeAskLater(_ base: String) {
        AskLaterPolicy.remove(workDir: namesWorkDir, base: base)
        namesLater.counted[base] = nil
    }

    /// Save an entry; on failure count it in memory for this session so it is not posted again at once.
    private func saveAskLater(_ entry: AskLaterEntry) {
        do {
            try AskLaterPolicy.save(entry, workDir: namesWorkDir)
            namesLater.counted[entry.base] = nil
        } catch {
            namesLater.counted[entry.base] = entry
            log("Could not save the ask-later note: \(error.localizedDescription)")
        }
    }

    // MARK: The schedule

    /// At launch: drop entries whose recording is gone, turn an "after my next call" that never came (a day) into
    /// a timed one, then arm the timer. Does nothing with the option off.
    private func askLaterLaunchCleanup() async {
        guard askLaterOn else { return }
        let recordings = Config.resolvePath(config.recordingsDir)
        // The tree walk is off the main actor. An empty or unreadable listing removes nothing (`launchCleanup`).
        let bases = await Task.detached(priority: .utility) { Self.recordingBases(in: recordings) }.value
        guard askLaterOn else { return }
        let out = AskLaterPolicy.launchCleanup(askLaterEntries(), now: Date(), recordingBases: bases)
        for base in out.remove { removeAskLater(base) }
        for e in out.save { saveAskLater(e) }
        refreshNamesNeeded()
        rearmAskLaterTimer()
    }

    /// A call somebody ended (`AskLaterPolicy.countsAsNextCall`): whoever chose "after my next call" is due
    /// shortly. A short delay, so the reminder does not land on top of that recording's own question.
    func askLaterRecordingEnded() {
        guard askLaterOn else { return }
        let entries = askLaterEntries()
        guard !entries.isEmpty else { return }
        let updated = AskLaterPolicy.nextCallEnded(entries, now: Date().addingTimeInterval(90))
        for (old, new) in zip(entries, updated) where old != new { saveAskLater(new) }
        rearmAskLaterTimer()
    }

    /// Follow the option: called when the config is applied (`applyConfig`) and whenever the schedule changes.
    /// Off: the timer is stopped and the menu item hidden. On: the timer is armed and the menu item recounted.
    func rearmAskLaterTimer() {
        namesLater.timer?.invalidate()
        namesLater.timer = nil
        guard askLaterOn else { namesNeeded = 0; return }
        let entries = askLaterEntries()
        refreshNamesNeeded(entries)
        let now = Date()
        guard var wake = AskLaterPolicy.nextWake(entries, now: now) else { return }
        wake = max(wake, now.addingTimeInterval(
            AskLaterPolicy.retryDelay(ownerBusy: capture.namesFormsHeld, canPresent: namesLater.canPresent)))
        // Never again within `minimumWakeGap` of the last wake, whatever failed in between.
        if let last = namesLater.lastWake { wake = max(wake, last.addingTimeInterval(AskLaterPolicy.minimumWakeGap)) }
        let timer = Timer(fire: wake, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.askLaterTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        namesLater.timer = timer
    }

    private func askLaterTick() {
        namesLater.timer = nil
        guard askLaterOn else { return }
        Task { [weak self] in
            let allowed = await Notifier.notificationsAllowed()
            self?.runAskLaterTick(canPresent: allowed)
        }
    }

    private func runAskLaterTick(canPresent: Bool) {
        guard askLaterOn else { return }
        namesLater.canPresent = canPresent
        namesLater.lastWake = Date()
        let entries = askLaterEntries()
        let result = AskLaterPolicy.tick(entries, now: Date(), ownerBusy: capture.namesFormsHeld, canPresent: canPresent)
        for entry in result.updated {
            saveAskLater(entry)   // a spent entry is KEPT: the menu lists it; a failed save is counted in memory
        }
        for base in result.remind {
            guard let entry = entries.first(where: { $0.base == base }) else { continue }
            let text = AskLaterPolicy.reminderText(entry)
            notifier.notifyNames(kind: .later, base: base, title: text.title, body: text.body)
            log("Asked again who was in a recording")   // no name, no title
        }
        rearmAskLaterTimer()
    }

    // MARK: The menu item

    /// "N meetings need names…": reminders that were used up. Zero (hidden) with the option off.
    func refreshNamesNeeded(_ entries: [AskLaterEntry]? = nil) {
        guard askLaterOn else { namesNeeded = 0; return }
        namesNeeded = AskLaterPolicy.spent(entries ?? askLaterEntries(), now: Date()).count
    }

    /// The menu item: the form for the oldest meeting still without names.
    func askNamesForOldest() {
        guard let oldest = AskLaterPolicy.spent(askLaterEntries(), now: Date()).first else {
            refreshNamesNeeded()
            return
        }
        openNamesForm(kind: .later, base: oldest.base)
    }

    // MARK: Opening the form

    /// A notification (or the menu item) was used: the same form, for that recording.
    func openNamesForm(kind: Notifier.NamesKind, base: String) {
        let cfg = config
        let workDir = namesWorkDir
        guard let url = Self.recordingURL(forBase: base, in: Config.resolvePath(cfg.recordingsDir)) else {
            log("Names form for \(base): the recording is no longer in the recordings folder")
            if kind == .later { removeAskLater(base); refreshNamesNeeded() }
            return
        }
        // Another form is open (or its question is about to be): never a second modal on top, and no hint either.
        guard !capture.formOpen, !capture.dayMapPanelOpen else { log("Names form for \(base): another question is open, ignored"); return }
        guard !capture.recordingBusy else {
            notifier.notifyNames(kind: kind, base: base, title: "Finish the recording first",
                                 body: "Click here again once it has ended to say who was in \(DroppedFileSheet.displayName(url.lastPathComponent)).")
            return
        }
        let before = SpeakerHints.load(workDir: workDir, base: base)
        let languageBefore = LanguageOverride.load(workDir: workDir, base: base)
        let opened: Bool
        switch kind {
        case .later:
            opened = capture.askNames(for: url, heading: "Who was in this meeting?",
                                      informative: "The recording was written up without names. What you add updates the note (the previous version is kept). Leave it blank to leave the note as it is.")
        case .dropped:
            let prefill = namesLater.prefills[base]
                ?? DroppedFileSheet.prefill(workDir: workDir, base: base, record: nil,
                                            linkDuplicateCalls: cfg.notes.linkDuplicateCalls, owner: cfg.noteOwner)
            opened = capture.askNames(for: url, heading: "Who is in \(DroppedFileSheet.displayName(url.lastPathComponent))?",
                                      prefilled: prefill,
                                      informative: "This file was added to your recordings folder. What you add updates the note (the previous version is kept). Leave it blank to leave the note as it is.")
        }
        guard opened else { return }
        notifier.removeNamesNotification(kind: kind, base: base)
        namesLater.prefills[base] = nil
        if kind == .later { removeAskLater(base) }   // answered or declined: done
        refreshNamesNeeded()
        applyLateAnswer(base: base, before: before, languageBefore: languageBefore)
    }

    // MARK: Applying the answer

    /// The sheets are already saved (merged) by the form. Regenerate the note when they differ in something a
    /// regenerate applies (`LateAnswer.plan`); never a rename (the form has no label-to-name mapping).
    func applyLateAnswer(base: String, before: SpeakerHints?, languageBefore: LanguageOverride?) {
        guard let store = store() else { return }
        let after = SpeakerHints.load(workDir: namesWorkDir, base: base)
        let languageAfter = LanguageOverride.load(workDir: namesWorkDir, base: base)
        let plan = LateAnswer.plan(
            before: before, after: after, languageBefore: languageBefore, languageAfter: languageAfter,
            noteExists: FileManager.default.fileExists(atPath: store.notePath(base).path),
            processingStartedAt: store.processingStartedAt(base), answeredAt: Date())
        switch plan {
        case .nothing:
            log("Names for \(base): nothing new for the note")
        case .saveOnly:
            log("Names for \(base) saved; the recording has not been read yet and will use them")
        case .regenerate:
            log("Names for \(base) saved; applying them to the note")
            Task { await self.regenerateForLateAnswer(base: base) }
        case .regenerateWhenNoteExists:
            log("Names for \(base) saved; the note is regenerated when it is written")
            awaitNoteThenRegenerate(base: base)
        }
    }

    /// Regenerate for a late answer. A regenerate of the same note that is running or waiting makes it return
    /// "skipped": retry once that finishes (`RegenerateRetry`, bounded), and if it still cannot run say so
    /// instead of dropping the answer silently.
    private func regenerateForLateAnswer(base: String) async {
        var attempt = 0
        while true {
            attempt += 1
            let result = await regenerateNote(base: base, options: RegenerateOptions(), afterLateAnswer: true)
            switch RegenerateRetry.next(skipped: result.status == .skipped, attempt: attempt) {
            case .done:
                log("Names for \(base): regenerate finished (\(result.status))")
                return
            case .retry(let after):
                try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
            case .giveUp:
                log("Names for \(base): the note could not be regenerated now (\(result.message))")
                notifyUser(title: RegenerateRetry.giveUpNotice.title,
                           body: "\(base): \(RegenerateRetry.giveUpNotice.body)")
                return
            }
        }
    }

    /// Poll (bounded: every 20 s for up to 3 h, only while an answer is waiting) until the note exists and no
    /// pass is running, then regenerate. Nothing runs when nothing is waiting.
    private func awaitNoteThenRegenerate(base: String) {
        guard namesLater.awaitingNote.insert(base).inserted else { return }
        Task { [weak self] in
            for _ in 0..<540 {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self else { return }
                guard let store = self.store() else { continue }
                if FileManager.default.fileExists(atPath: store.notePath(base).path), !self.isScanning {
                    self.namesLater.awaitingNote.remove(base)
                    await self.regenerateForLateAnswer(base: base)
                    return
                }
            }
            self?.namesLater.awaitingNote.remove(base)
        }
    }

    // MARK: Dropped files

    /// The watcher is about to process `url`. `DroppedFileSheet.offerPlan` decides: a file that did not come from
    /// the built-in recorder, with the option on, no sheet and nothing offered before, gets a notification that
    /// opens the form (asked once, never held back); a file in a batch of more than three is only marked, so a
    /// later pass does not ask about days-old imports.
    ///
    /// What really happens with a twin's sheet: this runs BEFORE `Pipeline.processOne`, but processOne then calls
    /// `DuplicateCallLink.register`, which still copies a same-call twin's sheet into `<base>.speakers.json`
    /// (unchanged: that is `notes.link_duplicate_calls`). The note is therefore written with the copied names, and
    /// the question is still asked afterwards: the form opens on the sheet as saved (the copy), so the owner
    /// confirms or corrects it, and a correction regenerates the note. Nothing is held back for it.
    func offerNamesForDroppedFile(_ url: URL, pendingCount: Int, config cfg: Config) {
        guard cfg.notes.askParticipantsForDroppedFiles else { return }
        let workDir = namesWorkDir
        let base = DistavoState.baseFor(recordingsDir: Config.resolvePath(cfg.recordingsDir), path: url)
        // Whether a banner can be shown is asked at the moment of the offer (below), never cached from launch.
        let plan = DroppedFileSheet.offerPlan(
            enabled: true, canPresent: true, url: url, workDir: workDir, base: base,
            pendingCount: pendingCount, offeredThisSession: namesLater.offered.contains(base))
        guard plan != .ignore else { return }
        namesLater.offered.insert(base)
        guard plan == .offer else {
            if !DroppedFileSheet.markOffered(workDir: workDir, base: base) {
                log("Could not remember that \(url.lastPathComponent) was skipped; it is not offered again this session")
            }
            log("\(pendingCount) recordings arrived at once: not asking who is in them")
            return
        }
        let text = DroppedFileSheet.notificationText(fileName: url.lastPathComponent)
        let linkDuplicateCalls = cfg.notes.linkDuplicateCalls
        let owner = cfg.noteOwner
        let deps = self.deps
        // The prefill reads other recordings' sheets from disk: off the main actor, then back here.
        Task { [weak self] in
            guard await Notifier.notificationsAllowed() else {
                // Cannot be shown: nothing is marked, so nothing is lost; it is simply not asked this time.
                self?.namesLater.offered.remove(base)
                self?.log("Notifications are off: not asking who is in a dropped file")
                return
            }
            if !DroppedFileSheet.markOffered(workDir: workDir, base: base) {
                self?.log("Could not remember that a dropped file was offered; it is not offered again this session")
            }
            var record: CallRecord?
            if let time = await deps.recordingStart(url), let seconds = await deps.audioDurationSeconds(url), seconds > 0 {
                record = CallRecord(base: base, time: time, durationSeconds: seconds, isLiveCapture: false)
            }
            let prefill = await Task.detached(priority: .utility) {
                DroppedFileSheet.prefill(workDir: workDir, base: base, record: record,
                                         linkDuplicateCalls: linkDuplicateCalls, owner: owner)
            }.value
            guard let self else { return }
            self.namesLater.prefills[base] = prefill
            self.notifier.notifyNames(kind: .dropped, base: base, title: text.title, body: text.body)
            self.log("Asked who is in \(DroppedFileSheet.displayName(url.lastPathComponent))")
        }
    }
}
