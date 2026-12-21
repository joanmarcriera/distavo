import AppKit
import SwiftUI
import DistavoCore

/// What the setup journey window shows and does (docs/setup-journey.md). The pieces, the ticks' effect on the config
/// and the summary all come from `SetupJourney` (DistavoCore); this model holds the ticks and the screen, asks the
/// controller to save the Config `SetupJourney.apply` returns, and runs the two things that need macOS: the folder
/// chooser and, only when its button is pressed, the calendar permission prompt.
@MainActor
final class SetupModel: ObservableObject {
    enum Screen { case choose, done }

    let edition: TourEdition
    let mac: SetupMac
    /// A first launch: the intro says so, and Skip All is the same as closing.
    private(set) var firstRun = false

    @Published var choices = SetupChoices()
    @Published private(set) var screen: Screen = .choose
    @Published private(set) var summary = SetupSummary(switchedOn: [], switchedOff: [], waitingForFolder: [])
    @Published private(set) var calendarAccess: CalendarAccess = .notDetermined

    /// The ticks as the live config had them when the window opened, and again after each save: what "unticked"
    /// is measured against (`SetupJourney.apply(choices:startingFrom:)`).
    private var baseline = SetupChoices()

    var liveConfig: () -> Config = { Config() }
    var save: (Config) -> Void = { _ in }
    var openSettings: () -> Void = {}
    var onDone: () -> Void = {}

    init(edition: TourEdition, mac: SetupMac) {
        self.edition = edition
        self.mac = mac
    }

    var pieces: [SetupPiece] { SetupJourney.pieces(edition: edition, mac: mac) }

    /// Opens (or reopens) the journey from the live config: its ticks are what is on now.
    func open(firstRun: Bool) {
        self.firstRun = firstRun
        let config = liveConfig()
        // `baseline` is what is on now (what unticking is measured against). The ticks start there too, on a first run
        // as on a re-run: the recommended preset is only marked, never pre-ticked (docs/setup-journey.md).
        baseline = SetupJourney.initialChoices(from: config, edition: edition, mac: mac)
        choices = SetupJourney.startingChoices(config: config, edition: edition, mac: mac)
        pickedPreset = nil
        screen = .choose
        calendarAccess = EventKitCalendarProvider.shared.access   // reading the state never prompts
    }

    // MARK: Presets (they only pre-tick; nothing is applied until Continue)

    @Published private(set) var pickedPreset: SetupPresetID?

    var presets: [SetupPreset] { SetupJourney.presets(edition: edition, mac: mac) }
    var recommendedPreset: SetupPresetID { SetupJourney.recommendedPreset(for: mac) }
    var recommendationReason: String { SetupJourney.recommendationReason(for: mac) }

    /// The preset shown selected: the one last picked, while the ticks are still exactly its pieces.
    var selectedPreset: SetupPresetID? {
        guard let id = pickedPreset, let p = presets.first(where: { $0.id == id }), Set(p.pieces) == choices.chosen else { return nil }
        return id
    }

    func pick(_ id: SetupPresetID) {
        choices = SetupJourney.choices(picking: id, from: choices, keeping: baseline.chosen, firstRun: firstRun, edition: edition, mac: mac)
        pickedPreset = id
    }

    // MARK: Ticks

    func isChosen(_ id: SetupPieceID) -> Bool { choices.chosen.contains(id) }

    func setChosen(_ id: SetupPieceID, _ on: Bool) {
        if on { choices.chosen.insert(id) } else { choices.chosen.remove(id) }
    }

    /// Why the chosen vault folder cannot be used; nil when fine.
    var folderProblem: String? { SetupJourney.folderProblem(choices: choices, config: liveConfig()) }

    // MARK: Buttons

    /// The Obsidian folder chooser (the same panel Settings uses).
    func chooseVaultFolder() {
        if let url = SandboxFolders.chooseVault() { choices.vaultFolder = url.path }
    }

    /// Calendar access, asked for only here: the button's action, never the screen being shown.
    func allowCalendarAccess() {
        Task { calendarAccess = await EventKitCalendarProvider.shared.requestAccess() }
    }

    func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Continue: save what is ticked, then show what happened.
    func continueTapped() {
        // Obsidian wanted but no folder yet: ask for it now, once per press (the journey never invents a folder).
        if isChosen(.obsidian), choices.vaultFolder.trimmingCharacters(in: .whitespaces).isEmpty,
           !liveConfig().notes.hasVault, pieces.contains(where: { $0.id == .obsidian }) {
            chooseVaultFolder()
        }
        let before = liveConfig()
        let after = SetupJourney.apply(choices: choices, startingFrom: baseline, to: before, edition: edition, mac: mac)
        if after != before {
            if before.notes.hasVault, !after.notes.hasVault { SandboxFolders.clearVault() }
            save(after)
        }
        let now = liveConfig()
        summary = SetupJourney.summary(before: before, after: now, choices: choices, edition: edition, mac: mac)
        baseline = SetupJourney.initialChoices(from: now, edition: edition, mac: mac)
        screen = .done
    }

    func back() { screen = .choose }
}
