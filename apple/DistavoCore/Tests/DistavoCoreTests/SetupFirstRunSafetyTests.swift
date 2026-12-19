import XCTest
@testable import DistavoCore

/// Setup journey, first run (docs/setup-journey.md, "First run"): nothing is pre-ticked beyond what the config already
/// has on, so Return on an untouched window changes nothing, and nothing is ever switched OFF unless the owner unticks
/// that row in this window. Invented config and Macs.
final class SetupFirstRunSafetyTests: XCTestCase {

    private let gb: UInt64 = 1024 * 1024 * 1024
    private func mac(_ g: UInt64, silicon: Bool = true) -> SetupMac { SetupMac(appleSilicon: silicon, recorderAvailable: true, memoryBytes: g * gb) }
    private let vault = "/Volumes/Invented Vault"

    /// A Direct user who installed another edition: same config file, fresh UserDefaults, so a first run with things on.
    private var configWithThingsOn: Config {
        var c = Config()
        c.transcribe.voiceProfiles = true
        c.cockpit.dayBoard = true
        c.notes.vaultDir = vault
        return c
    }

    /// What the window does: baseline from the config, the ticks start there, a preset pick, then Continue.
    private func continueAfter(picking id: SetupPresetID?, config: Config, edition: TourEdition, mac m: SetupMac) -> Config {
        let baseline = SetupJourney.initialChoices(from: config, edition: edition, mac: m)
        var ticks = SetupJourney.startingChoices(config: config, edition: edition, mac: m)
        if let id {
            ticks = SetupJourney.choices(picking: id, from: ticks, keeping: baseline.chosen, firstRun: true, edition: edition, mac: m)
        }
        return SetupJourney.apply(choices: ticks, startingFrom: baseline, to: config, edition: edition, mac: m)
    }

    func testAFirstRunPreTicksNothingOnAFreshConfigWhateverTheMacRecommends() {
        for e in TourEdition.allCases {
            for m in [mac(8), mac(16), mac(32), mac(32, silicon: false)] {
                let start = SetupJourney.startingChoices(config: Config(), edition: e, mac: m)
                XCTAssertTrue(start.chosen.isEmpty, "\(e) \(m.memoryGB) GB: \(start.chosen)")
                XCTAssertEqual(start.vaultFolder, "")
            }
        }
    }

    func testAFirstRunStartsWithExactlyWhatTheConfigAlreadyHasOn() {
        for m in [mac(8), mac(16), mac(32)] {
            let start = SetupJourney.startingChoices(config: configWithThingsOn, edition: .direct, mac: m)
            XCTAssertEqual(start.chosen, [.voices, .dayBoard, .obsidian], "\(m.memoryGB) GB")
            XCTAssertEqual(start.vaultFolder, vault)
        }
    }

    func testReturnOnAnUntouchedFirstRunChangesNothingForEveryEditionAndMac() {
        for e in TourEdition.allCases {
            for m in [mac(8), mac(16), mac(32), mac(32, silicon: false)] {
                XCTAssertEqual(continueAfter(picking: nil, config: Config(), edition: e, mac: m), Config(), "\(e) \(m.memoryGB)")
                let on = configWithThingsOn
                XCTAssertEqual(continueAfter(picking: nil, config: on, edition: e, mac: m), on, "\(e) \(m.memoryGB)")
            }
        }
    }

    func testAFirstRunWithVoicesDayBoardAndAVaultOnNeverSwitchesThemOffWhateverPresetIsPicked() {
        for e in [TourEdition.direct, .setapp] {
            for m in [mac(8), mac(16), mac(32)] {
                for id in SetupPresetID.allCases {
                    let out = continueAfter(picking: id, config: configWithThingsOn, edition: e, mac: m)
                    XCTAssertTrue(out.transcribe.voiceProfiles, "\(id) \(e) \(m.memoryGB)")
                    XCTAssertEqual(out.cockpit.dayBoard, e == .direct ? true : configWithThingsOn.cockpit.dayBoard, "\(id) \(e)")
                    XCTAssertEqual(out.notes.vaultDir, vault, "\(id) \(e) \(m.memoryGB): the folder is lost")
                }
            }
        }
    }

    func testAPresetPickOnAFirstRunReplacesAnEarlierPickButKeepsWhatWasOn() {
        let cfg = configWithThingsOn, m = mac(32)
        let baseline = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: m)
        let everything = SetupJourney.choices(picking: .everything, from: baseline, keeping: baseline.chosen, firstRun: true, edition: .direct, mac: m)
        let light = SetupJourney.choices(picking: .lightweight, from: everything, keeping: baseline.chosen, firstRun: true, edition: .direct, mac: m)
        XCTAssertEqual(light.chosen, baseline.chosen)
        // from nothing on: the second pick replaces the first
        let none = SetupJourney.initialChoices(from: Config(), edition: .direct, mac: m)
        let meetings = SetupJourney.choices(picking: .meetings, from: none, keeping: none.chosen, firstRun: true, edition: .direct, mac: m)
        XCTAssertEqual(meetings.chosen, [.calendar, .meetingDetection, .peoplePages])
        XCTAssertTrue(SetupJourney.choices(picking: .lightweight, from: meetings, keeping: none.chosen, firstRun: true, edition: .direct, mac: m).chosen.isEmpty)
    }

    /// Review of 2026-12-19: a row the owner unticked in this window stays unticked when a preset without it is picked.
    func testAPresetPickOnAFirstRunDoesNotRetickARowTheOwnerUnticked() {
        let cfg = configWithThingsOn, m = mac(32)
        let baseline = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: m)
        XCTAssertTrue(baseline.chosen.contains(.voices))
        var ticks = baseline
        ticks.chosen.remove(.voices)
        let light = SetupJourney.choices(picking: .lightweight, from: ticks, keeping: baseline.chosen, firstRun: true, edition: .direct, mac: m)
        XCTAssertFalse(light.chosen.contains(.voices))
        XCTAssertEqual(light.chosen, baseline.chosen.subtracting([.voices]))
        // a preset that names the row ticks it again: the owner picked it
        let all = SetupJourney.choices(picking: .everything, from: ticks, keeping: baseline.chosen, firstRun: true, edition: .direct, mac: m)
        XCTAssertTrue(all.chosen.contains(.voices))
    }

    func testUntickingARowThatWasOnInTheWindowStillSwitchesItOffAndOnlyIt() {
        let cfg = configWithThingsOn, m = mac(32)
        let baseline = SetupJourney.initialChoices(from: cfg, edition: .direct, mac: m)
        var ticks = baseline
        ticks.chosen.remove(.voices)
        let out = SetupJourney.apply(choices: ticks, startingFrom: baseline, to: cfg, edition: .direct, mac: m)
        XCTAssertFalse(out.transcribe.voiceProfiles)
        XCTAssertTrue(out.cockpit.dayBoard)
        XCTAssertEqual(out.notes.vaultDir, vault)
    }

    func testVoicesAreNeverSwitchedOnByAnUntouchedOrPresetlessFirstRun() {
        for m in [mac(16), mac(64)] {
            XCTAssertFalse(continueAfter(picking: nil, config: Config(), edition: .direct, mac: m).transcribe.voiceProfiles)
        }
    }
}
