// LiveAssistSettingsTests - the Live assist section is found by the Settings search, and its keys stay off by default.
import XCTest
@testable import DistavoCore

final class LiveAssistSettingsTests: XCTestCase {
    func testTheRecordingPaneIsFoundByLiveAssistWords() {
        for word in ["live assist", "cue card", "catch me up", "notice"] {
            XCTAssertTrue(SettingsPane.recording.keywords.contains(word), word)
        }
    }

    func testTheCoachOptionsAreFoundBySettingsSearch() {
        let all = SettingsPane.visible(hasUpdates: true)
        for q in ["open question", "talk balance", "monologue", "points to cover"] {
            XCTAssertTrue(SettingsPane.filter(all, query: q).contains(.recording), q)
        }
        for q in ["points to cover", "talking points"] {
            XCTAssertTrue(SettingsPane.filter(all, query: q).contains(.notes), q)
        }
    }

    func testEveryLiveAssistKeyIsOffForAFreshConfig() {
        let c = Config()
        XCTAssertFalse(c.liveAssist.enabled)
        XCTAssertFalse(c.liveAssist.cueCards || c.liveAssist.catchUp || c.liveAssist.ask)
        XCTAssertFalse(c.recording.noticeEnabled)
        let fresh = Config.recommendedForThisMac()
        XCTAssertFalse(fresh.liveAssist.enabled)
        XCTAssertFalse(fresh.recording.noticeEnabled)
    }
}
