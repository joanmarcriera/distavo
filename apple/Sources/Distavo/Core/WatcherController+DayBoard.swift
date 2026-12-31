#if EDITION_DIRECT
import AppKit
import Combine
import DistavoCore

// The day board, watcher side (docs/day-board.md). `DayBoard.build` (DistavoCore) decides everything the window
// shows; this file resolves the folders, gathers what only the app knows (`DayBoard.Extra`), runs the scan OFF the
// main actor, one at a time, and forwards the three things the owner can do that write: type an objective, tick
// one, "Add to today" (all only ever the day file, through `DayPlan`).
//
// The day an action writes to is the model's own day and the stamp it was built with, never the clock at the moment
// of the click: a window left open past midnight still shows (and writes) the day it was built for until the next
// refresh rebuilds it for the new day (the refresh key includes the calendar day). A task of a NOTE ("Open from
// today", a person's card) is ticked through `toggleActionItem`, the same path as the Action Items window (scan-lock
// wait, `.busy` / `.noteChanged` as words).
//
// With `cockpit.day_board` off nothing here runs: no timer, no subscription, no scan, no window, no menu item, no
// file, no log line. With it on, nothing runs while the window is closed either: the 30 s timer and the
// subscriptions exist only while it is open, and a refresh skips the rebuild when `DayBoard.fingerprint` and the
// app's `Extra` are what they were (a stat-only listing, no note is opened).

@MainActor
final class DayBoardRuntime {
    let model = DayBoardViewModel()
    let cache = NotesLibraryCache()
    var timer: Timer?
    var subscriptions: [AnyCancellable] = []
    var refreshing = false
    var again = false
    var againForced = false
    var lastKey: String?
    /// Whether the last refresh computed the spoken proposals (a change rebuilds the board once).
    var spokenWasOn = false
}

extension WatcherController {

    func wireDayBoard() {
        let vm = dayBoardRuntime.model
        vm.add = { [weak self] text in self?.dayBoardAdd(text) }
        vm.toggle = { [weak self] item, done in self?.dayBoardToggle(item, done: done) }
        vm.addToToday = { [weak self] item in self?.dayBoardAddToToday(item) }
        vm.tickNote = { [weak self] item in self?.dayBoardTickNoteTask(item) }
        vm.tickHeard = { [weak self] p in self?.dayBoardTickHeard(p) }
        vm.dismissHeard = { [weak self] p in self?.dayBoardAnswerSpoken(id: p.id, .dismissed) }
        vm.usePlan = { [weak self] o in self?.dayBoardUsePlan(o) }
        vm.dismissPlan = { [weak self] o in self?.dayBoardAnswerSpoken(id: o.id, .dismissed) }
        vm.openNote = { url in NSWorkspace.shared.open(url) }
        vm.openVoices = { [weak self] in self?.showNameVoices() }
        DayBoardWindowController.shared.onClose = { [weak self] in self?.dayBoardClosed() }
        dayBoardAvailable = config.cockpit.dayBoard
    }

    /// Follows `cockpit.day_board`: off closes the window and stops everything.
    func refreshDayBoardAvailability() {
        dayBoardAvailable = config.cockpit.dayBoard
        if !dayBoardAvailable { DayBoardWindowController.shared.close(); stopDayBoardWatching() }
        // Piece 2: switching the proposals on or off rebuilds an open board once (the key carries the option).
        if dayBoardAvailable, dayBoardRuntime.spokenWasOn != config.cockpit.spokenProposalsActive, DayBoardWindowController.shared.isVisible {
            refreshDayBoard(force: true)
        }
    }

    func showDayBoard() {
        guard config.cockpit.dayBoard else { return }
        log("Day board: window opened")
        DayBoardWindowController.shared.show(model: dayBoardRuntime.model)
        startDayBoardWatching()
        refreshDayBoard(force: true)
    }

    private func dayBoardClosed() { stopDayBoardWatching() }

    private func startDayBoardWatching() {
        let rt = dayBoardRuntime
        guard rt.timer == nil else { return }
        rt.timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshDayBoard(force: false) }
        }
        rt.subscriptions = [
            capture.$isRecording.dropFirst().sink { [weak self] _ in Task { @MainActor in self?.refreshDayBoard(force: false) } },
            queueModel.$queue.dropFirst().debounce(for: .seconds(2), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in Task { @MainActor in self?.refreshDayBoard(force: false) } },
        ]
    }

    private func stopDayBoardWatching() {
        let rt = dayBoardRuntime
        rt.timer?.invalidate(); rt.timer = nil
        rt.subscriptions = []
    }

    /// After a note is written: only while the window is open.
    func refreshDayBoardAfterNote() {
        guard config.cockpit.dayBoard, DayBoardWindowController.shared.isVisible else { return }
        refreshDayBoard(force: false)
    }

    /// What only the app knows: the recording running now and the recordings with no note yet.
    private func dayBoardExtra() -> DayBoard.Extra {
        let zone = TimeZone.current
        var byBase: [String: DayBoard.Extra.Pending] = [:]
        func add(_ base: String, _ state: DayBoard.Session.State, reason: String?, duration: Double?) {
            let start = DayBoard.startDate(ofBase: base, timeZone: zone)
            let clock = start.map { Self.dayBoardClock.string(from: $0) }
            byBase[base] = .init(base: base, title: clock.map { "Recording at \($0)" } ?? "Recording", start: start,
                                 durationSeconds: duration, state: state, reason: reason)
        }
        for item in queueModel.queue.items {
            switch item.state {
            case .waiting, .copying, .deferred: add(item.base, .waiting, reason: nil, duration: item.durationSeconds)
            case .converting, .transcribing, .summarising: add(item.base, .processing, reason: nil, duration: item.durationSeconds)
            case .tooShort: add(item.base, .keptWithoutNote, reason: "too short", duration: item.durationSeconds)
            case .failed: add(item.base, .keptWithoutNote, reason: "failed", duration: item.durationSeconds)
            case .held: add(item.base, .keptWithoutNote, reason: "note waiting", duration: item.durationSeconds)
            case .done, .cancelled, .skipped: break
            }
        }
        for r in tooShortRecordings where byBase[r.base] == nil { add(r.base, .keptWithoutNote, reason: "too short", duration: nil) }
        for r in failedRecordings where byBase[r.base] == nil { add(r.base, .keptWithoutNote, reason: "failed", duration: nil) }
        return DayBoard.Extra(recordingSince: capture.recordingStartedAt, pending: byBase.values.sorted { $0.base < $1.base })
    }

    private static let dayBoardClock: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; return f
    }()

    /// Test home only: `DISTAVO_TEST_DAYBOARD_DAY=yyyy-MM-dd` shows that day (noon) instead of today, so a copy of
    /// earlier notes can be looked at. Outside a test home the variable is ignored.
    private static let dayBoardTestDay: Date? = {
        guard Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
              let text = ProcessInfo.processInfo.environment["DISTAVO_TEST_DAYBOARD_DAY"] else { return nil }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text + " 12:00")
    }()

    /// One refresh at a time; a request that arrives meanwhile runs once more afterwards. `force` rebuilds even when
    /// nothing a listing can see has changed (opening the window, a write of the board's own).
    func refreshDayBoard(force: Bool) {
        let rt = dayBoardRuntime
        guard config.cockpit.dayBoard, DayBoardWindowController.shared.isVisible else { return }
        rt.model.now = Date()
        if rt.refreshing { rt.again = true; rt.againForced = rt.againForced || force; return }
        rt.refreshing = true
        let notes = Config.resolvePath(config.notesDir), work = Config.resolvePath(config.workDir)
        let owner = config.noteOwner, zone = TimeZone.current, extra = dayBoardExtra(), cache = rt.cache
        let useVoices = config.transcribe.voiceProfiles
        let cockpit = config.cockpit
        let spokenOn = cockpit.spokenProposalsActive
        let shownSessions = rt.model.model?.sessions ?? []
        let day = Self.dayBoardTestDay ?? Date(), previousKey = force ? nil : rt.lastKey
        Task {
            let result: (key: String, model: DayBoardModel, spoken: SpokenProposalsModel?)? = await Task.detached(priority: .utility) {
                // Voices the owner named and asked Distavo to remember: who a `by_voice` name may be listed as. Only
                // with `transcribe.voice_profiles` on (biometric data: the file is not even opened otherwise).
                let remembered = useVoices ? Set(VoiceProfileStore.load(supportDir: NameGlossary.defaultSupportDir,
                                                                        model: VoiceProfileStore.builtInModel).profiles.map(\.name)) : []
                // Piece 2 adds its own stat-only part to the key only while the option is on: off, the key is piece 1's
                // (`refreshKeyPart` is "" then; the decision lives in the core and is tested there).
                let key = DayBoard.refreshKey(day: day, notesDir: notes, workDir: work, timeZone: zone, extra: extra,
                                              rememberedVoices: remembered)
                    + SpokenProposals.refreshKeyPart(config: cockpit, day: day, workDir: work, timeZone: zone,
                                                     sessions: shownSessions, ownerName: owner)
                if key == previousKey { return nil }
                let built = DayBoard.build(day: day, notesDir: notes, workDir: work, ownerName: owner,
                                           glossary: NameGlossary.load(supportDir: NameGlossary.defaultSupportDir),
                                           timeZone: zone, extra: extra, cache: cache, now: Date(),
                                           rememberedVoices: remembered)
                let spoken = SpokenProposals.computeIfActive(config: cockpit, model: built, workDir: work, ownerName: owner, timeZone: zone)
                return (key, built, spoken)
            }.value
            if let result { rt.lastKey = result.key; rt.model.model = result.model; rt.model.spoken = result.spoken; rt.spokenWasOn = spokenOn }
            rt.model.pendingTicks = []
            rt.refreshing = false
            if rt.again {
                let forced = rt.againForced
                rt.again = false; rt.againForced = false
                self.refreshDayBoard(force: forced)
            }
        }
    }

    // MARK: What the owner can do (each writes the day file only)

    private func dayBoardAdd(_ text: String) {
        let rt = dayBoardRuntime
        let notes = Config.resolvePath(config.notesDir), zone = TimeZone.current
        guard let shown = rt.model.model else { return }
        let stamp = shown.objectivesStamp, day = shown.day
        Task {
            let outcome: Result<Void, Error> = await Task.detached {
                Result { try DayPlan.append(objective: text, day: day, notesDir: notes, timeZone: zone, expecting: stamp) }.map { _ in () }
            }.value
            switch outcome {
            case .success: rt.model.typed = ""; rt.model.message = nil
            case .failure(let e as DayPlanError) where e == .emptyLine: rt.model.message = nil
            case .failure(let e): rt.model.message = e.localizedDescription
            }
            self.refreshDayBoard(force: true)
        }
    }

    private func dayBoardToggle(_ item: ActionItem, done: Bool) {
        let rt = dayBoardRuntime
        Task {
            let outcome: Result<Void, Error> = await Task.detached { Result { try DayPlan.toggle(item: item, to: done) } }.value
            if case .failure(let e) = outcome { rt.model.message = e.localizedDescription } else { rt.model.message = nil }
            self.refreshDayBoard(force: true)
        }
    }

    private func dayBoardAddToToday(_ item: ActionItem) {
        let rt = dayBoardRuntime
        let notes = Config.resolvePath(config.notesDir), zone = TimeZone.current
        guard let shown = rt.model.model else { return }
        let stamp = shown.objectivesStamp, day = shown.day
        Task {
            let outcome: Result<DayPlan.Added, Error> = await Task.detached {
                Result { try DayPlan.addToToday(item, day: day, notesDir: notes, timeZone: zone, expecting: stamp) }
            }.value
            switch outcome {
            case .success(let added): rt.model.message = added.movedOnSource ? nil : "Added. Yesterday's line could not be marked as moved, so it may be listed twice."
            case .failure(let e): rt.model.message = e.localizedDescription
            }
            self.refreshDayBoard(force: true)
        }
    }

    /// Tick a task of a note. Same code as the Action Items window: waits for the scan lock (up to about 3 s), then
    /// one byte; `.busy` and `.noteChanged` come back as the words the window already uses. The board then refreshes.
    private func dayBoardTickNoteTask(_ item: ActionItem) {
        let rt = dayBoardRuntime
        rt.model.pendingTicks.insert(item.id)
        Task {
            do {
                try await self.toggleActionItem(item, done: true)
                rt.model.taskNotice = nil
            } catch {
                rt.model.pendingTicks.remove(item.id)
                rt.model.taskNotice = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self.refreshDayBoard(force: true)
        }
    }

    // MARK: Spoken proposals (cockpit piece 2: "Heard today"; each answer writes ONE outcome to the day's store)

    /// "Tick": the item is ticked through the board's own path (a task of a note through `toggleActionItem`, the
    /// same code as the Action Items window; an objective through `DayPlan.toggle`). The outcome is recorded only
    /// when the tick worked: a `.noteChanged` or `.busy` leaves the row and says why.
    private func dayBoardTickHeard(_ p: SpokenDone.Proposal) {
        let rt = dayBoardRuntime
        guard rt.model.busySpoken.insert(p.id).inserted else { return }   // a second click while it runs does nothing
        Task {
            defer { rt.model.busySpoken.remove(p.id) }
            do {
                if p.isObjective {
                    let item = p.item
                    try await Task.detached { try DayPlan.toggle(item: item, to: true) }.value
                } else {
                    try await self.toggleActionItem(p.item, done: true)
                }
                rt.model.taskNotice = nil
                await self.dayBoardRecordSpoken(id: p.id, .accepted)
            } catch {
                rt.model.taskNotice = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            self.refreshDayBoard(force: true)
        }
    }

    /// "Use": one objective line in today's day file (`DayPlan.append`, its Stamp guard), never the task boxes.
    private func dayBoardUsePlan(_ offer: SpokenPlan.Offer) {
        let rt = dayBoardRuntime
        let notes = Config.resolvePath(config.notesDir), zone = TimeZone.current
        guard let shown = rt.model.model, rt.model.busySpoken.insert(offer.id).inserted else { return }
        let stamp = shown.objectivesStamp, day = shown.day
        Task {
            defer { rt.model.busySpoken.remove(offer.id) }
            var outcome: Result<Void, Error> = await Task.detached {
                Result { try DayPlan.append(objective: offer.objectiveLine, day: day, notesDir: notes, timeZone: zone, expecting: stamp) }.map { _ in () }
            }.value
            // The file changed since the board read it. If the line is already in it (an earlier click got through)
            // the plan IS in today's objectives: that is success, not a banner.
            if case .failure(let e) = outcome, (e as? DayPlanError) == .changedOutside,
               await Task.detached(operation: { DayPlan.contains(line: offer.objectiveLine, day: day, notesDir: notes, timeZone: zone) }).value {
                outcome = .success(())
            }
            switch outcome {
            case .success: rt.model.message = nil; await self.dayBoardRecordSpoken(id: offer.id, .accepted)
            case .failure(let e): rt.model.message = e.localizedDescription
            }
            self.refreshDayBoard(force: true)
        }
    }

    /// "Not this".
    private func dayBoardAnswerSpoken(id: String, _ outcome: CockpitStore.Outcome) {
        let rt = dayBoardRuntime
        guard rt.model.busySpoken.insert(id).inserted else { return }
        Task {
            defer { rt.model.busySpoken.remove(id) }
            await self.dayBoardRecordSpoken(id: id, outcome)
            self.refreshDayBoard(force: true)
        }
    }

    private func dayBoardRecordSpoken(id: String, _ outcome: CockpitStore.Outcome) async {
        let rt = dayBoardRuntime
        guard let day = rt.model.model?.day else { return }
        let work = Config.resolvePath(config.workDir), zone = TimeZone.current
        let result: Result<CockpitStore.Counts, Error> = await Task.detached {
            Result { try CockpitStore.record(id: id, outcome: outcome, workDir: work, day: day, timeZone: zone) }
        }.value
        switch result {
        case .success(let counts): log(CockpitStore.logLine(counts))   // numbers only
        case .failure(let e): rt.model.taskNotice = "Could not save your answer: \(e.localizedDescription)"
        }
    }
}
#endif
