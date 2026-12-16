import Foundation
import AppKit
import Accelerate
import DistavoCore
import DistavoEmbedded

/// Live assist during a recording (docs/live-assist.md): live text, cue cards, Catch me up and Ask.
///
/// One session per recording, started by `MeetingCaptureController` right after the recorder runs (`begin`) and
/// ended by EVERY stop path (`end`): stop, stop-and-delete, quit, the silence / length / call-end stops, the
/// day-mode take ends, and the capture-lost stop all go through `stop(reason:)` or `discard()` there.
///
/// Audio path (docs/live-transcript-spike.md, "Where the tap goes"): `MeetingRecorder.writeMixed` copies each
/// mixed buffer into a `LiveAudioRing` (the producer never waits and never allocates; a full or busy ring drops
/// for the live side only, the recording file is untouched). `LiveAudioPipe` drains the ring every 100 ms on a
/// utility queue, resamples each side to 16 kHz and pushes it into `LiveTranscriber` (left = microphone = me,
/// right = system = them). Dropped audio and "Pause live text" become silence, so live times keep the
/// recording's clock.
///
/// Rules kept here:
///  - The decision is `LiveAssistPolicy.decide` (pure, in DistavoCore). Day-mode takes never start live assist.
///    A missing Fast (Parakeet) model or a non-English meeting opens the panel with the reason; nothing is
///    downloaded from here.
///  - A failure in live assist never stops or disturbs the recording: it is caught, logged as ONE line without
///    any transcript text, and shown in the panel.
///  - Live text lives in memory only and is thrown away at stop (the transcriber is cancelled, never finished: no
///    tail decode, and an in-flight Catch me up / Ask request is cancelled too). The note comes from the pipeline.
///  - Catch me up and Ask go through `LiveAssistRoute` (Ask's local-only guard, the configured Ollama model, 60 s
///    timeout); one request runs and at most one waits (`LiveRequestGate`), also while a pipeline pass runs.
///  - The recording notice (`RecordingNotice`) is put on the clipboard at start when switched on, not for
///    day-mode takes.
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
    private let quickNotePoints: () -> [String]
    private let onPointsHeard: (Set<String>) -> Void

    private enum LiveRequest { case catchUp, ask(String) }

    private final class Session {
        let id = UUID()
        let config: Config
        weak var recorder: AnyObject?
        var pipe: LiveAudioPipe?
        var transcriber: LiveTranscriber?
        var feed = LiveAssistFeed()
        var matcher: CueCardMatcher?
        var points = PointsTracker(points: [])
        var balance = LiveTalkBalance.Tracker()
        var pointsShown = Set<String>()
        var updates: Task<Void, Never>?
        var request: Task<Void, Never>?   // the running Catch me up / Ask; cancelled in `end`
        let stopFlag = LiveFlag()
        init(config: Config) { self.config = config }
    }

    init(configProvider: @escaping () -> Config, notify: @escaping (String, String) -> Void,
         log: @escaping (String) -> Void, quickNotePoints: @escaping () -> [String] = { [] },
         onPointsHeard: @escaping (Set<String>) -> Void = { _ in }) {
        self.quickNotePoints = quickNotePoints
        self.onPointsHeard = onPointsHeard
        self.configProvider = configProvider
        self.notify = notify
        self.log = log
        model.onPauseChanged = { [weak self] paused in self?.session?.pipe?.paused = paused }
        model.onDismissCard = { [weak self] id in self?.dismissCard(id) }
        model.onCatchUp = { [weak self] in self?.submit(.catchUp) }
        model.onAsk = { [weak self] q in self?.submit(.ask(q)) }
        model.onOpenCardsFolder = { [weak self] in self?.openCardsFolder() }
    }

    // MARK: Lifecycle

    /// A recording started (the recorder is running). Hook: `MeetingCaptureController.start()`.
    @available(macOS 14.4, *)
    func begin(recorder: MeetingRecorder, isDayMode: Bool) {
        end(discard: true)   // never two sessions
        let config = configProvider()
        offerRecordingNotice(config: config, isDayMode: isDayMode)
        guard !LiveAssistPolicy.isOff(config: config, isDayMode: isDayMode) else { return }   // before any probe
        let decision = LiveAssistPolicy.decide(config: config, isDayMode: isDayMode,
                                               hardwareSupported: HardwareProbe.supportsEmbeddedTranscription,
                                               modelPresent: EmbeddedModelStore.isParakeetOnDisk)
        guard decision != .off else { return }
        let s = Session(config: config)
        s.recorder = recorder
        session = s
        model.begin(config: config.liveAssist)
        if case .blocked(let why) = decision {
            model.notice = why
            log("Live assist not started: \(why)")
        } else if case .start(let canPause) = decision,
                  let rate = recorder.captureSampleRate, let pipe = LiveAudioPipe(sampleRate: rate, mono: false) {
            s.pipe = pipe
            recorder.setLiveSink(pipe.ring)
            model.canPause = canPause
            startTranscriber(s, sides: [.microphone, .system])
        } else {
            model.notice = "Live text could not start: the recorder's audio format is unknown."
            log("Live assist not started: unknown capture format")
        }
        prepareSession(s)
    }

    /// Every stop path. The live text is never kept, so `discard` makes no difference here (kept so the callers
    /// keep saying why they stop): the transcriber is cancelled, not finished, and any Catch me up / Ask request
    /// in flight is cancelled with it.
    func end(discard: Bool) {
        waitTimer?.invalidate(); waitTimer = nil
        coachTimer?.invalidate(); coachTimer = nil
        onPointsHeard([])
        gate.reset()
        panel.close()   // also with no session: "starts with the next recording" must not outlive the take
        guard let s = session else { return }
        session = nil
        s.stopFlag.set()
        s.request?.cancel()   // reaches URLSession through the timeout's task group; nothing is left running
        s.request = nil
        if #available(macOS 14.4, *) { (s.recorder as? MeetingRecorder)?.setLiveSink(nil) }
        s.pipe?.stop()
        s.updates?.cancel()
        if let t = s.transcriber {
            let stats = t.stats
            log("Live assist ended: \(stats.decodes) decodes, \(stats.failures) failed, "
                + "\(Int(stats.skippedSeconds)) s skipped, \(s.pipe?.ring.droppedFrames ?? 0) frames dropped")
            // The live text is thrown away at every stop, so the tail decode of `finish()` would be wasted work that
            // keeps the model busy into the next pipeline pass: cancel on every path.
            Task.detached(priority: .utility) { await t.cancel() }
        }
        model.end()
    }

    func showPanel() {
        if session == nil {
            model.reset()
            model.notice = configProvider().liveAssist.enabled
                ? "Live assist starts with the next recording."
                : "Live assist is off. Switch it on in Settings, Recording."
        }
        panel.show(model: model)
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
        s.pipe = pipe
        model.canPause = true
        model.notice = "Test audio: \(url.lastPathComponent)"
        startTranscriber(s, sides: mono ? [.mixed] : [.microphone, .system])
        prepareSession(s)
        let ring = pipe.ring, flag = s.stopFlag
        Thread.detachNewThread {
            do { try LiveTestAudio.feed(url, into: ring, shouldStop: { flag.isSet }) }
            catch { print("[Distavo] live test audio: \(error.localizedDescription)") }
        }
    }

    // MARK: Session pieces

    private func prepareSession(_ s: Session) {
        panel.show(model: model)
        if s.config.liveAssist.cueCardsOn { loadCards(s) }
        if s.config.liveAssist.catchUpOn || s.config.liveAssist.askOn { checkModelRoute(s) }
    }

    private func startTranscriber(_ s: Session, sides: [LiveAudioSide]) {
        model.status = "Loading the live text model…"
        let id = s.id
        Task { [weak self] in
            do {
                let decoder = try await ParakeetLiveDecoder.load(languageHint: "en")
                guard let self, let current = self.session, current.id == id else { await decoder.release(); return }
                let t = LiveTranscriber(decoder: decoder, sides: sides)
                current.transcriber = t
                current.pipe?.attach(t)
                self.model.status = nil
                self.model.isLive = true
                self.startCoach(current)   // only once live text really runs: never while loading, blocked or failed
                current.updates = Task { [weak self] in
                    for await update in t.updates { self?.apply(update, session: id) }
                    self?.transcriberEnded(session: id, stats: t.stats)
                }
            } catch {
                guard let self, self.session?.id == id else { return }
                self.failed("could not load the live text model", error)
            }
        }
    }

    private func apply(_ update: LiveTextUpdate, session id: UUID) {
        guard let s = session, s.id == id else { return }
        let newlyFinal = s.feed.apply(update)
        if s.config.liveAssist.pointsToCoverOn { for line in newlyFinal { s.points.add(line) } }
        if var matcher = s.matcher {
            for line in newlyFinal { _ = matcher.feed(line) }
            s.matcher = matcher
            model.cards = matcher.shown
        }
        model.show(s.feed)
        refreshCoach(s)
    }

    private func transcriberEnded(session id: UUID, stats: LiveTranscriber.Stats) {
        guard let s = session, s.id == id, !s.stopFlag.isSet else { return }
        model.isLive = false
        if stats.stoppedAfterFailures {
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
        if let s = session { stopLiveAudio(s) }
    }

    /// The audio side of live assist ends but the session (panel, notice) stays: stop the pipe and clear the
    /// recorder's live sink so the recorder stops copying into the ring.
    private func stopLiveAudio(_ s: Session) {
        stopCoach()
        s.pipe?.stop()
        if #available(macOS 14.4, *) { (s.recorder as? MeetingRecorder)?.setLiveSink(nil) }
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
        if la.pointsToCoverOn {
            let typed = quickNotePoints()
            if typed != s.points.points { s.points.setPoints(typed) }
            let keys = s.points.heardKeys
            if keys != s.pointsShown { s.pointsShown = keys; onPointsHeard(keys) }
        }
        guard la.openQuestionOn || la.talkBalanceOn else { return }
        let lines = s.feed.log.lines
        let tentative: (LiveTranscriptLine) -> Bool = { s.feed.isTentative($0) }
        let now = max(s.pipe?.seconds ?? 0, s.feed.log.lastEnd ?? 0)
        if la.openQuestionOn {
            let label = LiveOpenQuestion.current(lines: lines, now: now, isTentative: tentative)?.label
            if label != model.openQuestion { model.openQuestion = label }
        }
        if la.talkBalanceOn {
            let reading = s.balance.reading(lines: lines, isTentative: tentative, now: now,
                                            monologueLimit: Double(la.monologueSeconds))
            if reading?.text != model.talkBalance { model.talkBalance = reading?.text }
            let over = reading?.isOver ?? false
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

    // MARK: Catch me up and Ask

    private func checkModelRoute(_ s: Session) {
        let config = s.config, id = s.id
        Task { [weak self] in
            let why = await LiveAssistRoute.endpointReason(config)
            guard let self, self.session?.id == id else { return }
            self.model.modelReason = why
        }
    }

    private var pipelineBusy: Bool { AutomationHub.shared.controller?.isScanning ?? false }

    private func submit(_ request: LiveRequest) {
        guard session != nil else { return }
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
        let log = s.feed.log
        let now = s.pipe?.seconds ?? (log.lastEnd ?? 0)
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
            case (.model(let m, let ctx), .catchUp):
                catchUp = await LiveCatchUp.run(log: log, now: now, minutes: config.liveAssist.catchUpMinutes,
                                                language: nil, contextSize: ctx, model: m)
            case (.model(let m, let ctx), .ask(let q)):
                ask = await LiveAsk.run(question: q, log: log, now: now, language: nil, contextSize: ctx, model: m)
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
