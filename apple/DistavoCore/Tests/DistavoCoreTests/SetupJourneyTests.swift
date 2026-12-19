import XCTest
@testable import DistavoCore

/// Setup journey (docs/setup-journey.md): the optional pieces a new user can choose, the config edit each one makes,
/// what the journey never does, and when it is shown. Invented data and temp-free: only `Config` values are compared.
final class SetupJourneyTests: XCTestCase {

    private let silicon = SetupMac(appleSilicon: true, recorderAvailable: true)

    private func encoded(_ cfg: Config) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]   // as `Config.save`
        return try e.encode(cfg)
    }

    /// Leaf paths ("notes.vault_dir") whose value differs between two configs.
    private func changedPaths(_ a: Config, _ b: Config) throws -> Set<String> {
        func flat(_ v: Any, _ prefix: String, into out: inout [String: String]) {
            if let d = v as? [String: Any] { for (k, x) in d { flat(x, prefix.isEmpty ? k : prefix + "." + k, into: &out) } }
            else { out[prefix] = "\(v)" }
        }
        var fa: [String: String] = [:], fb: [String: String] = [:]
        flat(try JSONSerialization.jsonObject(with: encoded(a)), "", into: &fa)
        flat(try JSONSerialization.jsonObject(with: encoded(b)), "", into: &fb)
        return Set(Set(fa.keys).union(fb.keys).filter { fa[$0] != fb[$0] })
    }

    private func choose(_ ids: SetupPieceID..., folder: String = "") -> SetupChoices {
        SetupChoices(chosen: Set(ids), vaultFolder: folder)
    }

    // MARK: Defaults and the empty choice

    func testNothingIsChosenByDefault() {
        XCTAssertTrue(SetupChoices().chosen.isEmpty)
        XCTAssertEqual(SetupChoices().vaultFolder, "")
    }

    func testNoChoiceLeavesTheConfigByteIdentical() throws {
        var odd = Config()
        odd.noteOwner = "Anna"; odd.notes.trackedTerms = ["pricing"]; odd.calendar.enabled = true
        for cfg in [Config(), Config.recommendedForThisMac(), odd] {
            for e in TourEdition.allCases {
                let out = SetupJourney.apply(choices: SetupChoices(), to: cfg, edition: e, mac: silicon)
                XCTAssertEqual(try encoded(out), try encoded(cfg), "\(e)")
            }
        }
    }

    func testAFreshInstallStartsWithEveryPieceOff() {
        let fresh = Config.recommendedForThisMac()
        XCTAssertTrue(SetupJourney.initialChoices(from: fresh, edition: .direct, mac: silicon).chosen.isEmpty)
        XCTAssertTrue(SetupJourney.initialChoices(from: Config(), edition: .direct, mac: silicon).chosen.isEmpty)
    }

    // MARK: Each piece makes exactly the edit it declares

    func testEveryPieceChangesExactlyItsDeclaredKeys() throws {
        for piece in SetupJourney.pieces(edition: .direct, mac: silicon) {
            let folder = piece.id == .obsidian ? "/Volumes/Vault/Meetings-test" : ""
            let after = SetupJourney.apply(choices: SetupChoices(chosen: [piece.id], vaultFolder: folder),
                                           to: Config(), edition: .direct, mac: silicon)
            XCTAssertEqual(try changedPaths(Config(), after), Set(piece.configKeys), piece.id.rawValue)
            XCTAssertFalse(piece.configKeys.isEmpty)
        }
    }

    func testTheFiveKeysAreTheOnesTheSettingsControlsWrite() {
        func on(_ id: SetupPieceID, folder: String = "") -> Config {
            SetupJourney.apply(choices: SetupChoices(chosen: [id], vaultFolder: folder), to: Config(), edition: .direct, mac: silicon)
        }
        XCTAssertTrue(on(.voices).transcribe.voiceProfiles)
        XCTAssertTrue(on(.calendar).calendar.enabled)
        XCTAssertTrue(on(.meetingDetection).meetingDetection.enabled)
        XCTAssertTrue(on(.dayBoard).cockpit.dayBoard)
        XCTAssertTrue(on(.peoplePages).notes.refreshPeoplePages)
        XCTAssertEqual(on(.obsidian, folder: "/Volumes/Vault").notes.vaultDir, "/Volumes/Vault")
    }

    func testChoosingOnePieceLeavesEveryOtherKeyAlone() throws {
        var base = Config()
        base.noteOwner = "Anna"; base.notes.vaultSubfolder = "Meetings"; base.summarise.nameCheck = true
        let after = SetupJourney.apply(choices: choose(.calendar), to: base, edition: .direct, mac: silicon)
        XCTAssertEqual(try changedPaths(base, after), ["calendar.enabled"])
    }

    func testDayBoardDoesNotSwitchOnSpokenProposals() {
        let after = SetupJourney.apply(choices: choose(.dayBoard), to: Config(), edition: .direct, mac: silicon)
        XCTAssertTrue(after.cockpit.dayBoard)
        XCTAssertFalse(after.cockpit.spokenProposals)
    }

    // MARK: Obsidian needs a folder

    func testObsidianWithoutAFolderChangesNothingAndIsReportedAsWaiting() throws {
        let cfg = Config()
        for folder in ["", "   "] {
            let c = SetupChoices(chosen: [.obsidian], vaultFolder: folder)
            XCTAssertEqual(try encoded(SetupJourney.apply(choices: c, to: cfg, edition: .direct, mac: silicon)), try encoded(cfg))
            XCTAssertEqual(SetupJourney.waitingForFolder(choices: c, config: cfg, edition: .direct, mac: silicon), [.obsidian])
        }
    }

    func testObsidianWithAFolderSetsItTrimmedAndIsNoLongerWaiting() {
        let c = SetupChoices(chosen: [.obsidian], vaultFolder: "  /Volumes/Vault  ")
        let out = SetupJourney.apply(choices: c, to: Config(), edition: .direct, mac: silicon)
        XCTAssertEqual(out.notes.vaultDir, "/Volumes/Vault")
        XCTAssertTrue(out.notes.hasVault)
        XCTAssertTrue(SetupJourney.waitingForFolder(choices: c, config: out, edition: .direct, mac: silicon).isEmpty)
    }

    func testAFolderInsideTheNotesFolderIsRefusedLikeSettingsDoes() {
        var cfg = Config()
        cfg.notesDir = "/Users/test/Documents/Distavo/notes"
        let c = SetupChoices(chosen: [.obsidian], vaultFolder: "/Users/test/Documents/Distavo/notes/vault")
        let out = SetupJourney.apply(choices: c, to: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(out.notes.vaultDir, "", "a vault inside the scanned folders would list every note twice")
        XCTAssertNotNil(SetupJourney.folderProblem(choices: c, config: cfg))
        XCTAssertNil(SetupJourney.folderProblem(choices: choose(.obsidian, folder: "/Volumes/Vault"), config: cfg))
    }

    func testAFolderWithoutTheObsidianTickIsIgnored() throws {
        let c = SetupChoices(chosen: [.calendar], vaultFolder: "/Volumes/Vault")
        let out = SetupJourney.apply(choices: c, to: Config(), edition: .direct, mac: silicon)
        XCTAssertEqual(out.notes.vaultDir, "")
    }

    func testAVaultAlreadySetIsNotReplacedByAnEmptyFolder() {
        var cfg = Config(); cfg.notes.vaultDir = "/Volumes/Old"
        let out = SetupJourney.apply(choices: choose(.obsidian), to: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(out.notes.vaultDir, "/Volumes/Old")
        XCTAssertTrue(SetupJourney.waitingForFolder(choices: choose(.obsidian), config: cfg, edition: .direct, mac: silicon).isEmpty)
    }

    // MARK: Editions and this Mac

    func testAnEditionNeverListsAPieceItDoesNotShip() {
        func ids(_ e: TourEdition) -> Set<SetupPieceID> { Set(SetupJourney.pieces(edition: e, mac: silicon).map(\.id)) }
        XCTAssertTrue(ids(.direct).isSuperset(of: Set(SetupPieceID.allCases)))
        XCTAssertFalse(ids(.appStore).contains(.voices), "voice profiles are not in the App Store edition")
        XCTAssertFalse(ids(.appStore).contains(.dayBoard))
        XCTAssertFalse(ids(.setapp).contains(.dayBoard), "the day board window is Direct only")
        XCTAssertTrue(ids(.setapp).contains(.voices))
        for e in TourEdition.allCases {
            for p in SetupJourney.pieces(edition: e, mac: silicon) { XCTAssertTrue(p.editions.contains(e), "\(p.id) in \(e)") }
        }
    }

    func testAChoiceForAPieceTheEditionLacksChangesNothing() throws {
        let c = choose(.voices, .dayBoard)
        let out = SetupJourney.apply(choices: c, to: Config(), edition: .appStore, mac: silicon)
        XCTAssertEqual(try encoded(out), try encoded(Config()))
    }

    func testAPieceThisMacCannotRunIsListedWithAReasonAndNeverSwitchedOn() throws {
        let intel = SetupMac(appleSilicon: false, recorderAvailable: false)
        let list = SetupJourney.pieces(edition: .direct, mac: intel)
        func piece(_ id: SetupPieceID) -> SetupPiece { list.first { $0.id == id }! }
        for id in [SetupPieceID.voices, .meetingDetection] {
            XCTAssertFalse(piece(id).canRunHere, "\(id)")
            XCTAssertFalse((piece(id).unavailableReason ?? "").isEmpty, "\(id)")
        }
        XCTAssertTrue(piece(.calendar).canRunHere && piece(.obsidian).canRunHere && piece(.peoplePages).canRunHere && piece(.dayBoard).canRunHere)
        let out = SetupJourney.apply(choices: choose(.voices, .meetingDetection), to: Config(), edition: .direct, mac: intel)
        XCTAssertEqual(try encoded(out), try encoded(Config()))
    }

    // MARK: Calendar: the permission is asked for by a button, never by the screen

    func testOnlyTheCalendarPieceHasAPermissionButtonAndSaysSo() {
        let list = SetupJourney.pieces(edition: .direct, mac: silicon)
        XCTAssertEqual(list.filter { $0.permissionButton != nil }.map(\.id), [.calendar])
        let cal = list.first { $0.id == .calendar }!
        XCTAssertEqual(cal.permissionButton, "Allow calendar access\u{2026}")
        XCTAssertTrue(cal.cost.contains("asks macOS for calendar access"))
        XCTAssertTrue(cal.cost.contains("Allow calendar access\u{2026}"))
        XCTAssertTrue(cal.cost.contains("showing this screen asks nothing"))
    }

    func testChoosingCalendarSwitchesOnlyTheSettingNotThePermission() {
        // The config edit is the whole of `apply`; the permission lives in the app target behind the button.
        let out = SetupJourney.apply(choices: choose(.calendar), to: Config(), edition: .direct, mac: silicon)
        XCTAssertTrue(out.calendar.enabled)
        XCTAssertFalse(out.calendar.renameRecordings, "no rename of recordings is a first-run choice")
    }

    func testVoicesSaysItIsBiometricAndStaysOnThisMac() {
        let v = SetupJourney.pieces(edition: .direct, mac: silicon).first { $0.id == .voices }!
        XCTAssertTrue(v.cost.contains("biometric"))
        XCTAssertTrue(v.cost.contains("this Mac"))
    }

    // MARK: Running it again from the Help menu

    func testStartingTicksAreWhatIsAlreadyOn() {
        var cfg = Config()
        cfg.calendar.enabled = true; cfg.notes.vaultDir = "/Volumes/Vault"; cfg.transcribe.voiceProfiles = true
        let ticks = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(ticks.chosen, [.calendar, .obsidian, .voices])
        XCTAssertEqual(ticks.vaultFolder, "/Volumes/Vault")
    }

    func testStartingTicksNeverIncludeAPieceTheEditionLacks() {
        var cfg = Config()
        cfg.transcribe.voiceProfiles = true; cfg.cockpit.dayBoard = true
        XCTAssertEqual(SetupJourney.initialChoices(from: cfg, edition: .appStore, mac: silicon).chosen, [])
    }

    func testReapplyingTheStartingTicksChangesNothing() throws {
        var cfg = Config()
        cfg.calendar.enabled = true; cfg.notes.vaultDir = "/Volumes/Vault"; cfg.cockpit.dayBoard = true
        let start = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: silicon)
        let out = SetupJourney.apply(choices: start, startingFrom: start, to: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(try encoded(out), try encoded(cfg))
    }

    func testRerunningOnlySwitchesOnWhatIsTickedAndNeverOffWhatIsMerelyLeftAlone() throws {
        var cfg = Config()
        cfg.calendar.enabled = true; cfg.meetingDetection.enabled = true
        let start = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: silicon)
        var now = start
        now.chosen.insert(.peoplePages)
        let out = SetupJourney.apply(choices: now, startingFrom: start, to: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(try changedPaths(cfg, out), ["notes.refresh_people_pages"])
        XCTAssertTrue(out.calendar.enabled && out.meetingDetection.enabled)
    }

    func testUntickingAPieceThatWasOnSwitchesItOffAndNothingElse() throws {
        var cfg = Config()
        cfg.calendar.enabled = true; cfg.cockpit.dayBoard = true; cfg.notes.vaultDir = "/Volumes/Vault"
        cfg.transcribe.voiceProfiles = true; cfg.meetingDetection.enabled = true; cfg.notes.refreshPeoplePages = true
        let start = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(start.chosen, Set(SetupPieceID.allCases))
        var now = start
        now.chosen.subtract([.calendar, .dayBoard, .obsidian, .voices, .meetingDetection, .peoplePages])
        let out = SetupJourney.apply(choices: now, startingFrom: start, to: cfg, edition: .direct, mac: silicon)
        XCTAssertEqual(try changedPaths(cfg, out),
                       ["calendar.enabled", "cockpit.day_board", "notes.vault_dir", "transcribe.voice_profiles",
                        "meeting_detection.enabled", "notes.refresh_people_pages"])
        XCTAssertFalse(out.calendar.enabled || out.cockpit.dayBoard || out.notes.hasVault || out.transcribe.voiceProfiles
                       || out.meetingDetection.enabled || out.notes.refreshPeoplePages)
    }

    func testAPieceSwitchedOnElsewhereMeanwhileIsNotSwitchedOffByARerun() throws {
        // The window opened with calendar off; Settings then switched it on; the journey's Done must not undo that.
        var live = Config(); live.calendar.enabled = true
        let start = SetupChoices()   // opened with nothing ticked
        let out = SetupJourney.apply(choices: start, startingFrom: start, to: live, edition: .direct, mac: silicon)
        XCTAssertTrue(out.calendar.enabled)
    }

    func testUntickingAPieceThisEditionLacksNeverTouchesItsKey() throws {
        var cfg = Config(); cfg.transcribe.voiceProfiles = true
        var start = SetupChoices(); start.chosen = [.voices]
        let out = SetupJourney.apply(choices: SetupChoices(), startingFrom: start, to: cfg, edition: .appStore, mac: silicon)
        XCTAssertTrue(out.transcribe.voiceProfiles)
    }

    // MARK: The closing screen

    func testSummaryListsWhatWasSwitchedOnOffAndWaiting() {
        var before = Config(); before.cockpit.dayBoard = true
        let c = SetupChoices(chosen: [.calendar, .obsidian], vaultFolder: "")
        let start = SetupChoices(chosen: [.dayBoard])
        let after = SetupJourney.apply(choices: c, startingFrom: start, to: before, edition: .direct, mac: silicon)
        let s = SetupJourney.summary(before: before, after: after, choices: c, edition: .direct, mac: silicon)
        XCTAssertEqual(s.switchedOn.map(\.id), [.calendar])
        XCTAssertEqual(s.switchedOff.map(\.id), [.dayBoard])
        XCTAssertEqual(s.waitingForFolder.map(\.id), [.obsidian])
        XCTAssertFalse(s.isEmpty)
    }

    func testSummaryOfASkipIsEmpty() {
        let s = SetupJourney.summary(before: Config(), after: Config(), choices: SetupChoices(), edition: .direct, mac: silicon)
        XCTAssertTrue(s.isEmpty)
    }

    func testEveryPieceNamesAnExistingSettingsPlaceInItsEditions() {
        for e in TourEdition.allCases {
            for p in SetupJourney.pieces(edition: e, mac: silicon) {
                XCTAssertTrue(SettingsPane.visible(hasUpdates: e == .direct).contains(p.settingsPane), "\(p.id) in \(e)")
                XCTAssertEqual(p.settingsPlace, "Settings > \(p.settingsPane.title) > \(p.settingsControl)")
                XCTAssertFalse(p.settingsControl.isEmpty)
            }
        }
    }

    // MARK: Wording

    func testTextIsPlainAndShort() {
        for p in SetupJourney.pieces(edition: .direct, mac: silicon) {
            for text in [p.title, p.what, p.cost, p.settingsControl] {
                XCTAssertFalse(text.isEmpty, "\(p.id)")
                XCTAssertFalse(text.contains("\u{2014}"), "em dash in \(p.id)")
                XCTAssertFalse(text.contains("http") || text.contains("**") || text.contains("`"), "\(p.id)")
            }
            XCTAssertLessThanOrEqual(p.title.count, 40, "\(p.id)")
            XCTAssertLessThanOrEqual(p.what.count, 200, "\(p.id)")
            XCTAssertLessThanOrEqual(p.cost.count, 320, "\(p.id)")
        }
    }

    func testPiecesAreUniqueAndOrderedStably() {
        let ids = SetupJourney.pieces(edition: .direct, mac: silicon).map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertEqual(ids, SetupJourney.pieces(edition: .direct, mac: silicon).map(\.id))
    }

    // MARK: When the journey is shown

    func testShownOnlyToAnInstallThatNeverOnboardedAndOnlyOnce() {
        XCTAssertTrue(SetupJourney.shouldShow(didOnboard: false, alreadyShown: false))
        XCTAssertFalse(SetupJourney.shouldShow(didOnboard: false, alreadyShown: true), "once")
        XCTAssertFalse(SetupJourney.shouldShow(didOnboard: true, alreadyShown: false), "an existing user is never shown it by itself")
        XCTAssertFalse(SetupJourney.shouldShow(didOnboard: true, alreadyShown: true))
    }

    // MARK: Its own tour step

    func testTheJourneyAndItsHelpItemHaveATourStep() throws {
        let step = try XCTUnwrap(TourCatalog.steps.first { $0.id == "setup-journey" })
        XCTAssertEqual(step.since, "1.25.0")
        XCTAssertTrue(step.body.contains("Help > Set Up Distavo\u{2026}"))
    }
}
