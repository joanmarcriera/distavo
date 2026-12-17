import AppKit
import DistavoCore

// Scheduled recording, app half (docs/scheduled-recording.md; Vikunja #4004-#4008). Everything decided here is
// DistavoCore's: which meetings (`MeetingSchedule.candidates`), the digest and the reminder/auto-start rules
// (`ScheduleTicker` over `MeetingDigest` and `MeetingReminderPolicy`), the window's choices
// (`MeetingSchedule.applying`). This file keeps a light tick running while `schedule.enabled`, feeds it the
// events from EventKit (`ScheduleEventProvider`, read-only, never asks for permission), and renders the
// effects: a notification, or a start through the recorder's existing entry points.
//
// Inert while `schedule.enabled` is false (the default, also for fresh installs): no timer, no calendar read, no
// notification, no menu item. Calendar titles are untrusted: only `RecordCandidate.safeTitle` is ever shown, and
// nothing here puts a title in a prompt. An automatic start is always announced and says how to stop.

/// State of the schedule tick that an extension cannot hold itself (one instance, `WatcherController.scheduleRuntime`).
@MainActor
final class ScheduleRuntime {
    var notifier: Notifier?
    var timer: Timer?
    var ticker = ScheduleTicker()
    let model = TodaysMeetingsModel()
    /// Today's candidates as the last tick saw them; the window's choices are resolved against these.
    var candidates: [RecordCandidate] = []
    var prunedDay: String?
    /// The recording the schedule started (automatic start, the reminder's Record button or the menu line), with its
    /// occurrence: what the `ask_at_end` rule needs. Dropped when that recording ends by any route.
    var run: ScheduledRecordingEnd?
    /// The meeting for the menu line "Now: <title> - Record" (`ScheduleTicker.menuItem`), as the last tick saw it.
    var menuNow: RecordCandidate?
    /// `DISTAVO_TEST_SCHEDULE`: relative times in the file count from the first read, not from every tick.
    var testAnchor: Date?
    static let tickerKey = "schedule.ticker"          // UserDefaults: window/runtime state, not behaviour
    static let tickSeconds: TimeInterval = 30
}

extension WatcherController {

    /// The menu shows "Today's Meetings…" only while the feature is on (and the recorder exists on this Mac).
    var scheduleMenuVisible: Bool { MeetingCaptureController.isSupported && config.schedule.enabled }

    /// The meeting on now that was reminded (or could only be shown here: notifications not allowed) and is not being
    /// recorded: the menu line "Now: <title> - Record". nil while the feature is off.
    var scheduleMenuNow: RecordCandidate? { scheduleMenuVisible ? scheduleRuntime.menuNow : nil }

    /// Start or stop the tick to match Settings. Call at launch and after every config change; idempotent.
    func configureSchedule() {
        let rt = scheduleRuntime
        objectWillChange.send()   // the menu item follows the switch
        if scheduleMenuVisible {
            guard rt.timer == nil else { return }
            if !scheduleInTestHome, let data = UserDefaults.standard.data(forKey: ScheduleRuntime.tickerKey),
               let saved = try? JSONDecoder().decode(ScheduleTicker.self, from: data) { rt.ticker = saved }
            rt.model.onChoose = { [weak self] key, plan, always in self?.chooseSchedulePlan(key: key, plan: plan, always: always) }
            let t = Timer.scheduledTimer(withTimeInterval: ScheduleRuntime.tickSeconds, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleTick() }
            }
            t.tolerance = 5
            rt.timer = t
            // One banner per call: detection asks the schedule before it posts ITS banner (the offer and its menu
            // item are never withheld); true only for a reminder the schedule posted in the last 5 minutes.
            meetingDetection.holdBanner = { [weak self] in
                guard let self, self.scheduleMenuVisible else { return false }
                return self.scheduleRuntime.ticker.holdsBackDetectionBanner(candidates: self.scheduleRuntime.candidates, now: Date())
            }
            log("Scheduled recording on")
            // Not at once: at launch the notification permission may still be settling.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.scheduleTick()
            }
        } else if rt.timer != nil {
            rt.timer?.invalidate()
            rt.timer = nil
            rt.candidates = []
            rt.menuNow = nil
            endScheduledRun()   // withdraws a pending "still recording?" so an old Stop button can end nothing
            meetingDetection.holdBanner = nil
            rt.model.update(items: [], notice: nil)
            log("Scheduled recording off")
        }
    }

    /// Wire the notification buttons. Called once from `start()`, after `notifier.configure()`.
    func wireSchedule(notifier: Notifier) {
        scheduleRuntime.notifier = notifier
        notifier.onScheduleAction = { [weak self] action in
            switch action {
            case .record(let key): self?.recordScheduled(occurrence: key)
            case .openToday: self?.showTodaysMeetings()
            case .stopScheduled(let key): self?.stopScheduledFromQuestion(occurrence: key)
            case .keepScheduled(let key): self?.keepScheduledFromQuestion(occurrence: key)
            }
        }
        configureSchedule()
    }

    /// "Today's Meetings…": menu item and the digest notification.
    func showTodaysMeetings() {
        scheduleRefresh(now: Date())
        TodaysMeetingsWindowController.shared.show(model: scheduleRuntime.model)
    }

    // MARK: The tick

    private func scheduleTick() {
        guard scheduleMenuVisible else { return }   // inert: no permission query either while the feature is off
        Task { [weak self] in
            let allowed = await Notifier.notificationsAllowed()
            self?.scheduleTick(notificationsAllowed: allowed)
        }
    }

    private func scheduleTick(notificationsAllowed: Bool) {
        let rt = scheduleRuntime
        guard scheduleMenuVisible else { return }   // switched off while the permission was being read
        let now = Date()
        let today = MeetingDigest.dayKey(now, timeZone: .current)
        if rt.prunedDay != today {   // old per-occurrence choices must not grow the config forever
            rt.prunedDay = today
            let pruned = MeetingSchedule.pruningChoices(config.schedule, before: today)
            if pruned != config.schedule { saveSchedule(pruned) }
        }
        let candidates = scheduleCandidates(now: now)
        rt.candidates = candidates
        scheduleRefresh(now: now, candidates: candidates)

        let detection = config.meetingDetection.enabled
        let callActive = detection && CallEndStop.callActive(capturing: MeetingDetectionController.capturingBundleIDs(),
                                                             config: config.meetingDetection) == true
        var ticker = rt.ticker
        let effects = ticker.tick(.init(
            now: now, timeZone: .current, enabled: config.schedule.enabled, digestAtMinute: config.schedule.digestAtMinute,
            candidates: candidates, isRecording: scheduleRecorderBusy, isPaused: isPaused,
            detectionOn: detection, callActive: callActive,
            notificationsAllowed: notificationsAllowed, detectionOfferPending: meetingDetection.pendingOffer != nil))
        if ticker != rt.ticker {
            rt.ticker = ticker
            saveScheduleTicker()
        }
        let item = ticker.menuItem(candidates: candidates, now: now)
        if item != rt.menuNow {
            rt.menuNow = item
            if let item { log("Schedule: \(item.safeTitle) is offered in the menu (Now: Record)") }
            objectWillChange.send()   // the menu line follows
        }
        for effect in effects { render(effect, now: now) }
        scheduleEndTick(now: now, notificationsAllowed: notificationsAllowed)
    }

    private func render(_ effect: ScheduleTicker.Effect, now: Date) {
        let notifier = scheduleRuntime.notifier
        switch effect {
        case .digest(let text):
            log("Schedule digest shown: \(text)")
            notifier?.notifyScheduleDigest(title: "Today's meetings", body: text + ". Open the list to choose what to record.")
        case .remind(let c):
            log("Schedule reminder: \(c.safeTitle)")
            let when = now < c.start ? "starts in about a minute" : "starts now"
            notifier?.notifyScheduleReminder(title: "Distavo", body: "\(c.safeTitle) \(when). Record?", occurrence: c.occurrenceKey)
        case .start(let c):
            log("Schedule: starting the recording of \(c.safeTitle)")
            Task { [weak self] in
                guard let self else { return }
                let wasBusy = self.capture.recordingBusy
                if await self.capture.startRecording(automatic: true) {
                    if !wasBusy { self.claimScheduledRecording(c) }   // only a recording THIS start made is the schedule's
                    let ending = self.config.schedule.stopBehaviour == .askAtScheduledEnd
                        ? " You will be asked at the scheduled end whether it is still going."
                        : " A call stops it by itself about a minute after it ends."
                    self.postNotice(title: "Recording started: \(c.safeTitle)",
                                    body: "Distavo is recording this meeting automatically. To stop, choose Stop recording in the Distavo menu bar menu." + ending)
                } else {
                    // Not final and not retried as a start: the next tick asks instead (review of 5 Dec 2026).
                    self.log("Schedule: the recording of \(c.safeTitle) did not start; a reminder follows")
                    self.scheduleRuntime.ticker.startFailed(c.occurrenceKey)
                    self.saveScheduleTicker()
                }
            }
        }
    }

    // MARK: Starting by hand from the schedule, and the end of a scheduled recording

    /// The reminder's Record button. Starts like a detection offer (start-only) and, when this call really started the
    /// recording, remembers which occurrence it belongs to. A recording that was already running is not touched.
    func recordScheduled(occurrence key: String?) {
        let candidate = key.flatMap { k in scheduleRuntime.candidates.first { $0.occurrenceKey == k } }
        log("Meeting recording started from a schedule reminder")
        Task { [weak self] in
            guard let self else { return }
            let wasBusy = self.capture.recordingBusy
            guard await self.capture.startRecording(), !wasBusy else { return }
            self.claimScheduledRecording(candidate)
        }
    }

    /// The menu line "Now: <title> - Record". The line can be up to a tick old: a meeting that has ended since is
    /// not recorded from it.
    func recordScheduledFromMenu(occurrence key: String) {
        guard let c = scheduleRuntime.candidates.first(where: { $0.occurrenceKey == key }), Date() < c.scheduledEnd else {
            scheduleRuntime.menuNow = nil
            objectWillChange.send()
            return
        }
        recordScheduled(occurrence: key)
    }

    /// The schedule started the recording that is running: arm the call-end stop for it (`when_call_ends`) and keep its
    /// occurrence for the question at the scheduled end (`ask_at_end`). A recording started by hand is never claimed.
    /// Not claimed at all when no meeting is found for the occurrence or it is over (a stale reminder's Record button is
    /// a recording started by hand); the call-end stop is armed only for a meeting with a call link, and ignores the
    /// call apps that already held the microphone when this recording began (`ScheduledCallSignal`).
    private func claimScheduledRecording(_ candidate: RecordCandidate?) {
        let now = Date()
        endScheduledRun()
        guard ScheduledRecordingEnd.owns(candidate: candidate, now: now), let candidate else { return }
        if ScheduledRecordingEnd.armsCallEnd(candidate: candidate, now: now) { capture.markStartedBySchedule() }
        guard let started = capture.recordingStartedAt else { return }
        scheduleRuntime.run = ScheduledRecordingEnd(candidate: candidate, recordingStart: started)
    }

    /// Forget the scheduled recording and withdraw its question, so an old Stop button can never end a later recording.
    private func endScheduledRun() {
        let rt = scheduleRuntime
        if let run = rt.run { rt.notifier?.removeScheduleEndNotification(occurrence: run.occurrenceKey) }
        rt.run = nil
    }

    /// Each tick: the question at the scheduled end (`ask_at_end`). `when_call_ends` needs nothing here: the recorder's
    /// own once-a-second call-end stop is armed for the recording (`markStartedBySchedule`).
    private func scheduleEndTick(now: Date, notificationsAllowed: Bool) {
        let rt = scheduleRuntime
        guard var run = rt.run else { return }
        guard capture.recordingStartedAt == run.recordingStart else { endScheduledRun(); return }   // it ended, or another began
        let event = run.observe(now: now, behaviour: config.schedule.stopBehaviour)
        rt.run = run
        guard case .ask(let second) = event else { return }
        log("Schedule: \(run.safeTitle) was due to end; \(second ? "asking again" : "asking")")
        // Without notifications the question cannot be shown: the recording is in the menu (Stop) and stays as it is.
        guard notificationsAllowed else { return }
        rt.notifier?.notifyScheduleEnd(title: "Distavo", body: ScheduledRecordingEnd.askBody(safeTitle: run.safeTitle),
                                       occurrence: run.occurrenceKey)
    }

    /// "Stop" on the question: the normal stop path (the end-of-recording question follows), only if the recording that
    /// is running now is still the scheduled one this question was about.
    private func stopScheduledFromQuestion(occurrence key: String) {
        let rt = scheduleRuntime
        guard let run = rt.run, run.occurrenceKey == key, capture.recordingStartedAt == run.recordingStart else {
            rt.notifier?.removeScheduleEndNotification(occurrence: key)
            return
        }
        log("Schedule: \(run.safeTitle) stopped from the question at its scheduled end")
        endScheduledRun()
        capture.stopRecording()
    }

    /// "Keep Recording": nothing changes (the second question still comes once, 30 minutes after the first).
    private func keepScheduledFromQuestion(occurrence key: String) {
        log("Schedule: keeping the recording after its scheduled end")
        scheduleRuntime.notifier?.removeScheduleEndNotification(occurrence: key)
    }

    /// Recording, starting, the end-of-recording question open, or a day of day mode running (Direct edition).
    private var scheduleRecorderBusy: Bool {
        #if EDITION_DIRECT
        return capture.ownerBusy || capture.isRecordingDay
        #else
        return capture.ownerBusy
        #endif
    }

    private func saveScheduleTicker() {
        // UserDefaults is not redirected by a test home: a check must not mark the real day's digest as shown.
        guard !scheduleInTestHome, let data = try? JSONEncoder().encode(scheduleRuntime.ticker) else { return }
        UserDefaults.standard.set(data, forKey: ScheduleRuntime.tickerKey)
    }

    // MARK: Events, rows and choices

    /// Today's candidates: the test file in a test home, otherwise EventKit (nothing without permission).
    private func scheduleCandidates(now: Date) -> [RecordCandidate] {
        let events = scheduleTestEvents(now: now) ?? ScheduleEventProvider.todaysEvents(calendarIDs: config.calendar.calendars, now: now)
        return MeetingSchedule.candidates(events: events, config: config.schedule, day: now, timeZone: .current)
    }

    /// `DISTAVO_TEST_SCHEDULE=<json file>`: events without a calendar, only when the data is a test home (as
    /// `DISTAVO_TEST_OPEN`: `Config.homeDir` is only redirected by a DEBUG build of DistavoCore, so a Release
    /// build never takes this branch). Re-read every tick so a check can edit the file.
    private func scheduleTestEvents(now: Date) -> [ScheduleEvent]? {
        guard scheduleInTestHome,
              let path = ProcessInfo.processInfo.environment["DISTAVO_TEST_SCHEDULE"], !path.isEmpty,
              let data = FileManager.default.contents(atPath: path) else { return nil }
        let anchor = scheduleRuntime.testAnchor ?? now
        scheduleRuntime.testAnchor = anchor
        return ScheduleTestEvents.decode(data, now: anchor)
    }

    /// The data is a test home (`DISTAVO_TEST_HOME`, honoured by DEBUG builds of DistavoCore only).
    private var scheduleInTestHome: Bool {
        Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    /// Push the current rows into the window's model (cheap; also called when the window opens).
    private func scheduleRefresh(now: Date, candidates: [RecordCandidate]? = nil) {
        let cs = candidates ?? scheduleCandidates(now: now)
        scheduleRuntime.candidates = cs
        let items = MeetingDigest.rows(candidates: cs, now: now).map {
            TodaysMeetingsModel.Item(row: $0, isRecurring: MeetingSchedule.hasSeries(occurrenceKey: $0.occurrenceKey, candidates: cs))
        }
        var notice: String?
        if !config.schedule.enabled {
            notice = "Scheduled recording is off. Turn it on in Settings > Recording."
        } else if items.isEmpty, scheduleTestEvents(now: now) == nil, EventKitCalendarProvider.shared.access != .granted {
            notice = "Calendar access is not allowed. Allow it in Settings > Recording > Scheduled recording."
        }
        scheduleRuntime.model.update(items: items, notice: notice)
    }

    /// A choice made in the window. "Always" on a recurring meeting becomes a series rule.
    private func chooseSchedulePlan(key: String, plan: RecordPlan, always: Bool) {
        let updated = MeetingSchedule.applying(plan, always: always, occurrenceKey: key,
                                               candidates: scheduleRuntime.candidates, to: config.schedule)
        guard updated != config.schedule else { return }
        scheduleRuntime.ticker.planChanged(key)   // a choice made after a reminder counts again
        saveScheduleTicker()
        saveSchedule(updated)
        log("Schedule choice saved: \(plan.rawValue)\(always ? " (every occurrence)" : "")")
        scheduleRefresh(now: Date())
    }
}
