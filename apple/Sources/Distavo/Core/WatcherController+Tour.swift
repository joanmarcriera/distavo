import AppKit
import DistavoCore

// App tour (docs/app-tour.md). What the tour says and which part a launch shows is decided by `TourCatalog` and
// `TourPlanner` (DistavoCore); this file reads the running version and two UserDefaults values, opens the window and
// maps a step's `TourAction` onto the windows that already exist.
//
// State is window chrome, so it is UserDefaults, never a Config key: `tour.lastSeenVersion` (the version the tour was
// last shown for) and `tour.showAfterUpdates` (default true; the checkbox in the what's-new window).
//
// Rules for the launch decision:
//  * `lastSeenVersion` is written when the window for that plan is first shown, so a crash or a closed window never
//    brings it back at every launch; it is also written at a launch where the plan is `.nothing` (never lowered:
//    a downgrade keeps the higher number).
//  * The what's-new window does not open while a recording runs or starts (`capture.ownerBusy`), and then nothing is
//    written, so the next launch shows it. The full tour has no such guard: it is an ordinary window, and a first run
//    that skipped it would never get it back (a "pending" flag would only add state for a case that cannot happen
//    in practice: nobody is recording in the first second of their first launch).
//  * In a test home (`DISTAVO_TEST_HOME`, honoured by DEBUG builds of DistavoCore only) the tour writes nothing to
//    UserDefaults, which a test home does not redirect: not the last-seen version, and the "Show what's new" checkbox
//    is held in memory. ONE exception: "Show Me" on a Settings step still writes `settings.selectedPane`, because the
//    Settings window keeps its selected pane only in that `@AppStorage` key and has no other way to be told which pane
//    to show (clicking a pane in Settings writes the same key, test home or not). The launch decision runs only when
//    `DISTAVO_TEST_TOUR_LAST_SEEN=<version | none>` is set. `DISTAVO_TEST_TOUR_CURRENT=<version>` replaces the running
//    version there (a development build is not yet at the version whose steps a check wants to see).
extension WatcherController {

    static let tourLastSeenKey = "tour.lastSeenVersion"
    static let tourShowAfterUpdatesKey = "tour.showAfterUpdates"

    // MARK: Inputs

    static var tourEdition: TourEdition {
        #if EDITION_APPSTORE
        return .appStore
        #elseif EDITION_SETAPP
        return .setapp
        #else
        return .direct
        #endif
    }

    /// The data is a test home (as `scheduleInTestHome`; only a DEBUG build of DistavoCore redirects `Config.homeDir`).
    private var tourInTestHome: Bool {
        Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    private var tourCurrentVersion: String? {
        if tourInTestHome, let forced = ProcessInfo.processInfo.environment["DISTAVO_TEST_TOUR_CURRENT"], !forced.isEmpty {
            return forced
        }
        return Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
    }

    private var tourShowAfterUpdates: Bool {
        UserDefaults.standard.object(forKey: Self.tourShowAfterUpdatesKey) as? Bool ?? true
    }

    /// Wires the window's model before it is shown: the Show Me / full-tour buttons, and the checkbox (read from
    /// UserDefaults; written back only outside a test home). A tour that is already open keeps its checkbox.
    private func prepareTourWindow() {
        let model = TourWindowController.shared.model
        defer {
            if tourInTestHome, let id = ProcessInfo.processInfo.environment["DISTAVO_TEST_TOUR_STEP"] {
                DispatchQueue.main.async {   // after `show` has configured the steps
                    model.go(toStepID: id)
                    // `DISTAVO_TEST_TOUR_SHOWME=1`: press that step's Show Me too, a second later.
                    if ProcessInfo.processInfo.environment["DISTAVO_TEST_TOUR_SHOWME"] == "1", let step = model.current {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.performTourAction(step.action) }
                    }
                }
            }
        }
        model.onShowMe = { [weak self] in self?.performTourAction($0) }
        model.onTakeFullTour = { [weak self] in self?.showTour() }
        if !TourWindowController.shared.isOpen {
            model.loadChoice(stored: tourShowAfterUpdates, persists: !tourInTestHome)
        }
    }

    // MARK: Opening

    /// Help > Take the Tour.
    func showTour() {
        prepareTourWindow()
        TourWindowController.shared.show(kind: .full,
                                         steps: TourPlanner.onDemandFull(edition: Self.tourEdition, recorderAvailable: MeetingCaptureController.isSupported),
                                         version: tourCurrentVersion ?? "")
    }

    /// Help > What's New in This Version: the window also opens (with a line and a button) when there is nothing.
    func showWhatsNew() {
        prepareTourWindow()
        TourWindowController.shared.show(kind: .whatsNew,
                                         steps: TourPlanner.onDemandWhatsNew(current: tourCurrentVersion, edition: Self.tourEdition,
                                                                             recorderAvailable: MeetingCaptureController.isSupported),
                                         version: tourCurrentVersion ?? "")
    }

    // MARK: Launch

    /// The launch decision, from `LaunchPlanner` (DistavoCore), which is the only place that decides which windows a
    /// launch opens. `didOnboard` is the value `init` computed before the onboarded key was written.
    func launchPlan(didOnboard: Bool) -> LaunchPlan {
        LaunchPlanner.plan(didOnboard: didOnboard,
                           journeyShown: UserDefaults.standard.bool(forKey: Self.setupJourneyShownKey),
                           inTestHome: tourInTestHome,
                           current: tourCurrentVersion,
                           lastSeen: UserDefaults.standard.string(forKey: Self.tourLastSeenKey),
                           showAfterUpdates: tourShowAfterUpdates, edition: Self.tourEdition,
                           recorderAvailable: MeetingCaptureController.isSupported,
                           testLastSeen: ProcessInfo.processInfo.environment["DISTAVO_TEST_TOUR_LAST_SEEN"])
    }

    /// Called once from `runAfterLaunch`, after the first-run Settings window and welcome notification (so the tour
    /// is the window in front), with the tour half of `launchPlan`.
    func showTourAtLaunch(_ plan: TourPlan) {
        let current = tourCurrentVersion
        switch plan {
        case .nothing:
            // Remember where we are, but never lower it: a downgrade keeps the newer number.
            let stored = UserDefaults.standard.string(forKey: Self.tourLastSeenKey)
            if let now = TourVersion(current), TourVersion(stored).map({ $0 < now }) ?? true {
                markTourSeen(current)
            }
        case .full(let steps):
            present(.full, steps: steps, current: current)
        case .whatsNew(let steps):
            guard !capture.ownerBusy else { return }
            present(.whatsNew, steps: steps, current: current)
        }
    }

    private func present(_ kind: TourModel.Kind, steps: [TourStep], current: String?) {
        prepareTourWindow()
        TourWindowController.shared.show(kind: kind, steps: steps, version: current ?? "")
        markTourSeen(current)
    }

    private func markTourSeen(_ version: String?) {
        guard !tourInTestHome, let version, TourVersion(version) != nil else { return }
        UserDefaults.standard.set(version, forKey: Self.tourLastSeenKey)
    }

    // MARK: Show Me

    /// What a step's button opens. A pane is chosen through the remembered selection the Settings window reads.
    func performTourAction(_ action: TourAction) {
        defer {
            // Once the opened window exists: move the tour beside it so it covers nothing.
            // `.transcript` places the tour itself, after its scan has opened a window.
            if action != .none, action != .transcript { DispatchQueue.main.async { TourWindowController.shared.placeBeside() } }
        }
        switch action {
        case .none: break
        case .settings(let pane, let anchor):
            UserDefaults.standard.set(pane.rawValue, forKey: "settings.selectedPane")
            showSettings()
            // Lands ON the section: scrolled to and highlighted once the pane is drawn (SettingsView, TourSection).
            if let anchor { SettingsTourFocus.shared.focus(anchor) }
        case .notes: showNotes()
        case .transcript: showTranscriptForTour()
        case .queue: showProcessingQueue()
        case .voices:
            #if !EDITION_APPSTORE
            showVoices()
            #endif
        case .setup: showSetup()
        case .todaysMeetings: showTodaysMeetings()
        case .recordingsFolder: openRecordingsFolder()
        case .notesFolder: openNotesFolder()
        }
    }

    /// Show Me on the speaker-colours step: the transcript of one of the newest notes that has one (`TourTranscriptTarget`),
    /// with a short pointer in the window; with none, the Notes window. The folders are read off the main actor, as the
    /// Notes window does, and the tour moves beside whichever window opened.
    private func showTranscriptForTour() {
        let (notes, work) = notesFolders
        // What the transcript window showed when Show Me was pressed: a transcript the owner opened while the folders
        // were read is theirs, and the tour's pick must not replace it.
        let shownAtPress = TranscriptWindowController.shared.openBase
        Task { @MainActor [weak self] in
            let rows = await Task.detached(priority: .userInitiated) {
                NotesLibrary.scan(notesDir: notes, workDir: work)
            }.value
            guard let self else { return }
            guard TranscriptWindowController.shared.openBase == shownAtPress else {
                TourWindowController.shared.placeBeside()
                return
            }
            if let base = TourTranscriptTarget.pick(rows: rows) {
                self.showTranscriptViewer(base: base, fromTour: true)
            } else {
                self.showNotes()
            }
            DispatchQueue.main.async { TourWindowController.shared.placeBeside() }
        }
    }
}
