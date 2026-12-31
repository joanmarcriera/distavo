import AppKit
import DistavoCore

/// Entry points shared by App Intents, the Finder Service and the `distavo://`
/// URL scheme (#2953). Everything runs in the app process and goes through the
/// one `WatcherController`, so there is never a second pipeline: queued files
/// land in the watched recordings folder and the controller's single-flight
/// `scanOnce()` picks them up.
///
/// Sandbox (App Store): `config.recordingsDir` / `notesDir` already point at the
/// user-granted, security-scoped bookmark folders (`SandboxFolders`), whose scope
/// is open for the app's lifetime, so writing into / reading from them works the
/// same in all three editions. Files handed over by Shortcuts or Services are
/// only readable for the duration of the call, so they are COPIED (off the main
/// thread: videos can be GBs) and the original URL is never kept.

/// Errors surfaced to Shortcuts / the Services menu.
enum AutomationError: Error, CustomLocalizedStringResourceConvertible {
    case appNotReady
    case unsupportedFile(String)
    case notAFile(String)
    case emptyFile(String)
    case unreadableFile
    case copyFailed(String)
    case noNotes
    case recordingUnsupported
    case alreadyRecording
    case notRecording
    case recordingFailed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .appNotReady: return "Distavo is still starting. Try again in a moment."
        case .unsupportedFile(let n): return "Distavo cannot transcribe \"\(n)\". Use an audio or video file."
        case .notAFile(let n): return "\"\(n)\" is not a file (folders are not supported)."
        case .emptyFile(let n): return "\"\(n)\" is empty."
        case .unreadableFile: return "Distavo could not read that file."
        case .copyFailed(let m): return "Could not add the file to the recordings folder: \(m)"
        case .noNotes: return "There are no notes yet."
        case .recordingUnsupported: return "Recording needs macOS 14.4 or later."
        case .alreadyRecording: return "A recording is already running."
        case .notRecording: return "No recording is running."
        case .recordingFailed: return "Recording could not start. Check Distavo's permissions."
        }
    }
}

/// Gives intents (which are created by the system, not by us) access to the
/// app's controller. Set once from `DistavoApp.init`.
@MainActor
final class AutomationHub {
    static let shared = AutomationHub()
    weak var controller: WatcherController?
    /// A "start recording?" alert is on screen: further link requests are dropped.
    var recordPromptShowing = false
    /// Repeat limiter for URL-triggered commands.
    var throttle = CommandThrottle(interval: 5)
    let notifier = Notifier()

    func requireController() throws -> WatcherController {
        guard let c = controller else { throw AutomationError.appNotReady }
        return c
    }
}

/// A validated copy job, prepared on the main actor and executed off it.
private struct CopyJob: Sendable {
    let source: URL?
    let data: Data?
    let dest: URL
    let temp: URL
}

@MainActor
extension WatcherController {

    /// Validate, name and copy a file into the recordings folder (atomically via
    /// a `.distavo-copy` temp, never overwriting), then kick a scan. The copy runs
    /// on a background task. Returns the queued file name. A file already inside
    /// the recordings folder is not duplicated, only scanned.
    /// `releaseScope`: stop security-scoped access on `source` when done (the
    /// caller started it).
    func queueForTranscription(source: URL?, data: Data?, name: String,
                               releaseScope: Bool = false) async throws -> String {
        defer { if releaseScope { source?.stopAccessingSecurityScopedResource() } }
        guard QueuedFile.isSupportedMedia(name) else { throw AutomationError.unsupportedFile(name) }
        let dir = Config.resolvePath(config.recordingsDir)
        let fm = FileManager.default

        if let source {
            // Resolve symlinks, require a non-empty regular file.
            let resolved = source.resolvingSymlinksInPath()
            let v = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            switch QueuedFile.sourceProblem(isRegularFile: v?.isRegularFile ?? false, size: v?.fileSize) {
            case .notRegularFile: throw AutomationError.notAFile(name)
            case .empty: throw AutomationError.emptyFile(name)
            case nil: break
            }
            if QueuedFile.isInside(resolved, folder: dir) {
                Task { await self.scanOnce() }
                return resolved.lastPathComponent
            }
        } else if (data?.isEmpty ?? true) {
            throw AutomationError.emptyFile(name)
        }

        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = QueuedFile.uniqueDestination(forName: name, in: dir) { fm.fileExists(atPath: $0.path) }
        let job = CopyJob(source: source?.resolvingSymlinksInPath(), data: data,
                          dest: dest, temp: QueuedFile.tempURL(for: dest))
        do {
            try await Task.detached(priority: .utility) { try Self.runCopy(job) }.value
        } catch let e as AutomationError {
            throw e
        } catch {
            throw AutomationError.copyFailed(error.localizedDescription)
        }
        Task { await self.scanOnce() }
        return dest.lastPathComponent
    }

    /// The blocking copy (background thread only).
    nonisolated private static func runCopy(_ job: CopyJob) throws {
        let fm = FileManager.default
        do {
            if let source = job.source {
                try fm.copyItem(at: source, to: job.temp)
            } else if let data = job.data {
                try data.write(to: job.temp)
            } else {
                throw AutomationError.unreadableFile
            }
            try fm.moveItem(at: job.temp, to: job.dest)
        } catch {
            try? fm.removeItem(at: job.temp)
            throw error
        }
    }

    /// Remove temp copies left by a crash mid-copy (called at launch).
    func removeStaleAutomationTemps() {
        let dir = Config.resolvePath(config.recordingsDir)
        Task.detached(priority: .utility) { QueuedFile.removeStaleTemps(in: dir) }
    }

    /// Newest note on disk (skips `.prev-` backups), if any.
    func latestNoteURL() -> URL? {
        DistavoState.newestNote(inNotesDir: Config.resolvePath(config.notesDir))
    }

    /// Run a parsed `distavo://` command. The URL carries no paths and none of
    /// these read, move or delete files or change settings; starting a recording
    /// is confirmed with the user first (Cancel is the default button).
    func perform(_ command: AutomationCommand) {
        let hub = AutomationHub.shared
        switch command {
        case .openLatestNote:
            if let note = latestNoteURL() { NSWorkspace.shared.open(note) }
        case .processNow:
            // scanOnce, not processNow(): the latter also clears .failed markers.
            guard hub.throttle.allow(.processNow, now: ProcessInfo.processInfo.systemUptime) else { return }
            Task { await self.scanOnce() }
        case .settings:
            showSettings()
        case .notes:
            showNotes()
        case .recordStop:
            capture.stopRecording()
        case .dayLog(let date):
            // Writes only the derived day-logs/<date>-day.md (DayLog); the date is already validated.
            // One throttle key for every date (a page cycling dates is throttled too), and only the past
            // year up to today, so a link cannot fill the folder with empty logs.
            guard hub.throttle.allow(.dayLog(date: nil), now: ProcessInfo.processInfo.systemUptime),
                  DayLog.allowedFromLink(isoDate: date, today: Date(), timeZone: .current) else { return }
            writeDayLog(isoDate: date, fromLink: true)   // a link never rewrites an existing log
        case .recordStart:
            guard MeetingCaptureController.isSupported, !capture.isRecording,
                  !hub.recordPromptShowing else { return }
            hub.recordPromptShowing = true
            defer { hub.recordPromptShowing = false }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Start recording?"
            alert.informativeText = "A link asked Distavo to record your microphone and the audio playing on this Mac. Only continue if you started this yourself."
            // The first button is the default (Return) and a button titled
            // "Cancel" also answers Escape: a stray key press never starts a recording.
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Start recording")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            // State may have changed while the alert was up.
            guard !capture.isRecording else { return }
            Task { _ = await self.capture.startRecording() }
        }
    }
}

/// App delegate: receives `distavo://` URLs and hosts the Finder Service.
final class AutomationAppDelegate: NSObject, NSApplicationDelegate {

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        Task { @MainActor in AutomationHub.shared.controller?.removeStaleAutomationTemps() }
        // Testing on a copy of the data: `DISTAVO_TEST_OPEN=voices,settings,queue` opens those windows at
        // launch, so a check of them never goes through the menu-bar icon (the installed Distavo has one too).
        // Only when the data is a test home, which only a DEBUG build of DistavoCore honours (`Config.homeDir`;
        // the app target has no DEBUG condition of its own): a Release build never takes this branch.
        if Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path {
            let wanted = Set((ProcessInfo.processInfo.environment["DISTAVO_TEST_OPEN"] ?? "").split(separator: ",").map(String.init))
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let controller = AutomationHub.shared.controller else { return }
                if wanted.contains("settings") { controller.showSettings() }
                if wanted.contains("queue") { controller.showProcessingQueue() }
                // `today`: the Today's Meetings window (scheduled recording); events from DISTAVO_TEST_SCHEDULE=<json>.
                if wanted.contains("today") { controller.showTodaysMeetings() }
                // `tour` / `whatsnew`: the app tour's full tour and its what's-new window (docs/app-tour.md).
                // `daymap`: the day map. With DISTAVO_TEST_DAYMAP_LEVELS and DISTAVO_TEST_DAYMAP_TAKE the proposal for that
                // held-back take (`offerDayMapForTest`); DISTAVO_TEST_DAYMAP_ANSWER=cut presses "Cut and Save" after 5 s.
                // Without them, the day window of the last cut day.
                if wanted.contains("daymap") {
                    if controller.capture.offerDayMapForTest() {
                        if ProcessInfo.processInfo.environment["DISTAVO_TEST_DAYMAP_ANSWER"] == "cut" {
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            controller.dayMapRuntime.model.cutAndSave()
                        }
                    } else { controller.showDayMap() }
                }
                #if EDITION_DIRECT
                // `dayboard`: the day board (needs `cockpit.day_board` on in the test home's config).
                if wanted.contains("dayboard") { controller.showDayBoard() }
                #endif
                #if UNLOCK_ENABLED
                // `unlock`: the sheet about waiting notes (docs/unlock-design.md).
                if wanted.contains("unlock") { controller.showWaitingNotes() }
                #endif
                if wanted.contains("tour") { controller.showTour() }
                if wanted.contains("whatsnew") { controller.showWhatsNew() }
                // `setup`: the setup journey (docs/setup-journey.md); it saves into the test home's config only.
                // `DISTAVO_TEST_SETUP_FIRSTRUN=1` opens it as on a first launch (nothing pre-ticked, intro of a first run).
                if wanted.contains("setup") { controller.showSetup(firstRun: ProcessInfo.processInfo.environment["DISTAVO_TEST_SETUP_FIRSTRUN"] == "1") }
                // `live`: the Live Assist panel; with DISTAVO_TEST_LIVE_AUDIO=<wav> it is fed from that file (DEBUG only).
                if wanted.contains("live") { controller.capture.liveAssist.openForTest() }
                // DISTAVO_TEST_LIVE_STEPS="20:menu,45:off,60:on" (with `record` or `day`): at those seconds, click the
                // menu's "Live Assist…", or save Settings with the master switch off / on (docs/live-assist.md).
                let liveSteps = ProcessInfo.processInfo.environment["DISTAVO_TEST_LIVE_STEPS"] ?? ""
                if TestTape.shared != nil, !liveSteps.isEmpty { Self.runLiveSteps(liveSteps, on: controller) }
                // `record`: an ordinary recording from DISTAVO_TEST_CAPTURE_AUDIO (`TestTape`; never without it, so
                // never from a real microphone); DISTAVO_TEST_STOP_AFTER=<seconds> presses Stop.
                if wanted.contains("record"), TestTape.shared != nil {
                    controller.capture.toggle()
                    if let after = ProcessInfo.processInfo.environment["DISTAVO_TEST_STOP_AFTER"].flatMap(Double.init) {
                        try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                        controller.capture.toggle()
                    }
                }
                #if EDITION_DIRECT
                // `day`: a day recording from DISTAVO_TEST_CAPTURE_AUDIO (`TestTape`; never without it, so never
                // from a real microphone) with Live Assist open; DISTAVO_TEST_STOP_AFTER=<seconds> presses Stop.
                if wanted.contains("day"), TestTape.shared != nil {
                    controller.capture.startDay(.untilStopped)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if liveSteps.isEmpty { controller.capture.liveAssist.showPanel() }
                    if let after = ProcessInfo.processInfo.environment["DISTAVO_TEST_STOP_AFTER"].flatMap(Double.init) {
                        try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                        controller.capture.toggle()
                    }
                }
                #endif
                #if !EDITION_APPSTORE
                if wanted.contains("voices") { controller.showVoices() }
                #endif
            }
        }
    }

    /// The test home's scripted Live Assist actions (`DISTAVO_TEST_LIVE_STEPS`).
    @MainActor
    private static func runLiveSteps(_ steps: String, on controller: WatcherController) {
        for step in steps.split(separator: ",") {
            let part = step.split(separator: ":").map(String.init)
            guard part.count == 2, let after = Double(part[0]) else { continue }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                controller.log("Test step: live assist \(part[1])")
                if part[1] == "menu" { controller.capture.showLiveAssist(); return }
                var config = controller.config
                config.liveAssist.enabled = part[1] == "on"
                controller.applyConfig(config)
            }
        }
    }

    /// Unsaved transcript edits (Vikunja #2951): ask Save / Discard / Cancel; no
    /// transcript window with edits = quit as before.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { TranscriptWindowController.shared.confirmTerminate() ? .terminateNow : .terminateCancel }
    }

    /// A normal quit is not a crash (#6759): clear the in-flight `.processing` marker so the next launch does
    /// not set that recording aside.
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AutomationHub.shared.controller?.capture.stopForQuit()   // a recording in progress is saved, not left for recovery
            AutomationHub.shared.controller?.clearMarkersOnQuit()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            guard let command = AutomationCommand.parse(url) else {
                // Unknown or malformed: ignore, but leave a trace (truncated).
                NSLog("Distavo: ignored unknown URL command (%@)", String(url.absoluteString.prefix(80)))
                continue
            }
            Task { @MainActor in AutomationHub.shared.controller?.perform(command) }
        }
    }

    /// Finder Service "Transcribe with Distavo" (NSMessage `transcribeFiles`).
    /// Pasteboard URLs are read synchronously and security-scoped access started
    /// here (it is only guaranteed during this call); the actual copy happens on
    /// a background task so a multi-GB video never blocks the menu bar, with a
    /// notification on completion or failure.
    @objc func transcribeFiles(_ pboard: NSPasteboard, userData: String,
                               error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self],
                                       options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let scoped = urls.map { ($0, $0.startAccessingSecurityScopedResource()) }
        let ready: Bool = MainActor.assumeIsolated { AutomationHub.shared.controller != nil }
        guard ready, !urls.isEmpty else {
            for (u, s) in scoped where s { u.stopAccessingSecurityScopedResource() }
            error.pointee = (ready ? "No audio or video files selected."
                                   : "Distavo is still starting. Try again in a moment.") as NSString
            return
        }
        Task { @MainActor in
            guard let controller = AutomationHub.shared.controller else { return }
            let notifier = AutomationHub.shared.notifier
            var queued: [String] = []
            for (url, s) in scoped {
                do {
                    queued.append(try await controller.queueForTranscription(
                        source: url, data: nil, name: url.lastPathComponent, releaseScope: s))
                } catch {
                    notifier.notify(title: "Could not queue \(url.lastPathComponent)",
                                    body: String(localized: (error as? AutomationError)?.localizedStringResource
                                                 ?? "The file could not be copied."))
                }
            }
            if !queued.isEmpty {
                notifier.notify(title: "Queued for transcription",
                                body: queued.joined(separator: ", "))
            }
        }
    }
}
