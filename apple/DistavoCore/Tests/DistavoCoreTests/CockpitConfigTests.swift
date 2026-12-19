// CockpitConfigTests - migration/default rules for the `cockpit` config section (the day board).
import XCTest
@testable import DistavoCore

final class CockpitConfigTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    func testConfigPredatingTheSectionDecodesToOff() throws {
        XCTAssertFalse(try decode("{}").cockpit.dayBoard)
        XCTAssertEqual(try decode("{}").cockpit, CockpitConfig())
    }

    func testFreshInstallsKeepItOff() {
        XCTAssertEqual(Config.recommendedForThisMac().cockpit, CockpitConfig())
        XCTAssertEqual(Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30).cockpit, CockpitConfig())
        XCTAssertFalse(Config().cockpit.dayBoard)
    }

    func testWrongTypesAndNonObjectFallBackWithoutFailingTheConfig() throws {
        XCTAssertFalse(try decode(#"{"cockpit":{"day_board":"yes"}}"#).cockpit.dayBoard)
        XCTAssertFalse(try decode(#"{"cockpit":{"day_board":null}}"#).cockpit.dayBoard)
        let notObject = try decode(#"{"cockpit":7,"min_recording_seconds":42}"#)
        XCTAssertFalse(notObject.cockpit.dayBoard)
        XCTAssertEqual(notObject.minRecordingSeconds, 42)
    }

    func testRoundTripUnderItsName() throws {
        var cfg = Config()
        cfg.cockpit = CockpitConfig(dayBoard: true)
        let data = try JSONEncoder().encode(cfg)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cockpit = try XCTUnwrap(object["cockpit"] as? [String: Bool])
        XCTAssertEqual(cockpit, ["day_board": true, "spoken_proposals": false], "the whole cockpit object, nothing else")
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data), cfg)
    }

    /// An old config that is loaded and saved again gains exactly one key, the off section, and is otherwise the same value.
    func testAnOldConfigRoundTripsToTheSameValueWithTheOffSection() throws {
        let json = #"{"notes_dir":"~/N","day_mode":{"session_silence_minutes":9},"live_assist":{"enabled":true}}"#
        let once = try decode(json)
        let saved = String(decoding: try JSONEncoder().encode(once), as: UTF8.self)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
        XCTAssertEqual(object["cockpit"] as? [String: Bool], ["day_board": false, "spoken_proposals": false])
        let twice = try decode(saved)
        XCTAssertEqual(once, twice)
        XCTAssertEqual(twice.notesDir, "~/N")
        XCTAssertEqual(twice.dayMode.sessionSilenceMinutes, 9)
        XCTAssertTrue(twice.liveAssist.enabled)
    }

    func testOtherSectionsAreUntouchedByTheNewKey() throws {
        let cfg = try decode(#"{"cockpit":{"day_board":true},"day_mode":{"session_silence_minutes":9}}"#)
        XCTAssertTrue(cfg.cockpit.dayBoard)
        XCTAssertEqual(cfg.dayMode.sessionSilenceMinutes, 9)
    }

    // MARK: Spoken proposals (cockpit piece 2)

    func testSpokenProposalsAreOffForAConfigPredatingTheKeyAndForFreshInstalls() throws {
        XCTAssertFalse(try decode("{}").cockpit.spokenProposals)
        XCTAssertFalse(try decode(#"{"cockpit":{"day_board":true}}"#).cockpit.spokenProposals, "a piece-1 config keeps it off")
        XCTAssertFalse(Config.recommendedForThisMac().cockpit.spokenProposals)
        XCTAssertFalse(Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30).cockpit.spokenProposals)
        XCTAssertFalse(Config().cockpit.spokenProposals)
    }

    func testSpokenProposalsWrongTypesFallBackToOffWithoutLosingTheBoardKey() throws {
        let cfg = try decode(#"{"cockpit":{"day_board":true,"spoken_proposals":"yes"}}"#)
        XCTAssertTrue(cfg.cockpit.dayBoard)
        XCTAssertFalse(cfg.cockpit.spokenProposals)
        XCTAssertFalse(try decode(#"{"cockpit":{"spoken_proposals":null}}"#).cockpit.spokenProposals)
    }

    func testTheKeyCountsOnlyWhileTheDayBoardIsOn() throws {
        XCTAssertFalse(try decode(#"{"cockpit":{"day_board":false,"spoken_proposals":true}}"#).cockpit.spokenProposalsActive)
        XCTAssertFalse(try decode(#"{"cockpit":{"day_board":true,"spoken_proposals":false}}"#).cockpit.spokenProposalsActive)
        XCTAssertTrue(try decode(#"{"cockpit":{"day_board":true,"spoken_proposals":true}}"#).cockpit.spokenProposalsActive)
        XCTAssertFalse(CockpitConfig().spokenProposalsActive)
    }

    func testSpokenProposalsRoundTripUnderTheirName() throws {
        var cfg = Config()
        cfg.cockpit = CockpitConfig(dayBoard: true, spokenProposals: true)
        let data = try JSONEncoder().encode(cfg)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["cockpit"] as? [String: Bool], ["day_board": true, "spoken_proposals": true])
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data), cfg)
    }
}
