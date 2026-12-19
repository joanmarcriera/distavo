import AppKit
import DistavoCore

// Setup journey (docs/setup-journey.md). What the pieces are, what each one changes and when the journey is shown is
// decided by `SetupJourney` (DistavoCore); this file reads two UserDefaults values, opens the window and saves the
// config it returns through the same `applyConfig` the Settings window uses.
//
// State is window chrome, so UserDefaults, never a Config key: `setup.journeyShown` (the automatic first-run showing
// happened) next to the existing `distavo.didOnboard`.
//
//  * First launch (`LaunchPlanner` says `.journey`): the journey is shown
//    INSTEAD of the Settings window; when it closes, the tour decision runs (`showTourAtLaunch`). Skip All or
//    closing it saves nothing. Its final screen has an "Open Settings…" button.
//  * Help > Set Up Distavo… reopens it for anyone, with the current config as the starting ticks.
//  * In a test home (`DISTAVO_TEST_HOME`, DEBUG builds of DistavoCore only) it is never shown by itself and writes
//    nothing to UserDefaults, which a test home does not redirect; `DISTAVO_TEST_OPEN=setup` opens it. Saving a
//    choice writes the test home's config, never the real one.
extension WatcherController {

    static let setupJourneyShownKey = "setup.journeyShown"

    private var setupInTestHome: Bool {
        Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    private var setupMac: SetupMac { .thisMac(recorderAvailable: MeetingCaptureController.isSupported) }

    /// Help > Set Up Distavo… (and the tour step's Show Me, and the first launch). `onClose` runs once when it closes.
    func showSetup(firstRun: Bool = false, onClose: (() -> Void)? = nil) {
        let model = SetupWindowController.shared.model ?? SetupModel(edition: Self.tourEdition, mac: setupMac)
        if !SetupWindowController.shared.isOpen {
            model.liveConfig = { [weak self] in self?.config ?? Config() }
            model.save = { [weak self] in self?.applyConfig($0) }
            model.openSettings = { [weak self] in self?.showSettings() }
            model.open(firstRun: firstRun)
        }
        SetupWindowController.shared.show(model: model, onClose: onClose)
    }

    /// First launch only, when `LaunchPlanner` said `.journey`: shows it in place of the Settings window (the caller
    /// starts the tour decision from `onClose`). `setup.journeyShown` is written here, never in a test home.
    func showSetupAtFirstLaunch(onClose: @escaping () -> Void) {
        if !setupInTestHome { UserDefaults.standard.set(true, forKey: Self.setupJourneyShownKey) }
        showSetup(firstRun: true, onClose: onClose)
    }

    /// `distavo.didOnboard`: window chrome in UserDefaults, which a test home does not redirect, so a launch on a copy
    /// of the data never writes it.
    func markOnboarded() {
        guard !setupInTestHome else { return }
        UserDefaults.standard.set(true, forKey: Self.onboardedKey)
    }
}
