import Foundation
import AppKit
import AVFoundation
import DistavoCore
import DistavoEmbedded

/// UI-facing wrapper around `MeetingRecorder`: the one-time "what is going to
/// happen" pre-flight, the two permission prompts, the elapsed-time label, and
/// the honest outcome report (including "your recording had no system audio —
/// here's the permission to check"). The recording lands in the watched
/// recordings folder, so the existing pipeline picks it up unchanged.
///
/// Also owns the post-1.11 capture affordances: "Stop and delete" for a take
/// the owner never wanted (Vikunja #2068); the optional "who was in this
/// meeting?" question after stop, whose answer is saved beside the work files
/// for the summariser (Vikunja #2182); and, in the same question, a detected
/// meeting language the owner can confirm or override (Vikunja #2202).
///
/// Silence handling (Vikunja #2665): once a second `tickElapsed()` drains the
/// recorder's levels into a `SilenceMonitor` (pure, in DistavoCore). Its
/// events either post a "still recording?" suggestion (notification + menu
/// notice) or stop the recording through the same path as the menu's Stop.
@MainActor
final class MeetingCaptureController: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsedLabel = "0:00"
    /// Non-nil while a silence suggestion is pending, e.g. "silent 2 min".
    /// Drives the menu's Stop label, its "Keep recording" item and the icon.
    @Published private(set) var silenceNotice: String?

    /// Why a recording is being stopped.
    private enum StopReason {
        case manual
        /// Stopped by the auto-stop option after this many silent minutes.
        case silence(minutes: Int)
        /// The call app that held the microphone released it (#4007, `CallEndStop`). Behaves like a manual stop.
        case callEnded
        /// The recording reached `recording.max_duration_hours` (`RecordingDurationCap`). Nobody may be at the
        /// Mac, so like a silence stop it never asks the speakers question.
        case durationCap(hours: Int)
        /// Distavo is quitting (Quit, log out, restart, an update). No question and no calendar wait: the
        /// recorder is closed cleanly, the typed notes and people are saved, and the take is finalised at the
        /// next launch (finalising needs time a quitting process does not have).
        case quitting
        /// Day mode saved a session (`DaySessionCutter`): nobody is asked anything and nothing is announced.
        case daySession
        /// The recorder could not write to the disk for several seconds in a row (`RecordingWriteMonitor`, #7048).
        /// Nobody is asked anything (saving a sidecar may fail too); what was written is kept and processed.
        case storage
    }

    #if EDITION_DIRECT
    // Day mode ("record the day", docs/day-mode.md). Direct edition only; nil = an ordinary recording.
    private var dayCutter: DaySessionCutter?
    private var dayStartedAt: Date?
    private var dayTake = 0
    /// `live_assist.day_mode`: which call apps held the microphone, over the whole day (`DayCallMarks`).
    private var dayCallMarks = DayCallMarks()
    /// The take being stopped is saved whole whatever its marks: its disk could not be written.
    private var saveTakeAsOne = false
    /// The day takes being cut at their marks, one after another, beside the take that records.
    private var dayCutChain: Task<Void, Never>?
    /// "day · 2 sessions" while day mode runs, for the menu; nil otherwise.
    @Published private(set) var dayModeLabel: String?
    #endif
    /// A day recording is running (always false outside the Direct edition).
    var isDayMode: Bool {   // not private: `MeetingCaptureController+NewMeeting.swift`
        #if EDITION_DIRECT
        return dayCutter != nil
        #else
        return false
        #endif
    }

    /// A start is between its first check and the recorder running (a permission prompt may be open).
    private var isStarting = false
    /// The "Who was in this meeting?" window of the previous recording is open.
    var stopQuestionOpen = false   // not private: set by `MeetingCaptureController+DayMap.swift` while it cuts the take
    /// The held-back take is being cut into its meetings (`finishAsTwo`): no window is open, but a new recording
    /// must wait (it says "Still saving the last recording", not that a question is open).
    var cuttingParts = false   // not private: set by `MeetingCaptureController+DayMap.swift`

    /// The day map's window and the take it holds back (`MeetingCaptureController+DayMap.swift`); idle with `recording.day_map` off.
    let dayMapHold = DayMapHold()

    /// "Ask Me Later" (`AskLaterPolicy`, `recording.ask_later`) hooks, set by the watcher: a recording ended (so
    /// an entry waiting for "my next call" is due), and an entry was written (so the one timer is re-armed).
    /// Both stay nil-safe no-ops while the option is off.
    var onRecordingEnded: (() -> Void)?
    var onAskLaterSaved: (() -> Void)?
    /// Somebody is in the middle of a call or a question: a reminder must wait (never counted) so it never lands
    /// in the next call, and a modal form is not opened over a running recorder.
    var ownerBusy: Bool { recordingBusy || formOpen }
    /// A call is being recorded (or about to be).
    var recordingBusy: Bool { isRecording || isStarting }
    /// When the running recording started (nil when none): the schedule compares it to be sure the recording is still
    /// the one it started (docs/scheduled-recording.md).
    var recordingStartedAt: Date? { isRecording ? startedAt : nil }
    /// The schedule started the recording that is running now (its own start, never one made by hand).
    /// Remembers which call apps already hold the microphone, so the previous meeting's call cannot stop this one.
    func markStartedBySchedule() {
        guard isRecording else { return }
        startedBySchedule = true
        scheduledCallSignal = ScheduledCallSignal(capturingAtStart: MeetingDetectionController.capturingBundleIDs(),
                                                  config: configProvider().meetingDetection)
    }
    /// A speakers question is open, or is about to be (between Stop and the question the calendar is looked up).
    var formOpen: Bool { stopQuestionOpen || stopInFlight }
    private var stopInFlight = false

    /// What the owner did with the speakers question.
    struct SpeakersAnswer {
        var inPerson = false
        /// "Ask Me Later" was pressed with this delay (only when the question offered it).
        var later: AskLaterChoice?
    }

    /// Quit while recording: stop through the normal path so the take, the typed notes and the typed people
    /// are saved, instead of leaving a `.part` for crash recovery.
    func stopForQuit() {
        cancelDayMapCutForQuit()   // a day-map cut in progress stops copying; the take stays whole and is recovered at the next launch
        guard isRecording else { return }
        log("Distavo is quitting while recording - stopping the recording first")
        stop(reason: .quitting)
    }

    /// The tap TCC category settled in macOS 14.4 — hide the feature below it.
    static var isSupported: Bool {
        guard #available(macOS 14.4, *) else { return false }
        return true
    }

    let folderProvider: () -> URL   // not private: read by `MeetingCaptureController+DayMap.swift`
    // Not private: read by `MeetingCaptureController+NewMeeting.swift`.
    let configProvider: () -> Config
    let notify: (String, String) -> Void
    let log: (String) -> Void
    /// Posts the actionable "silence" notification (Stop / Keep recording).
    private let suggestSilence: (String, String) -> Void
    /// Removes that notification (sound resumed, Keep, or any stop).
    private let clearSilenceNotification: () -> Void
    /// Posts the "your microphone is silent" notification with the buttons of a `MicNoticePlan`; nil = a plain
    /// notification without buttons. `clearMicNotification` withdraws it (the recording ended, sound returned, Ignore).
    private let notifyMicSilent: ((String, String, MicNoticePlan, String) -> Void)?
    private let clearMicNotification: () -> Void

    /// Typed notes for the current recording (Vikunja #2949; see QuickNotes.swift).
    let quickNotes = QuickNotesModel()
    /// Key-moment markers for the current recording (Vikunja #2950; see KeyMoments.swift).
    let keyMoments = KeyMomentsModel()
    /// Live assist (docs/live-assist.md): `begin` after the recorder starts, `end` on every stop path.
    /// `quickNotePoints`: the "[ ]" points typed so far in Quick Notes (the reader the note uses too);
    /// `onPointsHeard`: ticks them in the Quick Notes panel (never in the Live Assist panel, which screen sharing shows).
    private(set) lazy var liveAssist: LiveAssistController = {
        let live = LiveAssistController(
            configProvider: configProvider, notify: notify, log: log,
            quickNotePoints: { [weak self] in PointsToCover.parse(self?.quickNotes.pad) },
            onPointsHeard: { [weak self] keys in self?.quickNotes.setHeardPoints(keys) })
        live.model.onKeyMoment = { [weak self] in self?.markKeyMoment() }
        live.model.onNewMeeting = { [weak self] in self?.markNewMeeting() }
        live.model.onPeople = { [weak self] in self?.quickNotes.showPeople() }
        return live
    }()

    /// The Live Assist panel's buttons follow what the running recording takes.
    private func syncLiveAssistButtons() {
        liveAssist.setButtons(recording: isRecording, newMeeting: newMeetingMarkerAvailable)
    }

    private var silenceMonitor: SilenceMonitor?
    /// "Was this two meetings?" (`TwoMeetingsSplit`): fed the same once-a-second levels as the silence monitor,
    /// read once at Stop and only with `recording.ask_two_meetings` on; reset per recording.
    private(set) var twoMeetings = TwoMeetingsDetector(now: 0)   // read by `+NewMeeting`
    /// "Mark New Meeting" (`NewMeetingMarks`, `recording.new_meeting_marker`): the marks of this recording and the
    /// number set, for the menu. Everything that uses them is in `MeetingCaptureController+NewMeeting.swift`.
    let newMeetingMarks = NewMeetingMarkModel()
    @Published private(set) var newMeetingMarkCount = 0
    func syncNewMeetingMarkCount() { newMeetingMarkCount = newMeetingMarks.count }
    /// Call-end stop (#4007): fed once a second only while `CallEndStop.isArmed`; reset per recording.
    private var callEndPolicy = CallEndStop.policy()
    /// Scheduled recording: the schedule started THIS recording (set by `markStartedBySchedule` after its start
    /// succeeded, reset in `start()` so a later recording started by hand never inherits it). With
    /// `schedule.stop_behaviour` = when_call_ends it arms the call-end stop below for this recording only.
    private var startedBySchedule = false
    private var scheduledCallSignal: ScheduledCallSignal?
    /// Longest-recording cap (8 h by default); fed the monotonic elapsed time once a second, reset per recording.
    private var durationCap = RecordingDurationCap()
    private(set) var capStartUptime: TimeInterval = 0   // read by `+NewMeeting`
    private var recorder: Any?  // MeetingRecorder (stored as Any: availability)
    private var timer: Timer?
    private var startedAt: Date?
    private var warnedSilentSystemAudio = false
    /// Start-of-recording level check (Vikunja #3502); reset per recording.
    private var startLevelCheck = StartLevelCheck()
    private var micLevelCheck = MicLevelCheck()   // #3930
    /// Input fallback (#4039); nil when `recording.mic_auto_switch` is off or there is nothing to switch to.
    private var micFallback: MicFallback?
    /// The input the take started on and the one it is on now, set only when a fallback switch happened (#4039);
    /// `markRecorderTakes` writes it beside the saved take for the note's footer. Reset at each start.
    /// `manual`: any of the switches was the owner's own choice ("Switch Input…", #3930).
    private var micSwitched: (first: String, current: String, manual: Bool)?
    /// Names the recording that is running, set at each start and cleared when it ends. A button on a "your microphone
    /// is silent" notification carries it, so a click left over from an earlier recording never acts on this one.
    private var recordingToken: String?
    /// The "your microphone is silent" notification is on screen (so it can be withdrawn when sound returns).
    private var micNoticeShown = false
    /// The "Switch Input…" chooser while it is open (a second click brings it forward); closed when the recording ends.
    private var micChooser: MicChooserPanel?
    /// Set once every input stayed silent: keeps the menu label up (notifications can be off or hidden).
    private var allInputsSilent = false
    /// Name of the input being recorded, shown in the menu while recording (#4039).
    @Published private(set) var liveInputName: String?
    private static let preflightKey = "distavo.didExplainCapture"
    /// UserDefaults: last stop-sheet template per recordings subfolder (#6667).
    private static let templatePicksKey = "stopSheet.templatePicks"
    /// How long to wait before telling the user the meeting side is silent
    /// (Vikunja #2060). Long enough to join a call and hear someone speak.
    static let silentSystemAudioWarningSeconds = 20

    init(folderProvider: @escaping () -> URL,
         configProvider: @escaping () -> Config,
         notify: @escaping (String, String) -> Void,
         log: @escaping (String) -> Void,
         suggestSilence: @escaping (String, String) -> Void = { _, _ in },
         clearSilenceNotification: @escaping () -> Void = {},
         notifyMicSilent: ((String, String, MicNoticePlan, String) -> Void)? = nil,
         clearMicNotification: @escaping () -> Void = {}) {
        self.suggestSilence = suggestSilence
        self.clearSilenceNotification = clearSilenceNotification
        self.notifyMicSilent = notifyMicSilent
        self.clearMicNotification = clearMicNotification
        self.folderProvider = folderProvider
        self.configProvider = configProvider
        self.notify = notify
        self.log = log
        quickNotes.onMarkKeyMoment = { [weak self] in self?.markKeyMoment() }   // #2950
        quickNotes.peopleSuggestions = { [weak self] in
            guard let self else { return [] }
            return PeoplePages.suggestions(notesDir: Config.resolvePath(self.configProvider().notesDir))
        }
        recoverOrphanedRecordings()
    }

    /// A crash mid-recording leaves a `.wav.part` in the recordings folder;
    /// finalise it in the background so that meeting still gets transcribed.
    private func recoverOrphanedRecordings() {
        guard #available(macOS 14.4, *) else { return }
        let folder = folderProvider()
        Task.detached(priority: .utility) { [weak self] in
            let recovered = MeetingRecorder.recoverOrphanedRecordings(in: folder)
            guard !recovered.isEmpty else { return }
            await MainActor.run {
                for url in recovered {
                    self?.log("Recovered interrupted meeting recording: \(url.lastPathComponent)")
                    // The people typed in Quick Notes before the crash are still the answer to "who was there".
                    if let self {
                        let config = self.configProvider()
                        let base = DistavoState.baseFor(recordingsDir: self.folderProvider(), path: url)
                        if let people = ScratchpadNotes.load(workDir: Config.resolvePath(config.workDir), base: base)?.cleanPeople {
                            self.keepTypedPeople(people, for: url, config: config)
                        }
                    }
                }
            }
        }
    }

    /// Automation entry (App Intents / `distavo://record/start`): start if idle.
    /// Returns whether a recording is now running.
    /// `automatic`: the schedule starts it with nobody asking (the reminder's Record button and the menu line are
    /// the owner's own start and pass false). Only an automatic start may have its refusal notice throttled.
    func startRecording(automatic: Bool = false) async -> Bool {
        if !isRecording { await start(automatic: automatic) }
        return isRecording
    }

    /// Automation entry: stop a running recording (same path as the menu's Stop).
    /// Returns false when nothing was recording.
    @discardableResult
    func stopRecording() -> Bool {
        guard isRecording else { return false }
        stop(reason: .manual)
        return true
    }

    private var startFromOfferInFlight = false

    /// Start-only entry for the meeting-detection offer (Vikunja #2945): unlike
    /// `toggle()` it can never turn a start still waiting on a permission or
    /// pre-flight dialog into a stop, and ignores a second tap meanwhile.
    func startIfIdle() {
        guard !isRecording, !startFromOfferInFlight else { return }
        startFromOfferInFlight = true
        Task {
            await start()
            startFromOfferInFlight = false
        }
    }

    /// "Quick Notes…" menu item: open the floating notes panel (recording only).
    func showQuickNotes() { quickNotes.showPanel() }

    /// "Live Assist…" menu item (docs/live-assist.md): in the menu while anything records, and the click is the
    /// consent (`LiveAssistSwitch`): what is off is switched on, and live text starts for the running recording.
    func showLiveAssist() {
        guard isRecording else { return }   // the take may have ended while the menu was open
        switch LiveAssistSwitch.click(config: configProvider(), isDayMode: isDayMode,
                                      hardwareSupported: HardwareProbe.supportsEmbeddedTranscription) {
        case .explain(let why):
            liveAssist.showReason(why)
            syncLiveAssistButtons()
            return
        case .switchOn:
            switchOnLiveAssist?(isDayMode)
        case .show:
            break
        }
        applyLiveAssistConfig()
        liveAssist.showPanel()   // last: beginning closes the panel first
    }

    /// Set by the watcher: save the switches the owner's click turned on (`LiveAssistSwitch.switchedOn`).
    var switchOnLiveAssist: ((Bool) -> Void)?

    /// The config changed while a recording runs (the menu's click, a Settings save): the new-meeting marker, then
    /// live assist begins or ends to match, then the panel's buttons (beginning resets them).
    private func applyLiveAssistConfig() {
        guard isRecording else { return }
        applyNewMeetingMarkerConfig()   // #6668; a day take takes marks with `live_assist.day_mode`
        followLiveAssistSwitches()
        syncLiveAssistButtons()
    }

    private func followLiveAssistSwitches() {
        guard #available(macOS 14.4, *), let recorder = recorder as? MeetingRecorder else { return }
        switch LiveAssistSwitch.follow(config: configProvider(), isDayMode: isDayMode, recording: isRecording,
                                       hasSession: liveAssist.hasSession) {
        case .begin:
            #if EDITION_DIRECT
            dayCallMarks = DayCallMarks()   // marks from this moment only
            #endif
            liveAssist.beginDuringRecording(recorder: recorder, isDayMode: isDayMode, takeStartedAt: capStartUptime)
        case .end:
            liveAssist.end(discard: true)
        case .nothing:
            break
        }
    }

    private let recordHotkey = RecordHotkeyModel()

    /// Register (or release) the global record start/stop shortcut from Settings (#4001). Called at
    /// launch and on every Settings change. Pressing it starts a recording with no dialog, or stops
    /// the running one (the end-of-recording sheet then appears as for the menu's Stop).
    func applyRecordHotkeyConfig() {
        let cfg = configProvider().recording
        guard Self.isSupported else { return }
        if let problem = recordHotkey.apply(cfg, onPress: { [weak self] in self?.recordHotkeyPressed() }) {
            log(problem)
        }
    }

    private func recordHotkeyPressed() {
        if isRecording {
            log("Recording stopped by the global shortcut")
            stopRecording()
        } else {
            log("Recording started by the global shortcut")
            startIfIdle()
            notify("Recording started", "Started with the keyboard shortcut. Press it again to stop.")
        }
    }

    /// Settings changed: re-register (or release) the hotkey of a running recording.
    func applyKeyMomentHotkeyConfig() {
        applyRecordHotkeyConfig()   // #4001: the record shortcut (and its clash check) follows the same changes
        applyLiveAssistConfig()   // and the new-meeting marker (#6668) and its shortcut, the same way
        guard isRecording else { return }
        let cfg = configProvider().recording
        if let problem = keyMoments.updateHotkey(cfg.bookmarkHotkeyEnabled ? cfg.bookmarkHotkey : nil) {
            log(problem); notify("Key-moment shortcut unavailable", problem)
        }
    }

    /// "Mark Key Moment" (menu / Quick Notes button / hotkey): recording only.
    func markKeyMoment() { keyMoments.mark() }

    func toggle() {
        if isRecording { stop(reason: .manual) } else { Task { await start() } }
    }

    /// Stop and throw the take away — nothing is saved or transcribed. Asks
    /// first: the menu item sits right under "Stop recording" and this cannot
    /// be undone.
    func discard() {
        guard #available(macOS 14.4, *), let recorder = recorder as? MeetingRecorder else { return }
        let alert = NSAlert()
        alert.messageText = "Delete this recording?"
        alert.informativeText = "The recording so far (\(elapsedLabel)) will be deleted and never transcribed. This cannot be undone."
        // Safe answer first so Return keeps the take (#3929); order pinned by DiscardPromptTests.
        for title in DiscardPrompt.buttonTitles { alert.addButton(withTitle: title) }
        if #available(macOS 11.0, *) { alert.buttons[DiscardPrompt.destructiveIndex].hasDestructiveAction = true }
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard DiscardPrompt.shouldDelete(buttonIndex: response) else { return }
        // The user may have stopped it through the other menu item while the
        // alert was up; nothing to discard then.
        // ... or stopped it and started another: that one is not the take this question was about.
        guard isRecording, (self.recorder as? MeetingRecorder) === recorder else { return }
        timer?.invalidate()
        timer = nil
        endSilenceTracking()
        let name = recorder.discard()
        liveAssist.end(discard: true)
        self.recorder = nil
        isRecording = false
        quickNotes.endAndDelete()
        keyMoments.endAndDelete()
        endNewMeetingMarks()
        log("Meeting recording deleted on request: \(name ?? "?") (\(elapsedLabel))")
        #if EDITION_DIRECT
        if dayCutter != nil {
            // "Stop and delete" during a day recording deletes the running session and ends the day.
            if let name { removeDaySidecar(fileName: name) }
            finishDay(note: "The session that was running was deleted.")
            return
        }
        #endif
        notify("Recording deleted", "Nothing was saved or transcribed.")
    }

    private func start(automatic: Bool = false) async {
        // One start at a time: a second click while the microphone prompt is open once started a second
        // recorder whose tap and timer were never released.
        guard Self.isSupported, !isRecording, !isStarting else { return }
        if dayMapHold.cutting {   // the day map's own flag: `stopQuestionOpen` belongs to whichever stop is finishing
            notify("Still saving the last recording",
                   "Distavo is cutting it into its meetings. Start recording again in a moment.")
            return
        }
        guard !stopQuestionOpen else {
            if cuttingParts {   // no window is open: the take is being cut into its meetings
                notify("Still saving the last recording",
                       "Distavo is cutting it into its meetings. Start recording again in a moment.")
                return
            }
            // Its once-a-second checks (silence, call end, the limit) could not run behind that window.
            notify("Answer the question about the last recording first",
                   "The “Who was in this meeting?” window is still open. Save or skip it, then start recording.")
            return
        }
        isStarting = true
        defer { isStarting = false }
        guard await storageAllowsStart(automatic: automatic) else { return }
        guard runPreflightIfNeeded() else { return }
        guard await ensureMicrophoneAccess() else { return }
        guard #available(macOS 14.4, *), !isRecording else { return }
        // An open day-map window: its take is saved as one, quietly. Only now, when this start is no longer
        // refused by storage, the preflight or the microphone: a refused start must not cost the owner the map.
        resolveDayMapForNewRecording()
        guard !dayMapHold.cutting else { return }

        let recorder = MeetingRecorder()
        recorder.storageFormat = configProvider().recording.storageFormat   // #6670
        recorder.onFinalizeFailed = { [weak self] part in
            // The "saved" line was written before the take was published; this corrects it (#7048).
            DispatchQueue.main.async {
                self?.log("Recording NOT published: the take is still at \(part.path) (finalising failed; Distavo recovers it at the next launch)")
                self?.notify("Recording could not be finished",
                             "The recording is still at \(part.lastPathComponent) in the recordings folder (is the disk or drive still there?). "
                             + "Distavo will pick it up again at the next launch.")
            }
        }
        do {
            // Creating the tap fires the System Audio Recording prompt on
            // first use (macOS shows a purple indicator while recording).
            try recorder.start(into: folderProvider())
        } catch {
            log("Meeting recording failed to start: \(error.localizedDescription)")
            notify("Could not start recording", error.localizedDescription)
            return
        }
        self.recorder = recorder
        isRecording = true
        startedAt = Date()
        if let url = recorder.fileURL {   // Quick Notes are keyed on the recording's final base
            quickNotes.begin(workDir: Config.resolvePath(configProvider().workDir),
                             base: DistavoState.baseFor(recordingsDir: folderProvider(), path: url),
                             startedAt: recorder.startedAt ?? Date())
            let cfg = configProvider()
            let recDir = folderProvider().standardizedFileURL.path
            let full = url.standardizedFileURL.path
            let rel = full.hasPrefix(recDir + "/") ? String(full.dropFirst(recDir.count + 1)) : url.lastPathComponent
            if let problem = keyMoments.begin(
                workDir: Config.resolvePath(cfg.workDir),
                base: DistavoState.baseFor(recordingsDir: folderProvider(), path: url), source: rel,
                startedAt: recorder.startedAt ?? Date(),
                hotkey: cfg.recording.bookmarkHotkeyEnabled ? cfg.recording.bookmarkHotkey : nil) {
                log(problem); notify("Key-moment shortcut unavailable", problem)
            }
        }
        elapsedLabel = "0:00"
        warnedSilentSystemAudio = false
        allInputsSilent = false
        micFallback = nil
        micSwitched = nil
        recordingToken = UUID().uuidString
        micNoticeShown = false
        clearMicNotification()   // a warning left over from the previous recording
        if #available(macOS 14.4, *), let rec = recorder as? MeetingRecorder {
            liveInputName = rec.inputName
            // Not in day mode: a quiet room between sessions is not a broken microphone.
            if configProvider().recording.micAutoSwitch, !isDayMode {
                let ring = MicCandidates.ordered(devices: AudioInputDevices.inputs(), defaultID: rec.inputUID).map(\.id)
                // Denied or restricted microphone permission: no switching (the policy is finished from the start).
                let permission: MicDiagnosis.Permission
                switch AVCaptureDevice.authorizationStatus(for: .audio) {
                case .authorized: permission = .granted
                case .notDetermined: permission = .undetermined
                case .restricted: permission = .restricted
                default: permission = .denied
                }
                // Only when the device we started on leads the ring (it may have been filtered out as virtual).
                if ring.first == rec.inputUID { micFallback = MicFallback(ring: ring, permission: permission) }
            }
            log("Recording input: \(RecordingInput.sanitisedName(rec.inputName ?? "?"))")
        }
        startLevelCheck = StartLevelCheck()
        // Day mode asks and warns about nothing: silence is what it expects between sessions.
        micLevelCheck = MicLevelCheck(window: isDayMode ? 0 : configProvider().micSilenceWarningSeconds)   // 0 = off (#3930)
        silenceMonitor = SilenceMonitor(policy: isDayMode ? SilencePolicy() : SilencePolicy(config: configProvider()),
                                        now: ProcessInfo.processInfo.systemUptime)
        #if EDITION_DIRECT
        beginDayTake(recorder: recorder)
        #endif
        silenceNotice = nil
        twoMeetings = TwoMeetingsDetector(now: ProcessInfo.processInfo.systemUptime)
        callEndPolicy = CallEndStop.policy()
        startedBySchedule = false
        scheduledCallSignal = nil
        durationCap = RecordingDurationCap(hours: configProvider().recording.maxDurationHours)
        capStartUptime = ProcessInfo.processInfo.systemUptime
        beginNewMeetingMarks()   // `recording.new_meeting_marker`; nothing at all with it off
        log("Meeting recording started → \(recorder.fileURL?.lastPathComponent ?? "?")")
        liveAssist.begin(recorder: recorder, isDayMode: isDayMode)
        syncLiveAssistButtons()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            // A Timer fires from the main run loop, so run the tick in place
            // (not as a main-queue job): if it ends in a modal dialog (manual
            // stop path), AppKit keeps servicing the rest of the app.
            MainActor.assumeIsolated { self?.tickElapsed() }
        }
    }

    /// "Stop recording" chosen from the silence notification (the user's own
    /// decision, so it behaves exactly like the menu's Stop). No-op if the
    /// recording already ended.
    func stopFromSilence() {
        guard isRecording else { return }
        log("Recording stopped from the silence notification")
        stop(reason: .manual)
    }

    /// "Keep recording": cancel the suggestion and any auto-stop for the
    /// current stretch of silence; the next sound starts a fresh episode.
    func keepRecording() {
        guard isRecording else { return }
        silenceMonitor?.keepRecording()
        micLevelCheck.ignore()   // listening-only call: no mic warning again (#3930)
        silenceNotice = nil
        clearSilenceNotification()
        log("Silence suggestion dismissed - keeping the recording")
    }

    private func endSilenceTracking() {
        recordingToken = nil
        micNoticeShown = false
        clearMicNotification()
        micChooser?.dismissWithoutAnswer()
        micChooser = nil
        micFallback = nil
        allInputsSilent = false
        liveInputName = nil
        silenceMonitor = nil
        silenceNotice = nil
        clearSilenceNotification()
    }

    private func stop(reason: StopReason) {
        guard #available(macOS 14.4, *), let recorder = recorder as? MeetingRecorder else { return }
        var daySession = false
        if case .daySession = reason { daySession = true }
        #if EDITION_DIRECT
        if dayCutter != nil, !daySession {
            if case .quitting = reason {
                // The take is closed like any other at Quit (finalised at the next launch, still a day session
                // through its sidecar); the day itself does not continue after a relaunch.
                clearDay()
            } else {
                // Stop from the menu, the shortcut or a link: the day ends here.
                endDay()
                return
            }
        }
        #endif
        timer?.invalidate()
        timer = nil
        endSilenceTracking()
        micFallback = nil
        allInputsSilent = false
        liveInputName = nil
        var silenceMinutes: Int?
        if case .silence(let m) = reason { silenceMinutes = m }
        var capHours: Int?
        if case .durationCap(let h) = reason { capHours = h }
        let config = configProvider()
        // An automatic silence stop never asks: nobody is at the Mac, and the
        // blocking dialog would sit there (freezing other main-thread work)
        // while the recording waited, untranscribed. It behaves exactly like
        // answering Skip: no speakers sidecar, no language override.
        var quitting = false
        if case .quitting = reason { quitting = true }
        // A call ended: whoever chose "after my next call" is due. Before this stop's own question, so the entry
        // that question may write is not due at once. Only a call somebody ended counts (`countsAsNextCall`): not
        // a silence or length-cap stop (nobody was there), a day session or a quit.
        let stopKind: AskLaterPolicy.StopKind
        switch reason {
        case .manual: stopKind = .manual
        case .callEnded: stopKind = .callEnded
        case .silence: stopKind = .silence
        case .durationCap: stopKind = .durationCap
        case .quitting: stopKind = .quitting
        case .daySession: stopKind = .daySession
        case .storage: stopKind = .silence   // nobody ended a call
        }
        var storage = false
        if case .storage = reason { storage = true }
        storageStopNoticeGiven = storage
        let ask = config.askSpeakersOnStop && silenceMinutes == nil && capHours == nil && !quitting && !daySession && !storage
        // Hold the take back as a `.part` while we ask about the speakers, so
        // the answer is on disk before the scanner can see the recording.
        let recStart = recorder.startedAt ?? startedAt ?? Date()
        // Calendar lookup (#2946) happens AFTER the recorder has stopped, off the main
        // thread with a timeout, so a slow calendar store can never delay Stop; the take
        // stays a `.part` until it is done.
        let wantsCalendar = !quitting && CalendarRecordingStep.wantsLookup(config: config)
        // "Was this two meetings?" (`TwoMeetingsSplit`): only with the option on, and only when somebody is at
        // the Mac to answer (never after a silence stop, the length limit or a quit). nil = nothing changes.
        // Never when a plan from the owner's marks will cut the take: they already said where (`NewMeetingMarks`).
        var asOne = storage
        #if EDITION_DIRECT
        if saveTakeAsOne { asOne = true; saveTakeAsOne = false }
        #endif
        let marksPlan = newMeetingStopPlan(quitting: quitting, storage: asOne)   // nil = no mark used
        #if EDITION_DIRECT
        // A day take cut at its marks is one session per part (the cutter counted it as one).
        if daySession { for _ in marksPlan?.cuts ?? [] { dayCutter?.countManualSession() } }
        #endif
        // The day map (`recording.day_map`) replaces "Was this two meetings?" for a long take it can cut. With the
        // option off `dayMapOffer` returns at once: nothing runs, nothing is logged, the stop path is as it was.
        let dayMap = dayMapOffer(config: config, stop: stopKind, hasMarksPlan: marksPlan != nil)
        let splitOffer = config.recording.askTwoMeetings && silenceMinutes == nil && capHours == nil && !quitting && !daySession && !storage
            && marksPlan == nil && dayMap == nil ? twoMeetings.suggestion() : nil
        // Quitting: the take stays a `.part`. Finalising runs in the background and the process is about to
        // exit, so it is left to start-up recovery (which also restores the people typed in Quick Notes).
        // Every stop reason passes here. A day take's end is not the live session's end (`live_assist.day_mode`).
        if daySession { liveAssist.detachTake() } else { liveAssist.end(discard: quitting) }
        let outcome = recorder.stop(deferFinalize: ask || wantsCalendar || quitting || splitOffer != nil || marksPlan != nil || dayMap != nil)
        self.recorder = nil
        isRecording = false
        endNewMeetingMarks()   // the plan above was taken first
        quickNotes.end()   // keeps the sidecar, closes the panel
        // Read now: a recording started while the calendar lookup below runs would clear it.
        let typedPeople = quickNotes.lastPeople
        keyMoments.end()   // keeps the sidecar, releases the hotkey

        guard let outcome else { return }
        // Only a stop that produced a recording is a call that ended. Still before this stop's own question
        // (`finishStop` below), so an entry that question writes is not due at once.
        if AskLaterPolicy.countsAsNextCall(stopKind) { onRecordingEnded?() }
        guard wantsCalendar else {
            finishStop(recorder: recorder, outcome: outcome, config: config, silenceMinutes: silenceMinutes,
                       capHours: capHours, ask: ask, recStart: recStart, calendarMatch: nil,
                       heldForCalendar: splitOffer != nil || marksPlan != nil || dayMap != nil, typedPeople: typedPeople, split: splitOffer,
                       marksPlan: marksPlan, quiet: daySession, dayMap: dayMap)
            return
        }
        stopInFlight = true   // the calendar lookup: the stop question is coming, a reminder must not open a form first
        Task { @MainActor [weak self] in
            // A day take that is cut is matched part by part (`finishHalves`), so it keeps the events themselves.
            var events: [CalendarCandidate] = []
            var match: CalendarMatch?
            if daySession, marksPlan != nil {
                events = await CalendarRecordingStep.candidates(start: recStart, config: config)
            } else {
                match = await CalendarRecordingStep.lookup(start: recStart, config: config)
            }
            self?.stopInFlight = false
            self?.finishStop(recorder: recorder, outcome: outcome, config: config, silenceMinutes: silenceMinutes,
                             capHours: capHours, ask: ask, recStart: recStart, calendarMatch: match, heldForCalendar: true,
                             typedPeople: typedPeople, split: splitOffer, marksPlan: marksPlan, quiet: daySession, dayMap: dayMap,
                             dayEvents: events)
        }
    }

    /// Everything after the recorder stopped: the calendar step, the notifications and the
    /// speakers window. `heldForCalendar`: the take was kept as a `.part` for the lookup (or for `split`).
    /// `split`: the quiet gap `TwoMeetingsSplit` found, nil when the option is off or there is none.
    @available(macOS 14.4, *)
    private func finishStop(recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, config: Config,
                            silenceMinutes: Int?, capHours: Int? = nil, ask: Bool, recStart: Date,
                            calendarMatch: CalendarMatch?, heldForCalendar: Bool, typedPeople: String = "",
                            split: TwoMeetingsSplit.Suggestion? = nil, marksPlan: SplitPlan? = nil, quiet: Bool = false,
                            dayMap: DayMap.Map? = nil, dayEvents: [CalendarCandidate] = []) {
        // The day map comes before the calendar step: a day is not one event, so nothing is renamed to it. A match
        // is applied only if the owner saves the take as one (`MeetingCaptureController+DayMap.swift`).
        if let dayMap {
            offerDayMap(dayMap, recorder: recorder, outcome: outcome, config: config, ask: ask, recStart: recStart,
                        calendarMatch: calendarMatch, typedPeople: typedPeople)
            return
        }
        // #2946: the sidecars move (and the file is renamed) while the take is still a `.part`.
        var savedURL = outcome.url
        if let calendarMatch {
            savedURL = CalendarRecordingStep.apply(
                calendarMatch, recording: outcome.url, start: recStart, config: config,
                recordingsDir: folderProvider(), log: log)
        }
        // The owner marked where the next meeting began (`NewMeetingMarks`): no question, the marks are the answer.
        if let marksPlan {
            #if EDITION_DIRECT
            if quiet {   // a day take: no question, no notification, and the next take does not wait for the cut
                cutDayTake(recorder: recorder, outcome: outcome, savedURL: savedURL, config: config, recStart: recStart,
                           events: dayEvents, typedPeople: typedPeople, plan: marksPlan)
                return
            }
            #endif
            finishAsTwo(recorder: recorder, outcome: outcome, savedURL: savedURL, config: config, ask: ask,
                        recStart: recStart, calendarMatch: calendarMatch, typedPeople: typedPeople, plan: marksPlan,
                        silenceMinutes: silenceMinutes, capHours: capHours)
            return
        }
        // Raised before the question, not after it: while the modal is up there is no recorder, and a new
        // recording started by the shortcut would have its once-a-second checks stalled behind it.
        if split != nil { stopQuestionOpen = true }
        let asTwo = split.map(askTwoMeetings) ?? false
        if split != nil { stopQuestionOpen = false }
        if let split, asTwo {
            finishAsTwo(recorder: recorder, outcome: outcome, savedURL: savedURL, config: config, ask: ask,
                        recStart: recStart, calendarMatch: calendarMatch, typedPeople: typedPeople, plan: split.plan)
            return
        }
        finishSaved(recorder: recorder, outcome: outcome, savedURL: savedURL, config: config,
                    silenceMinutes: silenceMinutes, capHours: capHours, ask: ask, calendarMatch: calendarMatch,
                    heldForCalendar: heldForCalendar, typedPeople: typedPeople, quiet: quiet, recStart: recStart)
    }

    /// The "no system audio" notice is a problem for a call but not for an in-person meeting
    /// (microphone only, #3586): when the speakers question is coming, it waits for that answer.
    private func noSystemAudioNotice(stoppedBySilence: Bool, microphoneHeard: Bool) {
        // Never opens System Settings unasked (#4022); the policy only picks the wording and rate-limits the hint.
        let key = "permissionNudge.lastHint"
        let last = UserDefaults.standard.object(forKey: key) as? Date
        let kind = PermissionNudgePolicy.notice(
            stoppedBySilence: stoppedBySilence, microphoneHeard: microphoneHeard,
            lastHint: last, now: Date())
        if kind == .permissionHint { UserDefaults.standard.set(Date(), forKey: key) }
        notify(PermissionNudgePolicy.title(kind), PermissionNudgePolicy.body(kind))
        log("Warning: recording contained no system audio (permission denied or nothing was playing)")
    }

    /// The take is saved as ONE recording under `savedURL`: the notifications and the speakers window.
    @available(macOS 14.4, *)
    // Not private: also called by `MeetingCaptureController+DayMap.swift`.
    func finishSaved(recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, savedURL: URL, config: Config,
                             silenceMinutes: Int?, capHours: Int?, ask: Bool,
                             calendarMatch: CalendarMatch?, heldForCalendar: Bool, typedPeople: String,
                             quiet: Bool = false, recStart: Date? = nil) {
        writeInputSidecar(for: savedURL, config: config)   // before the file reaches the pipeline (#4039)
        if heldForCalendar && !ask { recorder.finalizeDeferred(as: savedURL) }
        // The recorder's own take is never offered the dropped-file question (`notes.ask_participants_for_dropped_files`),
        // even when a calendar match renamed it.
        markRecorderTakes([savedURL], config: config)
        if quiet {
            // A day-mode session: saved like any take, with no notification and no question.
            log("Session saved: \(savedURL.lastPathComponent)")
            keepTypedPeople(typedPeople, for: savedURL, config: config)
            return
        }
        log("Meeting recording saved: \(savedURL.lastPathComponent) (\(elapsedLabel))")
        func noSystemAudioNotice() {
            self.noSystemAudioNotice(stoppedBySilence: silenceMinutes != nil, microphoneHeard: outcome.microphoneHeard)
        }
        if storageStopNoticeGiven {
            // The notice was posted when the recording stopped; a second "saved" one would only repeat it.
            storageStopNoticeGiven = false
            log("Meeting recording saved after a write failure: \(savedURL.lastPathComponent) (\(elapsedLabel))")
        } else if let capHours {
            // The cap message wins: it is the one thing the user must know (the meeting may still be going).
            let text = RecordingDurationCap.stoppedText(hours: capHours, fileName: savedURL.lastPathComponent)
            notify(text.title, text.body)
            log("Recording stopped automatically at the \(capHours)-hour limit")
            // What the take is missing still has to be said (review of 92c1091).
            if !outcome.systemAudioHeard { noSystemAudioNotice() }
            else if !outcome.microphoneHeard {
                notify("The microphone was silent in that recording",
                       "Check the Microphone permission in System Settings → Privacy & Security, and your input device.")
            }
        } else if !outcome.systemAudioHeard && ask {
            // decided after the question below
        } else if !outcome.systemAudioHeard {
            noSystemAudioNotice()
        } else if !outcome.microphoneHeard {
            notify("Recording saved — but the microphone was silent",
                   "Check the Microphone permission in System Settings → Privacy & Security, "
                   + "and your input device. The other participants were captured fine.")
        } else if let silenceMinutes {
            notify("Recording stopped after \(silenceMinutes) min of silence",
                   "\(savedURL.lastPathComponent) saved — Distavo will transcribe it shortly.")
        } else {
            notify("Meeting recording saved",
                   "\(savedURL.lastPathComponent) — Distavo will transcribe it shortly.")
        }
        if let silenceMinutes {
            log("Recording stopped automatically after \(silenceMinutes) min of silence")
        }
        // No question this time (auto-stop, or the question is switched off): the people typed in Quick
        // Notes are the answer.
        if !ask { keepTypedPeople(typedPeople, for: savedURL, config: config) }
        if ask {
            // Start detection on the still-`.part` file (deferred finalize
            // means it isn't renamed/balanced yet) before the modal alert, so
            // it can be already done — or close to it — by the time the
            // owner reaches the language row. `askSpeakers` never blocks on
            // it (Save must not wait for detection); this controller instead
            // holds `finalizeDeferred()` back until detection has finished
            // (or was skipped), so `StereoBalancer.balance` — which deletes
            // the `.part` file — never races the detector reading it.
            let detection = startLanguageDetection(partURL: savedURL.appendingPathExtension("part"))
            stopQuestionOpen = true
            defer { stopQuestionOpen = false }
            let answer = askSpeakersAnswer(for: savedURL, config: config, detection: detection,
                        typedOthers: typedPeople,
                        prefillOthers: config.calendar.attendeesAsParticipants
                            ? (calendarMatch?.attendees ?? []).joined(separator: ", ") : "",
                        systemAudioHeard: outcome.systemAudioHeard,
                        allowLater: config.recording.askLater)
            let inPerson = answer.inPerson
            // "Ask Me Later": handled like Skip (the take is finalised below and processed without names); the
            // sidecar below brings the question back.
            if let later = answer.later { scheduleAskLater(url: savedURL, choice: later, meetingStart: recStart, config: config) }
            if !outcome.systemAudioHeard {
                if inPerson {
                    notify("Meeting recording saved", "\(savedURL.lastPathComponent) — in person, microphone only. Distavo will transcribe it shortly.")
                    log("In-person recording (microphone only): \(savedURL.lastPathComponent)")
                } else {
                    noSystemAudioNotice()
                }
            }
            if calendarMatch != nil {
                CalendarRecordingStep.pruneAttendees(recording: savedURL, recordingsDir: folderProvider(), config: config)
            }
            Task {
                _ = await detection?.value
                recorder.finalizeDeferred(as: savedURL)
            }
        }
    }

    // MARK: Was this two meetings? (`TwoMeetingsSplit`)

    /// Asks whether the recording was two meetings back to back. Return = keep as one.
    private func askTwoMeetings(_ split: TwoMeetingsSplit.Suggestion) -> Bool {
        let text = TwoMeetingsSplit.question(for: split)
        let alert = NSAlert()
        alert.messageText = text.title
        alert.informativeText = text.body
        for title in TwoMeetingsSplit.buttonTitles { alert.addButton(withTitle: title) }
        NSApp.activate(ignoringOtherApps: true)
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        let yes = TwoMeetingsSplit.shouldSplit(buttonIndex: index)
        log("Quiet gap of \(Int(split.gap.duration.rounded())) s at \(TwoMeetingsSplit.clock(split.gap.start)) in a "
            + "recording of \(TwoMeetingsSplit.clock(split.duration)): asked whether it was two meetings - "
            + (yes ? "split in two" : "kept as one"))
        return yes
    }

    /// The held-back take is cut at every cut of `plan` (off the main thread: each cut copies what it moves), what
    /// was typed and marked goes to the part its time falls in, and the speakers question is asked once per part,
    /// so each gets its own `.speakers.json` and `.language.json`. A part is named by its own start time. If the
    /// first cut fails nothing has changed and the take is saved as one, as if "Keep as One"; if a later cut fails
    /// the cuts already made stay (each is lossless: `SplitPlan.cutParts`) and the rest of the take stays whole in
    /// the first part. One plan for the quiet-gap question (one cut) and for the owner's marks (`NewMeetingMarks`).
    @available(macOS 14.4, *)
    private func finishAsTwo(recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, savedURL: URL, config: Config,
                             ask: Bool, recStart: Date, calendarMatch: CalendarMatch?, typedPeople: String,
                             plan: SplitPlan, silenceMinutes: Int? = nil, capHours: Int? = nil) {
        let part = savedURL.appendingPathExtension("part")
        let folder = savedURL.deletingLastPathComponent()
        let secondURLs = laterPartURLs(plan: plan, recStart: recStart, beside: savedURL)
        let namesFound = secondURLs.count == plan.cuts.count
        // No new recording until every part is asked about and handed over (same guard as the speakers window).
        stopQuestionOpen = true
        cuttingParts = true
        Task { @MainActor [weak self] in
            var failure = "no free file name for a part"
            var made = 0
            var noRoom = false
            var cutError: Error?
            if namesFound {
                let secondParts = secondURLs.map { $0.appendingPathExtension("part") }
                // Cutting writes about the take's size again before the head replaces it: look first (an unreadable
                // volume tries the cut, as at the start of a recording).
                let result = await Task.detached(priority: .userInitiated) { () -> (done: Int, error: Error?, noRoom: Bool, megabytes: [Int]) in
                    let bytes = Int64(DistavoState.fileSize(part) ?? 0)
                    let free = RecordingStorage.freeBytes(at: folder)
                    guard SplitPlan.hasRoomToCut(partBytes: bytes, freeBytes: free) else {
                        return (0, nil, true, [Int(SplitPlan.roomNeeded(partBytes: bytes) / 1_000_000), Int((free ?? 0) / 1_000_000)])
                    }
                    let cut = plan.cutParts(part: part, secondParts: secondParts)
                    return (cut.done, cut.error, false, [])
                }.value
                made = result.done
                noRoom = result.noRoom
                cutError = result.error
                if noRoom { failure = "no room to cut: \(result.megabytes[0]) MB needed, \(result.megabytes[1]) MB free" }
                else if let error = result.error { failure = error.localizedDescription }
            }
            guard let self else { return }   // the take is still a `.part`: finalised at the next launch
            self.cuttingParts = false
            defer { self.stopQuestionOpen = false }
            let atRisk = self.recoverFailedCut(cutError, recorder: recorder)
            guard made > 0 else {
                self.log("Could not split the recording (\(failure)) - keeping it as one")
                if let atRisk { self.notify(atRisk.title, atRisk.body) }
                else if noRoom { self.notify(SplitPlan.noRoomNotice.title, SplitPlan.noRoomNotice.body) }
                else { self.notify("Could not split the recording", "It is saved as one recording, exactly as it was recorded.") }
                self.finishSaved(recorder: recorder, outcome: outcome, savedURL: savedURL, config: config,
                                 silenceMinutes: silenceMinutes, capHours: capHours, ask: ask, calendarMatch: calendarMatch,
                                 heldForCalendar: true, typedPeople: typedPeople)
                return
            }
            if made < plan.cuts.count {
                self.log("Could not make every cut (\(failure)): \(made) of \(plan.cuts.count) made, the rest stays in the first part")
                self.notify(atRisk?.title ?? "Could not split the recording everywhere",
                            atRisk?.body ?? "Some cuts could not be made. What was not cut stays in the first part, exactly as it was recorded.")
            }
            self.finishHalves(recorder: recorder, outcome: outcome, parts: [savedURL] + secondURLs.suffix(made), config: config,
                              ask: ask, calendarMatch: calendarMatch, typedPeople: typedPeople, plan: plan.keepingLast(made),
                              silenceMinutes: silenceMinutes, capHours: capHours)
        }
    }

    /// A free name at each later part's own start (a second later if that one is taken, never one another part
    /// takes); fewer than `plan.cuts` when one could not be found.
    @available(macOS 14.4, *)
    private func laterPartURLs(plan: SplitPlan, recStart: Date, beside savedURL: URL) -> [URL] {
        let fm = FileManager.default
        let folder = savedURL.deletingLastPathComponent()
        var taken = Set<String>()
        var urls: [URL] = []
        for cut in plan.cuts {
            let start = recStart.addingTimeInterval(cut)
            let free = (0..<5).lazy
                .map { folder.appendingPathComponent(MeetingRecorder.fileName(for: start.addingTimeInterval(Double($0)))) }
                .first { !fm.fileExists(atPath: $0.path) && !fm.fileExists(atPath: $0.appendingPathExtension("part").path)
                    && !taken.contains($0.lastPathComponent) }
            guard let free else { break }
            taken.insert(free.lastPathComponent)
            urls.append(free)
        }
        return urls
    }

    #if EDITION_DIRECT
    /// A day take with new-meeting marks is cut beside the take that now records (`live_assist.day_mode`). Safe
    /// there: the finished take is a closed `.part`, the cut writes hidden temporary files and `.part` names from
    /// before the next take started, and start-up recovery runs only at launch. Nothing here holds up a start
    /// (`cuttingParts` stays false). Each part is a day session of its own. No question and no notification; a cut
    /// that cannot be made leaves one log line and the take saved whole.
    @available(macOS 14.4, *)
    private func cutDayTake(recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, savedURL: URL, config: Config,
                            recStart: Date, events: [CalendarCandidate], typedPeople: String, plan: SplitPlan) {
        let part = savedURL.appendingPathExtension("part")
        let folder = savedURL.deletingLastPathComponent()
        let recordingsDir = folderProvider()
        let workDir = Config.resolvePath(config.workDir)
        let secondURLs = laterPartURLs(plan: plan, recStart: recStart, beside: savedURL)
        let takeBase = DistavoState.baseFor(recordingsDir: recordingsDir, path: savedURL)
        let bases = secondURLs.map { DistavoState.baseFor(recordingsDir: recordingsDir, path: $0) }
        let starts = plan.cuts.map { recStart.addingTimeInterval($0) }
        let previous = dayCutChain
        dayCutChain = Task { @MainActor [weak self] in
            await previous?.value
            var made = 0
            var problem: String? = "no free file name for a part"
            var cutError: Error?
            if secondURLs.count == plan.cuts.count {
                let secondParts = secondURLs.map { $0.appendingPathExtension("part") }
                let result = await Task.detached(priority: .utility) { () -> (made: Int, problem: String?, error: Error?) in
                    let bytes = Int64(DistavoState.fileSize(part) ?? 0)
                    let free = RecordingStorage.freeBytes(at: folder)
                    guard SplitPlan.hasRoomToCut(partBytes: bytes, freeBytes: free) else {
                        return (0, "no room to cut: \(SplitPlan.roomNeeded(partBytes: bytes) / 1_000_000) MB needed, "
                                + "\((free ?? 0) / 1_000_000) MB free", nil)
                    }
                    // Before the cut: no part may exist without the sidecar that makes it a day session.
                    do {
                        try DaySessionParts.write(workDir: workDir, takeBase: takeBase, partBases: bases,
                                                  starts: starts, takeStarted: recStart, takeSeconds: plan.duration)
                    } catch { return (0, "the parts' day sessions could not be written", nil) }
                    let cut = plan.cutParts(part: part, secondParts: secondParts)
                    return (cut.done, cut.error?.localizedDescription, cut.error)
                }.value
                made = result.made
                problem = result.problem
                cutError = result.error
            }
            DaySessionParts.remove(workDir: workDir, bases: Array(bases.dropLast(made)))
            guard let self else { return }   // the take is still a `.part`: finalised at the next launch
            // Day mode notifies nothing, except when audio was at risk.
            let atRisk = self.recoverFailedCut(cutError, recorder: recorder)
            if let problem {
                self.log("Day recording: \(made) of \(plan.cuts.count) cuts made (\(atRisk?.body ?? problem))")
            }
            if let atRisk { self.notify(atRisk.title, atRisk.body) }
            guard made > 0 else {
                // Saved as one: the whole take's own match, as for any session.
                var url = savedURL
                if let match = CalendarRecordingStep.match(start: recStart, end: recStart.addingTimeInterval(plan.duration),
                                                           candidates: events, config: config) {
                    url = CalendarRecordingStep.apply(match, recording: savedURL, start: recStart, config: config,
                                                      recordingsDir: recordingsDir, log: self.log)
                }
                self.finishSaved(recorder: recorder, outcome: outcome, savedURL: url, config: config,
                                 silenceMinutes: nil, capHours: nil, ask: false, calendarMatch: nil,
                                 heldForCalendar: true, typedPeople: typedPeople, quiet: true, recStart: recStart)
                return
            }
            self.finishHalves(recorder: recorder, outcome: outcome, parts: [savedURL] + secondURLs.suffix(made),
                              config: config, ask: false, calendarMatch: nil, typedPeople: typedPeople,
                              plan: plan.keepingLast(made), silenceMinutes: nil, capHours: nil, quiet: true,
                              dayCalendar: (recStart, events))
        }
    }
    #endif

    /// After a failed cut: what to tell the owner when audio was at risk (nil = nothing was touched). A second
    /// half that ended up under another name is handed to the pipeline now rather than at the next launch.
    @available(macOS 14.4, *)
    private func recoverFailedCut(_ error: Error?, recorder: MeetingRecorder) -> (title: String, body: String)? {
        if case .tailRenamed(let orphan) = error as? TwoMeetingsSplit.SplitError {
            recorder.finalizeHalf(part: orphan, to: orphan.deletingPathExtension())
        }
        return TwoMeetingsSplit.atRiskNotice(for: error)
    }

    /// Every part exists as a `.part` file: sidecars, the speakers question per part, hand-over to the pipeline.
    @available(macOS 14.4, *)
    private func finishHalves(recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, parts: [URL],
                              config: Config, ask: Bool, calendarMatch: CalendarMatch?, typedPeople: String,
                              plan: SplitPlan, silenceMinutes: Int?, capHours: Int?, quiet: Bool = false,
                              dayCalendar: (start: Date, events: [CalendarCandidate])? = nil) {
        var parts = parts
        let recordingsDir = folderProvider()
        let recDir = recordingsDir.standardizedFileURL.path
        func source(_ url: URL) -> String {
            let full = url.standardizedFileURL.path
            return full.hasPrefix(recDir + "/") ? String(full.dropFirst(recDir.count + 1)) : url.lastPathComponent
        }
        // Read before the routing, which moves them to the part they were typed in.
        let peopleIndex = plan.partForTypedPeople(
            workDir: Config.resolvePath(config.workDir),
            firstBase: DistavoState.baseFor(recordingsDir: recordingsDir, path: parts[0]))
        do {
            let moved = try plan.route(
                workDir: Config.resolvePath(config.workDir),
                bases: parts.map { DistavoState.baseFor(recordingsDir: recordingsDir, path: $0) },
                sources: parts.map { source($0) })
            if moved.lines + moved.marks > 0 {
                log("Moved \(moved.lines) typed notes and \(moved.marks) key moments to the later recordings")
            }
        } catch {
            log("Could not move the typed notes or key moments to the later recordings: \(error.localizedDescription)")
        }
        // A day take: each part is matched with the calendar on its own stretch, and a part with no event of its
        // own keeps its name. After the routing: a rename moves every sidecar of the part with it.
        if let day = dayCalendar, !day.events.isEmpty {
            let matches = CalendarMatcher.bestPerPart(
                recordingStart: day.start, ranges: plan.ranges, candidates: day.events,
                calendarIDs: config.calendar.calendars, ownerName: config.noteOwner)
            for (index, match) in matches.enumerated() where index < parts.count {
                guard let match else { continue }
                parts[index] = CalendarRecordingStep.apply(
                    match, recording: parts[index], start: day.start.addingTimeInterval(plan.partStart(index)),
                    config: config, recordingsDir: recordingsDir, log: log)
            }
        }
        let first = parts[0]
        let peoplePart = min(peopleIndex, parts.count - 1)
        log("Recording split into \(parts.count): \(parts.map(\.lastPathComponent).joined(separator: ", "))")
        markRecorderTakes(parts, config: config)

        var inPerson = false
        if ask {
            for (index, url) in parts.enumerated() {
                let isFirst = index == 0
                // Same order as for one recording: detection on the `.part`, the question, then the hand-over.
                let detection = startLanguageDetection(partURL: url.appendingPathExtension("part"))
                let answer = askSpeakers(
                    for: url, config: config, detection: detection,
                    // Typed names belong to the meeting they were typed in; the calendar event to the one the
                    // recording started with.
                    typedOthers: index == peoplePart ? typedPeople : "",
                    prefillOthers: isFirst && config.calendar.attendeesAsParticipants
                        ? (calendarMatch?.attendees ?? []).joined(separator: ", ") : "",
                    systemAudioHeard: outcome.systemAudioHeard, heading: plan.headings[index],
                    // A later meeting must not be pre-filled with the people just entered for an earlier one.
                    suggestFromHistory: isFirst)
                inPerson = inPerson || answer
                if isFirst, calendarMatch != nil {
                    CalendarRecordingStep.pruneAttendees(recording: url, recordingsDir: recordingsDir, config: config)
                }
                Task {
                    _ = await detection?.value
                    if isFirst { recorder.finalizeDeferred(as: url) }
                    else { recorder.finalizeHalf(part: url.appendingPathExtension("part"), to: url) }
                }
            }
        } else {
            keepTypedPeople(typedPeople, for: parts[peoplePart], config: config)
            recorder.finalizeDeferred(as: first)
            for url in parts.dropFirst() { recorder.finalizeHalf(part: url.appendingPathExtension("part"), to: url) }
        }
        let names = parts.map(\.lastPathComponent)
        if quiet { return }   // day mode: saved like any session, with no notification
        notify(SplitPlan.noticeTitle(parts: parts.count),
               "\(names.count == 2 ? names.joined(separator: " and ") : names.joined(separator: ", ")) - Distavo will transcribe them shortly.")
        // Why the recording ended, when nobody ended it: said once, as for a recording saved whole.
        if let capHours {
            let text = RecordingDurationCap.stoppedText(hours: capHours, fileName: first.lastPathComponent)
            notify(text.title, text.body)
            log("Recording stopped automatically at the \(capHours)-hour limit")
        } else if let silenceMinutes {
            notify("Recording stopped after \(silenceMinutes) min of silence",
                   "\(first.lastPathComponent) and the later parts are saved - Distavo will transcribe them shortly.")
            log("Recording stopped automatically after \(silenceMinutes) min of silence")
        }
        // The whole take was heard or not; it is not known per part.
        if !outcome.systemAudioHeard && !inPerson {
            noSystemAudioNotice(stoppedBySilence: silenceMinutes != nil, microphoneHeard: outcome.microphoneHeard)
        } else if !outcome.microphoneHeard {
            notify("The microphone was silent in that recording",
                   "Check the Microphone permission in System Settings → Privacy & Security, and your input device.")
        }
    }

    // MARK: Detected meeting language (Vikunja #2202)

    /// Kicks off `LanguageDetector` on the raw recording, or nil when the
    /// built-in engine isn't available on this Mac (Intel) — the language
    /// row then stays on "Automatic" with no detection attempted, exactly as
    /// if this feature didn't exist. Errors (including a corrupt/missing
    /// file) are swallowed to an empty result, same durability rule as the
    /// router's own detector call in `AppPipelineDeps`: losing the detector
    /// must never block or fail the meeting-capture flow.
    private func startLanguageDetection(partURL: URL) -> Task<[LanguageDetection], Never>? {
        guard HardwareProbe.supportsEmbeddedTranscription else { return nil }
        return Task.detached(priority: .userInitiated) {
            (try? await LanguageDetector.shared.detect(wavURL: partURL)) ?? []
        }
    }

    private func tickElapsed() {
        guard let startedAt else { return }
        let seconds = Int(Date().timeIntervalSince(startedAt))
        elapsedLabel = String(format: "%d:%02d", seconds / 60, seconds % 60)
        warnIfSystemAudioSilent(after: seconds)
        checkWriteHealth()
        guard isRecording else { return }   // a write failure ended the take
        checkSilence()
        checkCallEnded(at: ProcessInfo.processInfo.systemUptime)   // monotonic, like the silence monitor
        checkDurationCap(at: ProcessInfo.processInfo.systemUptime)
    }

    /// Once a second (#7048): the recorder only counts failed writes on its audio queue; here the one log line is
    /// written and, when the failures have gone on for `RecordingWriteMonitor.stopAfterSeconds` of audio, the
    /// recording is stopped through the normal stop path (what was written is kept and processed) with ONE
    /// notification that says why. Day mode ends the same way (its stop ends the day).
    private func checkWriteHealth() {
        guard #available(macOS 14.4, *), isRecording, let recorder = recorder as? MeetingRecorder else { return }
        let health = recorder.drainWriteHealth()
        if let line = health.logLine { log(line) }
        guard health.stopDue else { return }
        log("Recording stopped: audio could not be written for \(Int(RecordingWriteMonitor.stopAfterSeconds)) s in a row (\(health.summary))")
        notify("Recording stopped: it could not be written",
               "Distavo could not save the audio to the disk (is it full?), so it stopped the recording. "
               + "What was recorded up to then is kept and will be transcribed.")
        #if EDITION_DIRECT
        if isDayMode {
            // A stall of a few seconds must not end the whole day: this take ends as a session (like the length
            // limit of one recording does) and the next take's start decides, through its three tries and the
            // free-space refusal. The day ends only if no take can start (`startNextDayTake`).
            dayCutter?.countManualSession()
            saveTakeAsOne = true   // cutting copies the take, and this disk has just failed to take it
            stop(reason: .daySession)
            startNextDayTake()
            return
        }
        #endif
        stop(reason: .storage)
    }

    /// Free-space check when a recording starts (#6670, `RecordingStartCheck`). Every start passes here: the menu,
    /// the shortcut, the schedule and each take of day mode. It never asks a question: a refusal or a warning is a
    /// notification (an automatic start's repeats follow `RecordingStartCheck.noticeDue`). A volume that cannot be read
    /// (nil) starts; the read runs off the main thread, a slow or hung network volume must not freeze the menu.
    private func storageAllowsStart(automatic: Bool) async -> Bool {
        let folder = folderProvider()
        let recording = configProvider().recording
        let free = await Task.detached(priority: .utility) { RecordingStorage.freeBytes(at: folder) }.value
        let verdict = RecordingStartCheck.evaluate(
            freeBytes: free,
            bytesPerHour: recording.storageFormat.bytesPerHour(sampleRate: 48_000),   // the tap's usual rate
            capHours: recording.maxDurationHours)
        let now = ProcessInfo.processInfo.systemUptime
        switch verdict {
        case .ok:
            return true
        case .low(let minutes):
            log("Warning: about \(minutes) min of recording fit on the disk")
            if RecordingStartCheck.noticeDue(refused: false, last: lastLowSpaceNoticeAt, now: now) {
                lastLowSpaceNoticeAt = now
                let text = RecordingStartCheck.lowText(minutesLeft: minutes, format: recording.storageFormat)
                notify(text.title, text.body)
            }
            return true
        case .refuse(let minutes):
            log("Recording not started: only about \(minutes) min of recording fit on the disk")
            // A start somebody asked for (menu, shortcut, link, a reminder's Record button) ALWAYS says why it did
            // not happen; only an automatic start (a day-mode take, the schedule) is throttled.
            if !automatic || RecordingStartCheck.noticeDue(refused: true, last: lastRefusedNoticeAt, now: now) {
                lastRefusedNoticeAt = now
                let text = RecordingStartCheck.refuseText(minutesLeft: minutes, format: recording.storageFormat)
                notify(text.title, text.body)
            }
            return false
        }
    }
    private var lastLowSpaceNoticeAt: TimeInterval?
    private var lastRefusedNoticeAt: TimeInterval?
    /// `stop(reason: .storage)` posted its own notification: `finishSaved` must not add a second one.
    private var storageStopNoticeGiven = false

    /// Once a second: the longest-recording cap (`RecordingDurationCap`, 8 h by default). The limit follows
    /// Settings live; the elapsed time is monotonic, so a clock change never stops or extends a take.
    private func checkDurationCap(at now: TimeInterval) {
        guard isRecording else { return }
        durationCap.hours = configProvider().recording.maxDurationHours
        switch durationCap.observe(elapsed: now - capStartUptime) {
        case .none: break
        case .warn where isDayMode: break
        case .stop where isDayMode:
            // The limit of one recording ends a session, not the day.
            #if EDITION_DIRECT
            log("Day recording: the session reached the length limit of one recording - starting the next")
            dayCutter?.countManualSession()
            stop(reason: .daySession)
            startNextDayTake()
            #endif
            break
        case .warn(let minutesLeft):
            let text = RecordingDurationCap.warningText(minutesLeft: minutesLeft, hours: durationCap.hours)
            log("Recording reaches the \(durationCap.hours)-hour limit in \(minutesLeft) min")
            notify(text.title, text.body)
        case .stop(let hours):
            log("Recording reached the \(hours)-hour limit - stopping it")
            stop(reason: .durationCap(hours: hours))
        }
    }

    /// Once a second, only with meeting detection and `stop_when_call_ends` on (#4007): stop 60 s after the
    /// call app that was holding the microphone released it. The decision is `MeetingEndPolicy` (pure, in
    /// DistavoCore); this reads which processes capture the mic (read-only Core Audio metadata, Distavo
    /// excluded) and stops. A call never seen, or an unreadable capture state, never stops anything. Also armed, for
    /// THIS recording only, when the schedule started it and `schedule.stop_behaviour` is when_call_ends
    /// (`ScheduledRecordingEnd.callEndArmed`), whether or not meeting detection is on.
    private func checkCallEnded(at now: TimeInterval) {
        let detection = configProvider().meetingDetection
        guard isRecording, !isDayMode else { return }   // day mode cuts on silence only
        let scheduled = ScheduledRecordingEnd.callEndArmed(startedBySchedule: startedBySchedule,
                                                           schedule: configProvider().schedule)
        guard CallEndStop.isArmed(detection) || scheduled else {
            // Disarmed (switched off in Settings): forget what was seen, so switching it back on later in the
            // same recording cannot stop at once on a stale release time (review of p).
            callEndPolicy = CallEndStop.policy()
            return
        }
        let capturing = MeetingDetectionController.capturingBundleIDs()
        let signal: Bool?
        if startedBySchedule, var filter = scheduledCallSignal {
            // The schedule's recording: the previous meeting's call, still holding the microphone at the start, is ignored.
            signal = filter.callActive(capturing: capturing, config: detection)
            scheduledCallSignal = filter
        } else {
            signal = CallEndStop.callActive(capturing: capturing, config: detection)
        }
        guard callEndPolicy.observe(now: now, callActive: signal) == .stop else { return }
        log("The call released the microphone 60 s ago - stopping the recording")
        stop(reason: .callEnded)
        // Only once the stop really happened (a bail-out in stop() must not notify every second).
        if !isRecording { notify("Recording stopped", "The call ended, so Distavo stopped the recording.") }
    }

    /// Once a second: refresh the policy from Settings (changes apply live),
    /// drain the recorder's levels and act on the monitor's verdict. The
    /// monotonic clock plus the monitor's gap clamp mean a blocked main thread
    /// (a modal alert) can never be counted as minutes of silence.
    private func checkSilence() {
        guard #available(macOS 14.4, *), var monitor = silenceMonitor,
              let recorder = recorder as? MeetingRecorder else { return }
        monitor.policy = isDayMode ? SilencePolicy() : SilencePolicy(config: configProvider())
        let levels = recorder.drainLevels()
        let event = monitor.ingest(mic: levels.mic, system: levels.system,
                                   at: ProcessInfo.processInfo.systemUptime)
        twoMeetings.ingest(mic: levels.mic, system: levels.system, at: ProcessInfo.processInfo.systemUptime)
        silenceMonitor = monitor
        if startLevelCheck.ingest(mic: levels.mic, system: levels.system), !isDayMode {
            log("Warning: no sound at all in the first \(startLevelCheck.window) s of recording")
            notify("Nothing is being recorded",
                   "No sound from the microphone or the call in the first \(startLevelCheck.window) seconds. "
                   + "Check the microphone (is it covered, muted or disconnected?) and the selected input.")
        }

        if micLevelCheck.ingest(mic: levels.mic, system: levels.system) {
            log("Warning: microphone silent for the first \(micLevelCheck.window) s while the call is audible")
            postMicSilentNotice(recorder: recorder)
        }
        if micNoticeShown, !micLevelCheck.warning {   // sound came back (or Ignore): the warning is out of date
            micNoticeShown = false
            clearMicNotification()
        }

        if applyMicFallback(levels: levels, recorder: recorder) { return }   // take ended
        #if EDITION_DIRECT
        if dayTick(levels: levels) { return }   // the session ended, or the day
        #endif

        switch event {
        case .autoStop(let silentFor):
            if monitor.stoppedByNotices(silentFor: silentFor) {
                log("Recording stopped after \(monitor.policy.stopAfterUnansweredNotices) unanswered silence notices (kept)")   // D027
            }
            stop(reason: .silence(minutes: max(1, Int((silentFor / 60).rounded()))))
        case .suggestStop(let silentFor):
            let minutes = max(1, Int((silentFor / 60).rounded()))
            log("No sound for \(minutes) min - suggested stopping the recording")
            silenceNotice = "silent \(minutes) min"
            // D027: with repeated notices, say when Distavo will stop (and keep) on its own.
            let tail = monitor.minutesUntilStopAfterNotices.map {
                " If nobody answers, Distavo stops and keeps the recording in \($0) min."
            } ?? ""
            suggestSilence("Still recording — no sound for \(minutes) min",
                           "Stop the recording, or keep going?" + tail)
        case .none:
            if monitor.suggestionActive {
                silenceNotice = "silent \(max(1, Int(monitor.silentFor / 60))) min"
            } else if micLevelCheck.warning || allInputsSilent {
                silenceNotice = "mic silent"   // withdraws itself when sound arrives (#3930, #4039)
            } else if silenceNotice != nil {
                // Sound came back: withdraw the notice and the notification.
                silenceNotice = nil
                clearSilenceNotification()
            }
        }
    }

    private static func microphonePermission() -> MicDiagnosis.Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .notDetermined: return .undetermined
        case .restricted: return .restricted
        default: return .denied
        }
    }

    // MARK: "Your microphone is silent" with buttons (#3930)

    /// Say WHY when we can tell (permission / muted / which input) and offer what can be done about it. The device
    /// list and the mute reading are Core Audio property reads, taken off the main thread; the notification is posted
    /// only if the same recording is still running by then.
    @available(macOS 14.4, *)
    private func postMicSilentNotice(recorder: MeetingRecorder) {
        guard let token = recordingToken else { return }
        let permission = Self.microphonePermission()
        let uid = recorder.inputUID
        let name = liveInputName.map(RecordingInput.sanitisedName)
        Task.detached(priority: .utility) { [weak self] in
            let devices = AudioInputDevices.inputs()
            let muted = uid.map { AudioInputDevices.isInputMuted(uid: $0) } ?? false
            await MainActor.run {
                // The reads took a moment: post only if this recording is still running and the warning still stands
                // (sound may have returned, or Ignore been chosen), and describe the input it is on NOW.
                guard let self, self.recordingToken == token, self.isRecording, self.micLevelCheck.warning,
                      let current = self.recorder as? MeetingRecorder else { return }
                let nowUID = current.inputUID
                let nowName = nowUID == uid ? name : self.liveInputName.map(RecordingInput.sanitisedName)
                let diagnosis = MicDiagnosis.diagnose(permission: permission, inputName: nowName,
                                                      inputMuted: nowUID == uid ? muted : false)
                let plan = MicNoticePlan.make(diagnosis: diagnosis,
                                              otherInputs: MicInputChooser.otherInputs(devices: devices, currentID: nowUID))
                let title = "Your microphone is silent"
                let body = "The other side is coming through, but nothing is reaching the microphone. " + diagnosis.message
                self.log("Microphone diagnosis: \(diagnosis.cause); buttons: \(plan.buttons.map(\.title).joined(separator: ", "))")
                self.micNoticeShown = true
                if let post = self.notifyMicSilent { post(title, body, plan, token) } else { self.notify(title, body) }
            }
        }
    }

    /// A button on the warning was clicked (delivered by the notification delegate on the main actor). "Open
    /// Microphone Settings" never gets here: `Notifier` opens it itself, so it works even for a click that launched the app.
    func micNoticeAction(_ button: MicNoticeButton, token: String?, settings: MicSettingsTarget) {
        let live = isRecording ? recordingToken : nil
        let outcome = MicNoticeClick.resolve(button, noticeToken: token, currentToken: live)
        guard outcome == .act else {
            // Said once, and only for the button that would have changed something; nothing is changed.
            if button == .switchInput, let n = MicNoticeClick.notice(for: outcome) { notify(n.title, n.body) }
            return
        }
        switch button {
        case .openSettings:
            if let url = URL(string: settings.urlString) { NSWorkspace.shared.open(url) }   // on the owner's click only
        case .ignore:
            ignoreMicWarning()
        case .switchInput:
            if #available(macOS 14.4, *) { chooseMicInput(token: token) }
        }
    }

    /// "Ignore": a listening-only call. No further warning for this recording and the label is withdrawn. Like
    /// `keepRecording()` it leaves the automatic input fallback (`recording.mic_auto_switch`) alone.
    private func ignoreMicWarning() {
        micLevelCheck.ignore()
        allInputsSilent = false
        micNoticeShown = false
        clearMicNotification()
        log("Microphone warning ignored for this recording")
    }

    /// "Switch Input…": a small NON-modal chooser (`MicChooserPanel`, closes itself after 60 s = Cancel), then the same
    /// `switchInput` path the automatic fallback uses. The tick keeps running while it is open (a modal alert would
    /// stop it), and everything is checked again when it closes: the recording may have ended or the device gone.
    @available(macOS 14.4, *)
    private func chooseMicInput(token: String?) {
        if let open = micChooser { open.bringToFront(); return }   // a second click never opens a second chooser
        guard let rec = recorder as? MeetingRecorder else { return }
        let choices = MicInputChooser.choices(devices: AudioInputDevices.inputs(), currentID: rec.inputUID)
        guard !choices.isEmpty else {
            notify("No input to switch to", "No microphone is available to switch to.")
            return
        }
        micNoticeShown = false
        clearMicNotification()   // the question is being answered: the warning leaves
        let panel = MicChooserPanel(choices: choices) { [weak self] choice in
            guard let self else { return }
            self.micChooser = nil
            if let choice { self.applyManualMicChoice(choice, token: token) }
        }
        micChooser = panel
        panel.show()
    }

    /// The chooser closed with a choice: check the world again, then move the recording.
    @available(macOS 14.4, *)
    private func applyManualMicChoice(_ choice: MicInputChoice, token: String?) {
        let current = recorder as? MeetingRecorder
        let decision = MicManualSwitch.decide(chosenID: choice.id, currentID: current?.inputUID,
                                              available: AudioInputDevices.inputs(), noticeToken: token,
                                              currentToken: isRecording && current != nil ? recordingToken : nil)
        guard case .switchTo(let uid) = decision, let current else {
            if let n = MicManualSwitch.notice(for: decision) { notify(n.title, n.body) }
            return
        }
        let before = current.inputName ?? "the microphone"
        guard let now = moveRecorder(current, to: uid) else {
            if endIfCaptureLost(current, before: before) { return }   // restore failed too: the take is saved and ended
            let n = MicManualSwitch.failureNotice(chosen: choice.title, stillOn: current.inputName)
            notify(n.title, n.body)   // the previous input is back: nothing changed
            return
        }
        // The owner chose, so the automatic policy stays off for the rest of this recording (it must not move the
        // microphone away again). One fresh warning check is armed for the new input, so a hand-picked input that is
        // silent too, or that dies later, is still noticed once.
        micFallback = nil
        micLevelCheck = MicLevelCheck(window: isDayMode ? 0 : configProvider().micSilenceWarningSeconds)
        allInputsSilent = false
        liveInputName = now
        micSwitched = (micSwitched?.first ?? before, now, true)
        micNoticeShown = false
        clearMicNotification()
        let shown = RecordingInput.sanitisedName(now)
        log("Microphone \(RecordingInput.sanitisedName(before)) switched by hand to \(shown)")
        notify("Microphone switched", "Now recording from \(shown.isEmpty ? "the chosen input" : shown).")
    }

    /// Move the take to another input without ending it (`MeetingRecorder.switchInput`); nil when that failed.
    @available(macOS 14.4, *)
    private func moveRecorder(_ recorder: MeetingRecorder, to uid: String) -> String? {
        do { return try recorder.switchInput(toUID: uid) }
        catch { log("Microphone switch failed: \(error.localizedDescription)"); return nil }
    }

    /// A failed switch whose restore also failed leaves the take open with no device: stop it (saving what was
    /// recorded) and say so, instead of recording nothing in silence. Returns true when it did. Device names are
    /// sanitised wherever they reach a notification or the log.
    @available(macOS 14.4, *)
    private func endIfCaptureLost(_ recorder: MeetingRecorder, before: String) -> Bool {
        guard !recorder.isCapturing else { return false }
        let shown = RecordingInput.sanitisedName(before)
        log("Recording stopped: the microphone could not be switched and \(shown) could not be restored")
        notify("Recording stopped — microphone lost",
               "Distavo could not switch away from \(shown) or go back to it. "
               + "What was recorded so far has been saved; start a new recording to continue.")
        stop(reason: .manual)
        return true
    }

    /// #4039: feed the shared silence signal to the fallback policy and carry out what it says.
    /// Every switch is announced (notification, activity log, menu label); all-silent is announced
    /// even when the call side is silent too, the case #3930 skips.
    /// Returns true when the recording was stopped because a failed switch left nothing recording.
    @available(macOS 14.4, *)
    @discardableResult
    private func applyMicFallback(levels: (mic: Float, system: Float), recorder: MeetingRecorder) -> Bool {
        guard var fb = micFallback else { return false }
        let available = Set(AudioInputDevices.inputs().map(\.id))
        let action = fb.ingest(mic: levels.mic, available: available)
        micFallback = fb.finished ? nil : fb
        let before = recorder.inputName ?? "the microphone"
        switch action {
        case .none:
            break
        case .switchTo(let uid):
            if let now = moveRecorder(recorder, to: uid) {
                liveInputName = now
                micSwitched = (micSwitched?.first ?? before, now, micSwitched?.manual ?? false)
                let was = RecordingInput.sanitisedName(before), using = RecordingInput.sanitisedName(now)
                log("Microphone \(was) was silent, now using \(using)")
                notify("Microphone switched", "\(was) was silent, now using \(using).")
            } else {
                micFallback = nil   // could not move: stop trying rather than loop on a broken device
                if endIfCaptureLost(recorder, before: before) { return true }
            }
        case .allSilent(let back):
            if let back {
                if let now = moveRecorder(recorder, to: back) {
                    liveInputName = now
                    micSwitched = (micSwitched?.first ?? before, now, micSwitched?.manual ?? false)
                } else if endIfCaptureLost(recorder, before: before) { return true }
            }
            allInputsSilent = true
            log("No microphone is picking up sound; staying on \(RecordingInput.sanitisedName(recorder.inputName ?? "the first input"))")
            notify("No microphone is picking up sound",
                   "Check that it is not muted, plugged in, and that Distavo has microphone access.")
            silenceNotice = "mic silent"
        }
        if levels.mic >= StereoBalancer.noiseGate { allInputsSilent = false }
        return false
    }

    /// Vikunja #2060: a denied permission (or a call that isn't actually
    /// playing through this Mac) used to surface only when the recording
    /// stopped — after the whole meeting. Say so once, early, while the user
    /// can still fix it. Mic-only notes are legitimate, so it is a notification
    /// rather than a modal and the privacy pane is not opened mid-call.
    private func warnIfSystemAudioSilent(after seconds: Int) {
        guard #available(macOS 14.4, *), !warnedSilentSystemAudio, !isDayMode,
              seconds >= Self.silentSystemAudioWarningSeconds,
              let recorder = recorder as? MeetingRecorder else { return }
        warnedSilentSystemAudio = true
        guard !recorder.systemAudioHeardSoFar else { return }
        log("Warning: no system audio heard in the first \(seconds) s of recording")
        notify("No system audio heard yet",
               "Only the microphone has signal so far. If the other participants are on a call "
               + "on this Mac, check System Settings → Privacy & Security → Screen & System Audio "
               + "Recording. Recording a mic-only note? Ignore this.")
    }

    // MARK: Day mode (docs/day-mode.md; Direct edition only)

    #if EDITION_DIRECT
    /// Whether the owner allowed day mode on this Mac (Settings > Recording > Day mode).
    var dayModeAllowed: Bool {
        Self.isSupported && DayModeConsent.isAllowed(configProvider().dayMode, hardwareID: MachineIdentity.hardwareID)
    }
    var isRecordingDay: Bool { dayCutter != nil }

    /// Menu "Record the Day": record for `length`, cut into sessions by `DaySessionCutter`.
    func startDay(_ length: DayModeLength) {
        guard dayModeAllowed else {
            notify("Day mode is not allowed on this Mac", "Allow it in Settings, Recording, Day mode.")
            return
        }
        guard !isRecording, !isStarting, dayCutter == nil else {
            notify("A recording is running", "Stop it first, then start the day recording.")
            return
        }
        dayCutter = DaySessionCutter(policy: .init(config: configProvider().dayMode, length: length),
                                     now: ProcessInfo.processInfo.systemUptime)
        dayStartedAt = Date()
        dayTake = 0
        dayCallMarks = DayCallMarks()
        saveTakeAsOne = false
        log("Day recording started (\(length.menuTitle.lowercased()))")
        Task {
            await start()
            guard isRecording else {
                clearDay()   // start() said why
                return
            }
            notify("Recording the day",
                   "Distavo records until you stop it" + (length.hours.map { " or \($0) hours have passed" } ?? "")
                   + ", and writes a note for every stretch of talk. Sessions without your voice are "
                   + (configProvider().dayMode.deleteWithoutMyVoice ? "deleted." : "kept and marked."))
        }
    }

    /// A take of the day began: mark it as a day session from its first second (a take recovered after a
    /// crash is then still one) and tell the cutter.
    @available(macOS 14.4, *)
    private func beginDayTake(recorder: MeetingRecorder) {
        guard dayCutter != nil, let dayStartedAt else { return }
        dayTake += 1
        dayCutter?.takeStarted(at: ProcessInfo.processInfo.systemUptime)
        if let url = recorder.fileURL {
            let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
            do {
                try DaySession(take: dayTake, dayStarted: dayStartedAt)
                    .save(workDir: Config.resolvePath(configProvider().workDir), base: base)
            } catch {
                // Without the mark the take is an ordinary recording: kept, never deleted.
                log("Day recording: could not mark \(url.lastPathComponent) as a day session (\(error.localizedDescription))")
            }
        }
        updateDayLabel()
    }

    private func updateDayLabel() {
        guard let cutter = dayCutter else { dayModeLabel = nil; return }
        let n = cutter.sessionsKept
        dayModeLabel = "day · \(n) session\(n == 1 ? "" : "s")"
    }

    /// Once a second, after the other checks. Returns true when the running take ended.
    private func dayTick(levels: (mic: Float, system: Float)) -> Bool {
        guard var cutter = dayCutter, let dayStartedAt else { return false }
        tickDayLiveAssist()
        let event = cutter.ingest(mic: levels.mic, system: levels.system, at: ProcessInfo.processInfo.systemUptime,
                                  wallElapsed: Date().timeIntervalSince(dayStartedAt))
        dayCutter = cutter
        // The levels behind the decision, for the log (numbers only): the thresholds are still guesses.
        if event != .none { log("Day recording levels: \(cutter.levelSummary)") }
        switch event {
        case .none:
            return false
        case .endSession(let silentFor):
            log("Day recording: session ended after \(Int(silentFor / 60)) min without sound")
            liveAssist.meetingChanged(.takeChange)
            stop(reason: .daySession)
            startNextDayTake()
        case .discardTake:
            endSilentDayTake()
            startNextDayTake()
        case .dayOver(let keepTake):
            if keepTake { stop(reason: .daySession) } else { endSilentDayTake() }
            finishDay(note: nil)
        }
        updateDayLabel()
        return true
    }

    /// Once a second while the day records: what live assist does with `live_assist.day_mode`. With the key off
    /// nothing is read (no look at which apps hold the microphone).
    private func tickDayLiveAssist() {
        let config = configProvider()
        guard config.liveAssist.dayModeOn else {
            liveAssist.endDay()
            dayCallMarks = DayCallMarks()
            return
        }
        let call = dayCallActive(config)
        syncLiveAssistButtons()
        liveAssist.dayTick(callActive: call)
        let now = ProcessInfo.processInfo.systemUptime
        if let mark = dayCallMarks.observe(now: now, callActive: call) { setCallMark(mark, now: now) }
    }

    /// A call started or ended: a new-meeting mark in the running take, the same as the owner's own.
    private func setCallMark(_ mark: DayCallMarks.Mark, now: TimeInterval) {
        // A release noticed after the take changed belongs to the take before: that change already divides.
        guard let inTake = mark.elapsed(takeStartedAt: capStartUptime),
              newMeetingMarks.mark(atUptime: mark.at) != nil else { return }
        syncNewMeetingMarkCount()
        log("Day recording: new-meeting mark from the call app (\(mark.kind.rawValue)) at \(TwoMeetingsSplit.clock(inTake))")
        liveAssist.meetingChanged(.mark, secondsAgo: now - mark.at)
    }

    /// Whether a listed call app holds the microphone now; nil = unreadable.
    private func dayCallActive(_ config: Config) -> Bool? {
        if let tape = TestTape.shared { return tape.callActive }   // never the real call apps during a test
        return CallEndStop.callActive(capturing: MeetingDetectionController.capturingBundleIDs(), config: config.meetingDetection)
    }

    /// Nothing was heard in the running take: throw it away. Not when the owner typed Quick Notes or marked a
    /// key moment in it: then it is saved like a session.
    private func endSilentDayTake() {
        guard #available(macOS 14.4, *), let recorder = recorder as? MeetingRecorder else { return }
        guard quickNotes.items.isEmpty, keyMoments.count == 0 else {
            dayCutter?.countManualSession()
            stop(reason: .daySession)
            return
        }
        timer?.invalidate()
        timer = nil
        endSilenceTracking()
        let name = recorder.discard()
        liveAssist.detachTake()
        self.recorder = nil
        isRecording = false
        endNewMeetingMarks()   // or its shortcut would outlive the take
        quickNotes.endAndDelete()
        keyMoments.endAndDelete()
        if let name { removeDaySidecar(fileName: name) }
    }

    private func removeDaySidecar(fileName: String) {
        let url = folderProvider().appendingPathComponent(fileName)
        DaySession.remove(workDir: Config.resolvePath(configProvider().workDir),
                          base: DistavoState.baseFor(recordingsDir: folderProvider(), path: url))
    }

    /// The next take of the day. A recorder that will not start is tried three times, ten seconds apart
    /// (an input device that is just changing); then the day ends and says so.
    private func startNextDayTake() {
        Task {
            for attempt in 1...3 {
                guard dayCutter != nil, !isRecording else { return }
                await start(automatic: true)
                if isRecording || dayCutter == nil { return }
                log("Day recording: the recorder did not start (attempt \(attempt) of 3)")
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
            guard dayCutter != nil, !isRecording else { return }
            finishDay(note: "The recorder could not start again, so the day recording stopped.")
        }
    }

    /// Stop chosen by the owner: the running take is saved when it holds a session, thrown away when nothing
    /// was heard in it, and the day ends.
    private func endDay() {
        guard var cutter = dayCutter else { return }
        if cutter.takeIsSession {
            cutter.countManualSession()
            dayCutter = cutter
            stop(reason: .daySession)
        } else {
            endSilentDayTake()
        }
        finishDay(note: nil)
    }

    private func clearDay() {
        liveAssist.endDay()   // whatever ended the day
        dayCutter = nil
        dayStartedAt = nil
        dayModeLabel = nil
    }

    private func finishDay(note: String?) {
        let sessions = dayCutter?.sessionsKept ?? 0
        clearDay()
        let text = DaySessionCutter.finishedText(sessions: sessions)
        log("Day recording finished: \(sessions) session\(sessions == 1 ? "" : "s")" + (note.map { " (\($0))" } ?? ""))
        notify(text.title, [note, text.body].compactMap { $0 }.joined(separator: " "))
    }
    #endif

    // MARK: Speakers question (Vikunja #2182)

    /// The people typed in Quick Notes become the participants of the recording when nothing else answered
    /// the question (never over an answer that is already there).
    // Not private: also called by `MeetingCaptureController+DayMap.swift`.
    func keepTypedPeople(_ people: String, for url: URL, config: Config) {
        guard !people.isEmpty else { return }
        let workDir = Config.resolvePath(config.workDir)
        let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
        guard SpeakerHints.load(workDir: workDir, base: base) == nil else { return }
        try? SpeakerHints(participants: "Other participants: \(people)").save(workDir: workDir, base: base)
        log("People typed in Quick Notes saved for \(url.lastPathComponent)")   // no names in the log
    }

    /// Ask who was in the meeting and save the answer as `SpeakerHints` in the
    /// work dir under the recording's base name. Skip/empty saves nothing, so
    /// the prompt stays exactly as it was for this recording.
    @discardableResult
    private func askSpeakers(for url: URL, config: Config, detection: Task<[LanguageDetection], Never>?,
                             typedOthers: String = "", prefillOthers: String = "", systemAudioHeard: Bool = false,
                             heading: String? = nil, suggestFromHistory: Bool = true) -> Bool {
        askSpeakersAnswer(for: url, config: config, detection: detection, typedOthers: typedOthers,
                          prefillOthers: prefillOthers, systemAudioHeard: systemAudioHeard, heading: heading,
                          suggestFromHistory: suggestFromHistory).inPerson
    }

    /// The question itself. `allowLater` (`recording.ask_later`, the end-of-recording question only) adds the
    /// "Ask Me Later" button and its delay pop-up; with it false the alert is exactly what it was.
    /// `prefilled` is the dropped-file form (`DroppedFileSheet.prefill`): its values and source line replace the
    /// history suggestions.
    private func askSpeakersAnswer(for url: URL, config: Config, detection: Task<[LanguageDetection], Never>?,
                                   typedOthers: String = "", prefillOthers: String = "", systemAudioHeard: Bool = false,
                                   heading: String? = nil, suggestFromHistory: Bool = true,
                                   allowLater: Bool = false, prefilled: DroppedFileSheet.Prefill? = nil,
                                   informative: String? = nil,
                                   savedHints: SpeakerHints? = nil, savedLanguage: LanguageOverride? = nil,
                                   late: Bool = false,
                                   recallFor: ((_ formHeight: CGFloat) -> RecallAidsPanel?)? = nil) -> SpeakersAnswer {
        let owner = config.noteOwner.trimmingCharacters(in: .whitespaces)
        let ownerLabel = owner.isEmpty || owner == "Me" ? "me" : "\(owner), me"
        // A LATE form (Ask Me Later reminder, dropped file) starts from what is already saved for the recording and
        // MERGES its answer back (`LateAnswer.merged`): it never drops what the form does not show.
        let saved = late && !(savedHints?.isEmpty ?? true) ? savedHints : nil

        // Empty = automatic (#3580). A count set in Settings pre-fills; otherwise the field follows the
        // number of people named below until the owner types in it.
        let count = NSTextField(string: saved?.count.map(String.init)
                                ?? (config.transcribe.numSpeakers > 0 ? String(config.transcribe.numSpeakers) : ""))
        count.placeholderString = "auto"
        count.alignment = .right
        // Recommended values from earlier sheets (#3943): editable, never sent unless left in.
        var suggested = SpeakerSuggestions.make(
            history: suggestFromHistory ? SpeakerSuggestions.recentHistory(workDir: Config.resolvePath(config.workDir)) : [],
            calendarOthers: prefillOthers)
        if let prefilled {
            // A dropped file: what `DroppedFileSheet.prefill` found (a twin's sheet, or recent meetings), shown with its own source line.
            suggested = SpeakerSuggestions.empty
            suggested.role = SpeakerSuggestions.role(in: prefilled.hints.participants)
            suggested.roleOrigin = .lastUsed
            suggested.others = SpeakerSuggestions.others(in: prefilled.hints.participants)
            suggested.othersOrigin = .lastUsed
            suggested.terms = prefilled.hints.terms ?? []
            suggested.termsOrigin = .lastUsed
        }
        if let saved {
            suggested = SpeakerSuggestions.empty
            suggested.role = SpeakerSuggestions.role(in: saved.participants)
            suggested.others = SpeakerSuggestions.others(in: saved.participants)
            suggested.terms = saved.terms ?? []
        }
        let myRole = NSTextField(string: suggested.role ?? "")
        myRole.placeholderString = "e.g. candidate, host, the one taking notes"
        let others = NSTextField(string: suggested.others)   // calendar attendees (#2946) or last used, editable
        if let o = suggested.othersOrigin { others.toolTip = "Suggested (\(o.rawValue)) - edit or clear" }
        // What the owner typed in Quick Notes during this recording wins over any suggestion.
        if !typedOthers.isEmpty {
            others.stringValue = typedOthers
            others.toolTip = "Typed in Quick Notes during the recording - edit or clear"
        }
        if let o = suggested.roleOrigin { myRole.toolTip = "Suggested (\(o.rawValue)) - edit or clear" }
        others.placeholderString = "e.g. Edward, Cambridge University — interviewer"
        others.usesSingleLineMode = false
        others.lineBreakMode = .byWordWrapping
        others.maximumNumberOfLines = 3
        // In-person meeting, microphone only (#3586): no system-audio warnings, and a hint that speaker
        // separation needs the number of people.
        let boxPolicy = InPersonBoxPolicy.make(systemAudioHeard: systemAudioHeard)   // #4023
        let inPersonBox = NSButton(checkboxWithTitle: boxPolicy.title, target: nil, action: nil)
        inPersonBox.toolTip = boxPolicy.tooltip
        if saved?.capture == SpeakerHints.inPersonCapture { inPersonBox.state = .on }
        let inPersonHelp = NSTextField(wrappingLabelWithString: boxPolicy.help)
        inPersonHelp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        inPersonHelp.textColor = .secondaryLabelColor
        inPersonHelp.isSelectable = false   // plain help text: nothing to select or drag
        // Names and jargon for this meeting only (#3584): merged ahead of the global vocabulary.
        let meetingTerms = NSTextField(string: suggested.terms.joined(separator: ", "))
        if let o = suggested.termsOrigin { meetingTerms.toolTip = "Suggested (\(o.rawValue)) - edit or clear" }
        meetingTerms.placeholderString = "e.g. WatchGuard, Entra ID, ERP"

        // Language confirm/override (Vikunja #2202). Starts on "Automatic"
        // (empty code, `WhisperLanguageCatalog.autoDetect`) and STAYS there
        // even once detection finishes — the "Detected: X" label shows the
        // result, but the picker itself only moves when the owner touches
        // it. `userChangedLanguage` (set only by the popup's own
        // target/action, i.e. a real click — `selectItem(at:)` called from
        // code below never fires it) is what makes a selection "explicit";
        // Save checks it before writing the `LanguageOverride` sidecar, so
        // clicking Save on an untouched "Automatic" row (even one showing a
        // confident detection) leaves routing to the pipeline's own
        // detection, exactly as if this feature didn't exist (review
        // finding on #2202 — a silent auto-pin previously fixed the
        // recording's language to whatever the detector's single top guess
        // was, at any confidence, the moment detection happened to finish
        // before Save was clicked).
        let languageCodes = WhisperLanguageCatalog.all.map(\.code)
        let language = NSPopUpButton(frame: .zero, pullsDown: false)
        for lang in WhisperLanguageCatalog.all { language.addItem(withTitle: lang.englishName) }
        language.selectItem(at: 0)
        var userChangedLanguage = false
        let languagePickerTarget = LanguagePickerActionTarget { userChangedLanguage = true }
        language.target = languagePickerTarget
        language.action = #selector(LanguagePickerActionTarget.picked)
        // Per-recording note language (Vikunja #2956). Index 0 = no override (the
        // Settings value applies); then English, the meeting's own language, and
        // every fixed language. Only a click saves anything (same rule as above).
        let noteChoices: [(title: String, value: String?)] =
            // The first entry names what Settings holds, so it is clear what is being accepted (1.18).
            [(SettingsDefaults.noteLanguageLabel(config), nil), ("English", "en"), ("Same as the meeting", "auto")]
            + WhisperLanguageCatalog.all.filter { !$0.code.isEmpty && $0.code != "en" }
                .map { ("Always \($0.englishName)", $0.code) }
        let noteLanguagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for choice in noteChoices { noteLanguagePopup.addItem(withTitle: choice.title) }
        noteLanguagePopup.selectItem(at: 0)
        var userChangedNoteLanguage = false
        let noteLanguageTarget = LanguagePickerActionTarget { userChangedNoteLanguage = true }
        noteLanguagePopup.target = noteLanguageTarget
        noteLanguagePopup.action = #selector(LanguagePickerActionTarget.picked)
        // Per-recording summary template (Vikunja #2940, #6667). Auto is the first row and is preselected
        // unless the owner picked something for this folder before or a folder rule names a template; a stale
        // global Settings template is never preselected (`StopSheetTemplate`). The "Default from Settings" row
        // is still there, second.
        let templateFolder = SummaryTemplateCatalog.folder(of: url, in: folderProvider())
        let templateChoices = StopSheetTemplate.choices(config: config, folder: templateFolder)
        let templatePicks = UserDefaults.standard.dictionary(forKey: Self.templatePicksKey) as? [String: String] ?? [:]
        let templatePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for choice in templateChoices { templatePopup.addItem(withTitle: choice.title) }
        templatePopup.selectItem(at: StopSheetTemplate.preselectedIndex(
            config: config, folder: templateFolder, lastPicks: templatePicks))
        // A late form shows the template already chosen for this recording.
        if late, let t = savedLanguage?.template, let i = templateChoices.firstIndex(where: { $0.value == t }) {
            templatePopup.selectItem(at: i)
        }
        var userChangedTemplate = false
        let templateTarget = LanguagePickerActionTarget { userChangedTemplate = true }
        templatePopup.target = templateTarget
        templatePopup.action = #selector(LanguagePickerActionTarget.picked)
        // Count follows the participants text (#3580) and warns when the two disagree.
        let countWarning = NSTextField(labelWithString: "")
        countWarning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        countWarning.textColor = .systemOrange
        var userEditedCount = false
        // A suggested participants line the owner has not touched never sets the count (`prefilledCount`).
        var ownerGaveTheList = !typedOthers.isEmpty
        let initialCount = count.stringValue
        let countObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: count, queue: .main) { _ in userEditedCount = true }
        let refreshCount: () -> Void = {
            let listed = "Other participants: " + others.stringValue
            if !userEditedCount {
                count.stringValue = SpeakerHints.prefilledCount(participants: listed, ownerGaveTheList: ownerGaveTheList)
                    .map(String.init) ?? initialCount
            }
            // The warning compares a count with a list: nothing to compare while the list is only a suggestion.
            countWarning.stringValue = ownerGaveTheList || userEditedCount ? (SpeakerHints.mismatchWarning(
                count: Int(count.stringValue.trimmingCharacters(in: .whitespaces)), participants: listed) ?? "") : ""
        }
        let othersObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: others, queue: .main) { _ in
                ownerGaveTheList = true
                refreshCount()
            }
        let countCheckObserver = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: count, queue: .main) { _ in refreshCount() }
        defer { [countObserver, othersObserver, countCheckObserver].forEach(NotificationCenter.default.removeObserver) }
        refreshCount()
        let languageStatus = NSTextField(labelWithString: detection == nil ? "" : "Detecting…")
        languageStatus.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        languageStatus.textColor = .secondaryLabelColor

        func row(_ label: String, _ field: NSView, width: CGFloat) -> NSView {
            let text = NSTextField(labelWithString: label)
            text.alignment = .right
            text.widthAnchor.constraint(equalToConstant: 140).isActive = true
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            let stack = NSStackView(views: [text, field])
            stack.orientation = .horizontal
            stack.alignment = .firstBaseline
            return stack
        }
        // Recent sets of people (#3943): one pick fills "Other participants" (still editable).
        let recentSets = SpeakerSuggestions.recentParticipantSets(
            history: SpeakerSuggestions.recentHistory(workDir: Config.resolvePath(config.workDir)))
        let recentPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        recentPopup.addItem(withTitle: "Recent people…")
        for set in recentSets { recentPopup.addItem(withTitle: set.count > 60 ? String(set.prefix(57)) + "…" : set) }
        let recentTarget = LanguagePickerActionTarget {
            let i = recentPopup.indexOfSelectedItem - 1
            guard recentSets.indices.contains(i) else { return }
            others.stringValue = recentSets[i]
            ownerGaveTheList = true
            refreshCount()
            recentPopup.selectItem(at: 0)
        }
        recentPopup.target = recentTarget
        recentPopup.action = #selector(LanguagePickerActionTarget.picked)
        // People pages (`PeoplePages`, menu "Update People Pages"): one pick ADDS that person, with the role and
        // organisation written on their page, to "Other participants" (still editable). Nothing without pages.
        let people = PeoplePages.suggestions(notesDir: Config.resolvePath(config.notesDir))
        let peoplePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        peoplePopup.addItem(withTitle: "Add a person…")
        for p in people {
            let entry = p.participantsEntry
            peoplePopup.addItem(withTitle: entry.count > 60 ? String(entry.prefix(57)) + "…" : entry)
        }
        let peopleTarget = LanguagePickerActionTarget {
            let i = peoplePopup.indexOfSelectedItem - 1
            guard people.indices.contains(i) else { return }
            others.stringValue = PeoplePages.adding(people[i], to: others.stringValue)
            ownerGaveTheList = true
            refreshCount()
            peoplePopup.selectItem(at: 0)
        }
        peoplePopup.target = peopleTarget
        peoplePopup.action = #selector(LanguagePickerActionTarget.picked)
        let sourceLineText = saved != nil ? "These are the names already saved for this recording. Edit or add to them; blank fields are left as they are."
            : (prefilled != nil ? prefilled?.sourceLine : suggested.sourceLine)
        let sourceNote = NSTextField(wrappingLabelWithString: sourceLineText ?? "")
        sourceNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sourceNote.textColor = .secondaryLabelColor
        sourceNote.isSelectable = false
        var rows = [
            row("People who spoke:", count, width: 60),
            row("", countWarning, width: 300),
            row("Your role (\(ownerLabel)):", myRole, width: 300),
            row("Other participants:", others, width: 300),
        ]
        if !recentSets.isEmpty { rows.append(row("", recentPopup, width: 300)) }
        if !people.isEmpty { rows.append(row("", peoplePopup, width: 300)) }
        rows.append(row("Terms for this meeting:", meetingTerms, width: 300))
        if sourceLineText != nil { rows.append(row("", sourceNote, width: 300)) }
        if boxPolicy.visible {
            rows.append(row("", inPersonBox, width: 300))
            rows.append(row("", inPersonHelp, width: 300))
        }
        if detection != nil {
            rows.append(row("Meeting language:", language, width: 200))
            let statusRow = NSStackView(views: [NSTextField(labelWithString: ""), languageStatus])
            statusRow.orientation = .horizontal
            rows.append(statusRow)
        }
        rows.append(row("Write notes in:", noteLanguagePopup, width: 200))
        rows.append(row("Note template:", templatePopup, width: 200))
        // "Ask Me Later" (`recording.ask_later`): how long to wait. Only with the option on; nothing changes otherwise.
        let laterPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        if allowLater {
            for choice in AskLaterChoice.menu { laterPopup.addItem(withTitle: choice.title) }
            laterPopup.selectItem(at: 0)
            rows.append(row("If you ask me later:", laterPopup, width: 200))
        }
        let form = NSStackView(views: rows)
        form.orientation = .vertical
        form.alignment = .trailing
        form.spacing = 8
        // Late form only (#4021): what jogs the memory, above the rows, if the screen has room for it.
        form.layoutSubtreeIfNeeded()
        let recall = recallFor?(form.fittingSize.height)
        if let recall { form.insertArrangedSubview(recall.view, at: 0) }
        // #6982/#6983: the sheet used to be a fixed 300/350 pt tall, but with every row showing (recent people, source
        // line, in-person box and help, language status) the rows need ~430 pt, so they overlapped: text drawn over
        // text over NSAlert's own message (the mangled text of #6982), and the stack's top rows (the people count)
        // stuck out of the alert's 350 pt container, so a click there hit the alert's selectable message text, not the
        // field (#6983). Size to the content; `apple/scripts/stop-sheet-layout-check.swift` hit-tests it headless.
        form.layoutSubtreeIfNeeded()
        let sheetFrame = AccessoryFormSizing.frame(fittingWidth: form.fittingSize.width, fittingHeight: form.fittingSize.height)
        form.frame = NSRect(x: 0, y: 0, width: sheetFrame.width, height: sheetFrame.height)

        // Update the status label and pre-select the popup as soon as
        // detection finishes — even while the alert's modal loop is running,
        // since `DispatchQueue.main`/`MainActor` work is still delivered
        // during `runModal()`. If the owner has already clicked Save by
        // then, this simply never runs (the Task is cancelled-in-spirit by
        // there being no view left to update — updating a detached alert's
        // views is harmless but the result is unused).
        if let detection {
            Task { [weak self] in
                let detections = await detection.value
                guard let top = detections.max(by: { $0.probability < $1.probability }) else {
                    languageStatus.stringValue = "No language detected — leave on Automatic, or choose one."
                    return
                }
                let name = WhisperLanguageCatalog.language(forCode: top.code)?.englishName ?? top.code
                // Label only — the picker itself stays on Automatic until the
                // owner clicks it; see the comment above `languageCodes`.
                languageStatus.stringValue = "Detected: \(name) (\(Int((top.probability * 100).rounded()))%)"
                self?.log("Detected meeting language: \(name) (\(Int((top.probability * 100).rounded()))%)")
            }
        }

        let alert = NSAlert()
        alert.messageText = heading ?? "Who was in this meeting?"
        alert.informativeText = informative ?? "Distavo uses this to name the speakers and write the notes and follow-up email from your side. Leave it blank to skip. (Turn this question off in Settings.)"
        alert.accessoryView = form
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Skip")
        if allowLater { alert.addButton(withTitle: "Ask Me Later") }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = myRole
        // NSControl.target is weak: keep both popup targets alive for the modal run.
        recall?.start()
        let response = withExtendedLifetime((languagePickerTarget, noteLanguageTarget, templateTarget, recentTarget, peopleTarget)) { alert.runModal() }
        recall?.stop()
        let inPerson = inPersonBox.state == .on
        if allowLater, response == .alertThirdButtonReturn {
            // Same as Skip for what was typed in Quick Notes; nothing else on the form is kept.
            keepTypedPeople(typedOthers, for: url, config: config)
            return SpeakersAnswer(inPerson: false, later: AskLaterChoice.menu[max(0, laterPopup.indexOfSelectedItem)])
        }
        guard response == .alertFirstButtonReturn else {
            // Skipped: what the owner typed in Quick Notes during the recording is still their answer.
            keepTypedPeople(typedOthers, for: url, config: config)
            return SpeakersAnswer()
        }

        let recordingsDir = folderProvider()
        let base = DistavoState.baseFor(recordingsDir: recordingsDir, path: url)
        let workDir = Config.resolvePath(config.workDir)

        // Only a selection the owner actually clicked (`userChangedLanguage`)
        // is the "explicit override" that gets saved; an untouched Automatic
        // row — including one showing a "Detected: X" label — saves nothing,
        // leaving routing to the pipeline's own detection.
        let selectedCode = languageCodes[max(0, language.indexOfSelectedItem)]
        let spokenCode = userChangedLanguage ? selectedCode : ""
        let noteChoice = userChangedNoteLanguage
            ? noteChoices[max(0, noteLanguagePopup.indexOfSelectedItem)].value : nil
        // The preselected row counts as a choice (#6667): an untouched sheet saves Auto, not the Settings value.
        // (A late form saves a template only when it was clicked: an untouched sheet must not overwrite the
        // template chosen at the recording with Auto.)
        // With `summarise.untouched_sheet_auto` on, the "Default from Settings" row writes the Settings template
        // itself (a recording with nothing saved follows Auto then); off, the row saves nothing, as before.
        let templateChoice = late && !userChangedTemplate ? nil : StopSheetTemplate.valueToSave(
            choices: templateChoices, selectedIndex: templatePopup.indexOfSelectedItem,
            config: config, folder: templateFolder)
        // Only a pick the owner clicked is remembered (never the untouched preselection); the Settings row
        // forgets the folder's pick, whatever it saves.
        if userChangedTemplate {
            UserDefaults.standard.set(
                StopSheetTemplate.remembering(
                    StopSheetTemplate.valueToSave(choices: templateChoices, selectedIndex: templatePopup.indexOfSelectedItem),
                    folder: templateFolder, in: templatePicks),
                forKey: Self.templatePicksKey)
        }
        // One sidecar carries the spoken language, the note language and the summary
        // template (#2940); any may be absent. Nothing clicked = no file, as before.
        // A click on "Default from Settings" is recorded as such (additive `summary_template_settings_row`), so the
        // Settings hint does not count that recording as one nobody picked a template for (#6667).
        let settingsRowPick = userChangedTemplate
            && StopSheetTemplate.isSettingsRow(choices: templateChoices, selectedIndex: templatePopup.indexOfSelectedItem)
        if !spokenCode.isEmpty || noteChoice != nil || templateChoice != nil || settingsRowPick {
            do {
                let answer = LanguageOverride(code: spokenCode, noteLanguage: noteChoice, template: templateChoice,
                                              settingsRow: settingsRowPick ? true : nil)
                try (late ? LateAnswer.merged(existing: savedLanguage, answer: answer) : answer)
                    .save(workDir: workDir, base: base)
                log("Language confirmed for \(url.lastPathComponent): spoken \(spokenCode.isEmpty ? "unchanged" : spokenCode), notes \(noteChoice ?? "per Settings"), template \(templateChoice ?? "per Settings")")
            } catch {
                log("Could not save the language override for \(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        var parts: [String] = []
        let role = myRole.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // "Me (me)" read oddly (#3586): the default owner name "Me" is written as "The note owner (me)".
        let ownerName = owner.isEmpty || owner == "Me" ? "The note owner" : owner
        if !role.isEmpty { parts.append("\(ownerName) (\(ownerLabel)): \(role)") }
        if inPerson { parts.append("In-person meeting recorded with one microphone") }
        let rest = others.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !rest.isEmpty { parts.append("Other participants: \(rest)") }
        let hints = SpeakerHints(
            count: Int(count.stringValue.trimmingCharacters(in: .whitespaces)),
            // A late form that left the role, the others and the in-person box as it opened leaves the saved line
            // alone (it may hold wording the fields cannot show); only an edit rebuilds it.
            participants: (parts.isEmpty || (saved != nil && !LateAnswer.participantsEdited(
                openedRole: suggested.role ?? "", openedOthers: suggested.others,
                openedInPerson: saved?.capture == SpeakerHints.inPersonCapture,
                role: role, others: rest, inPerson: inPerson))) ? nil : parts.joined(separator: ". "),
            terms: Vocabulary.normalisedTerms([meetingTerms.stringValue]),
            capture: inPerson ? SpeakerHints.inPersonCapture : nil)
        guard !hints.isEmpty else { return SpeakersAnswer(inPerson: inPerson) }

        do {
            try (late ? LateAnswer.merged(existing: savedHints, answer: hints) : hints).save(workDir: workDir, base: base)
            // Counts only: the participants line holds names, employers and roles.
            log("Speakers noted for \(url.lastPathComponent): "
                + [hints.count.map { "\($0) people" }, hints.participants.map { _ in "participants given" }].compactMap { $0 }.joined(separator: "; "))
        } catch {
            log("Could not save the speakers for \(url.lastPathComponent): \(error.localizedDescription)")
        }
        return SpeakersAnswer(inPerson: inPerson)
    }

    // MARK: Ask Me Later and the dropped-file question (`AskLaterPolicy`, `DroppedFileSheet`)

    /// Every take the recorder saves (one, or both halves of a split) is marked as already offered, whatever a
    /// calendar match or the split named it: the dropped-file question is for files that did not come from here.
    // Not private: also called by `MeetingCaptureController+DayMap.swift`.
    func markRecorderTakes(_ urls: [URL], config: Config) {
        let workDir = Config.resolvePath(config.workDir)
        for url in urls {
            let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
            DroppedFileSheet.markRecorderTake(
                workDir: workDir, base: base, enabled: config.notes.askParticipantsForDroppedFiles)
        }
    }

    /// #4039: the input a SINGLE saved take ended on, only when it differs from the one it started on (a take that
    /// came back to its first input after every one was silent has nothing to say). Never written for the halves of
    /// a split: which half the switch fell in is not known. Called before `finalizeDeferred` hands the file on.
    private func writeInputSidecar(for url: URL, config: Config) {
        guard let m = micSwitched, m.first != m.current else { return }
        let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
        do {
            try RecordingInput(inputName: m.current, startedOn: m.first, switched: true, manual: m.manual)
                .save(workDir: Config.resolvePath(config.workDir), base: base)
        } catch { log("Could not record the microphone used for \(url.lastPathComponent): \(error.localizedDescription)") }
    }

    /// Write the "ask again" entry for a recording that was just handed to the pipeline without names. The file
    /// is keyed by base like the other sidecars, so a calendar rename (`CalendarMatch.moveSidecars`) carries it.
    private func scheduleAskLater(url: URL, choice: AskLaterChoice, meetingStart: Date?, config: Config) {
        let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
        let entry = AskLaterPolicy.start(base: base, choice: choice, now: Date(), meetingStart: meetingStart)
        do {
            try AskLaterPolicy.save(entry, workDir: Config.resolvePath(config.workDir))
            log("Names to be asked again for \(url.lastPathComponent): \(choice.title.lowercased())")
            onAskLaterSaved?()
        } catch {
            log("Could not save the ask-later note for \(url.lastPathComponent): \(error.localizedDescription)")
        }
    }

    /// The same form for a recording that already went through the pipeline (an "Ask Me Later" reminder) or a
    /// file that is about to (the dropped-file question). Modal like the stop question, so it never opens over a
    /// recording or another question (`ownerBusy`); the caller applies what changed (`LateAnswer`).
    /// Returns false when it could not open.
    @discardableResult
    func askNames(for url: URL, heading: String, prefilled: DroppedFileSheet.Prefill? = nil, informative: String? = nil) -> Bool {
        guard !namesFormsHeld else { return false }   // a recording, a question, or the day map's window (`+DayMap`)
        stopQuestionOpen = true
        defer { stopQuestionOpen = false }
        let config = configProvider()
        let workDir = Config.resolvePath(config.workDir)
        let base = DistavoState.baseFor(recordingsDir: folderProvider(), path: url)
        let savedHints = SpeakerHints.load(workDir: workDir, base: base)
        // Whether the other side was heard is not known any more: never claim it was not. The in-person box is
        // shown only for a recording already saved as in person.
        _ = askSpeakersAnswer(for: url, config: config, detection: nil,
                              systemAudioHeard: savedHints?.capture != SpeakerHints.inPersonCapture, heading: heading,
                              prefilled: prefilled, informative: informative, savedHints: savedHints,
                              savedLanguage: LanguageOverride.load(workDir: workDir, base: base), late: true,
                              recallFor: { RecallAidsPanel.make(recording: url, workDir: workDir, base: base, formHeight: $0) })
        return true
    }

    /// One-time, plain-language explanation before any system prompt appears.
    /// Returns false if the user cancels.
    private func runPreflightIfNeeded() -> Bool {
        if TestTape.shared != nil { return true }
        guard !UserDefaults.standard.bool(forKey: Self.preflightKey) else { return true }
        let alert = NSAlert()
        alert.messageText = "Record meetings with Distavo"
        alert.informativeText = """
        Distavo records the meeting audio playing on this Mac (Zoom, Meet, Teams, \
        any app) together with your microphone, and drops the file into your \
        recordings folder for transcription.

        macOS will ask for two permissions: Microphone (your voice) and System \
        Audio Recording (the other participants). A purple indicator shows in the \
        menu bar while recording. Nothing is installed — no drivers, no virtual \
        audio devices — and the audio never leaves this Mac except to the \
        transcription/summary engines you configured.

        Tip: wear headphones. On loudspeakers your mic also picks up the other \
        participants, so their words can appear twice in the transcript.

        You can revoke both permissions anytime in System Settings → Privacy & \
        Security.
        """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        UserDefaults.standard.set(true, forKey: Self.preflightKey)
        return true
    }

    private func ensureMicrophoneAccess() async -> Bool {
        if TestTape.shared != nil { return true }   // DEBUG + test home: the recorder reads a file
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .audio)
        default:
            let alert = NSAlert()
            alert.messageText = "Microphone access is off"
            alert.informativeText = "Enable Distavo under System Settings → Privacy & Security → Microphone to record your side of the meeting."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
            return false
        }
    }
}

/// `NSControl.target`/`.action` needs an `NSObject`; this is the smallest one
/// that turns "the owner clicked the language popup" into a plain callback
/// (Vikunja #2202 review finding — see the comment above `languageCodes` in
/// `askSpeakers`). `NSPopUpButton.selectItem(at:)` called from Swift code
/// never invokes target/action, only a real click does, which is exactly the
/// "explicit override" distinction this exists to capture.
private final class LanguagePickerActionTarget: NSObject {
    private let onPick: () -> Void
    init(onPick: @escaping () -> Void) { self.onPick = onPick }
    @objc func picked() { onPick() }
}
