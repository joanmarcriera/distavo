import Foundation

// Setup journey (spec: docs/setup-journey.md; `SetupJourneyTests`). Pure: the optional pieces a new user can choose on
// the first launch (and anyone can choose again from Help > Set Up Distavo…), the exact config edit each one makes, and
// when the journey is shown. The app target (`apple/Sources/Distavo/Setup/`, `Core/WatcherController+Setup.swift`) only
// renders it, asks macOS for the one permission behind a button, and saves the Config this file returns.
//
// Rules:
//  1. Every piece is NOT chosen by default (`SetupChoices()` is empty). With no choice `apply` returns the config
//     unchanged, so a skipped journey saves byte-identical bytes (`SetupJourneyTests`).
//  2. A piece changes only the keys it declares in `configKeys` (a test diffs the encoded configs). The day board does
//     not also switch on "Heard today"; calendar titles do not also rename recordings.
//  3. A piece the edition does not ship is never listed and never touched (no voice profiles in the App Store edition:
//     they store biometric data; the day board window is Direct only). A piece this Mac cannot run is listed with its
//     reason (`canRunHere`, `unavailableReason`) and is never switched on.
//  4. The Obsidian vault copy needs a folder. The journey only records that it is wanted; `apply` sets
//     `notes.vault_dir` only when a folder was chosen and it is not inside the notes, recordings or work folders
//     (`VaultExport.conflict`, as Settings does). Wanted without a folder = nothing is on (`waitingForFolder`).
//  5. The calendar piece switches on `calendar.enabled` only. macOS is asked for calendar access when the user presses
//     `permissionButton`, never by showing the screen: that call lives in the app target behind the button.
//  6. Starting ticks come from the config (`initialChoices`). `apply(choices:startingFrom:)` switches ON what is ticked
//     and switches OFF only what was ticked at the start and is now unticked; anything else is left as it is, even if
//     Settings changed it while the window was open.
//  7. `shouldShow`: only for a never-onboarded install, once. An existing user is never shown it by itself.
//  8. Presets (`presets`, `recommendedPreset`, `choices(picking:)`) only PRE-TICK the checklist when the owner picks one;
//     `apply` is still what changes the config, on Continue. A preset lists only pieces the edition ships and this Mac
//     can run. Both a first run and a re-run START from the config (`startingChoices`): nothing is pre-ticked beyond what
//     is already on, the recommended preset is only marked as recommended, so Return on an untouched window changes
//     nothing (a first run must never switch on voiceprints or open a folder chooser by itself). Picking a preset on a
//     first run ticks its pieces plus what was already on (a second pick replaces the first); on a re-run it only ADDS
//     ticks. Either way a pick never unticks a piece that is on: the journey switches a piece off only when the owner
//     unticks that row in this window (rule 6). Obsidian still needs its folder and the calendar permission is still
//     asked for only by its button.

/// What the journey can switch on. Raw values are stable ids (tests, logs); order here is the order shown.
public enum SetupPieceID: String, CaseIterable, Sendable {
    case peoplePages, voices, calendar, meetingDetection, obsidian, dayBoard
}

/// What this Mac can run. The app passes `MeetingCaptureController.isSupported` for the recorder.
public struct SetupMac: Equatable, Sendable {
    public var appleSilicon: Bool
    public var recorderAvailable: Bool
    /// Physical memory, for the recommended preset only (no piece depends on it).
    public var memoryBytes: UInt64
    public init(appleSilicon: Bool, recorderAvailable: Bool, memoryBytes: UInt64 = 16 * 1024 * 1024 * 1024) {
        self.appleSilicon = appleSilicon; self.recorderAvailable = recorderAvailable; self.memoryBytes = memoryBytes
    }
    /// The hardware half of this Mac; `recorderAvailable` is the app's to say.
    public static func thisMac(recorderAvailable: Bool) -> SetupMac {
        SetupMac(appleSilicon: HardwareProbe.isAppleSilicon, recorderAvailable: recorderAvailable,
                 memoryBytes: HardwareProbe.physicalMemoryBytes)
    }
    /// Whole gigabytes, rounded to the nearest (a 16 GB Mac reports exactly 16 x 2^30 bytes).
    public var memoryGB: UInt64 { (memoryBytes + 512 * 1024 * 1024) / (1024 * 1024 * 1024) }
}

/// The four starting points. Raw values are stable ids; `allCases` is the order shown.
public enum SetupPresetID: String, CaseIterable, Sendable {
    case lightweight, meetings, projectTracking, everything
}

/// A named set of pieces and one sentence on who it is for. `pieces` lists only what the edition ships and this Mac can run.
public struct SetupPreset: Equatable, Identifiable, Sendable {
    public let id: SetupPresetID
    public let title: String
    public let whoFor: String
    public let pieces: [SetupPieceID]
}

/// The user's ticks, and the folder typed or chosen for the Obsidian piece.
public struct SetupChoices: Equatable, Sendable {
    public var chosen: Set<SetupPieceID>
    public var vaultFolder: String
    public init(chosen: Set<SetupPieceID> = [], vaultFolder: String = "") {
        self.chosen = chosen; self.vaultFolder = vaultFolder
    }
}

public struct SetupPiece: Equatable, Identifiable, Sendable {
    public let id: SetupPieceID
    public let title: String
    /// One plain sentence: what it does.
    public let what: String
    /// What it costs: a permission, a download, disk, or what it keeps.
    public let cost: String
    public let editions: Set<TourEdition>
    public let settingsPane: SettingsPane
    /// The section or control in that pane, as Settings names it.
    public let settingsControl: String
    /// The config keys `apply` changes when this piece is switched on (or off).
    public let configKeys: [String]
    /// The one piece with a macOS permission: a button that asks for it. Showing the screen asks nothing.
    public let permissionButton: String?
    public let needsFolder: Bool
    public let canRunHere: Bool
    public let unavailableReason: String?

    public var settingsPlace: String { "Settings > \(settingsPane.title) > \(settingsControl)" }
}

/// The closing screen: what changed and what is still waiting.
public struct SetupSummary: Equatable, Sendable {
    public var switchedOn: [SetupPiece]
    public var switchedOff: [SetupPiece]
    public var waitingForFolder: [SetupPiece]
    public var isEmpty: Bool { switchedOn.isEmpty && switchedOff.isEmpty && waitingForFolder.isEmpty }
    public init(switchedOn: [SetupPiece] = [], switchedOff: [SetupPiece] = [], waitingForFolder: [SetupPiece] = []) {
        self.switchedOn = switchedOn; self.switchedOff = switchedOff; self.waitingForFolder = waitingForFolder
    }
}

public enum SetupJourney {

    // MARK: The catalogue

    private struct Entry {
        let id: SetupPieceID, title: String, what: String, cost: String
        let editions: Set<TourEdition>
        let pane: SettingsPane, control: String
        let keys: [String]
        var permissionButton: String? = nil
        var needsFolder = false
    }

    private static let entries: [Entry] = [
        Entry(id: .peoplePages, title: "People pages",
              what: "After each note, Distavo keeps one Markdown page per person you have confirmed, in the people folder of your notes.",
              cost: "Writes small files in your notes folder. It needs no permission and nothing leaves this Mac.",
              editions: Set(TourEdition.allCases), pane: .notes, control: "Update my people pages after every note",
              keys: ["notes.refresh_people_pages"]),
        Entry(id: .voices, title: "Remembered voices",
              what: "Names the speakers in new notes by how their voice sounds, for the people you choose to remember.",
              cost: "Downloads a 13 MB voice model the first time it is used. A voiceprint is biometric data: it is kept only on this Mac and only for people you choose. Needs an Apple silicon Mac.",
              editions: [.direct, .setapp], pane: .transcription, control: "Recognise remembered voices",
              keys: ["transcribe.voice_profiles"]),
        Entry(id: .calendar, title: "Calendar titles",
              what: "Names a note after the calendar event that overlaps the recording and uses its attendees as the participants.",
              cost: "Distavo only reads your calendar. It asks macOS for calendar access only when you press the \u{201C}Allow calendar access\u{2026}\u{201D} button; showing this screen asks nothing. Until you allow it, notes keep their normal names.",
              editions: Set(TourEdition.allCases), pane: .notes, control: "Calendar",
              keys: ["calendar.enabled"], permissionButton: "Allow calendar access\u{2026}"),
        Entry(id: .meetingDetection, title: "Meeting detection",
              what: "Offers to record when a call app such as Zoom or Teams starts using the microphone.",
              cost: "Shows a notification with Record and Not now. It reads only which apps are running and using the microphone, and nothing is recorded until you click Record. Needs macOS 14.4 or later.",
              editions: Set(TourEdition.allCases), pane: .recording, control: "Meeting detection",
              keys: ["meeting_detection.enabled"]),
        Entry(id: .obsidian, title: "Obsidian vault copy",
              what: "Puts a second copy of every finished note in a folder you choose, such as an Obsidian vault.",
              cost: "Needs a folder, which you choose here; nothing is copied until you do. Uses a little disk space. Switch on frontmatter in Settings > Notes if you want Obsidian properties.",
              editions: Set(TourEdition.allCases), pane: .notes, control: "Obsidian & frontmatter",
              keys: ["notes.vault_dir"], needsFolder: true),
        Entry(id: .dayBoard, title: "Day Board",
              what: "A window to keep open all day: today's sessions, who was in them, and your open tasks and objectives.",
              cost: "Reads finished notes only. It writes a day file in your notes folder only when you type or tick an objective. Direct download only.",
              editions: [.direct], pane: .recording, control: "Day board",
              keys: ["cockpit.day_board"]),
    ]

    /// The pieces an edition ships, in the order they are shown, each with whether this Mac can run it.
    public static func pieces(edition: TourEdition, mac: SetupMac) -> [SetupPiece] {
        entries.filter { $0.editions.contains(edition) }.map { e in
            var reason: String?
            switch e.id {
            case .voices where !mac.appleSilicon: reason = "Needs a Mac with Apple silicon."
            case .meetingDetection where !mac.recorderAvailable: reason = "Needs macOS 14.4 or later."
            default: reason = nil
            }
            return SetupPiece(id: e.id, title: e.title, what: e.what, cost: e.cost, editions: e.editions,
                              settingsPane: e.pane, settingsControl: e.control, configKeys: e.keys,
                              permissionButton: e.permissionButton, needsFolder: e.needsFolder,
                              canRunHere: reason == nil, unavailableReason: reason)
        }
    }

    /// The one sentence a piece says about itself, so the Features overview (`FeatureCatalog`) quotes it instead of retyping it.
    public static func what(_ id: SetupPieceID) -> String {
        entries.first { $0.id == id }!.what
    }

    // MARK: State of a config

    /// Whether the piece's setting is on in this config.
    public static func isOn(_ id: SetupPieceID, in config: Config) -> Bool {
        switch id {
        case .peoplePages: return config.notes.refreshPeoplePages
        case .voices: return config.transcribe.voiceProfiles
        case .calendar: return config.calendar.enabled
        case .meetingDetection: return config.meetingDetection.enabled
        case .obsidian: return config.notes.hasVault
        case .dayBoard: return config.cockpit.dayBoard
        }
    }

    /// The ticks to start from: every listed piece that is already on (and the vault folder).
    public static func initialChoices(from config: Config, edition: TourEdition, mac: SetupMac) -> SetupChoices {
        let on = pieces(edition: edition, mac: mac).map(\.id).filter { isOn($0, in: config) }
        return SetupChoices(chosen: Set(on), vaultFolder: config.notes.vaultDir)
    }

    // MARK: The obsidian folder

    private static func trimmed(_ folder: String) -> String { folder.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why the chosen folder cannot be used (it lies inside a folder Distavo scans); nil when fine or no folder.
    public static func folderProblem(choices: SetupChoices, config: Config) -> String? {
        VaultExport.conflict(vaultDir: trimmed(choices.vaultFolder), notesDir: config.notesDir,
                             recordingsDir: config.recordingsDir, workDir: config.workDir)
    }

    /// Pieces that are wanted but need a folder that is not set (in `config`, normally the config `apply` returned).
    public static func waitingForFolder(choices: SetupChoices, config: Config, edition: TourEdition, mac: SetupMac) -> [SetupPieceID] {
        pieces(edition: edition, mac: mac)
            .filter { $0.needsFolder && $0.canRunHere && choices.chosen.contains($0.id) && !isOn($0.id, in: config) }
            .map(\.id)
    }

    // MARK: Apply

    /// Switches ON what is ticked, nothing else.
    public static func apply(choices: SetupChoices, to config: Config, edition: TourEdition, mac: SetupMac) -> Config {
        apply(choices: choices, startingFrom: SetupChoices(), to: config, edition: edition, mac: mac)
    }

    /// Switches ON what is ticked, and OFF what was ticked in `start` and is no longer ticked. Everything else, a piece
    /// the edition lacks or this Mac cannot run included, is left exactly as it is.
    public static func apply(choices: SetupChoices, startingFrom start: SetupChoices, to config: Config,
                             edition: TourEdition, mac: SetupMac) -> Config {
        var out = config
        for piece in pieces(edition: edition, mac: mac) where piece.canRunHere {
            if choices.chosen.contains(piece.id) {
                switchOn(piece.id, in: &out, choices: choices)
            } else if start.chosen.contains(piece.id) {
                switchOff(piece.id, in: &out)
            }
        }
        return out
    }

    private static func switchOn(_ id: SetupPieceID, in c: inout Config, choices: SetupChoices) {
        switch id {
        case .peoplePages: c.notes.refreshPeoplePages = true
        case .voices: c.transcribe.voiceProfiles = true
        case .calendar: c.calendar.enabled = true
        case .meetingDetection: c.meetingDetection.enabled = true
        case .dayBoard: c.cockpit.dayBoard = true
        case .obsidian:
            let folder = trimmed(choices.vaultFolder)
            guard !folder.isEmpty, folderProblem(choices: choices, config: c) == nil else { return }
            c.notes.vaultDir = folder
        }
    }

    private static func switchOff(_ id: SetupPieceID, in c: inout Config) {
        switch id {
        case .peoplePages: c.notes.refreshPeoplePages = false
        case .voices: c.transcribe.voiceProfiles = false
        case .calendar: c.calendar.enabled = false
        case .meetingDetection: c.meetingDetection.enabled = false
        case .dayBoard: c.cockpit.dayBoard = false
        case .obsidian: c.notes.vaultDir = ""
        }
    }

    // MARK: Closing screen

    public static func summary(before: Config, after: Config, choices: SetupChoices, edition: TourEdition, mac: SetupMac) -> SetupSummary {
        let list = pieces(edition: edition, mac: mac)
        let waiting = Set(waitingForFolder(choices: choices, config: after, edition: edition, mac: mac))
        return SetupSummary(
            switchedOn: list.filter { !isOn($0.id, in: before) && isOn($0.id, in: after) },
            switchedOff: list.filter { isOn($0.id, in: before) && !isOn($0.id, in: after) },
            waitingForFolder: list.filter { waiting.contains($0.id) })
    }

    // MARK: Presets

    private struct PresetEntry {
        let id: SetupPresetID, title: String, whoFor: String
        /// Pieces in the order shown; `nil` = every piece.
        let pieces: [SetupPieceID]?
    }

    private static let meetingsPieces: [SetupPieceID] = [.peoplePages, .calendar, .meetingDetection]

    private static let presetEntries: [PresetEntry] = [
        PresetEntry(id: .lightweight, title: "Lightweight",
                    whoFor: "For a small Mac or a first try: just record, transcribe and write the note, with nothing optional switched on.",
                    pieces: []),
        PresetEntry(id: .meetings, title: "Meetings",
                    whoFor: "For someone in many calls: notes named from your calendar, an offer to record when a call starts, and a page for each person.",
                    pieces: meetingsPieces),
        PresetEntry(id: .projectTracking, title: "Project tracking",
                    whoFor: "For following work across meetings: Meetings plus the day board, remembered voices and a copy of every note in your Obsidian vault.",
                    pieces: meetingsPieces + [.dayBoard, .voices, .obsidian]),
        PresetEntry(id: .everything, title: "Everything",
                    whoFor: "For trying every optional piece this edition and this Mac can run, which you can untick one by one.",
                    pieces: nil),
    ]

    /// One preset, restricted to pieces the edition ships and this Mac can run, in the order the checklist shows them.
    public static func preset(_ id: SetupPresetID, edition: TourEdition, mac: SetupMac) -> SetupPreset {
        let entry = presetEntries.first { $0.id == id }!
        let usable = pieces(edition: edition, mac: mac).filter(\.canRunHere).map(\.id)
        let wanted = entry.pieces.map(Set.init) ?? Set(usable)
        return SetupPreset(id: id, title: entry.title, whoFor: entry.whoFor, pieces: usable.filter { wanted.contains($0) })
    }

    public static func presets(edition: TourEdition, mac: SetupMac) -> [SetupPreset] {
        SetupPresetID.allCases.map { preset($0, edition: edition, mac: mac) }
    }

    /// Chosen from the facts about this Mac: under 16 GB or without Apple silicon = Lightweight, 16 GB = Meetings, more =
    /// Project tracking. Never Everything.
    public static func recommendedPreset(for mac: SetupMac) -> SetupPresetID {
        if !mac.appleSilicon || mac.memoryGB < 16 { return .lightweight }
        return mac.memoryGB == 16 ? .meetings : .projectTracking
    }

    /// The one true sentence shown beside the recommendation.
    public static func recommendationReason(for mac: SetupMac) -> String {
        mac.appleSilicon ? "Recommended for this Mac: \(mac.memoryGB) GB of memory"
                         : "Recommended for this Mac: it does not have an Apple silicon chip"
    }

    /// Where the checklist starts, on a first run and on a re-run alike: exactly what the config already has on, never
    /// anything more. The recommended preset is only MARKED (`recommendedPreset`); the owner ticks it by picking it, so
    /// Return on an untouched window changes nothing, and nothing already on can be left unticked (and so switched off).
    public static func startingChoices(config: Config, edition: TourEdition, mac: SetupMac) -> SetupChoices {
        initialChoices(from: config, edition: edition, mac: mac)
    }

    /// The ticks after picking a preset. First run: the preset's pieces plus what of `keeping` (what the config already
    /// has on, which a pick never unticks) is still ticked, so a second pick replaces the first and a row the owner
    /// unticked in this window stays unticked unless the preset names it. Re-run: what was ticked plus the preset's
    /// pieces, so nothing that is on is ever unticked. The chosen vault folder is kept. Pure: nothing is applied.
    public static func choices(picking id: SetupPresetID, from current: SetupChoices, keeping: Set<SetupPieceID> = [],
                               firstRun: Bool, edition: TourEdition, mac: SetupMac) -> SetupChoices {
        let wanted = Set(preset(id, edition: edition, mac: mac).pieces)
        var out = current
        out.chosen = firstRun ? wanted.union(keeping.intersection(current.chosen)) : current.chosen.union(wanted)
        return out
    }

    /// The preset whose pieces are exactly the ticked ones, or nil for a custom set. When two presets coincide in this
    /// edition the lighter one (earlier in `SetupPresetID.allCases`) names it.
    public static func matchingPreset(choices: SetupChoices, edition: TourEdition, mac: SetupMac) -> SetupPresetID? {
        presets(edition: edition, mac: mac).first { Set($0.pieces) == choices.chosen }?.id
    }

    // MARK: When it is shown

    /// Automatically only on a first run, once. `didOnboard` is `distavo.didOnboard`; `alreadyShown` the journey's own flag.
    public static func shouldShow(didOnboard: Bool, alreadyShown: Bool) -> Bool {
        !didOnboard && !alreadyShown
    }
}
