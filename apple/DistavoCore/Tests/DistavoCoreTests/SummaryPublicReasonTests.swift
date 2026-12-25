import XCTest
@testable import DistavoCore

final class SummaryPublicReasonTests: XCTestCase {
    func testTheRepeatedPhraseNeverReachesANotification() {
        let m = "summary invalid: possible repetition collapse: 'we don't know what's next' appears 14 times"
        let r = SummaryValidator.publicReason(m)
        XCTAssertEqual(r, "summary invalid: possible repetition collapse")
        for word in ["don", "know", "next", "14"] { XCTAssertFalse(r.contains(word), r) }
    }

    func testAPhraseHoldingTheEndingItselfIsStillCutWhole() {
        let m = "possible repetition collapse: 'it appears 3 times' appears 9 times; summary is truncated (12 words)"
        XCTAssertEqual(SummaryValidator.publicReason(m), "possible repetition collapse; summary is truncated (12 words)")
    }

    func testOtherReasonsAreUnchanged() {
        XCTAssertEqual(SummaryValidator.publicReason("skipped: another pass is running"), "skipped: another pass is running")
    }
}
