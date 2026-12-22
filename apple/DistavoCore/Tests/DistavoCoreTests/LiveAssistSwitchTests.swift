import XCTest
@testable import DistavoCore

/// The menu's "Live Assist…" and a change of its switches while something records (`LiveAssistSwitch`).
final class LiveAssistSwitchTests: XCTestCase {
    private func config(enabled: Bool = false, dayMode: Bool = false, language: String = "auto") -> Config {
        var c = Config()
        c.liveAssist.enabled = enabled
        c.liveAssist.dayMode = dayMode
        c.transcribe.language = language
        return c
    }

    private func click(_ c: Config, day: Bool = false, hardware: Bool = true) -> LiveAssistSwitch.Click {
        LiveAssistSwitch.click(config: c, isDayMode: day, hardwareSupported: hardware)
    }

    // MARK: What the menu offers

    func testTheMenuItemIsOfferedWhileAnythingRecordsAndOnlyThen() {
        XCTAssertTrue(LiveAssistSwitch.offered(recording: true))
        XCTAssertFalse(LiveAssistSwitch.offered(recording: false))
    }

    // MARK: A click

    func testAClickWithEverythingOnOnlyShowsThePanel() {
        XCTAssertEqual(click(config(enabled: true)), .show)
        XCTAssertEqual(click(config(enabled: true, dayMode: true), day: true), .show)
        XCTAssertEqual(click(config(enabled: true)), .show)
    }

    func testAClickInAnOrdinaryRecordingSwitchesOnTheMasterSwitchOnly() {
        XCTAssertEqual(click(config()), .switchOn)
        let on = LiveAssistSwitch.switchedOn(config(), isDayMode: false)
        XCTAssertTrue(on.liveAssist.enabled)
        XCTAssertFalse(on.liveAssist.dayMode)
    }

    func testAClickInADayRecordingSwitchesOnBoth() {
        for c in [config(), config(enabled: true), config(dayMode: true)] {
            XCTAssertEqual(click(c, day: true), .switchOn)
            let on = LiveAssistSwitch.switchedOn(c, isDayMode: true)
            XCTAssertTrue(on.liveAssist.enabled)
            XCTAssertTrue(on.liveAssist.dayMode)
        }
    }

    func testSwitchingOnChangesNothingElse() {
        var expected = config()
        expected.liveAssist.enabled = true
        expected.liveAssist.dayMode = true
        XCTAssertEqual(LiveAssistSwitch.switchedOn(config(), isDayMode: true), expected)
    }

    func testAClickThatCannotRunSaysWhyAndSwitchesNothingOn() {
        XCTAssertEqual(click(config(), hardware: false), .explain(LiveAssistPolicy.needsAppleSilicon))
        XCTAssertEqual(click(config(language: "ca")), .explain(LiveAssistPolicy.englishOnly))
        XCTAssertEqual(click(config(enabled: true, language: "es"), day: true), .explain(LiveAssistPolicy.englishOnly))
    }

    /// Already switched on: the session holds its own reason, the click just shows the panel.
    func testAClickAlreadySwitchedOnShowsThePanelEvenWhenBlocked() {
        XCTAssertEqual(click(config(enabled: true, language: "ca")), .show)
        XCTAssertEqual(click(config(enabled: true, dayMode: true), day: true, hardware: false), .show)
    }

    // MARK: The switches change while something records

    private func follow(_ c: Config, day: Bool = false, recording: Bool = true, session: Bool) -> LiveAssistSwitch.Follow {
        LiveAssistSwitch.follow(config: c, isDayMode: day, recording: recording, hasSession: session)
    }

    func testSwitchedOnMidRecordingBegins() {
        XCTAssertEqual(follow(config(enabled: true), session: false), .begin)
        XCTAssertEqual(follow(config(enabled: true, dayMode: true), day: true, session: false), .begin)
    }

    func testSwitchedOffMidRecordingEnds() {
        XCTAssertEqual(follow(config(), session: true), .end)
        XCTAssertEqual(follow(config(enabled: true), day: true, session: true), .end)
        XCTAssertEqual(follow(config(dayMode: true), day: true, session: true), .end)
    }

    /// An unrelated Settings save must not restart a running session and lose its text.
    func testARunningSessionThatIsStillWantedIsLeftAlone() {
        XCTAssertEqual(follow(config(enabled: true), session: true), .nothing)
        XCTAssertEqual(follow(config(enabled: true, dayMode: true), day: true, session: true), .nothing)
    }

    func testOffAndNoSessionIsNothing() {
        XCTAssertEqual(follow(config(), session: false), .nothing)
        XCTAssertEqual(follow(config(enabled: true), day: true, session: false), .nothing)
    }

    func testNothingFollowsWhenNothingRecords() {
        XCTAssertEqual(follow(config(enabled: true), recording: false, session: false), .nothing)
        XCTAssertEqual(follow(config(), recording: false, session: true), .nothing)
    }
}
