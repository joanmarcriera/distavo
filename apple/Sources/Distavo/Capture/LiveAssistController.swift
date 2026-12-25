import Foundation
import AppKit
import Accelerate
import DistavoCore
import DistavoEmbedded

/// Live assist during a recording (docs/live-assist.md): live text, cue cards, Catch me up and Ask.
///
/// One session per recording, started by `MeetingCaptureController` right after the recorder runs (`begin`), or
/// while it already runs (`beginDuringRecording`: the menu's "Live Assist…", a Settings save; `LiveAssistSwitch`),
/// and ended by EVERY stop path (`end`): stop, stop-and-delete, quit, the silence / length / call-end stops and the
/// capture-lost stop all go through `stop(reason:)` or `discard()` there.
///
/// Day mode with `live_assist.day_mode` (spec 2026-12-22): ONE session for the whole day. The panel, the text, the
/// dividers, Catch me up and Ask, the cue-card cooldowns and the coach belong to the session; the audio side (ring,
/// resampler, transcriber) is an `Attachment` that comes and goes: with the call and the panel (`DayLiveActivity`,
/// `dayTick`) and with every take (`detachTake`, then `begin` with the next recorder). A take end never ends the
/// session; `endDay` and every `end` do. While only the open panel keeps it running and nothing is said, the model
/// sleeps (`DayLiveSleep`, on the session so it outlasts a take): the attachment is released through the same
/// `detach`, the text stays, the panel says so, and sound, a call or the owner attach it again. Day sessions only:
/// an ordinary recording never consults it.
///
/// Audio path (docs/live-transcript-spike.md, "Where the tap goes"): `MeetingRecorder.writeMixed` copies each
/// mixed buffer into a `LiveAudioRing` (the producer never waits and never allocates; a full or busy ring drops
/// for the live side only, the recording file is untouched). `LiveAudioPipe` drains the ring every 100 ms on a
/// utility queue, resamples each side to 16 kHz and pushes it into `LiveTranscriber` (left = microphone = me,
/// right = system = them). Dropped audio and "Pause live text" become silence, so live times keep the
/// recording's clock.
///
/// Rules kept here:
///  - The decision is `LiveAssistPolicy.decide` (pure, in DistavoCore). Day-mode takes start live assist only with
///    `live_assist.day_mode`, and then never open the panel by themselves. A missing Fast (Parakeet) model or a non-English meeting opens the panel with the reason; nothing is
///    downloaded from here on its own. For the missing model the panel has an install button (`LiveModelInstaller`);
///    when the model lands, the recording that runs gets live text without a restart (`modelInstalled`).
///  - A failure in live assist never stops or disturbs the recording: it is caught, logged as ONE line without
///    any transcript text, and shown in the panel.
///  - Live text lives in memory only and is thrown away at stop (the transcriber is cancelled, never finished: no
///    tail decode, and an in-flight Catch me up / Ask request is cancelled too). The note comes from the pipeline.
///  - Catch me up and Ask go through `LiveAssistRoute` (Ask's local-only guard, the configured Ollama model, 60 s
///    timeout); one request runs and at most one waits (`LiveRequestGate`), also while a pipeline pass runs.
///  - The recording notice (`RecordingNotice`) is put on the clipboard at start when switched on, not for
///    day-mode takes.
///  - "One room" (`LiveRoomMode`, in the feed): until the system side carried speech, and again after 5 minutes
///    without it, nothing is named "me" or "them": the lines, the talk balance (one quiet line instead), the open
///    question and cue cards (every line), Catch me up and Ask. Not an option.
///  - The live coach (`open_question`, `talk_balance`, `points_to_cover`) is three pure readings of the feed's FINAL,
///    de-echoed lines (`LiveAssistFeed.finalLines`), recomputed on every update and once a second (so an expiry or a
///    running monologue moves in a silent stretch). No model, no request, nothing written to disk or to the log;
///    `end` stops the timer with everything else. They start only when live text itself starts.
@MainActor
final class LiveAssistController {
    let model = LiveAssistModel()
    private let panel = LiveAssistPanelController()
    private let configProvider: () -> Config
    private let notify: (String, String) -> Void
    private let log: (String) -> Void
    private var session: Session?
    private var gate = LiveRequestGate<LiveRequest>()
    private var waitTimer: Timer?
    private var coachTimer: Timer?
    private var lagTimer: Timer?
    /// Where an explicit Copy goes. On a test home (which only a Debug build honours: `Config.homeDir`), a pasteboard
    /// of its own, so checking the panel never overwrites what the owner has on the clipboard. No `#if DEBUG` here:
    /// the app target's compilation conditions do not define DEBUG, so that branch was compiled out and a test run
    /// overwrote the real clipboard (2026-12-25).
    private var pasteboard: NSPasteboard {
        if LiveTestAudio.isTestHome { return NSPasteboard(name: NSPasteboard.Name("uk.co.riera.distavo.test-copy")) }
        return .general
    }
    private let quickNotePoints: () -> [String]
    private let onPointsHeard: (Set<String>) -> Void

    private enum LiveRequest { case catchUp(Int?), ask(String) }   // nil minutes = the setting

    /// The audio side of a session: one recorder, one ring, one loaded model.
    private final class Attachment {
        let id = UUID()
        let pipe: LiveAudioPipe
        /// What this transcriber's times (from zero) are shifted by; 0 outside day mode.
        let offset: Double
        var transcriber: LiveTranscriber?
        var updates: Task<Void, Never>?
        let stopFlag = LiveFlag()
        var behind = LiveBehindNotice()   // per attachment: its counters start at zero
        init(pipe: LiveAudioPipe, offset: Double) { self.pipe = pipe; self.offset = offset }
        var seconds: Double { offset + pipe.seconds }
    }

    private final class Session {
        let id = UUID()
        var config: Config   // refreshed at each day take
        weak var recorder: AnyObject?
        var attachment: Attachment?
        /// Non-nil = the session of a day recording.
        var day: LiveDayTimeline?
        var activity = DayLiveActivity()
        /// The model released because nobody is talking (day sessions only).
        var sleep = DayLiveSleep()
        /// Cue cards read and the model route checked (once, when live assist first becomes active).
        var prepared = false
        /// The model could not start: not tried again until the panel is closed and no call is on.
        var held = false
        /// Blocked because the live model is not on this Mac: an install retries (`modelInstalled`).
        var blockedOnModel = false
        /// When an ordinary take began: a late start's live times count from here.
        let startedAt: TimeInterval
        var feed = LiveAssistFeed()
        var matcher: CueCardMatcher?
        var points = PointsTracker(points: [])
        var balance = LiveTalkBalance.Tracker()
        var pointsShown = Set<String>()
        var wasRoom = true   // for the one log line when the mode changes
        var request: Task<Void, Never>?   // the running Catch me up / Ask; cancelled in `end`
        init(config: Config, startedAt: TimeInterval = ProcessInfo.processInfo.systemUptime) {
            self.config = config
            self.startedAt = startedAt
        }
        /// The text of the meeting going on: everything outside day mode.
        var currentLog: LiveTranscriptLog { day?.currentLog(feed.log) ?? feed.log }
    }

    init(configProvider: @escaping () -> Config, notify: @escaping (String, String) -> Void,
         log: @escaping (String) -> Void, quickNotePoints: @escaping () -> [String] = { [] },
         onPointsHeard: @escaping (Set<String>) -> Void = { _ in }) {
        self.quickNotePoints = quickNotePoints
        self.onPointsHeard = onPointsHeard
        self.configProvider = configProvider
        self.notify = notify
        self.log = log
        model.onPauseChanged = { [weak self] paused in self?.session?.attachment?.pipe.paused = paused }
        model.onDismissCard = { [weak self] id in self?.dismissCard(id) }
        model.onCatchUp = { [weak self] minutes in self?.submit(.catchUp(minutes)) }
        model.onCopy = { [weak self] what in self?.copy(what) }
        model.onAsk = { [weak self] q in self?.submit(.ask(q)) }
        model.onOpenCardsFolder = { [weak self] in self?.openCardsFolder() }
        LiveModelInstaller.shared.onInstalled = { [weak self] in self?.modelInstalled() }
    }

    // MARK: Lifecycle

    /// A recording started (the recorder is running). Hook: `MeetingCaptureController.start()`.
    @available(macOS 14.4, *)
    func begin(recorder: MeetingRecorder, isDayMode: Bool) {
        let config = configProvider()
        if isDayMode, config.liveAssist.dayModeOn { beginDayTake(recorder: recorder, config: config); return }
        end(discard: true)   // never two sessions
        offerRecordingNotice(config: config, isDayMode: isDayMode)
        beginOrdinary(recorder: recorder, config: config, isDayMode: isDayMode, takeStartedAt: nil)
    }

    /// Switched on while a recording runs (the menu item, a Settings save): the same session a start would have
    /// made, from now on. `takeStartedAt` (the capture clock) keeps the live times on the recording's own clock.
    /// No recording notice: it belongs to the start, and would overwrite the clipboard in the middle of a call.
    @available(macOS 14.4, *)
    func beginDuringRecording(recorder: MeetingRecorder, isDayMode: Bool, takeStartedAt: TimeInterval) {
        let config = configProvider()
        log("Live assist switched on during the recording")
        if isDayMode {
            if config.liveAssist.dayModeOn { beginDayTake(recorder: recorder, config: config) }
            return
        }
        end(discard: true)
        beginOrdinary(recorder: recorder, config: config, isDayMode: false, takeStartedAt: takeStartedAt)
    }

    /// A take that is not a day session's. `takeStartedAt` non-nil = it was already running.
    @available(macOS 14.4, *)
    private func beginOrdinary(recorder: MeetingRecorder, config: Config, isDayMode: Bool,
                               takeStartedAt: TimeInterval?) {
        guard !LiveAssistPolicy.isOff(config: config, isDayMode: isDayMode) else { return }   // before any probe
        let decision = LiveAssistPolicy.decide(config: config, isDayMode: isDayMode,
                                               hardwareSupported: HardwareProbe.supportsEmbeddedTranscription,
                                               modelPresent: EmbeddedModelStore.isParakeetOnDisk)
        guard decision != .off else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let s = Session(config: config, startedAt: takeStartedAt ?? now)
        s.recorder = recorder
        session = s
        model.begin(config: config.liveAssist)
        model.startedLate = takeStartedAt != nil
        if case .blocked(let why) = decision {
            block(s, why)
        } else if case .start(let canPause) = decision {
            startTake(s, recorder: recorder, canPause: canPause, offset: now - s.startedAt)
        }
        panel.show(model: model)
        prepare(s)
        checkModelRoute(s)
    }

    /// Live text does not run, and why. A missing model also gets the panel's install button.
    private func block(_ s: Session, _ why: String) {
        s.blockedOnModel = why == LiveAssistPolicy.modelMissing
        model.needsModel = s.blockedOnModel
        model.notice = why
        log("Live assist not started: \(why)")
    }

    /// The audio side of an ordinary take, at its start or after the model was installed during it.
    @available(macOS 14.4, *)
    private func startTake(_ s: Session, recorder: MeetingRecorder, canPause: Bool, offset: Double) {
        guard let rate = recorder.captureSampleRate, let pipe = LiveAudioPipe(sampleRate: rate, mono: false) else {
            model.notice = "Live text could not start: the recorder's audio format is unknown."
            log("Live assist not started: unknown capture format")
            return
        }
        let a = Attachment(pipe: pipe, offset: offset)
        s.attachment = a
        pipe.paused = model.paused
        recorder.setLiveSink(pipe.ring)
        model.canPause = canPause
        startTranscriber(s, a, sides: [.microphone, .system])
    }

    /// The live model was installed while this session was blocked for it (`LiveModelInstall.retry`).
    private func modelInstalled() {
        guard #available(macOS 14.4, *), let s = session else { return }
        let recorder = s.recorder as? MeetingRecorder
        let retry = LiveModelInstall.retry(blockedOnModel: s.blockedOnModel,
                                           modelPresent: EmbeddedModelStore.isParakeetOnDisk,
                                           isDaySession: s.day != nil,
                                           dayActive: s.activity.isActive && !s.sleep.isAsleep,
                                           recording: recorder?.isRecording == true,
                                           attached: s.attachment != nil)
        guard retry != .nothing else { return }
        s.blockedOnModel = false
        model.needsModel = false
        model.notice = nil
        log("Live assist: the live model was installed, trying again")
        switch retry {
        case .nothing: break
        case .releaseDay: s.held = false
        case .attachDay: s.held = false; attach(s)
        case .startTake:
            guard let recorder else { return }
            let decision = LiveAssistPolicy.decide(config: s.config, isDayMode: false,
                                                   hardwareSupported: HardwareProbe.supportsEmbeddedTranscription,
                                                   modelPresent: true)
            if case .blocked(let why) = decision { block(s, why) }
            if case .start(let canPause) = decision {
                startTake(s, recorder: recorder, canPause: canPause,
                          offset: ProcessInfo.processInfo.systemUptime - s.startedAt)
            }
        }
    }

    /// A live session exists (running, blocked or waiting for a call), so there is nothing to begin.
    var hasSession: Bool { session != nil }

    /// The menu was clicked and live text cannot run for this recording: the panel says why. Nothing is switched on.
    func showReason(_ why: String) {
        guard session == nil else { showPanel(); return }
        model.reset()
        model.notice = why
        panel.show(model: model)
    }

    /// The panel's button row (Direct): whether something records now, and whether it takes new-meeting marks.
    func setButtons(recording: Bool, newMeeting: Bool) {
        if model.recording != recording { model.recording = recording }
        if model.offersNewMeeting != newMeeting { model.offersNewMeeting = newMeeting }
    }

    // MARK: Day mode

    /// A day take's recorder runs. The session is kept from the take before; the panel is never opened from here.
    @available(macOS 14.4, *)
    private func beginDayTake(recorder: MeetingRecorder, config: Config) {
        if session?.day == nil {
            end(discard: true)
            let s = Session(config: config)
            s.day = LiveDayTimeline(startedAt: Date())
            session = s
            model.begin(config: config.liveAssist)
            model.dayScope = true
        }
        guard let s = session else { return }
        detach(s)
        // What was changed in Settings since the last take, without touching the text.
        if s.config.liveAssist != config.liveAssist {
            s.prepared = false
            s.matcher = nil
            model.cards = []
            model.configure(config.liveAssist)
        }
        s.config = config
        s.recorder = recorder
        s.points = PointsTracker(points: [])   // each take has its own Quick Notes
        s.pointsShown = []
        if s.activity.isActive, !s.sleep.isAsleep { attach(s) }   // a take change wakes nothing
    }

    /// Once a second while a day take records: load the model while the panel is open or a call is on, release it
    /// a minute after both stopped, or while the panel alone keeps it and the room is silent. `levels` are the
    /// recorder's of this second, `quietLimits` the day cutter's.
    func dayTick(callActive: Bool?, levels: (mic: Float, system: Float), quietLimits: (mic: Float, system: Float)) {
        guard let s = session, s.day != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let active = s.activity.observe(now: now, panelOpen: panel.isOpen, callActive: callActive)
        let listening = s.attachment?.transcriber != nil && model.isLive && !s.held && !model.paused
        let event = s.sleep.observe(now: now, active: active, panelOpen: panel.isOpen, callActive: callActive,
                                    listening: listening, mic: levels.mic, system: levels.system,
                                    micLimit: quietLimits.mic, systemLimit: quietLimits.system)
        applyDayState(s, after: event)
    }

    /// The owner wants text now (the panel opened, Catch me up, Ask): wake the model without waiting for a tick.
    private func wakeDay(_ s: Session) {
        guard s.day != nil else { return }
        let event = s.sleep.wake()
        _ = s.activity.observe(now: ProcessInfo.processInfo.systemUptime, panelOpen: panel.isOpen, callActive: nil)
        applyDayState(s, after: event)
    }

    /// Attach or release the model to match the two day rules; one numbers-only log line when it falls asleep or
    /// wakes.
    private func applyDayState(_ s: Session, after event: DayLiveSleep.Event) {
        let active = s.activity.isActive
        if !active { s.held = false }
        if model.asleep != s.sleep.isAsleep { model.asleep = s.sleep.isAsleep }
        if case .woke(let why) = event { log("Live assist woke (\(why.rawValue))") }
        if !active || s.sleep.isAsleep {
            if case .slept(let silentFor, let wait) = event {
                detach(s, saying: "Live assist asleep after \(Int(silentFor)) s without a word, "
                    + "sound can wake it after \(Int(wait)) s")
            } else {
                detach(s)
            }
        } else if s.attachment == nil, !s.held, #available(macOS 14.4, *) {
            attach(s)
        }
    }

    @available(macOS 14.4, *)
    private func attach(_ s: Session) {
        guard let day = s.day, let recorder = s.recorder as? MeetingRecorder, recorder.isRecording else { return }
        let decision = LiveAssistPolicy.decide(config: s.config, isDayMode: true,
                                               hardwareSupported: HardwareProbe.supportsEmbeddedTranscription,
                                               modelPresent: EmbeddedModelStore.isParakeetOnDisk)
        guard case .start(let canPause) = decision,
              let rate = recorder.captureSampleRate, let pipe = LiveAudioPipe(sampleRate: rate, mono: false) else {
            let why: String
            if case .blocked(let reason) = decision { why = reason }
            else { why = "Live text could not start: the recorder's audio format is unknown." }
            s.held = true
            block(s, why)
            return
        }
        let a = Attachment(pipe: pipe, offset: day.offset(at: Date(), after: s.feed.log))
        s.attachment = a
        pipe.paused = model.paused
        recorder.setLiveSink(pipe.ring)
        model.canPause = canPause
        s.blockedOnModel = false
        model.needsModel = false
        model.notice = nil
        startTranscriber(s, a, sides: [.microphone, .system])
        prepare(s)
        checkModelRoute(s)   // every time: an Ollama that was not up in the morning may be now
    }

    /// The take ended and the day goes on: keep the panel and the text, let the audio go. Outside a day session
    /// (day mode without `live_assist.day_mode`) it is a stop like any other.
    func detachTake() {
        guard let s = session, s.day != nil else { end(discard: true); return }
        detach(s)
        s.recorder = nil
        setButtons(recording: false, newMeeting: false)   // between takes there is nothing to mark
    }

    /// The day is over, whatever ended it.
    func endDay() {
        if session?.day != nil { end(discard: true) }
    }

    /// A meeting changed `secondsAgo` seconds ago: a dividing line, and Catch me up and Ask start from it.
    func meetingChanged(_ source: LiveDayTimeline.Source, secondsAgo: TimeInterval = 0) {
        guard let s = session, var day = s.day else { return }
        day.meetingChanged(at: day.seconds(for: Date()) - max(0, secondsAgo), source: source)
        s.day = day
        meetingBoundaryMoved(s)
    }

    /// The last new-meeting mark was taken back.
    func markRemoved() {
        guard let s = session, s.day != nil else { return }
        s.day?.removeLastMark()
        meetingBoundaryMoved(s)
    }

    private func meetingBoundaryMoved(_ s: Session) {
        s.balance = LiveTalkBalance.Tracker()   // its running totals are per meeting
        model.openQuestion = nil
        model.talkBalance = nil
        model.talkBalanceOver = false
        model.show(s.feed, day: s.day)
        refreshCoach(s)
    }

    /// Every stop path. The live text is never kept, so `discard` makes no difference here (kept so the callers
    /// keep saying why they stop): the transcriber is cancelled, not finished, and any Catch me up / Ask request
    /// in flight is cancelled with it.
    func end(discard: Bool) {
        waitTimer?.invalidate(); waitTimer = nil
        coachTimer?.invalidate(); coachTimer = nil
        stopLagWatch()
        onPointsHeard([])
        gate.reset()
        panel.close()   // also with no session: "starts with the next recording" must not outlive the take
        guard let s = session else { return }
        session = nil
        s.request?.cancel()   // reaches URLSession through the timeout's task group; nothing is left running
        s.request = nil
        release(s.attachment, of: s, saying: "Live assist ended")
        s.attachment = nil
        model.end()
    }

    /// Stop the audio side. The live text is thrown away at every stop, so the tail decode of `finish()` would be
    /// wasted work that keeps the model busy into the next pipeline pass: cancel on every path.
    private func release(_ a: Attachment?, of s: Session, saying: String) {
        guard let a else { return }
        a.stopFlag.set()
        if #available(macOS 14.4, *) { (s.recorder as? MeetingRecorder)?.setLiveSink(nil) }
        a.pipe.stop()
        a.updates?.cancel()
        if let t = a.transcriber {
            let stats = t.stats
            log("\(saying): \(stats.decodes) decodes, \(stats.failures) failed, "
                + "\(Int(stats.skippedSeconds)) s skipped, \(a.pipe.ring.droppedFrames) frames dropped")
            Task.detached(priority: .utility) { await t.cancel() }
        }
    }

    /// A day session lets its model go; the text stays.
    private func detach(_ s: Session, saying: String = "Live assist released the model") {
        guard let a = s.attachment else { return }
        s.attachment = nil
        release(a, of: s, saying: saying)
        coachTimer?.invalidate(); coachTimer = nil
        stopLagWatch()
        s.feed.detach()
        model.status = nil
        model.isLive = false
        model.canPause = false
        model.openQuestion = nil
        model.talkBalance = nil
        model.talkBalanceOver = false
        model.show(s.feed, day: s.day)
    }

    func showPanel() {
        if session == nil {
            model.reset()
            model.notice = configProvider().liveAssist.enabled
                ? "Live assist starts with the next recording."
                : "Live assist is off. Choose Live Assist\u{2026} in the menu while recording."
        }
        panel.show(model: model)
        // Opened in a day: the model loads now, not at the next tick. An unreadable call signal does not matter here.
        if let s = session { wakeDay(s) }
    }

    // MARK: Test hook (docs/live-assist.md, "Testing on a copy")

    /// `DISTAVO_TEST_OPEN=live` with a test home: open the panel, and with `DISTAVO_TEST_LIVE_AUDIO=<wav>` feed that
    /// file through the same consumer at real-time pace, with live assist treated as enabled. Release builds:
    /// `LiveTestAudio.path()` is always nil.
    func openForTest() {
        guard let url = LiveTestAudio.path(), let format = LiveTestAudio.format(of: url) else { showPanel(); return }
        end(discard: true)
        var config = configProvider()
        config.liveAssist.enabled = true
        let s = Session(config: config)
        session = s
        model.begin(config: config.liveAssist)
        let mono = format.channels < 2
        guard let pipe = LiveAudioPipe(sampleRate: format.sampleRate, mono: mono) else { return }
        let a = Attachment(pipe: pipe, offset: 0)
        s.attachment = a
        model.canPause = true
        model.notice = "Test audio: \(url.lastPathComponent)"
        // `DISTAVO_TEST_LIVE_QUERY`: what to find. A field cannot be typed in without taking the keyboard.
        if LiveTestAudio.isTestHome { model.query = ProcessInfo.processInfo.environment["DISTAVO_TEST_LIVE_QUERY"] ?? "" }
        startTranscriber(s, a, sides: mono ? [.mixed] : [.microphone, .system])
        panel.show(model: model)
        prepare(s)
        checkModelRoute(s)
        let ring = pipe.ring, flag = a.stopFlag
        Thread.detachNewThread {
            do { try LiveTestAudio.feed(url, into: ring, shouldStop: { flag.isSet }) }
            catch { print("[Distavo] live test audio: \(error.localizedDescription)") }
        }
    }

    // MARK: Session pieces

    private func prepare(_ s: Session) {
        guard !s.prepared else { return }
        s.prepared = true
        if s.config.liveAssist.cueCardsOn { loadCards(s) }
    }

    /// The session and attachment a late callback belongs to, or nil when either is gone.
    private func current(_ id: UUID, _ attachment: UUID) -> (Session, Attachment)? {
        guard let s = session, s.id == id, let a = s.attachment, a.id == attachment else { return nil }
        return (s, a)
    }

    private func startTranscriber(_ s: Session, _ a: Attachment, sides: [LiveAudioSide]) {
        model.status = "Loading the live text model…"
        let id = s.id, attachment = a.id
        Task { [weak self] in
            do {
                let decoder = try await ParakeetLiveDecoder.load(languageHint: "en")
                guard let self, let (s, a) = self.current(id, attachment) else { await decoder.release(); return }
                let t = LiveTranscriber(decoder: decoder, sides: sides)
                a.transcriber = t
                a.pipe.attach(t)
                self.model.status = nil
                self.model.isLive = true
                self.startCoach(s)   // only once live text really runs: never while loading, blocked or failed
                self.startLagWatch(session: id, attachment: attachment)
                a.updates = Task { [weak self] in
                    for await update in t.updates { self?.apply(update, session: id, attachment: attachment) }
                    self?.transcriberEnded(session: id, attachment: attachment, stats: t.stats)
                }
            } catch {
                guard let self, self.current(id, attachment) != nil else { return }
                self.failed("could not load the live text model", error)
            }
        }
    }

    private func apply(_ update: LiveTextUpdate, session id: UUID, attachment: UUID) {
        guard let (s, a) = current(id, attachment) else { return }
        if s.day != nil, update.hasWords { s.sleep.heardWord() }
        let newlyFinal = s.feed.apply(a.offset == 0 ? update : update.shifted(by: a.offset), now: a.seconds)
        model.finalLinesArrived(newlyFinal.count)
        logRoomChange(s)
        if s.config.liveAssist.pointsToCoverOn { for line in newlyFinal { s.points.add(line) } }
        if var matcher = s.matcher {
            for line in newlyFinal { _ = matcher.feed(line, everySide: s.feed.room.isRoom(at: line.start)) }
            s.matcher = matcher
            model.cards = matcher.shown
        }
        model.show(s.feed, day: s.day)
        refreshCoach(s)
    }

    /// One log line, without any text of the call, when "me"/"them" appear or go.
    private func logRoomChange(_ s: Session) {
        guard s.wasRoom != s.feed.room.isRoom else { return }
        s.wasRoom = s.feed.room.isRoom
        log(s.wasRoom ? "Live assist: no call audio, speakers are not told apart"
                      : "Live assist: call audio heard, speakers are told apart")
    }

    /// The five minutes can run out while nothing arrives.
    private func tickRoom(_ s: Session, now: Double) {
        guard s.feed.refreshRoom(now: now) else { return }
        logRoomChange(s)
        model.show(s.feed, day: s.day)
    }

    private func transcriberEnded(session id: UUID, attachment: UUID, stats: LiveTranscriber.Stats) {
        guard let (s, a) = current(id, attachment), !a.stopFlag.isSet else { return }
        model.isLive = false
        if stats.stoppedAfterFailures {
            s.held = true
            stopLiveAudio(s)   // nothing consumes the audio any more: no draining, resampling or copying
            model.notice = "Live text stopped after repeated errors. The recording goes on."
            log("Live assist: live text stopped after \(stats.failures) failed decodes; the recording goes on")
        }
    }

    /// Live assist failed: the recording goes on; one log line without any text of the call.
    private func failed(_ what: String, _ error: Error) {
        model.status = nil
        model.isLive = false
        model.notice = "Live text is off for this recording: \(error.localizedDescription)"
        log("Live assist: \(what) (\(error.localizedDescription)); the recording goes on")
        if let s = session { s.held = true; stopLiveAudio(s) }
    }

    /// The audio side of live assist ends but the session (panel, notice) stays: stop the pipe and clear the
    /// recorder's live sink so the recorder stops copying into the ring.
    private func stopLiveAudio(_ s: Session) {
        stopCoach()
        stopLagWatch()
        s.attachment?.pipe.stop()
        if #available(macOS 14.4, *) { (s.recorder as? MeetingRecorder)?.setLiveSink(nil) }
    }

    // MARK: Behind

    /// Once a second while live text runs: whether it lost audio lately or stopped decoding (`LiveBehindNotice`).
    private func startLagWatch(session id: UUID, attachment: UUID) {
        stopLagWatch()
        lagTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let (_, a) = self.current(id, attachment), let t = a.transcriber else { return }
                let stats = t.stats
                let behind = a.behind.observe(lostSeconds: a.pipe.droppedSeconds + stats.skippedSeconds,
                                              now: ProcessInfo.processInfo.systemUptime,
                                              decodes: stats.decodes, heardSeconds: a.pipe.seconds)
                if behind != self.model.behind { self.model.behind = behind }
            }
        }
    }

    private func stopLagWatch() {
        lagTimer?.invalidate(); lagTimer = nil
        if model.behind { model.behind = false }
    }

    // MARK: Live coach (open question, talk balance, points to cover)

    private func startCoach(_ s: Session) {
        let la = s.config.liveAssist
        guard la.openQuestionOn || la.talkBalanceOn || la.pointsToCoverOn else { return }
        model.openQuestionOn = la.openQuestionOn
        model.talkBalanceOn = la.talkBalanceOn
        let id = s.id
        coachTimer?.invalidate()
        coachTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.session, current.id == id else { return }
                self.refreshCoach(current)
            }
        }
        refreshCoach(s)
    }

    /// Live text stopped (a failure) or the session ended: no timer, nothing pinned, no ticks.
    private func stopCoach() {
        coachTimer?.invalidate(); coachTimer = nil
        model.openQuestionOn = false; model.openQuestion = nil
        model.talkBalanceOn = false; model.talkBalance = nil; model.talkBalanceOver = false
        onPointsHeard([])
        session?.pointsShown = []
    }

    /// Recompute the three readings from the current state of the feed (never from what an update reported: a "me"
    /// line that was final can be hidden as an echo a moment later). Published only when they changed. The talk
    /// balance keeps running totals and the open question looks at the last two minutes only, so a long call costs
    /// the same each second. Points are ticked in Quick Notes, never in this panel.
    private func refreshCoach(_ s: Session) {
        guard coachTimer != nil else { return }   // not started (live text not running) or stopped
        let la = s.config.liveAssist
        let now = max(s.attachment?.seconds ?? 0, s.feed.log.lastEnd ?? 0)
        tickRoom(s, now: now)
        let room = s.feed.room.isRoom
        if la.pointsToCoverOn {
            let typed = quickNotePoints()
            if typed != s.points.points { s.points.setPoints(typed) }
            let keys = s.points.heardKeys
            if keys != s.pointsShown { s.pointsShown = keys; onPointsHeard(keys) }
        }
        guard la.openQuestionOn || la.talkBalanceOn else { return }
        let lines = s.currentLog.lines
        let tentative: (LiveTranscriptLine) -> Bool = { s.feed.isTentative($0) }
        if la.openQuestionOn {
            let label = LiveOpenQuestion.current(lines: lines, now: now, isTentative: tentative,
                                                 roomSince: room ? s.feed.room.since : nil)?.label
            if label != model.openQuestion { model.openQuestion = label }
        }
        if la.talkBalanceOn {
            var text: String?
            var over = false
            if room {   // no share and no monologue warning: say why, once there is text to say it about
                if lines.contains(where: { !tentative($0) }) { text = LiveRoomMode.balanceNote }
            } else {
                let reading = s.balance.reading(lines: s.feed.room.balanceLines(lines), isTentative: tentative,
                                                now: now, monologueLimit: Double(la.monologueSeconds))
                text = reading?.text
                over = reading?.isOver ?? false
            }
            if text != model.talkBalance { model.talkBalance = text }
            if over != model.talkBalanceOver { model.talkBalanceOver = over }
        }
    }

    // MARK: Cue cards

    private func loadCards(_ s: Session) {
        let folder = s.config.liveAssist.resolvedCueCardsFolder
        let cfg = s.config.liveAssist
        let id = s.id
        Task.detached(priority: .utility) { [weak self] in
            let library = CueCardLibrary.load(folder: folder)   // read once per recording
            await MainActor.run {
                guard let self, let current = self.session, current.id == id else { return }
                current.matcher = CueCardMatcher(cards: library.cards, config: cfg)
                self.model.cardsNote = library.problem
                    ?? (library.cards.isEmpty ? "No cue cards yet. Open the folder to see an example." : nil)
            }
        }
    }

    private func dismissCard(_ id: String) {
        guard let s = session, var matcher = s.matcher else { return }
        matcher.dismiss(id: id)
        s.matcher = matcher
        model.cards = matcher.shown
    }

    private func openCardsFolder() {
        let folder = (session?.config ?? configProvider()).liveAssist.resolvedCueCardsFolder
        do {
            try CueCardFolder.prepare(folder)
            NSWorkspace.shared.open(folder)
        } catch {
            model.cardsNote = "Could not open the cue cards folder: \(error.localizedDescription)"
        }
    }

    // MARK: Copy

    /// The recording's clock for "the last N minutes".
    private func clock(_ s: Session) -> Double {
        s.attachment?.seconds ?? s.day?.seconds(for: Date()) ?? (s.currentLog.lastEnd ?? 0)
    }

    /// The Copy buttons: an owner's click, to this Mac's clipboard only (`.currentHostOnly` keeps it from Universal
    /// Clipboard). Nothing of it is logged. (The panel's text is also selectable: a Cmd-C on a selection is the
    /// system's own copy and carries no such mark.)
    private func copy(_ what: LiveAssistModel.Copy) {
        let text: String
        switch what {
        case .wholeCall:
            guard let s = session else { return }
            text = LiveTranscriptCopy.text(s.currentLog.lines, room: s.feed.room)
        case .lastMinutes(let minutes):
            guard let s = session else { return }
            text = LiveTranscriptCopy.text(s.currentLog, room: s.feed.room, lastMinutes: minutes, now: clock(s))
        case .catchUp:
            text = LiveTranscriptCopy.bullets(model.catchUpLines)
        case .answer:
            text = model.answerCopyable ? model.answer ?? "" : ""
        }
        guard !text.isEmpty else { model.showCopied(what, done: false); return }
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        model.showCopied(what, done: pasteboard.setString(text, forType: .string))
    }

    // MARK: Catch me up and Ask

    private func checkModelRoute(_ s: Session) {
        guard s.config.liveAssist.catchUpOn || s.config.liveAssist.askOn else { return }
        let config = s.config, id = s.id
        Task { [weak self] in
            let why = await LiveAssistRoute.endpointReason(config)
            guard let self, self.session?.id == id else { return }
            self.model.modelReason = why
        }
    }

    private var pipelineBusy: Bool { AutomationHub.shared.controller?.isScanning ?? false }

    private func submit(_ request: LiveRequest) {
        guard let s = session else { return }
        wakeDay(s)
        switch gate.submit(request, outsideBusy: pipelineBusy) {
        case .run: run(request)
        case .queued:
            model.requestNote = pipelineBusy
                ? "Waiting for Distavo to finish processing a recording…" : "Waiting for the previous answer…"
            if pipelineBusy { pollWhileBusy() }
        case .busy:
            model.requestNote = "Busy: one request is running and one is waiting."
        }
    }

    private func pollWhileBusy() {
        guard waitTimer == nil else { return }
        waitTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let next = self.gate.startQueued(outsideBusy: self.pipelineBusy) {
                    self.waitTimer?.invalidate(); self.waitTimer = nil
                    self.run(next)
                } else if self.gate.queued == nil {
                    self.waitTimer?.invalidate(); self.waitTimer = nil
                }
            }
        }
    }

    private func run(_ request: LiveRequest) {
        guard let s = session else { gate.reset(); return }
        let id = s.id
        let config = s.config
        let now = clock(s)
        tickRoom(s, now: now)
        let log = s.feed.promptLog(s.currentLog)
        let room = s.feed.room.isRoom
        model.requestNote = nil
        switch request {
        case .catchUp: model.catchUpBusy = true
        case .ask: model.askBusy = true
        }
        let deps = AskDeps.live(from: PipelineDeps.appLive(), retrieve: { _, _, _ in [] }, indexEnabled: { false })
        s.request = Task { [weak self] in
            let resolved = await LiveAssistRoute.resolve(config: config, deps: deps)
            var catchUp: LiveCatchUpOutcome?
            var ask: LiveAskOutcome?
            switch (resolved, request) {
            case (.unavailable(let why), .catchUp): catchUp = .failed(why)
            case (.unavailable(let why), .ask): ask = .failed(why)
            case (.model(let m, let ctx), .catchUp(let minutes)):
                catchUp = await LiveCatchUp.run(log: log, now: now,
                                                minutes: minutes ?? config.liveAssist.catchUpMinutes,
                                                language: nil, contextSize: ctx, model: m, room: room)
            case (.model(let m, let ctx), .ask(let q)):
                ask = await LiveAsk.run(question: q, log: log, now: now, language: nil, contextSize: ctx, model: m,
                                        room: room)
            }
            // A request of an ended session writes nothing into a later session's panel.
            guard !Task.isCancelled, let self, self.session?.id == id else { return }
            if let catchUp { self.model.show(catchUp) }
            if let ask { self.model.show(ask) }
            if case .failed(let why)? = catchUp { self.log("Live assist: catch me up failed (\(why))") }
            if case .failed(let why)? = ask { self.log("Live assist: ask failed (\(why))") }
            if let next = self.gate.finished(outsideBusy: self.pipelineBusy) {
                self.run(next)
            } else if self.gate.queued != nil {   // a pipeline pass began meanwhile: wait for it, never stranded
                self.model.requestNote = "Waiting for Distavo to finish processing a recording…"
                self.pollWhileBusy()
            }
        }
    }

    // MARK: Recording notice

    private func offerRecordingNotice(config: Config, isDayMode: Bool) {
        guard !isDayMode else { return }
        let language = LiveAssistPolicy.isAuto(config.transcribe.language) ? nil : config.transcribe.language
        guard let text = RecordingNotice.text(config: config, language: language) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        notify("Recording notice copied", "Paste it into the call chat.")
    }
}

/// A flag set once from the main actor and read from other threads.
final class LiveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Ring -> 16 kHz per side -> transcriber, on its own utility queue (see `LiveAssistController`).
final class LiveAudioPipe: @unchecked Sendable {
    let ring: LiveAudioRing
    private let rate: Double
    private let mono: Bool
    private let blockFrames: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let resamplers: [LiveResampler]
    private let queue = DispatchQueue(label: "distavo.live-assist.consumer", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?          // on `queue`
    private var transcriber: LiveTranscribing?       // guarded by `lock`
    private var pausedValue = false                  // guarded by `lock`
    private var consumedFrames = 0                   // guarded by `lock`
    private var gapRemainder = 0.0                   // on `queue`
    private static let silenceBlock = Int(LiveResampler.outputRate)   // one second at the transcriber rate
    private let zeroBlock = [Float](repeating: 0, count: LiveAudioPipe.silenceBlock)

    /// 10 s of audio fits while the model loads or the consumer is late; beyond that the recorder drops.
    init?(sampleRate: Double, mono: Bool, ringSeconds: Double = 10) {
        guard sampleRate.isFinite, sampleRate >= 8_000 else { return nil }
        let resamplers = (0..<(mono ? 1 : 2)).compactMap { _ in LiveResampler(inputRate: sampleRate) }
        guard resamplers.count == (mono ? 1 : 2) else { return nil }
        self.resamplers = resamplers
        rate = sampleRate
        self.mono = mono
        ring = LiveAudioRing(capacityFrames: Int(sampleRate * ringSeconds))
        blockFrames = Int(sampleRate / 5)
        left = .allocate(capacity: blockFrames)
        right = .allocate(capacity: blockFrames)
    }

    deinit { left.deallocate(); right.deallocate() }

    /// Audio the recorder could not hand over, in seconds.
    var droppedSeconds: Double { Double(ring.droppedFrames) / rate }

    var paused: Bool {
        get { lock.withLock { pausedValue } }
        set { lock.withLock { pausedValue = newValue } }
    }

    /// Seconds of the recording the consumer has passed on: the "now" of Catch me up and Ask.
    var seconds: Double { lock.withLock { Double(consumedFrames) } / rate }

    /// The transcriber is ready: start draining (audio from before waited in the ring).
    func attach(_ t: LiveTranscribing) {
        lock.withLock { transcriber = t }
        queue.async { [weak self] in
            guard let self, self.timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.drain() }
            self.timer = timer
            timer.resume()
        }
    }

    func stop() {
        lock.withLock { transcriber = nil }
        queue.async { [weak self] in self?.timer?.cancel(); self?.timer = nil }
    }

    private func drain() {
        while true {
            let chunk = ring.read(left: left, right: right, maxFrames: blockFrames)
            if chunk.frames == 0 && chunk.gapAfter == 0 { return }
            let (t, paused) = lock.withLock { (transcriber, pausedValue) }
            guard let t else { return }
            if chunk.frames > 0 {
                if paused {   // silence keeps the clock while the owner paused live text
                    vDSP_vclr(left, 1, vDSP_Length(chunk.frames))
                    vDSP_vclr(right, 1, vDSP_Length(chunk.frames))
                }
                if mono {
                    t.push(resamplers[0].process(left, count: chunk.frames), side: .mixed)
                } else {
                    t.push(resamplers[0].process(left, count: chunk.frames), side: .microphone)
                    t.push(resamplers[1].process(right, count: chunk.frames), side: .system)
                }
            }
            if chunk.gapAfter > 0 {   // dropped audio: the same length of silence
                let exact = Double(chunk.gapAfter) * LiveResampler.outputRate / rate + gapRemainder
                let whole = Int(exact)
                gapRemainder = exact - Double(whole)
                // Silence in bounded blocks from one zero block: no array of the whole gap (a long model load).
                let sides = mono ? [LiveAudioSide.mixed] : [.microphone, .system]
                for size in LiveSilence.blockSizes(total: whole, block: Self.silenceBlock) {
                    let block = size == Self.silenceBlock ? zeroBlock : Array(zeroBlock[0..<size])
                    for side in sides { t.push(block, side: side) }
                }
            }
            lock.withLock { consumedFrames += chunk.frames + chunk.gapAfter }
        }
    }
}
