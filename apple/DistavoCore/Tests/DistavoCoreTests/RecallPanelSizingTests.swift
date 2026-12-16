import XCTest
@testable import DistavoCore

/// Vikunja #4021: the recall panel never pushes the form's fields or the Save row off a small screen.
final class RecallPanelSizingTests: XCTestCase {
    func testRoomyScreenGetsThePreferredHeight() {
        XCTAssertEqual(RecallPanelSizing.height(visibleHeight: 1200, formHeight: 430), RecallPanelSizing.preferred)
    }

    func testTightScreenGetsWhatIsLeft() {
        let visible = 430 + RecallPanelSizing.chrome + 120
        XCTAssertEqual(RecallPanelSizing.height(visibleHeight: visible, formHeight: 430), 120)
    }

    func testUnderTheMinimumThePanelIsHidden() {
        XCTAssertNil(RecallPanelSizing.height(visibleHeight: 430 + RecallPanelSizing.chrome + 79, formHeight: 430))
        XCTAssertNotNil(RecallPanelSizing.height(visibleHeight: 430 + RecallPanelSizing.chrome + 80, formHeight: 430))
    }

    func testNonsenseInputHidesThePanel() {
        XCTAssertNil(RecallPanelSizing.height(visibleHeight: .nan, formHeight: 430))
        XCTAssertNil(RecallPanelSizing.height(visibleHeight: 800, formHeight: .infinity))
        XCTAssertNil(RecallPanelSizing.height(visibleHeight: 0, formHeight: 0))
    }
}
