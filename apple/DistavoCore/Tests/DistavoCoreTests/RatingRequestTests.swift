import XCTest
@testable import DistavoCore

final class RatingRequestTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func due(_ notes: Int = 5, busy: Bool = false, last: RatingRequest.Asked? = nil) -> Bool {
        RatingRequest.isDue(notes: notes, busy: busy, last: last, version: "1.29.0", now: now)
    }

    func testOnlySomebodyWithSeveralNotesAndNothingGoingOn() {
        XCTAssertTrue(due())
        XCTAssertFalse(due(4))
        XCTAssertFalse(due(busy: true))
    }

    func testOncePerVersionAndNotWithinFourMonths() {
        let long = now.addingTimeInterval(-200 * 86_400), recent = now.addingTimeInterval(-30 * 86_400)
        XCTAssertFalse(due(last: .init(version: "1.29.0", at: long)))
        XCTAssertFalse(due(last: .init(version: "1.28.0", at: recent)))
        XCTAssertTrue(due(last: .init(version: "1.28.0", at: long)))
        XCTAssertFalse(due(last: .init(version: "1.28.0", at: now.addingTimeInterval(86_400))), "a clock set back")
    }
}
