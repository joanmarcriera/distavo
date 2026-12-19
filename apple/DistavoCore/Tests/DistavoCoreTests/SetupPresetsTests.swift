import XCTest
@testable import DistavoCore

/// Setup presets (docs/setup-journey.md, "Presets"): named sets of pieces that only PRE-TICK the checklist. Nothing is
/// applied until Continue, every tick stays changeable, a piece a Mac cannot run is never ticked, and on a re-run a
/// preset only adds ticks. Invented hardware facts only.
final class SetupPresetsTests: XCTestCase {

    private let gb: UInt64 = 1024 * 1024 * 1024

    private func mac(_ memoryGB: UInt64, silicon: Bool = true, recorder: Bool = true) -> SetupMac {
        SetupMac(appleSilicon: silicon, recorderAvailable: recorder, memoryBytes: memoryGB * gb)
    }

    private func ids(_ id: SetupPresetID, _ e: TourEdition, _ m: SetupMac) -> Set<SetupPieceID> {
        Set(SetupJourney.preset(id, edition: e, mac: m).pieces)
    }

    // MARK: The four presets

    func testThereAreFourPresetsInAFixedOrderEachWithOneSentenceOnWhoItIsFor() {
        let list = SetupJourney.presets(edition: .direct, mac: mac(16))
        XCTAssertEqual(list.map(\.id), [.lightweight, .meetings, .projectTracking, .everything])
        XCTAssertEqual(list.map(\.title), ["Lightweight", "Meetings", "Project tracking", "Everything"])
        for p in list {
            XCTAssertFalse(p.whoFor.isEmpty, "\(p.id)")
            XCTAssertLessThanOrEqual(p.whoFor.count, 160, "\(p.id)")
            XCTAssertFalse(p.whoFor.contains("\u{2014}") || p.whoFor.contains("http"), "\(p.id)")
            XCTAssertEqual(p.whoFor.filter { $0 == "." }.count, 1, "one sentence: \(p.id)")
        }
    }

    func testLightweightTicksNothing() {
        for e in TourEdition.allCases { XCTAssertEqual(ids(.lightweight, e, mac(16)), [], "\(e)") }
    }

    func testMeetingsIsCalendarDetectionAndPeoplePages() {
        for e in TourEdition.allCases {
            XCTAssertEqual(ids(.meetings, e, mac(16)), [.calendar, .meetingDetection, .peoplePages], "\(e)")
        }
    }

    func testProjectTrackingIsMeetingsPlusBoardVoicesAndObsidianWhereTheEditionHasThem() {
        XCTAssertEqual(ids(.projectTracking, .direct, mac(32)),
                       [.calendar, .meetingDetection, .peoplePages, .dayBoard, .voices, .obsidian])
        XCTAssertEqual(ids(.projectTracking, .setapp, mac(32)),
                       [.calendar, .meetingDetection, .peoplePages, .voices, .obsidian], "no day board outside Direct")
        XCTAssertEqual(ids(.projectTracking, .appStore, mac(32)),
                       [.calendar, .meetingDetection, .peoplePages, .obsidian], "no voices, no day board in the App Store edition")
    }

    func testEverythingIsEveryPieceTheEditionShips() {
        for e in TourEdition.allCases {
            let shipped = Set(SetupJourney.pieces(edition: e, mac: mac(32)).map(\.id))
            XCTAssertEqual(ids(.everything, e, mac(32)), shipped, "\(e)")
        }
    }

    func testNoPresetEverTicksAPieceThisMacCannotRun() {
        let weak = [mac(8, silicon: false, recorder: false), mac(16, silicon: false), mac(32, recorder: false)]
        for m in weak {
            let blocked = Set(SetupJourney.pieces(edition: .direct, mac: m).filter { !$0.canRunHere }.map(\.id))
            XCTAssertFalse(blocked.isEmpty)
            for id in SetupPresetID.allCases {
                for e in TourEdition.allCases {
                    XCTAssertTrue(ids(id, e, m).isDisjoint(with: blocked), "\(id) \(e) \(m)")
                }
            }
        }
    }

    func testEveryPresetPieceIsListedByTheEditionOnlyOnce() {
        for e in TourEdition.allCases {
            let listed = Set(SetupJourney.pieces(edition: e, mac: mac(32)).map(\.id))
            for p in SetupJourney.presets(edition: e, mac: mac(32)) {
                XCTAssertTrue(Set(p.pieces).isSubset(of: listed), "\(p.id) \(e)")
                XCTAssertEqual(Set(p.pieces).count, p.pieces.count)
            }
        }
    }

    // MARK: The recommendation, from the memory and chip of this Mac

    func testUnderSixteenGigabytesOrWithoutAppleSiliconRecommendsLightweight() {
        XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(8)), .lightweight)
        XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(15)), .lightweight)
        XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(64, silicon: false)), .lightweight)
    }

    func testSixteenGigabytesRecommendsMeetings() {
        XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(16)), .meetings)
    }

    func testMoreThanSixteenGigabytesRecommendsProjectTrackingAndNeverEverything() {
        for g: UInt64 in [18, 24, 32, 64, 128, 512] {
            XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(g)), .projectTracking, "\(g) GB")
        }
        for g: UInt64 in [4, 8, 16, 24, 96, 1024] {
            XCTAssertNotEqual(SetupJourney.recommendedPreset(for: mac(g)), .everything)
            XCTAssertNotEqual(SetupJourney.recommendedPreset(for: mac(g, silicon: false)), .everything)
        }
    }

    func testTheReasonIsOneTrueSentenceNamingTheMemoryOrTheChip() {
        XCTAssertEqual(SetupJourney.recommendationReason(for: mac(16)), "Recommended for this Mac: 16 GB of memory")
        XCTAssertEqual(SetupJourney.recommendationReason(for: mac(8)), "Recommended for this Mac: 8 GB of memory")
        XCTAssertEqual(SetupJourney.recommendationReason(for: mac(32)), "Recommended for this Mac: 32 GB of memory")
        XCTAssertEqual(SetupJourney.recommendationReason(for: mac(64, silicon: false)),
                       "Recommended for this Mac: it does not have an Apple silicon chip")
    }

    func testTheMemoryInTheReasonIsRoundedToWholeGigabytesTheWayTheMacIsSold() {
        // A 16 GB Mac reports 17 179 869 184 bytes; do not print 15 or 17.
        let m = SetupMac(appleSilicon: true, recorderAvailable: true, memoryBytes: 17_179_869_184)
        XCTAssertEqual(SetupJourney.recommendationReason(for: m), "Recommended for this Mac: 16 GB of memory")
        XCTAssertEqual(SetupJourney.recommendedPreset(for: m), .meetings)
    }

    func testTheMacOfThisMachineCarriesItsRealMemory() {
        XCTAssertEqual(SetupMac.thisMac(recorderAvailable: true).memoryBytes, HardwareProbe.physicalMemoryBytes)
    }

    func testTheRecommendedPresetOfEveryHardwareClassPerEditionOnlyTicksWhatTheEditionHas() {
        for e in TourEdition.allCases {
            for m in [mac(8), mac(16), mac(32), mac(32, silicon: false)] {
                let rec = SetupJourney.recommendedPreset(for: m)
                let shipped = Set(SetupJourney.pieces(edition: e, mac: m).map(\.id))
                XCTAssertTrue(ids(rec, e, m).isSubset(of: shipped))
            }
        }
    }

    // MARK: Starting ticks: a first run is pre-ticked, a re-run starts from the config

    func testAFirstRunMarksTheRecommendedPresetButTicksNothing() {
        // Marked (recommendedPreset, the badge), not ticked: see SetupFirstRunSafetyTests for the config-on cases.
        XCTAssertEqual(SetupJourney.recommendedPreset(for: mac(16)), .meetings)
        let start = SetupJourney.startingChoices(config: Config(), edition: .direct, mac: mac(16))
        XCTAssertTrue(start.chosen.isEmpty)
        XCTAssertEqual(start.vaultFolder, "")
    }

    func testAReRunPreSelectsNoPresetAndStartsFromTheConfig() {
        var cfg = Config(); cfg.calendar.enabled = true
        for m in [mac(8), mac(16), mac(64)] {
            let start = SetupJourney.startingChoices(config: cfg, edition: .direct, mac: m)
            XCTAssertEqual(start, SetupJourney.initialChoices(from: cfg, edition: .direct, mac: m))
            XCTAssertEqual(start.chosen, [.calendar])
        }
        XCTAssertTrue(SetupJourney.startingChoices(config: Config(), edition: .direct, mac: mac(64)).chosen.isEmpty)
    }

    // MARK: Picking a preset

    func testPickingOnAFirstRunReplacesAnEarlierPickAndKeepsTheFolder() {
        let current = SetupChoices(chosen: [.dayBoard, .voices], vaultFolder: "/Volumes/Vault")
        let out = SetupJourney.choices(picking: .meetings, from: current, firstRun: true, edition: .direct, mac: mac(32))
        XCTAssertEqual(out.chosen, [.calendar, .meetingDetection, .peoplePages])
        XCTAssertEqual(out.vaultFolder, "/Volumes/Vault")
    }

    func testPickingOnAReRunOnlyAddsAndNeverRemovesATick() {
        var cfg = Config(); cfg.cockpit.dayBoard = true; cfg.notes.vaultDir = "/Volumes/Vault"
        let start = SetupJourney.startingChoices(config: cfg, edition: .direct, mac: mac(32))
        XCTAssertEqual(start.chosen, [.dayBoard, .obsidian])
        for id in SetupPresetID.allCases {
            let out = SetupJourney.choices(picking: id, from: start, firstRun: false, edition: .direct, mac: mac(32))
            XCTAssertTrue(start.chosen.isSubset(of: out.chosen), "\(id) removed a tick that is on")
            XCTAssertTrue(ids(id, .direct, mac(32)).isSubset(of: out.chosen), "\(id)")
        }
        let light = SetupJourney.choices(picking: .lightweight, from: start, firstRun: false, edition: .direct, mac: mac(32))
        XCTAssertEqual(light, start, "Lightweight adds nothing on a re-run")
    }

    func testAReRunPresetNeverSwitchesAnythingOffWhenApplied() throws {
        var cfg = Config(); cfg.cockpit.dayBoard = true; cfg.calendar.enabled = true
        let m = mac(32)
        let start = SetupJourney.startingChoices(config: cfg, edition: .direct, mac: m)
        for id in SetupPresetID.allCases {
            let picked = SetupJourney.choices(picking: id, from: start, firstRun: false, edition: .direct, mac: m)
            let out = SetupJourney.apply(choices: picked, startingFrom: start, to: cfg, edition: .direct, mac: m)
            XCTAssertTrue(out.cockpit.dayBoard && out.calendar.enabled, "\(id)")
        }
    }

    func testPickingChangesNothingUntilApply() throws {
        let before = Config()
        _ = SetupJourney.choices(picking: .everything, from: SetupChoices(), firstRun: true, edition: .direct, mac: mac(32))
        XCTAssertEqual(before, Config())
    }

    func testAPresetThatTicksObsidianStillNeedsAFolder() {
        let picked = SetupJourney.choices(picking: .projectTracking, from: SetupChoices(), firstRun: true, edition: .direct, mac: mac(32))
        XCTAssertTrue(picked.chosen.contains(.obsidian))
        let out = SetupJourney.apply(choices: picked, to: Config(), edition: .direct, mac: mac(32))
        XCTAssertFalse(out.notes.hasVault, "no folder, nothing on")
        XCTAssertEqual(SetupJourney.waitingForFolder(choices: picked, config: out, edition: .direct, mac: mac(32)), [.obsidian])
    }

    func testAPresetNeverSwitchesOnThePermissionOnlyTheSettingAndAppliesOnlyDeclaredKeys() throws {
        let picked = SetupJourney.choices(picking: .everything, from: SetupChoices(), firstRun: true, edition: .direct, mac: mac(32))
        let out = SetupJourney.apply(choices: picked, to: Config(), edition: .direct, mac: mac(32))
        XCTAssertTrue(out.calendar.enabled)
        XCTAssertFalse(out.calendar.renameRecordings)
        XCTAssertFalse(out.cockpit.spokenProposals)
    }

    // MARK: Which preset the ticks are

    func testTheTicksNameThePresetTheyEqualOrNone() {
        let m = mac(32)
        for id in SetupPresetID.allCases {
            let c = SetupChoices(chosen: Set(ids(id, .direct, m)))
            // In the Direct edition Project tracking already holds every piece, so Everything is the same set and the
            // lighter name wins (`testWhenPresetsCoincide...`); every other preset names itself.
            let expected: SetupPresetID = id == .everything ? .projectTracking : id
            XCTAssertEqual(SetupJourney.matchingPreset(choices: c, edition: .direct, mac: m), expected, "\(id)")
        }
        let odd = SetupChoices(chosen: [.voices])
        XCTAssertNil(SetupJourney.matchingPreset(choices: odd, edition: .direct, mac: m))
    }

    func testWhenPresetsCoincideInAnEditionTheLighterOneNamesTheTicks() {
        // On a Mac without the recorder or silicon, Meetings and Project tracking can collapse onto each other.
        let m = mac(32, silicon: false, recorder: false)
        let a = ids(.meetings, .appStore, m), b = ids(.projectTracking, .appStore, m)
        if a == b {
            XCTAssertEqual(SetupJourney.matchingPreset(choices: SetupChoices(chosen: a), edition: .appStore, mac: m), .meetings)
        }
        XCTAssertEqual(SetupJourney.matchingPreset(choices: SetupChoices(), edition: .appStore, mac: m), .lightweight)
    }

    // MARK: Wording of the calendar piece (the stray ellipsis and semicolon)

    func testTheCalendarCostSentenceHasNoStrayPunctuation() throws {
        let cal = try XCTUnwrap(SetupJourney.pieces(edition: .direct, mac: mac(16)).first { $0.id == .calendar })
        for bad in ["\u{2026};", "...;", "\u{2026},", "\u{2026}."] {
            XCTAssertFalse(cal.cost.contains(bad), bad)
        }
        XCTAssertTrue(cal.cost.contains("showing this screen asks nothing"))
    }
}
