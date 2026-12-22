// LiveAssistConfigTests - migration/default rules for the `live_assist` config section.
import XCTest
@testable import DistavoCore

final class LiveAssistConfigTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: Data(json.utf8))
    }

    func testConfigPredatingTheSectionDecodesToEverythingOff() throws {
        let la = try decode("{}").liveAssist
        XCTAssertFalse(la.enabled)
        XCTAssertFalse(la.cueCards)
        XCTAssertFalse(la.catchUp)
        XCTAssertFalse(la.ask)
        XCTAssertFalse(la.cueCardsOn)
        XCTAssertFalse(la.catchUpOn)
        XCTAssertFalse(la.askOn)
        XCTAssertEqual(la.cueCardsFolder, "cue-cards")
        XCTAssertEqual(la.catchUpMinutes, 3)
        XCTAssertEqual(la.maxCardsShown, 2)
        XCTAssertEqual(la.cardCooldownSeconds, 300)
        XCTAssertEqual(la, LiveAssistConfig())
    }

    func testFreshInstallsKeepEverythingOff() {
        XCTAssertEqual(Config.recommendedForThisMac().liveAssist, LiveAssistConfig())
        XCTAssertEqual(Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30).liveAssist,
                       LiveAssistConfig())
        XCTAssertEqual(Config().liveAssist, LiveAssistConfig())
    }

    func testFeatureSwitchesNeedTheMasterSwitch() {
        var la = LiveAssistConfig(enabled: false, cueCards: true, catchUp: true, ask: true)
        XCTAssertFalse(la.cueCardsOn); XCTAssertFalse(la.catchUpOn); XCTAssertFalse(la.askOn)
        la.enabled = true
        XCTAssertTrue(la.cueCardsOn); XCTAssertTrue(la.catchUpOn); XCTAssertTrue(la.askOn)
        la.catchUp = false
        XCTAssertFalse(la.catchUpOn)
        XCTAssertTrue(la.cueCardsOn)
    }

    func testPartialWrongTypedAndNonObjectValuesFallBack() throws {
        let partial = try decode(#"{"live_assist":{"enabled":true,"cue_cards":true,"catch_up_minutes":7}}"#).liveAssist
        XCTAssertTrue(partial.enabled); XCTAssertTrue(partial.cueCards)
        XCTAssertFalse(partial.ask)
        XCTAssertEqual(partial.catchUpMinutes, 7)
        XCTAssertEqual(partial.maxCardsShown, 2)
        let bad = try decode(#"{"live_assist":{"enabled":"yes","cue_cards_folder":4,"catch_up_minutes":"x","max_cards_shown":null}}"#).liveAssist
        XCTAssertEqual(bad, LiveAssistConfig())
        let notObject = try decode(#"{"live_assist":7,"min_recording_seconds":42}"#)
        XCTAssertEqual(notObject.liveAssist, LiveAssistConfig())
        XCTAssertEqual(notObject.minRecordingSeconds, 42)
    }

    func testClamping() throws {
        XCTAssertEqual(try decode(#"{"live_assist":{"catch_up_minutes":0}}"#).liveAssist.catchUpMinutes, 1)
        XCTAssertEqual(try decode(#"{"live_assist":{"catch_up_minutes":99}}"#).liveAssist.catchUpMinutes, 15)
        XCTAssertEqual(try decode(#"{"live_assist":{"max_cards_shown":0}}"#).liveAssist.maxCardsShown, 1)
        XCTAssertEqual(try decode(#"{"live_assist":{"max_cards_shown":50}}"#).liveAssist.maxCardsShown, 5)
        XCTAssertEqual(try decode(#"{"live_assist":{"card_cooldown_seconds":-5}}"#).liveAssist.cardCooldownSeconds, 0)
        XCTAssertEqual(try decode(#"{"live_assist":{"card_cooldown_seconds":999999}}"#).liveAssist.cardCooldownSeconds, 3600)
        let made = LiveAssistConfig(catchUpMinutes: -3, maxCardsShown: 99, cardCooldownSeconds: 10_000_000)
        XCTAssertEqual(made.catchUpMinutes, 1); XCTAssertEqual(made.maxCardsShown, 5)
        XCTAssertEqual(made.cardCooldownSeconds, 3600)
    }

    func testRoundTripThroughConfig() throws {
        var cfg = Config()
        cfg.liveAssist = LiveAssistConfig(enabled: true, cueCards: true, catchUp: false, ask: true,
                                          cueCardsFolder: "~/Cards", catchUpMinutes: 9, maxCardsShown: 4,
                                          cardCooldownSeconds: 60)
        let data = try JSONEncoder().encode(cfg)
        let back = try JSONDecoder().decode(Config.self, from: data)
        XCTAssertEqual(back.liveAssist, cfg.liveAssist)
        XCTAssertEqual(back, cfg)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"live_assist\""))
        XCTAssertTrue(json.contains("\"cue_cards_folder\""))
        XCTAssertTrue(json.contains("\"card_cooldown_seconds\""))
    }

    func testFolderResolvesLikeOtherPaths() {
        let la = LiveAssistConfig()
        XCTAssertEqual(la.resolvedCueCardsFolder, Config.resolvePath("cue-cards"))
        XCTAssertEqual(la.resolvedCueCardsFolder.path,
                       Config.dataBaseDir.appendingPathComponent("cue-cards").standardizedFileURL.path)
        // Empty or blank means the default, not the data folder itself.
        XCTAssertEqual(LiveAssistConfig(cueCardsFolder: "").resolvedCueCardsFolder, Config.resolvePath("cue-cards"))
        XCTAssertEqual(LiveAssistConfig(cueCardsFolder: "   \n").resolvedCueCardsFolder, Config.resolvePath("cue-cards"))
        XCTAssertEqual(LiveAssistConfig(cueCardsFolder: "/Volumes/X/cards").resolvedCueCardsFolder.path, "/Volumes/X/cards")
        XCTAssertEqual(LiveAssistConfig(cueCardsFolder: "~/Cards").resolvedCueCardsFolder, Config.resolvePath("~/Cards"))
    }

    func testOtherSectionsAreUntouchedByTheNewKey() throws {
        let cfg = try decode(#"{"live_assist":{"enabled":true},"day_mode":{"session_silence_minutes":9}}"#)
        XCTAssertEqual(cfg.dayMode.sessionSilenceMinutes, 9)
        XCTAssertTrue(cfg.liveAssist.enabled)
    }

    // MARK: Live coach keys (open question, talk balance, points to cover)

    func testCoachKeysAreOffForOldConfigsAndFreshInstalls() throws {
        let old = try decode(#"{"live_assist":{"enabled":true,"cue_cards":true,"catch_up_minutes":7}}"#).liveAssist
        XCTAssertTrue(old.enabled)
        XCTAssertFalse(old.openQuestion || old.talkBalance || old.pointsToCover)
        XCTAssertFalse(old.openQuestionOn || old.talkBalanceOn || old.pointsToCoverOn)
        XCTAssertEqual(old.monologueSeconds, 150)
        XCTAssertEqual(try decode("{}").liveAssist, LiveAssistConfig())
        let fresh = Config.recommendedForThisMac().liveAssist
        XCTAssertFalse(fresh.openQuestion || fresh.talkBalance || fresh.pointsToCover)
        XCTAssertEqual(fresh.monologueSeconds, 150)
    }

    func testCoachSwitchesNeedTheMasterSwitch() {
        var la = LiveAssistConfig(enabled: false, openQuestion: true, talkBalance: true, pointsToCover: true)
        XCTAssertFalse(la.openQuestionOn); XCTAssertFalse(la.talkBalanceOn); XCTAssertFalse(la.pointsToCoverOn)
        la.enabled = true
        XCTAssertTrue(la.openQuestionOn); XCTAssertTrue(la.talkBalanceOn); XCTAssertTrue(la.pointsToCoverOn)
        la.talkBalance = false
        XCTAssertFalse(la.talkBalanceOn)
        XCTAssertTrue(la.openQuestionOn)
    }

    func testMonologueLimitIsClampedAndWrongTypesFallBack() throws {
        XCTAssertEqual(try decode(#"{"live_assist":{"monologue_seconds":0}}"#).liveAssist.monologueSeconds, 30)
        XCTAssertEqual(try decode(#"{"live_assist":{"monologue_seconds":99999}}"#).liveAssist.monologueSeconds, 900)
        XCTAssertEqual(try decode(#"{"live_assist":{"monologue_seconds":240}}"#).liveAssist.monologueSeconds, 240)
        XCTAssertEqual(try decode(#"{"live_assist":{"monologue_seconds":"long","open_question":1,"talk_balance":"x","points_to_cover":null}}"#).liveAssist,
                       LiveAssistConfig())
        XCTAssertEqual(LiveAssistConfig(monologueSeconds: -5).monologueSeconds, 30)
        XCTAssertEqual(LiveAssistConfig(monologueSeconds: 1_000_000).monologueSeconds, 900)
    }

    func testCoachKeysRoundTripUnderTheirNames() throws {
        var cfg = Config()
        cfg.liveAssist = LiveAssistConfig(enabled: true, openQuestion: true, talkBalance: false, pointsToCover: true, monologueSeconds: 200)
        let data = try JSONEncoder().encode(cfg)
        let json = String(decoding: data, as: UTF8.self)
        for key in ["\"open_question\":true", "\"talk_balance\":false", "\"points_to_cover\":true", "\"monologue_seconds\":200"] {
            XCTAssertTrue(json.contains(key), key)
        }
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data), cfg)
    }

    func testAnOldConfigStillRoundTripsToTheSameValue() throws {
        let json = #"{"live_assist":{"enabled":true,"cue_cards":true,"ask":true,"cue_cards_folder":"~/Cards","card_cooldown_seconds":60}}"#
        let once = try decode(json)
        let twice = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(once))
        XCTAssertEqual(once, twice)
        XCTAssertEqual(twice.liveAssist.cueCardsFolder, "~/Cards")
        XCTAssertFalse(twice.liveAssist.openQuestion)
    }

    // MARK: live_assist.day_mode

    func testDayModeIsOffOnDecodeForAWrongTypeAndForFreshInstalls() throws {
        for json in [#"{}"#, #"{"live_assist": {}}"#, #"{"live_assist": {"enabled": true}}"#,
                     #"{"live_assist": {"enabled": true, "day_mode": "yes"}}"#] {
            let c = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
            XCTAssertFalse(c.liveAssist.dayMode, json)
            XCTAssertFalse(c.liveAssist.dayModeOn, json)
        }
        XCTAssertFalse(Config.recommendedForThisMac().liveAssist.dayMode)
    }

    func testDayModeRoundTripsAndCountsOnlyWithTheMasterSwitch() throws {
        var c = Config()
        c.liveAssist.dayMode = true
        XCTAssertFalse(c.liveAssist.dayModeOn)
        c.liveAssist.enabled = true
        XCTAssertTrue(c.liveAssist.dayModeOn)
        let data = try JSONEncoder().encode(c)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"day_mode\""))
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data).liveAssist, c.liveAssist)
    }
}
