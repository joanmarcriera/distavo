import XCTest
@testable import DistavoCore

final class Tour129Tests: XCTestCase {
    func testAnUpgradeTo129ShowsTheNoteFixesInEveryEdition() {
        for e in TourEdition.allCases {
            let steps = TourCatalog.whatsNewSteps(after: TourVersion("1.28.0")!, upTo: TourVersion("1.29.0")!, edition: e)
            XCTAssertEqual(steps.map(\.id), ["summary-first", "who-is-who"], e.rawValue)
        }
    }

    /// The step tells people to switch these on, so an old settings file must really have them off and a new install on.
    func testTheStepIsRightAboutWhoHasThemOn() throws {
        let old = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertFalse(old.notes.factsAtEnd); XCTAssertFalse(old.summarise.resolveRelativeDates)
    }
}
