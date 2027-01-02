import Foundation
import AppKit
import Combine
import UniformTypeIdentifiers
import DistavoCore
import DistavoEmbedded

/// Menu-bar controller — the GUI-agnostic core, mirroring the Python
/// `WatcherController`. Owns config, the scan loop, status, the deferred set,
/// and the manual actions. Heavy work runs off the main actor inside the
/// (nonisolated) DistavoCore pipeline; this class only marshals state + UI.
@MainActor
final class WatcherController: ObservableObject {
    /// Drives the menu-bar glyph. Precedence (high→low): a live recording wins,
    /// then the current processing phase, then an unread new note, then idle.
    /// `recordingSilent` = recording, but a silence suggestion is pending (#2665).
    enum IconState { case idle, recording, recordingSilent, recordingMarked, loading, transcribing, done }

    @Published private(set) var status = "Idle"
    @Published private(set) var iconState: IconState = .idle
    @Published var isPaused = false
    @Published private(set) var allowLocalOllama: Bool
    @Published private(set) var watchIntervalSeconds: Int
    @Published private(set) var hasLastNote = false
    @Published private(set) var lastError: String?
    @Published private(set) var recentActivity: [String] = []
    /// Recordings sitting on a `.failed` marker. Unlike `lastError` (which only
    /// reflects the current run and resets on relaunch), this is read from disk,
    /// so a recording that failed weeks ago stays visible until it is retried.
    @Published private(set) var failedRecordings: [(base: String, error: String)] = []
    /// Recordings set aside as too short to transcribe (Vikunja #2185), read
    /// from their `.tooshort` markers like `failedRecordings`. The menu offers
    /// to move each one to the Bin.
    @Published private(set) var tooShortRecordings: [(base: String, reason: String)] = []
    /// Recordings whose conversion failed identically twice (`.unreadable`, Vikunja #5283/#5404): skipped
    /// until the user picks Retry or Move to Bin in the menu, or "Process now".
    @Published private(set) var unreadableRecordings: [(base: String, reason: String)] = []
    /// "Low disk space: 3.4 GB free" while the recordings volume has under 25 GB (Vikunja #6670), else nil.
    /// Read by `refreshDiskLine` from the watch loop, at most once a minute; see `WatcherController+DiskLine`.
    @Published var lowDiskLine: String?
    var lastDiskRead: TimeInterval?
    /// "Compacting recordings: 3 of 12" while a lossless compaction pass runs (`WatcherController+Compaction`), else nil.
    @Published var compactionStatus: String?
    var compactionTask: Task<Void, Never>?
    /// How many finished recordings a compaction could certainly convert, when the once-a-launch scan found some and the
    /// owner has not dealt with the suggestion; the menu shows one line for it. Never a dialog.
    @Published var compactionOffer: Int?
    /// Transcription copies in the work folder as last counted (`WatcherController+WorkWavs`), for Settings.
    @Published var workWavPlan: WorkWavCleanup.Plan?
    @Published var workWavBusy = false
    var lastWorkWavPass: Date?
    /// "Catalan 92%, English 71%" from the last recording the router detected
    /// a language for (Vikunja #2161); survives relaunch via UserDefaults so
    /// Settings can caption the Language picker with it.
    @Published private(set) var lastDetectedLanguages: String? =
        UserDefaults.standard.string(forKey: WatcherController.lastDetectedKey)

    /// The `ModelCoordinator`'s latest progress message, published unconditionally
    /// (unlike `status`, which only moves while `processingActive`) so Settings'
    /// "Download now" can show it. This controller owns the coordinator's one
    /// `setProgressHandler` registration at runtime — Settings reads this
    /// property instead of registering its own handler.
    @Published private(set) var modelProgress: String?

    private(set) var config: Config
    private(set) var deps: PipelineDeps   // read by WatcherController+Queue
    let notifier = Notifier()   // read by WatcherController+NamesLater
    @Published var namesNeeded = 0   // "N meetings need names…" in the menu (WatcherController+NamesLater); 0 = hidden
    let namesLater = NamesLaterState()   // "Ask Me Later" / dropped-file question, WatcherController+NamesLater
    private var recordingCancellable: AnyCancellable?
    private var silenceCancellable: AnyCancellable?
    private var keyMomentFlashCancellable: AnyCancellable?
    /// Direct-edition auto-updater (nil in App Store / Setapp builds, where the
    /// store handles updates).
    let updater: AppUpdater? = AppUpdaterFactory.make()

    /// Built-in meeting recorder (macOS 14.4+): records system audio + mic
    /// into the watched folder, where the normal pipeline picks it up.
    lazy var capture = MeetingCaptureController(
        folderProvider: { [weak self] in
            Config.resolvePath(self?.config.recordingsDir ?? Config().recordingsDir)
        },
        configProvider: { [weak self] in self?.config ?? Config() },

        notify: { [weak self] title, body in self?.notifier.notify(title: title, body: body) },
        log: { [weak self] message in self?.log(message) },
        suggestSilence: { [weak self] title, body in self?.notifier.notifySilence(title: title, body: body) },
        clearSilenceNotification: { [weak self] in self?.notifier.removeSilenceNotification() },
        notifyMicSilent: { [weak self] title, body, plan, token in
            self?.notifier.notifyMicSilent(title: title, body: body, plan: plan, token: token)
        },
        clearMicNotification: { [weak self] in self?.notifier.removeMicNotification() })
    /// Meeting auto-detect (Vikunja #2945): off unless enabled in Settings.
    lazy var meetingDetection = MeetingDetectionController(
        configProvider: { [weak self] in self?.config ?? Config() },
        isRecording: { [weak self] in self?.capture.isRecording ?? false },
        startRecording: { [weak self] in self?.capture.startIfIdle() },
        notifyOffer: { [weak self] title, body in self?.notifier.notifyMeeting(title: title, body: body) },
        clearNotification: { [weak self] in self?.notifier.removeMeetingNotification() },
        log: { [weak self] message in self?.log(message) })
    /// Scheduled recording's tick state (WatcherController+Schedule.swift); inert while `schedule.enabled` is off.
    lazy var scheduleRuntime = ScheduleRuntime()
    /// The day map's window and day (WatcherController+DayMap.swift); idle while `recording.day_map` is off.
    lazy var dayMapRuntime = DayMapRuntime()
    /// "Day Map…" in the menu: a cut day is in memory or its records are on disk, and the option is on.
    @Published var dayMapAvailable = false
    #if EDITION_DIRECT
    /// The day board's window state and scans (WatcherController+DayBoard.swift); idle while `cockpit.day_board` is off.
    lazy var dayBoardRuntime = DayBoardRuntime()
    /// "Day Board…" in the menu: follows `cockpit.day_board`.
    @Published var dayBoardAvailable = false
    #endif
    /// Transcribed recordings whose note waits for a summariser (Ollama or an on-device model), not for the unlock.
    @Published var transcriptsWaiting: [String] = []
    #if UNLOCK_ENABLED
    /// The one-time unlock (WatcherController+Unlock.swift, docs/unlock-design.md); App Store edition only.
    let unlock = WatcherController.makeUnlockCenter()
    /// Recordings whose note is waiting for the unlock, read from their markers.
    @Published var notesWaiting: [String] = []
    @Published var showsUnlockSheet = false
    #endif
    private let needsOnboarding: Bool
    private let activityLog = ActivityLog()

    private(set) var isScanning = false   // read by +Queue; written only here (see runExclusivePass)
    private(set) var processingActive = false
    /// Which sub-phase the current scan is in (loading vs transcribing); only
    /// meaningful while `processingActive`.
    private(set) var processingPhase: IconState = .loading
    private var unseenDone = false
    private var deferredBases: Set<String> = []
    private var lastDone: (base: String, note: URL?, transcript: URL?)?
    private var scanTask: Task<Void, Never>?
    /// Queue window model (#2952); all logic lives in WatcherController+Queue.swift.
    let queueModel = QueueModel()

    static let intervalChoices = [10, 20, 60, 300]
    /// "60s" → "1m"; shared by the menu and the settings picker.
    static func intervalLabel(_ seconds: Int) -> String {
        seconds % 60 == 0 ? "\(seconds / 60)m" : "\(seconds)s"
    }
    static let onboardedKey = "distavo.didOnboard"
    private static let lastDetectedKey = "distavo.lastDetectedLanguages"

    private static let localNetWarnedKey = "distavo.didWarnLocalNetwork"

    init(deps: PipelineDeps = .appLive()) {
        self.deps = deps
        self.needsOnboarding = !UserDefaults.standard.bool(forKey: Self.onboardedKey)
        // Fresh installs default to the on-device engine sized for this Mac;
        // existing config files keep whatever backend they already use.
        // An unreadable config gives defaults AND a log line, with the broken file kept beside it (#4374).
        let loaded = Config.loadReportingProblems(from: Config.defaultConfigURL,
                                                  fresh: .recommendedForThisMac())
        var cfg = loaded.config
        let configProblem = loaded.problem
        // A config carried over from another Mac may say "embedded" on
        // hardware that can't run it (Intel) — fall back to the server backend
        // rather than failing every recording.
        if cfg.transcribe.backend == "embedded" && !HardwareProbe.supportsEmbeddedTranscription {
            cfg.transcribe.backend = "server"
        }
        cfg.applyEnvOverrides()
        self.config = cfg
        self.watchIntervalSeconds = cfg.watchIntervalSeconds
        self.isPaused = !cfg.watchEnabled   // the pause is a setting: it survives a relaunch
        if !cfg.watchEnabled { self.status = "Paused" }
        self.allowLocalOllama = cfg.summarise.allowLocalFallback
        // #6759: a `.processing` marker that survived to launch means Distavo died on that recording (a normal
        // quit clears them, `clearMarkersOnQuit`). Set it aside instead of retrying it into another crash.
        interruptedAtLaunch = store()?.setAsideInterrupted() ?? []
        recentActivity = activityLog.recent(12)
        log("Distavo started")
        if let configProblem { log("Config problem: \(configProblem)") }
        // Map pipeline stage boundaries onto the icon (converting → loading;
        // transcribing/summarising → transcribing). Both backends emit these.
        self.deps.onPhase = { [weak self] phase in
            Task { @MainActor in self?.handlePhase(phase) }
        }
        #if UNLOCK_ENABLED
        self.deps.noteGate = unlockGate()
        #endif
        // A live recording flips the icon immediately (capture is a separate
        // ObservableObject, so observe it explicitly).
        recordingCancellable = capture.$isRecording
            .sink { [weak self] _ in Task { @MainActor in self?.refreshActivity() } }
        // The pending-silence notice recolours the icon the same way.
        silenceCancellable = capture.$silenceNotice
            .sink { [weak self] _ in Task { @MainActor in self?.refreshActivity() } }
        keyMomentFlashCancellable = capture.keyMoments.$flash   // #2950: marker cue
            .sink { [weak self] _ in Task { @MainActor in self?.refreshActivity() } }
        wireEmbeddedProgress()
        start()
    }

    /// Update the current processing sub-phase from a pipeline stage boundary.
    private func handlePhase(_ phase: ProcessingPhase) {
        guard processingActive else { return }
        queueModel.phase(phase)
        processingPhase = (phase == .converting) ? .loading : .transcribing
        refreshActivity()
    }

    /// Surface embedded-engine phases (model download, transcribing,
    /// diarizing, and the on-device summariser's map-reduce passes) in the menu
    /// status and the activity log.
    private func wireEmbeddedProgress() {
        Task {
            await EmbeddedTranscriber.shared.setProgressHandler { [weak self] message in
                self?.reportEmbeddedProgress(message)
            }
        }
        // On-device summarisation reports "Summarising part 2 of 6…" style
        // progress; a long meeting is many passes and would otherwise look stuck.
        EmbeddedSummariser.setProgressHandler { [weak self] message in
            self?.reportEmbeddedProgress(message)
        }
        // The coordinator carries language-detection and routing-decision
        // messages (LanguageDetector, ParakeetTranscriber, and the router's
        // note/"Using …" lines in AppPipelineDeps) — a separate handler from
        // EmbeddedTranscriber's own, not a duplicate of it.
        Task {
            await ModelCoordinator.shared.setProgressHandler { [weak self] message in
                self?.reportModelProgress(message)
            }
        }
    }

    /// The coordinator's handler: always publishes `modelProgress` (Settings'
    /// "Download now" reads it even when nothing is processing), then folds into
    /// the normal status/activity path only while a scan is actually running.
    private nonisolated func reportModelProgress(_ message: String) {
        Task { @MainActor [weak self] in self?.modelProgress = message }
        reportEmbeddedProgress(message)
    }

    private nonisolated func reportEmbeddedProgress(_ message: String) {
        Task { @MainActor [weak self] in
            guard let self, self.processingActive else { return }
            self.status = message
            self.log(message)
            // Refine the icon: the embedded engine loads/downloads the
            // model before it transcribes — the server path can't.
            if message.contains("Download") || message.contains("Loading")
                        || message.contains("Detecting") || message.hasPrefix("Using ") {
                self.processingPhase = .loading
            } else if message.contains("Transcribing") || message.contains("Identifying")
                        || message.contains("Summarising") || message.contains("Condensing") {
                self.processingPhase = .transcribing
            }
            self.refreshActivity()
        }
    }

    // MARK: Lifecycle

    private func start() {
        // Delegate + silence-notification actions (Vikunja #2665): route the
        // buttons to the recorder; both no-op if the recording already ended.
        notifier.configure()
        notifier.onSilenceAction = { [weak self] action in
            switch action {
            case .stopKeep: self?.capture.stopFromSilence()
            case .keepRecording: self?.capture.keepRecording()
            // The existing discard path: it shows the "Delete this recording?" confirmation first (#3929).
            case .stopDiscard: self?.capture.discard()
            }
        }
        // The silent-microphone warning's buttons (#3930): Open Microphone Settings / Switch Input… / Ignore.
        notifier.onMicAction = { [weak self] button, token, settings in
            self?.capture.micNoticeAction(button, token: token, settings: settings)
        }
        notifier.onMeetingAction = { [weak self] action in
            switch action {
            case .record: self?.meetingDetection.accept()
            case .notNow: self?.meetingDetection.decline()
            }
        }
        meetingDetection.configure()
        wireSchedule(notifier: notifier)   // scheduled recording: notification buttons + the tick (off unless enabled)
        capture.switchOnLiveAssist = { [weak self] in self?.switchOnLiveAssist(isDayMode: $0) }
        wireNamesLater()   // Ask Me Later reminders and the dropped-file question
        wireDayMap()   // the day map's window; nothing happens unless `recording.day_map` is on
        #if EDITION_DIRECT
        wireDayBoard()   // the day board; nothing happens unless `cockpit.day_board` is on
        #endif
        #if UNLOCK_ENABLED
        wireUnlock()
        #endif
        capture.applyRecordHotkeyConfig()   // #4001: the global start/stop shortcut, from launch
        notifier.requestAuthorization()
        scanTask = Task { [weak self] in await self?.runAfterLaunch() }
    }

    private func runAfterLaunch() async {
        applySandboxFoldersIfNeeded()
        // Unfinished recordings, only now: the App Store edition cannot read its folder before the line above.
        capture.stepStartupRecovery()
        // Which windows a launch opens is decided by `LaunchPlanner` (DistavoCore, `LaunchPlannerTests`), nowhere else.
        // `needsOnboarding` was computed in init, before the key below was written.
        let launch = launchPlan(didOnboard: !needsOnboarding)
        var tourWaitsForSetup = false
        if needsOnboarding {
            // First launch: the setup journey (docs/setup-journey.md) is shown INSTEAD of the Settings window, and the
            // tour decision runs when it closes. Not shown (a test home, or it was shown before): Settings, as before.
            if launch.windows.first == .journey {
                tourWaitsForSetup = true
                showSetupAtFirstLaunch { [weak self] in
                    guard let self else { return }
                    // Onboarded only now: a quit while the journey was open leaves the next launch a first run (Settings
                    // and the full tour; the journey itself is not repeated, `setup.journeyShown` is already set).
                    self.markOnboarded()
                    self.showTourAtLaunch(launch.tour)
                }
            } else {
                SettingsWindowController.shared.show(self)
            }
            notifier.notify(title: "Welcome to Distavo",
                            body: config.transcribe.backend == "embedded"
                                ? (MeetingCaptureController.isSupported ? "Record a meeting from the menu bar, or put a recording in your recordings folder."
                                    : "Put a recording in your recordings folder.") + " After the first one, Distavo shows you how its note can be written."
                                : "Choose your folders and point Distavo at your WhisperX & Ollama servers to begin.")
            if !tourWaitsForSetup { markOnboarded() }
        }
        // The app tour (docs/app-tour.md): the full tour for a new user, in front of the Settings window opened
        // above; what's new once per version for everybody else.
        if !tourWaitsForSetup { showTourAtLaunch(launch.tour) }
        seedLastNoteFromDisk()
        refreshFailedRecordings()
        announceInterrupted()   // #6759
        reconcileSearchIndex()   // #2942, background
        maybeWarnLocalNetwork()
        var offerChecked = false
        while !Task.isCancelled {
            if !isPaused { await scanOnce(.automatic) }
            if !offerChecked { offerChecked = true; maybeOfferCompaction() }   // #6670: after the first scan, a menu line only
            await refreshDiskLine()   // #6670: its own once-a-minute throttle, no timer of its own
            try? await Task.sleep(nanoseconds: UInt64(max(1, watchIntervalSeconds)) * 1_000_000_000)
        }
    }

    /// Seed "last note" from the newest note already on disk.
    ///
    /// `hasLastNote` used to start false and only become true after a recording
    /// was processed *in this run*, so after every relaunch both "Copy last
    /// transcript" and "Open last note" were greyed out even with a folder full
    /// of real notes. Only seeds when nothing has been processed yet this run,
    /// so it can never overwrite a fresher in-session result.
    private func seedLastNoteFromDisk() {
        guard lastDone == nil,
              let note = DistavoState.newestNote(
                inNotesDir: Config.resolvePath(config.notesDir)) else { return }
        let base = note.deletingPathExtension().lastPathComponent
        let transcript = Config.resolvePath(config.workDir)
            .appendingPathComponent("\(base).transcript.clean.txt")
        let haveTranscript = FileManager.default.fileExists(atPath: transcript.path)
        lastDone = (base, note, haveTranscript ? transcript : nil)
        hasLastNote = true
    }

    /// A user notification (for the KeyMoments extension, which cannot see `notifier`).
    func postNotice(title: String, body: String) { notifier.notify(title: title, body: body) }

    func showSettings() { SettingsWindowController.shared.show(self) }

    /// Open the timestamped activity log in the user's default text viewer.
    func openLog() { NSWorkspace.shared.open(activityLog.url) }

    func log(_ message: String) {
        let entry = activityLog.append(message)
        recentActivity.append(entry)
        if recentActivity.count > 12 { recentActivity.removeFirst(recentActivity.count - 12) }
    }

    func refreshActivity() {
        if capture.isRecording {
            iconState = capture.silenceNotice != nil ? .recordingSilent
                : (capture.keyMoments.flash ? .recordingMarked : .recording)   // #2950
        }
        else if processingActive { iconState = processingPhase }
        else if unseenDone { iconState = .done }
        else { iconState = .idle }
    }

    // MARK: Scanning

    func store() -> DistavoState.Store? {
        let workDir = Config.resolvePath(config.workDir)
        let notesDir = Config.resolvePath(config.notesDir)
        return try? DistavoState.Store(
            stateDir: workDir.appendingPathComponent(".state"), notesDir: notesDir)
    }

    /// Recordings set aside at launch because Distavo stopped while processing them (#6759); announced once
    /// the notifier is ready (`runAfterLaunch`).
    private var interruptedAtLaunch: [String] = []

    /// A normal quit (#6759): drop the in-flight `.processing` marker, so only a crash leaves one for
    /// `setAsideInterrupted` at the next launch. The file stays pending and is processed again next time.
    func clearMarkersOnQuit() { store()?.clearProcessingMarkers() }

    private func announceInterrupted() {
        guard !interruptedAtLaunch.isEmpty else { return }
        for base in interruptedAtLaunch {
            log("Set aside \(base): Distavo stopped while processing it last time; Process now tries it again")
        }
        let names = interruptedAtLaunch.prefix(2).joined(separator: ", ")
            + (interruptedAtLaunch.count > 2 ? " and \(interruptedAtLaunch.count - 2) more" : "")
        notifier.notify(title: "Recording set aside",
                        body: "Distavo stopped while processing \(names). It was set aside so it cannot stop Distavo "
                            + "again. Choose Process now in the menu to try once more.")
        interruptedAtLaunch = []
    }

    /// Re-read the failed set from disk so the menu reflects reality rather than
    /// only what happened since launch.
    func refreshFailedRecordings() {
        failedRecordings = store()?.failedBases() ?? []
        tooShortRecordings = store()?.tooShortBases() ?? []
        unreadableRecordings = store()?.unreadableBases() ?? []
        #if UNLOCK_ENABLED
        notesWaiting = noteHoldReason == nil ? [] : store()?.heldBases() ?? []
        #endif
        transcriptsWaiting = noteHoldReason == nil ? store().map { Pipeline.waitingTranscripts(config: config, store: $0) } ?? [] : []
    }

    /// Menu "Retry": release every unreadable recording and rescan (Vikunja #5404).
    func retryUnreadableRecordings() {
        Task { [weak self] in
            guard let self else { return }
            self.log("Retrying \(self.unreadableRecordings.count) unreadable recording(s)")
            self.store()?.retryUnreadable()
            self.refreshFailedRecordings()
            await self.scanOnce()
        }
    }

    /// Menu "Move to Bin" for an unreadable recording. Like the too-short path: the Bin (recoverable),
    /// and a file that changed size since the marker was set is released instead of trashed.
    func trashUnreadableRecording(_ base: String) {
        let recordingsDir = Config.resolvePath(config.recordingsDir)
        guard let url = Self.recordingURL(forBase: base, in: recordingsDir) else {
            store()?.clearUnreadable(base)
            refreshFailedRecordings()
            return
        }
        guard store()?.isUnreadable(base, currentSize: DistavoState.fileSize(url)) == true else {
            store()?.clearUnreadable(base)
            log("\(url.lastPathComponent) changed since it was marked unreadable — it will be processed instead")
            refreshFailedRecordings()
            return
        }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            store()?.clearUnreadable(base)
            log("Moved unreadable recording to the Bin: \(url.lastPathComponent)")
        } catch {
            log("Could not move \(url.lastPathComponent) to the Bin: \(error.localizedDescription)")
            notifier.notify(title: "Could not move recording to the Bin", body: error.localizedDescription)
        }
        refreshFailedRecordings()
    }

    /// Move a too-short recording to the Bin and forget its marker (Vikunja
    /// #2185). The Bin, not `removeItem`, so a mis-click is recoverable.
    func deleteTooShortRecording(_ base: String) {
        let recordingsDir = Config.resolvePath(config.recordingsDir)
        guard let url = Self.recordingURL(forBase: base, in: recordingsDir) else {
            // Already gone (deleted in Finder) — just drop the marker.
            store()?.clearTooShort(base)
            refreshFailedRecordings()
            return
        }
        // The marker is fingerprinted with the file it was set for: if a
        // different file now sits under that name, it is a real recording —
        // release it to the scanner instead of trashing it.
        guard store()?.isTooShort(base, currentSize: DistavoState.fileSize(url)) == true else {
            store()?.clearTooShort(base)
            log("\(url.lastPathComponent) was replaced since it was marked too short — it will be processed instead")
            refreshFailedRecordings()
            return
        }
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            store()?.clearTooShort(base)
            // Its Quick Notes (#2949) have nothing left to attach to.
            ScratchpadNotes.delete(workDir: Config.resolvePath(config.workDir), base: base)
            RecordingBookmarks.delete(workDir: Config.resolvePath(config.workDir), base: base)   // #2950
            log("Moved too-short recording to the Bin: \(url.lastPathComponent)")
        } catch {
            log("Could not delete \(url.lastPathComponent): \(error.localizedDescription)")
            notifier.notify(title: "Could not delete recording", body: error.localizedDescription)
        }
        refreshFailedRecordings()
    }

    func deleteAllTooShortRecordings() {
        for entry in tooShortRecordings { deleteTooShortRecording(entry.base) }
    }

    /// The recording whose sanitized, subfolder-aware base is `base`. Bases
    /// are one-way (unsafe characters become `_`), so this walks the folder
    /// the same way `iterPending` does and compares.
    nonisolated static func recordingURL(forBase base: String, in recordingsDir: URL) -> URL? {
        guard let en = FileManager.default.enumerator(
            at: recordingsDir, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        for case let url as URL in en {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  supportedExtensions.contains("." + url.pathExtension.lowercased()) else { continue }
            if DistavoState.baseFor(recordingsDir: recordingsDir, path: url) == base { return url }
        }
        return nil
    }

    /// Clear the failed markers and rescan, so a user who sees the warning has a
    /// way to act on it. Previously the only route was "Process now", which does
    /// not say that it retries failures.
    func retryFailedRecordings() {
        Task { [weak self] in
            guard let self else { return }
            self.log("Retrying \(self.failedRecordings.count) failed recording(s)")
            self.store()?.retryFailed()
            await self.scanOnce()
        }
    }

    /// Warn (once) that macOS is about to ask for Local Network permission, so the
    /// user understands the prompt and clicks Allow. Only when a LAN server is set.
    ///
    /// `NetworkScope.usesLocalNetwork` resolves each configured host with a
    /// synchronous `getaddrinfo`, so it must never run on the main actor: a
    /// remote summarise URL on a flaky DNS path would freeze the menu bar for
    /// the full resolver timeout (5-30 s) at launch and on every settings Save.
    /// Resolve off-actor, then present the alert back on the main actor.
    private func maybeWarnLocalNetwork() {
        guard !UserDefaults.standard.bool(forKey: Self.localNetWarnedKey) else { return }
        let cfg = config
        Task.detached(priority: .utility) { [weak self] in
            guard NetworkScope.usesLocalNetwork(cfg) else { return }
            await self?.presentLocalNetworkWarning()
        }
    }

    private func presentLocalNetworkWarning() {
        // Re-check: two resolutions can land here (launch + an early Save), and
        // the flag can only be set once we are back on the main actor.
        guard !UserDefaults.standard.bool(forKey: Self.localNetWarnedKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.localNetWarnedKey)
        let alert = NSAlert()
        alert.messageText = "Distavo needs Local Network access"
        alert.informativeText = """
        Your WhisperX/Ollama servers are on your local network, so macOS will now ask \
        permission to find devices on your network. Please click “Allow” — Distavo only uses \
        this to reach the servers you configured. You can change it later in \
        System Settings → Privacy & Security → Local Network.
        """
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// In the sandboxed edition, point the recordings/notes folders at the
    /// user-granted (bookmarked) locations. No-op elsewhere.
    private func applySandboxFoldersIfNeeded() {
        let access = SandboxFolders.ensureAccess()
        var changed = false
        if let recordings = access.recordings { config.recordingsDir = recordings.path; changed = true }
        if let notes = access.notes { config.notesDir = notes.path; changed = true }
        if changed { persist(backup: false) }
    }

    /// Second copy of a finished note in the configured vault folder (Vikunja #2954). Runs off
    /// the main actor (the vault may be a slow or network folder); a missing vault or any
    /// failure is logged and notified but NEVER affects the recording. Variant runs
    /// (`<base>@…`) are comparison artefacts and are not exported.
    private func exportToVault(_ result: ProcessResult) {
        guard let note = result.notePath else { return }
        exportToVault(base: result.base, note: note)
    }

    /// Also used after a speaker rename, so the vault copy never goes stale.
    func exportToVault(base: String, note: URL) {   // also used by +Voices
        let notes = config.notes
        guard notes.hasVault, !base.contains("@") else { return }
        let workDir = Config.resolvePath(config.workDir)
        // The vault must not sit inside a folder Distavo scans itself (duplicates in search / tasks).
        let avoiding = [config.notesDir, config.recordingsDir].map(Config.resolvePath)
        Task.detached(priority: .utility) { [weak self] in
            let title = NoteMeta.loadTitle(workDir: workDir, base: base)
            let (outcome, daily) = SandboxFolders.withVaultAccess(path: notes.vaultDir) { path -> (VaultExport.Outcome, VaultDailyPage.Outcome) in
                var scoped = notes
                scoped.vaultDir = path
                let copied = VaultExport.export(note: note, base: base, notes: scoped, workDir: workDir,
                                                title: title, avoiding: avoiding)
                // The day page (`+VaultDaily`, off unless `notes.vault_daily_page`): only after a copy that is in the vault.
                return (copied, Self.refreshVaultDailyPage(after: copied, base: base, notes: scoped, workDir: workDir))
            }
            await MainActor.run { [weak self] in
                self?.log("Vault copy of \(base): \(outcome.message)")
                if case .skipped(let why) = outcome {
                    self?.notifier.notify(title: "Note not copied to your vault", body: "\(base): \(why)")
                }
                self?.reportVaultDailyPage(daily, base: base)
            }
        }
    }

    /// Process all pending recordings (self-serializing so overlapping timer
    /// ticks and "Process now" can't double-process).
    /// `trigger`: only the timer is `.automatic`; every user-initiated entry point
    /// (Process now, Shortcuts/URL, Finder Service, Retry failed...) runs even while
    /// "Pause watching" is on - pause holds automatic work only (`PausePolicy`).
    func scanOnce(_ trigger: ScanTrigger = .userInitiated) async {
        if isScanning { return }
        guard PausePolicy.mayStart(trigger, paused: isPaused) else { return }
        isScanning = true
        defer { isScanning = false }

        let cfg = config
        guard let store = store() else { return }
        #if UNLOCK_ENABLED
        await unlock.waitForFirstAnswer()   // one short wait after launch, never again
        unlock.refreshInBackgroundIfNeeded()   // not awaited: the scan lock is held and an App Store call can hang
        await writeWaitingNotesWithoutRecording(config: cfg, store: store)
        #endif
        let pending = DistavoState.iterPending(
            recordingsDir: Config.resolvePath(cfg.recordingsDir), state: store, skippingHeld: noteHoldReason != nil)
        if pending.isEmpty {
            if !isPaused { status = "Idle" }
            refreshFailedRecordings()
            refreshActivity()
            await removeWorkWavsAfterPass()   // off unless `storage.remove_work_wavs`; the lock is held
            return
        }
        processingActive = true
        processingPhase = .loading
        refreshActivity()
        await runQueueLoop(pending, config: cfg, trigger: trigger)   // sequential, pause-aware (+Queue)
        processingActive = false
        if isPaused { status = "Paused" }   // a pause switched on mid-pass must not leave "Last note: …"
        refreshFailedRecordings()
        refreshActivity()
        await removeWorkWavsAfterPass()
    }

    /// Helpers for WatcherController+Queue (it cannot write the private(set) state).
    func setStatus(_ text: String) { status = text }

    /// Why new notes have to wait right now; always nil unless the unlock is compiled in.
    var noteHoldReason: String? {
        #if UNLOCK_ENABLED
        return unlockHoldReason
        #else
        return nil
        #endif
    }

    /// One processing pass under the single-flight lock for the +Queue extension
    /// (waits for a running scan, like `runVariant`). `onlyIf` is re-checked once
    /// the lock is held, so a pass with nothing to do never flashes the icon.
    /// For `+Feature` files: the controller's one notifier.
    func notifyUser(title: String, body: String) { notifier.notify(title: title, body: body) }

    func runExclusivePass(onlyIf: () -> Bool, _ body: () async -> Void) async {
        while isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
        isScanning = true
        defer { isScanning = false }
        guard onlyIf() else { return }
        processingActive = true
        processingPhase = .loading
        refreshActivity()
        await body()
        processingActive = false
        if isPaused { status = "Paused" }
        refreshFailedRecordings()
        refreshActivity()
    }

    /// `sourcePath` is the original recording, needed to queue a `WhenDoneAction`
    /// retry through `runVariant`. It is nil for a variant run's own result
    /// (`runVariant` below) so a retry action's re-run never re-triggers
    /// itself — `runWhenDoneActions` also guards on `result.base` containing
    /// "@" for the same reason, belt and braces.
    func handle(_ result: ProcessResult, sourcePath: URL? = nil) {
        queueModel.finish(result)
        // Day mode: what the voice check found and did. Numbers only, and no name (the title may come from a
        // calendar event); the line before or after it names the note when one was written.
        if let check = result.dayModeCheck { log(check) }
        // The summary template the note used (names only; `StopSheetTemplate.logLine`, Vikunja #6667).
        if let line = result.templateLine { log(line) }
        switch result.status {
        case .done:
            status = "Last note: \(result.base)"
            deferredBases.remove(result.base)
            lastDone = (result.base, result.notePath, result.transcriptPath)
            hasLastNote = result.notePath != nil
            unseenDone = true
            lastError = nil
            if let detected = result.detectedLanguages {
                log("Detected language: \(detected)")
                lastDetectedLanguages = detected
                UserDefaults.standard.set(detected, forKey: Self.lastDetectedKey)
            }
            log("Saved note: \(result.base)")
            indexForSearch(base: result.base, note: result.notePath)   // #2942
            logTasksReport(result.notePath)                            // #2941
            if result.message.contains("recording compacted") {
                log(result.message.replacingOccurrences(of: "note written; ", with: "")
                    .replacingOccurrences(of: "recording compacted", with: "Recording compacted"))
            }
            // A readable name (`NoteEntry.displayTitle`), cleaned of control characters; the log keeps the base.
            let shownName = NotesLibrary.notificationName(base: result.base, note: result.notePath,
                                                          workDir: Config.resolvePath(config.workDir))
            notifier.notify(title: "✅ Transcribed & summarised",
                            body: "\(shownName) — note ready.")
            exportToVault(result)
            autoExportSalesCall(result)
            refreshPeoplePagesAfterNote()
            #if EDITION_DIRECT
            refreshDayBoardAfterNote()
            #endif
            #if !EDITION_APPSTORE
            offerToNameVoices(afterNote: result.base)   // #2944: who were the two who spoke most?
            #endif
            if let sourcePath { runWhenDoneActions(result, sourcePath: sourcePath) }
        case .tooShort where result.dayModeNoWords:
            // A day session that was kept and has no words, or only a few: a line in the log, no notification (a day asks
            // nothing). The menu lists it with the too-short recordings, which can be moved to the Bin.
            status = "Day mode: a session had no words to write up"
            log("Day mode: no note for this session (\(result.message))")
        case .tooShort:
            status = "Too short: \(result.base)"
            log("Too short to transcribe — \(result.message): \(result.base)")
            notifier.notify(title: "Recording too short — delete it?",
                            body: "\(result.base): \(result.message). Delete it from the Distavo menu, "
                                + "or lower the minimum in Settings and choose Process now.")

        case .held:
            status = "Transcribed: \(result.base)"
            log("Transcribed, no note yet — \(result.message): \(result.base)")
            #if UNLOCK_ENABLED
            refreshFailedRecordings()
            announceWaitingNote()
            #endif

        case .deferredNeedLocal:
            let transcribed = result.transcriptPath != nil
            status = transcribed ? "Transcribed, note waiting: \(result.base)" : "Waiting for a summary model: \(result.base)"
            if !deferredBases.contains(result.base) {
                deferredBases.insert(result.base)
                log((transcribed ? "Transcribed, the note is waiting" : "Deferred") + " — \(result.message): \(result.base)")
                notifier.notify(title: transcribed ? "Transcribed. The note is waiting" : "The note is waiting",
                                body: (transcribed ? "The transcript of \(result.base) is saved. " : "\(result.base): ")
                                    + (result.needsAnotherSummariser
                                       ? "For the note, choose another way in Settings > Summaries: \(result.message)"
                                       : "Distavo writes the note when it can reach Ollama or the model chosen in "
                                         + "Settings > Summaries." + (transcribed ? onDeviceNotesHint : "")))
            }
            refreshFailedRecordings()   // the menu line and "Open Transcript", also in the middle of a long pass
            openQueueForFirstNote()
        case .deferred:
            status = "Waiting to retry: \(result.base)"
            log("Deferred — \(result.message): \(result.base)")
            // A server that has kept this recording waiting for three attempts: one notification, never more (#7048).
            if let notice = result.deferralNotice {
                notifier.notify(title: "Recording is still waiting", body: "\(result.base): \(notice)")
            }
            refreshFailedRecordings()
            openQueueForFirstNote()   // Ollama is there without the model: the command is in the queue
        case .failed:
            status = "Failed: \(result.base)"
            lastError = "\(result.base): \(result.message)"
            log("Failed: \(result.base) — \(result.message)")
            notifier.notify(title: "Processing failed", body: "\(result.base): \(result.message)")
        case .skipped:
            // Day mode deleted a session (docs/day-mode.md): say so in the log, with the time only.
            if let reason = result.dayModeDeleted {
                status = "Day mode: a session was deleted"
                log("Day mode deleted a session: \(reason.words)")   // no name: the title may come from a calendar event
            }
        }
        refreshActivity()
    }

    // MARK: Manual actions (menu)

    /// "Process a recording with…" (Vikunja #2159): pick a file, then an
    /// engine/model and a language, and run the pipeline once with those
    /// settings. The note is written beside the normal one as
    /// `<base>@<model>-<language>.md`, with its own markers, so the automatic
    /// run of the same file is neither pre-empted nor duplicated. The tool
    /// for comparing models on a real meeting without a terminal.
    func processRecordingWith() {
        let panel = NSOpenPanel()
        panel.title = "Process a recording with…"
        panel.message = "Choose a recording; you will pick the engine and language next."
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = supportedExtensions.compactMap { UTType(filenameExtension: String($0.dropFirst())) }
        panel.directoryURL = Config.resolvePath(config.recordingsDir)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let variant = chooseVariant(for: url) else { return }
        Task { [weak self] in await self?.runVariant(variant, on: url) }
    }

    /// The model + language sheet. Built-in engine: every catalog model plus
    /// Automatic; WhisperX server: its model sizes. Language: Automatic (the
    /// router picks) / Auto-detect within the model / a fixed language.
    func chooseVariant(for url: URL) -> ProcessVariant? {
        var chosen = config.transcribe
        let embedded = chosen.backend == "embedded" && HardwareProbe.supportsEmbeddedTranscription

        let modelPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        var modelIDs: [String] = []
        if embedded {
            modelPopup.addItem(withTitle: "Automatic (route by language)")
            modelIDs.append(EmbeddedModelCatalog.automaticID)
            for m in EmbeddedModelCatalog.models {
                modelPopup.addItem(withTitle: "\(m.displayName) — \(m.downloadLabel), \(m.ramLabel)")
                modelIDs.append(m.id)
            }
            modelPopup.selectItem(at: max(0, modelIDs.firstIndex(of: chosen.embeddedModel) ?? 0))
        } else {
            for size in ["tiny", "base", "small", "medium", "large-v2", "large-v3"] {
                modelPopup.addItem(withTitle: size)
                modelIDs.append(size)
            }
            modelPopup.selectItem(at: max(0, modelIDs.firstIndex(of: chosen.model) ?? 0))
        }

        let languagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        var languageCodes: [String] = []
        if embedded {
            languagePopup.addItem(withTitle: "Automatic — pick the engine by language")
            languageCodes.append(EmbeddedModelCatalog.automaticID)
        }
        for lang in WhisperLanguageCatalog.all {
            languagePopup.addItem(withTitle: lang.code.isEmpty ? "Auto-detect within the chosen model" : lang.englishName)
            languageCodes.append(lang.code)
        }
        languagePopup.selectItem(at: max(0, languageCodes.firstIndex(of: chosen.language) ?? 0))

        func row(_ label: String, _ control: NSView) -> NSView {
            let text = NSTextField(labelWithString: label)
            text.alignment = .right
            text.widthAnchor.constraint(equalToConstant: 90).isActive = true
            control.widthAnchor.constraint(equalToConstant: 340).isActive = true
            let stack = NSStackView(views: [text, control])
            stack.orientation = .horizontal
            stack.alignment = .firstBaseline
            return stack
        }
        let form = NSStackView(views: [row(embedded ? "Model:" : "WhisperX model:", modelPopup),
                                       row("Language:", languagePopup)])
        form.orientation = .vertical
        form.alignment = .trailing
        form.spacing = 8
        form.frame = NSRect(x: 0, y: 0, width: 440, height: 64)

        let alert = NSAlert()
        alert.messageText = "Process “\(url.lastPathComponent)” with…"
        alert.informativeText = "The note is written beside the normal one, named after the model and language, so you can compare them. The automatic run is not affected."
        alert.accessoryView = form
        alert.addButton(withTitle: "Process")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let modelID = modelIDs[max(0, modelPopup.indexOfSelectedItem)]
        let language = languageCodes[max(0, languagePopup.indexOfSelectedItem)]
        if embedded { chosen.embeddedModel = modelID } else { chosen.model = modelID }
        chosen.language = language
        return ProcessVariant(suffix: ProcessVariant.suffix(model: modelID, language: language),
                              transcribe: chosen)
    }

    /// Run one variant under the same single-flight lock as the scanner, so
    /// it never overlaps a timer tick (the built-in engines share memory and
    /// the model folder).
    func runVariant(_ variant: ProcessVariant, on url: URL) async {
        while isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
        isScanning = true
        defer { isScanning = false }
        let cfg = config
        processingActive = true
        processingPhase = .loading
        queueBeginVariant(variant, on: url)
        status = "Processing \(url.lastPathComponent) with \(variant.suffix)…"
        log("Processing \(url.lastPathComponent) with \(variant.suffix)")
        refreshActivity()
        // A repeat of the same variant is a deliberate re-run: clear its markers.
        store()?.clearFailed(variant.base(for: DistavoState.baseFor(
            recordingsDir: Config.resolvePath(cfg.recordingsDir), path: url)))
        let result = await Pipeline.processOne(path: url, config: cfg, deps: deps, variant: variant)
        if result.status == .skipped {
            notifier.notify(title: "Already processed with \(variant.suffix)",
                            body: "\(result.base).md exists — open the notes folder to compare.")
        }
        handle(result)
        processingActive = false
        refreshFailedRecordings()
        refreshActivity()
    }

    /// "Benchmark this Mac" (Vikunja #2160): measure every downloaded engine
    /// under the scanner's lock, store the results in the config and log them.
    @Published private(set) var benchmarkRunning = false

    func runBenchmark() {
        guard !benchmarkRunning else { return }
        benchmarkRunning = true
        Task { [weak self] in
            guard let self else { return }
            defer { self.benchmarkRunning = false }
            while self.isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
            self.isScanning = true
            defer { self.isScanning = false }
            let models = BenchmarkRunner.downloadedModels()
            guard !models.isEmpty else {
                self.modelProgress = "Nothing to benchmark — download a model first."
                return
            }
            self.log("Benchmarking \(models.count) downloaded model(s) on this Mac")
            let results = await BenchmarkRunner.run(
                models: models, workDir: Config.resolvePath(self.config.workDir),
                baseConfig: self.config.transcribe)
            self.config.benchmark = results
            self.persist()
            for r in results {
                let name = EmbeddedModelCatalog.model(id: r.modelID).displayName
                self.log(r.error.map { "Benchmark \(name): failed — \($0)" }
                    ?? "Benchmark \(name): \(String(format: "%.1f", r.secondsPerAudioMinute)) s per minute of audio"
                       + (r.peakMemoryMB.map { ", peak \($0) MB" } ?? ""))
            }
            self.modelProgress = "Benchmark finished — recommended: "
                + Benchmark.recommended(results: results, memoryBytes: HardwareProbe.physicalMemoryBytes).displayName
        }
    }

    /// "Process now" clears failed markers so every file gets retried, then scans. `includingNoSpeech`: false for
    /// the callers that are not that button, so day takes nobody spoke in stay set aside (`SpeechGate`).
    func processNow(includingNoSpeech: Bool = true) {
        Task { [weak self] in
            guard let self else { return }
            self.store()?.retryFailed(includingNoSpeech: includingNoSpeech)
            self.store()?.retryUnreadable()   // an explicit user action revives terminal files too (#5404)
            await self.scanOnce()
        }
    }

    /// "When a recording finishes" (Vikunja #2199, extended to a checklist by
    /// #2205): runs every action in `config.whenDone` once processing
    /// succeeds — opening the note/transcript, and/or queueing a bigger-model
    /// re-run. Only called for `.done` (a deferred, too-short, or failed
    /// recording has nothing ready to open or improve on), and never for a
    /// variant's own result (`result.base` would contain "@" — see `handle`).
    private func runWhenDoneActions(_ result: ProcessResult, sourcePath: URL) {
        guard !result.base.contains("@") else { return }
        for action in config.whenDone {
            switch action {
            case .openNote:
                if let url = result.notePath { NSWorkspace.shared.open(url) }
            case .openTranscript:
                if let url = result.transcriptPath { NSWorkspace.shared.open(url) }
            case .retryTranscribeBigger:
                queueRetryTranscribeBigger(result, sourcePath: sourcePath)
            case .retrySummariseBigger:
                queueRetrySummariseBigger(result, sourcePath: sourcePath)
            }
        }
    }

    /// Re-run transcription (and summarisation) through
    /// `EmbeddedModelCatalog.nextBigger`, landing beside the normal note as
    /// `<base>@<model>-<lang>.md` — the same sibling-file pattern as
    /// "Process a recording with…" (#2159). Built-in-engine only; a no-op
    /// when the backend is the WhisperX server (no catalog to step up in) or
    /// the automatic router chose the model (the actually-used catalog id
    /// isn't surfaced past the pipeline, so there's nothing safe to compare
    /// "bigger" against — a fixed model in Settings is required), or when
    /// `nextBigger` finds nothing larger for the language.
    private func queueRetryTranscribeBigger(_ result: ProcessResult, sourcePath: URL) {
        guard config.transcribe.backend == "embedded",
              !EmbeddedModelCatalog.isAutomatic(config.transcribe.embeddedModel) else {
            log("Skipped re-transcribe with a bigger model for \(result.base): needs a fixed built-in model in Settings")
            return
        }
        let language = result.dominantLanguageCode ?? config.transcribe.language
        guard let bigger = EmbeddedModelCatalog.nextBigger(
            for: config.transcribe.embeddedModel, language: language,
            memoryBytes: HardwareProbe.physicalMemoryBytes,
            measuredOK: Benchmark.measuredOK(config.benchmark),
            enabledLanguagePacks: config.transcribe.languagePacks) else {
            log("No bigger model available for \(result.base) (\(language)) — skipping re-transcribe")
            return
        }
        var transcribeConfig = config.transcribe
        transcribeConfig.embeddedModel = bigger.id
        transcribeConfig.language = language
        let variant = ProcessVariant(suffix: ProcessVariant.suffix(model: bigger.id, language: language),
                                     transcribe: transcribeConfig)
        log("Queueing re-transcribe of \(result.base) with \(bigger.displayName)")
        Task { [weak self] in await self?.runVariant(variant, on: sourcePath) }
    }

    /// Re-run summarisation against `SummariseConfig.biggerModel`, using the
    /// same transcribe settings as the normal run (no need to re-transcribe
    /// just to try a bigger summariser). A no-op when no bigger model is
    /// configured — Settings only offers the checkbox once one is set.
    private func queueRetrySummariseBigger(_ result: ProcessResult, sourcePath: URL) {
        guard let biggerModel = config.summarise.biggerModel, !biggerModel.isEmpty else {
            log("Skipped re-summarise with a bigger model for \(result.base): no bigger model configured")
            return
        }
        let override = OllamaTarget(url: config.summarise.server.url, model: biggerModel)
        let variant = ProcessVariant(suffix: ProcessVariant.suffix(model: "resummarise", language: biggerModel),
                                     transcribe: config.transcribe, summariseOverride: override)
        log("Queueing re-summarise of \(result.base) with \(biggerModel)")
        Task { [weak self] in await self?.runVariant(variant, on: sourcePath) }
    }

    /// "Open Action Items…" (Vikunja #2941): open checkboxes across the notes folder.
    func showActionItems() {
        ActionItemsWindowController.shared.show(
            notesDir: Config.resolvePath(config.notesDir), workDir: Config.resolvePath(config.workDir),
            toggle: { [weak self] item, done in try await self?.toggleActionItem(item, done: done) })
    }

    /// Tick/untick one action item. Runs under the same single-flight lock as a scan,
    /// regenerate or variant run so it never interleaves with a rewrite of the same note:
    /// waits up to ~3 s for the lock, else throws `ActionItemsError.busy`.
    func toggleActionItem(_ item: ActionItem, done: Bool) async throws {
        var waited = 0
        while isScanning {
            if waited >= 30 { throw ActionItemsError.busy }
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        isScanning = true
        defer { isScanning = false }
        try await Task.detached { try ActionItems.toggle(item: item, to: done) }.value
        let note = URL(fileURLWithPath: item.notePath)
        indexForSearch(base: note.deletingPathExtension().lastPathComponent, note: note)   // #2942
    }

    /// Informational activity-log line about the `## Tasks` section of a fresh note when the
    /// option is on (#2941). Never affects the note.
    private func logTasksReport(_ note: URL?) {
        guard config.summarise.actionItems, let note,
              let text = try? String(contentsOf: note, encoding: .utf8) else { return }
        let r = SummaryValidator.tasksReport(text)
        if !r.hasSection { log("Tasks: the model wrote no ## Tasks section"); return }
        log("Tasks: \(r.wellFormed) checkbox item(s)"
            + (r.malformed.isEmpty ? "" : ", \(r.malformed.count) line(s) not in checkbox format (kept as written)"))
    }

    /// Re-summarise `base` from its saved transcript under the same single-flight
    /// lock as the scanner (so it never overlaps a scan or another variant run).
    /// Not routed through `handle`: a regenerate that cannot run must not look
    /// like a failed recording (no marker, no "failed" menu entry).
    ///
    /// The run is a row in the Processing Queue from the moment it is asked for
    /// (1.18, manual check 2947.9): while it waits for the lock it shows as
    /// waiting, and a second regenerate of the same note is refused until it ends.
    @discardableResult
    func regenerateNote(base: String, options: RegenerateOptions, title: String? = nil,
                        afterLateAnswer: Bool = false) async -> ProcessResult {
        guard queueModel.enqueueRegenerate(base: base, title: title ?? base) else {
            // One already pending. A waiting one reads the transcript when it runs, so it
            // covers this request; a running one may have read it before a later edit.
            let running = queueModel.pendingRegenerate(base) == .running
            return ProcessResult(status: .skipped, base: base, message: running
                ? "this note is being regenerated right now; regenerate again when it finishes to include later changes"
                : "a regenerate of this note is already waiting; it will use the transcript as saved when it runs")
        }
        if isScanning { log("Regenerate of \(base) is waiting until the recordings being processed are finished") }
        // The scan holds the lock for its whole pass, which can be many files: the
        // wait can be cancelled from the Processing Queue until the run starts.
        while isScanning {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !queueModel.isRegenerateWaiting(base) {
                log("Regenerate of \(base) cancelled before it started")
                return ProcessResult(status: .skipped, base: base, message: "cancelled before it started")
            }
        }
        guard queueModel.isRegenerateWaiting(base) else {
            return ProcessResult(status: .skipped, base: base, message: "cancelled before it started")
        }
        isScanning = true
        defer { isScanning = false }
        queueModel.beginRegenerate(base: base)
        let cfg = config
        processingActive = true
        processingPhase = .transcribing
        status = "Regenerating \(base)…"
        log("Regenerating note for \(base) (transcript reused)")
        refreshActivity()
        let source = Self.recordingURL(
            forBase: LanguageOverride.sourceBase(from: base), in: Config.resolvePath(cfg.recordingsDir))
        let result = await Pipeline.regenerate(
            base: base, options: options, config: cfg, deps: deps, sourcePath: source)
        processingActive = false
        queueModel.finishRegenerate(base: base, done: result.status == .done, message: result.message)
        switch result.status {
        case .done:
            status = "Last note: \(base)"
            lastDone = (base, result.notePath, result.transcriptPath)
            hasLastNote = result.notePath != nil
            unseenDone = true
            log("Regenerated note: \(base) — \(result.message)")
            if let line = result.templateLine { log(line) }
            indexForSearch(base: base, note: result.notePath)   // #2942
            logTasksReport(result.notePath)                     // #2941
            notifier.notify(title: afterLateAnswer ? "✅ Note updated with the names" : "✅ Note regenerated",
                            body: afterLateAnswer
                                ? "\(base) — the previous version is kept beside it as a .prev- copy."
                                : "\(base) — the previous version was kept.")
            exportToVault(result)
            autoExportSalesCall(result)
        default:
            status = "Idle"
            log("Regenerate not done: \(base) — \(result.message)")
            // The validator quotes the model's own words ('<phrase>' appears N times): never on a notification
            // (lock screen, shared screen). The log keeps the full reason.
            let reason = SummaryValidator.publicReason(result.message)
            notifier.notify(title: "Note not regenerated", body: "\(base): \(reason)")
        }
        refreshActivity()
        return result
    }

    /// "Reset to original labels": transcript, timestamps and mapping are reset exactly;
    /// the note is restored only if it is untouched since the last rename.
    func resetSpeakers(base: String) async {
        while isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
        isScanning = true
        defer { isScanning = false }
        let notesDir = Config.resolvePath(config.notesDir)
        let workDir = Config.resolvePath(config.workDir)
        do {
            let result = try SpeakerRename.reset(base: base, notesDir: notesDir, workDir: workDir)
            indexForSearch(base: base, note: notesDir.appendingPathComponent("\(base).md"))
            log("Reset speaker labels in \(base): \(result.message)")
            notifier.notify(title: "Speaker labels reset", body: "\(base): \(result.message)")
        } catch {
            log("Speaker reset failed: \(base) — \(error.localizedDescription)")
            notifier.notify(title: "Speakers not reset", body: "\(base): \(error.localizedDescription) Nothing was changed.")
        }
        refreshActivity()
    }

    /// Apply a speaker rename under the same single-flight lock as the scanner,
    /// so it never rewrites a note while a scan or regenerate is writing it.
    func renameSpeakers(base: String, mapping: [String: String]) async {
        while isScanning { try? await Task.sleep(nanoseconds: 500_000_000) }
        isScanning = true
        defer { isScanning = false }
        let notesDir = Config.resolvePath(config.notesDir)
        let workDir = Config.resolvePath(config.workDir)
        do {
            let result = try SpeakerRename.apply(mapping: mapping, base: base, notesDir: notesDir, workDir: workDir)
            if !result.changedFiles.isEmpty {
                // Refresh the full-text index (#2942); a no-op unless search is enabled.
                indexForSearch(base: base, note: notesDir.appendingPathComponent("\(base).md"))
                exportToVault(base: base, note: notesDir.appendingPathComponent("\(base).md"))   // #2954
            }
            log("Renamed speakers in \(base): \(mapping.count) speaker\(mapping.count == 1 ? "" : "s")")   // never the names
            notifier.notify(title: result.changedFiles.isEmpty ? "Nothing to rename" : "✅ Speakers renamed",
                            body: result.changedFiles.isEmpty ? "\(base) has no mention of those speakers."
                                                              : "\(base) — the previous note was kept.")
        } catch {
            log("Speaker rename failed: \(base) — \(error.localizedDescription)")
            notifier.notify(title: "Speakers not renamed", body: "\(base): \(error.localizedDescription) Nothing was changed.")
        }
        refreshActivity()
    }

    func openLastNote() {
        guard let note = lastDone?.note, FileManager.default.fileExists(atPath: note.path) else {
            notifier.notify(title: "No note yet", body: "Process a recording first.")
            return
        }
        NSWorkspace.shared.open(note)
        acknowledgeNote()
    }

    /// Clear the green "new note" badge once the user has looked at the result.
    func acknowledgeNote() {
        unseenDone = false
        refreshActivity()
    }

    func openNotesFolder() { openFolder(Config.resolvePath(config.notesDir)) }
    func openRecordingsFolder() { openFolder(Config.resolvePath(config.recordingsDir)) }

    private func openFolder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    /// The menu's "Pause watching" and the Settings switch are one flag, `watch_enabled`, so it is saved.
    func togglePause() {
        isPaused.toggle()
        config.watchEnabled = !isPaused
        status = isPaused ? "Paused" : "Idle"
        persist(backup: false)
    }

    func setInterval(_ seconds: Int) {
        config.watchIntervalSeconds = seconds
        watchIntervalSeconds = seconds
        persist(backup: false)
    }

    /// "Live Assist…" clicked with a switch off (`LiveAssistSwitch`): a one-key menu toggle like the pause, so no
    /// backup and no rescan. An open Settings window follows it (`SettingsModel.followLiveConfig`).
    func switchOnLiveAssist(isDayMode: Bool) {
        objectWillChange.send()   // `config` is not published
        config = LiveAssistSwitch.switchedOn(config, isDayMode: isDayMode)
        persist(backup: false)
        log("Live assist switched on from the menu" + (isDayMode ? " (also during a day recording)" : ""))
    }

    func toggleAllowLocal() {
        allowLocalOllama.toggle()
        config.summarise.allowLocalFallback = allowLocalOllama
        persist(backup: false)
        if allowLocalOllama {
            deferredBases.removeAll()
            processNow(includingNoSpeech: false)
        }
    }

    // MARK: Settings integration

    var openAtLogin: Bool { LoginItem.isEnabled }
    func setOpenAtLogin(_ enabled: Bool) { LoginItem.setEnabled(enabled) }

    /// Resolved folders Distavo reads/writes (shown in onboarding so the user
    /// knows what will be created).
    var resolvedFolders: (recordings: String, notes: String, work: String) {
        (Config.resolvePath(config.recordingsDir).path,
         Config.resolvePath(config.notesDir).path,
         Config.resolvePath(config.workDir).path)
    }

    /// Persist + apply a config the Settings window auto-saved because it was
    /// closed with unsaved edits still in the draft — same as a Save click,
    /// plus one activity line since there's no window left to show a banner in.
    func applyConfigOnClose(_ newConfig: Config) {
        applyConfig(newConfig)
        log("Settings saved on close")
    }

    /// Persist + apply a full config from the settings window.
    func applyConfig(_ newConfig: Config) {
        let wasAllowed = config.summarise.allowLocalFallback
        config = newConfig
        watchIntervalSeconds = newConfig.watchIntervalSeconds
        if isPaused == newConfig.watchEnabled {   // the Settings switch changed it
            isPaused = !newConfig.watchEnabled
            if !isScanning { status = isPaused ? "Paused" : "Idle" }
        }
        allowLocalOllama = newConfig.summarise.allowLocalFallback
        meetingDetection.configure()
        configureSchedule()
        rearmAskLaterTimer()   // follows recording.ask_later: stops the timer and hides the menu item when off
        refreshDayMapAvailability()   // follows recording.day_map: the "Day Map…" menu item
        #if EDITION_DIRECT
        refreshDayBoardAvailability()   // follows cockpit.day_board: the menu item, and the window closes when it goes off
        #endif
        capture.applyKeyMomentHotkeyConfig()   // #2950: live hotkey changes
        persist()
        if newConfig.summarise.allowLocalFallback && !wasAllowed { deferredBases.removeAll() }
        // New settings may fix a prior failure — clear failed markers and retry.
        lastError = nil
        seedLastNoteFromDisk()   // the notes folder may have just been re-pointed
        maybeWarnLocalNetwork()
        // With watching switched off nothing starts on its own, a Settings save included (it used to
        // process everything pending the moment the switch was turned off and saved).
        if PausePolicy.rescansAfterSettingsSaved(paused: isPaused) { processNow(includingNoSpeech: false) }
    }

    func testConnections(_ cfg: Config) async -> (whisperx: Bool, ollamaServer: Bool, ollamaLocal: Bool) {
        let whisper = WhisperXClient()
        let ollama = OllamaClient()
        // With the embedded engine there is no WhisperX to probe — skip the
        // TCP-timeout wait (the dot is hidden in that mode anyway).
        async let whisperxOK = cfg.transcribe.backend == "embedded"
            ? true : whisper.reachable(cfg.transcribe.whisperxURL)
        async let serverOK = ollama.reachable(cfg.summarise.server.url)
        async let localOK = ollama.reachable(cfg.summarise.local.url)
        return (await whisperxOK, await serverOK, await localOK)
    }

    /// Host names of the tested endpoints that are unreachable AND on the local
    /// network (by name or DNS resolution) — i.e. the ones a missing/stale Local
    /// Network permission would explain. Runs the DNS resolution off the main
    /// actor. Loopback (local Ollama) is excluded: it needs no such permission.
    nonisolated func localUnreachableHosts(
        _ cfg: Config,
        _ r: (whisperx: Bool, ollamaServer: Bool, ollamaLocal: Bool)) async -> [String] {
        await Task.detached {
            var hosts: [String] = []
            func check(_ ok: Bool, _ url: String) {
                guard !ok, !url.isEmpty, NetworkScope.isLocalOrResolvesLocal(url),
                      let host = URLComponents(string: url)?.host else { return }
                if !hosts.contains(host) { hosts.append(host) }
            }
            if cfg.transcribe.backend != "embedded" { check(r.whisperx, cfg.transcribe.whisperxURL) }
            check(r.ollamaServer, cfg.summarise.server.url)
            check(r.ollamaLocal, cfg.summarise.local.url)
            return hosts
        }.value
    }

    /// Per-endpoint presentation of a Test Connections result (off the main
    /// actor — diagnose may resolve DNS). The WhisperX slot is nil with the
    /// embedded engine, where there is no server to talk about.
    nonisolated func diagnoseConnections(
        _ cfg: Config,
        _ r: (whisperx: Bool, ollamaServer: Bool, ollamaLocal: Bool)) async
        -> (whisperx: NetworkScope.EndpointDiagnosis?,
            server: NetworkScope.EndpointDiagnosis,
            local: NetworkScope.EndpointDiagnosis) {
        await Task.detached {
            let whisperx: NetworkScope.EndpointDiagnosis? = cfg.transcribe.backend == "embedded"
                ? nil : NetworkScope.diagnose(url: cfg.transcribe.whisperxURL, reachable: r.whisperx)
            return (whisperx,
                    NetworkScope.diagnose(url: cfg.summarise.server.url, reachable: r.ollamaServer),
                    NetworkScope.diagnose(url: cfg.summarise.local.url, reachable: r.ollamaLocal))
        }.value
    }

    /// Save the `schedule` section alone (the Today's Meetings window's choices): no rescan, no side effects.
    func saveSchedule(_ schedule: ScheduleConfig) {
        config.schedule = schedule
        persist()
    }

    /// `backup`: keep the bytes this save replaces in `config-backups/` (`ConfigBackups`; a failed backup is logged and
    /// never stops the save). Settings saves, `saveSchedule`, the benchmark and an import/restore take one; the one-key
    /// menu toggles (pause, interval, local Ollama) and the launch-time sandbox folder bookmarks do not, so a pause
    /// toggled ten times cannot push the real Settings backups out of the newest 20. The next covered save backs up
    /// whatever those left on disk.
    private func persist(backup: Bool = true) {
        // A failed save (disk full, permissions) used to be dropped silently, so a change looked
        // saved until the next launch reverted it. Keep the in-memory config; record the failure.
        do {
            if backup {
                let report = try ConfigBackups.save(config, to: Config.defaultConfigURL)
                if let line = report.logLine { log(line) }
            } else {
                try Config.save(config, to: Config.defaultConfigURL)
            }
        }
        catch { log("Could not save settings: \(error.localizedDescription)") }
    }
}
