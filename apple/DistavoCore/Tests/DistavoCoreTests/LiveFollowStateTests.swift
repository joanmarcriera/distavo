// LiveFollowStateTests - whether the Live Assist panel follows the newest line, and what its "Latest" button says.
import XCTest
@testable import DistavoCore

final class LiveFollowStateTests: XCTestCase {
    func testItStartsFollowingWithNoButton() {
        var s = LiveFollowState()
        XCTAssertTrue(s.isFollowing)
        XCTAssertNil(s.buttonTitle)
        s.finalLinesArrived(3)
        XCTAssertEqual(s.newLines, 0)
        XCTAssertNil(s.buttonTitle)
    }

    func testScrollingUpCountsTheFinalLinesFromThen() {
        var s = LiveFollowState()
        s.finalLinesArrived(5)
        s.scrolled(atBottom: false, movedUp: true)
        XCTAssertFalse(s.isFollowing)
        XCTAssertEqual(s.buttonTitle, "Latest")
        s.finalLinesArrived(2)
        s.finalLinesArrived(0)
        s.finalLinesArrived(1)
        XCTAssertEqual(s.newLines, 3)
        XCTAssertEqual(s.buttonTitle, "Latest (3 new)")
    }

    func testLosingTheBottomAgainDoesNotRestartTheCount() {
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: true)
        s.finalLinesArrived(4)
        s.scrolled(atBottom: false, movedUp: true)
        XCTAssertEqual(s.newLines, 4)
    }

    /// New lines push the bottom out of the view before the panel has scrolled to it: that is not the reader.
    func testGrowingTextAloneNeverStopsFollowing() {
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: false)
        XCTAssertTrue(s.isFollowing)
    }

    func testScrollingDownShortOfTheBottomStaysWhereItWas() {
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: true)
        s.scrolled(atBottom: false, movedUp: false)
        XCTAssertFalse(s.isFollowing)
    }

    /// Content that shrinks (a revised line) moves the view up but leaves it at the bottom.
    func testAtTheBottomIsFollowingWhicheverWayItMoved() {
        var s = LiveFollowState()
        s.scrolled(atBottom: true, movedUp: true)
        XCTAssertTrue(s.isFollowing)
    }

    func testScrollingBackDownFollowsAgain() {
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: true)
        s.finalLinesArrived(4)
        s.scrolled(atBottom: true, movedUp: false)
        XCTAssertTrue(s.isFollowing)
        XCTAssertEqual(s.newLines, 0)
        XCTAssertNil(s.buttonTitle)
        s.scrolled(atBottom: false, movedUp: true)
        XCTAssertEqual(s.buttonTitle, "Latest", "the old count is gone")
    }

    /// The rows of a jump end somewhere in the past: seeing their bottom is not seeing the newest line.
    func testAJumpStaysPutUntilLatestIsPressed() {
        var s = LiveFollowState()
        s.jumped()
        XCTAssertTrue(s.isJumped)
        XCTAssertFalse(s.isFollowing)
        XCTAssertEqual(s.buttonTitle, "Latest")
        s.scrolled(atBottom: true, movedUp: false)
        XCTAssertFalse(s.isFollowing)
        s.finalLinesArrived(2)
        XCTAssertEqual(s.buttonTitle, "Latest (2 new)")
        s.jumped()
        XCTAssertEqual(s.newLines, 2, "another jump keeps counting")
        s.latest()
        XCTAssertFalse(s.isJumped)
        XCTAssertTrue(s.isFollowing)
        XCTAssertEqual(s.newLines, 0)
    }
}

// MARK: - The rows under a reader who scrolled up

extension LiveFollowStateTests {
    private func lines(_ range: Range<Int>) -> [LiveTranscriptLine] {
        range.map { LiveTranscriptLine(start: Double($0 * 4), end: Double($0 * 4 + 3), text: "line \($0)", side: .them) }
    }

    /// The panel shows the newest 300 rows: without a hold, every new line took one away above the reader.
    func testTheFirstRowStaysPutWhileTheReaderIsUp() {
        var s = LiveFollowState()
        var all = lines(0..<350)
        XCTAssertEqual(s.shown(all, newest: 300).first?.text, "line 50")
        s.scrolled(atBottom: false, movedUp: true, lines: all, newest: 300)
        all += lines(350..<400)
        XCTAssertEqual(s.shown(all, newest: 300).first?.text, "line 50")
        XCTAssertEqual(s.shown(all, newest: 300).last?.text, "line 399")
    }

    /// A second scroll up later must not move the hold down to the newest 300 of then.
    func testScrollingFurtherKeepsTheSameFirstRow() {
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: true, lines: lines(0..<350), newest: 300)
        s.scrolled(atBottom: false, movedUp: true, lines: lines(0..<380), newest: 300)
        XCTAssertEqual(s.shown(lines(0..<400), newest: 300).first?.text, "line 50")
    }

    /// Everything was on screen: a late line of the slower side that starts before it must still appear.
    func testWithEveryLineShownTheHoldIsTheBeginning() {
        var s = LiveFollowState()
        var all = lines(10..<20)
        s.scrolled(atBottom: false, movedUp: true, lines: all, newest: 300)
        all.insert(LiveTranscriptLine(start: 1, end: 2, text: "late", side: .me), at: 0)
        XCTAssertEqual(s.shown(all, newest: 300).first?.text, "late")
        all += lines(20..<400)
        XCTAssertEqual(s.shown(all, newest: 300).count, 391, "nothing slides off later either")
    }

    func testFollowingAgainShowsTheNewestRows() {
        var all = lines(0..<350)
        var s = LiveFollowState()
        s.scrolled(atBottom: false, movedUp: true, lines: all, newest: 300)
        all += lines(350..<400)
        s.scrolled(atBottom: true, movedUp: false, lines: all, newest: 300)
        XCTAssertEqual(s.shown(all, newest: 300).map(\.text), all.suffix(300).map(\.text))

        s.scrolled(atBottom: false, movedUp: true, lines: all, newest: 300)
        s.latest()
        XCTAssertEqual(s.shown(all, newest: 300).first?.text, "line 100")

        s.scrolled(atBottom: false, movedUp: true, lines: all, newest: 300)
        s.jumped()
        s.latest()
        XCTAssertEqual(s.shown(all, newest: 300).first?.text, "line 100")
    }
}

// MARK: - Whose movement it was

/// The numbers are from the running panel (24 Dec 2026), where each of the first three stopped the following by itself.
final class LiveScrollTrackerTests: XCTestCase {
    private func tracker(top: Double, visible: Double, document: Double) -> LiveScrollTracker {
        var t = LiveScrollTracker()
        _ = t.observe(top: top, visible: visible, document: document, userScrolled: false)
        return t
    }

    func testTheViewGrowingIsNotTheReader() {
        var t = tracker(top: 3453, visible: 487, document: 3955)   // following, 15 short of the bottom
        let seen = t.observe(top: 3364, visible: 591, document: 3955, userScrolled: false)
        XCTAssertFalse(seen.movedUp)
        XCTAssertTrue(seen.atBottom)
    }

    func testTheViewGrowingShortOfTheBottomIsNotTheReaderEither() {
        var t = tracker(top: 3453, visible: 487, document: 3955)
        XCTAssertFalse(t.observe(top: 3420, visible: 517, document: 3955, userScrolled: false).movedUp)
    }

    func testTextThatShrinksIsNotTheReader() {
        var t = tracker(top: 3453, visible: 487, document: 3955)
        XCTAssertFalse(t.observe(top: 3413, visible: 487, document: 3915, userScrolled: false).movedUp)
    }

    func testAScrollUpIsTheReader() {
        var t = tracker(top: 3453, visible: 487, document: 3955)
        let seen = t.observe(top: 3300, visible: 487, document: 3955, userScrolled: false)
        XCTAssertTrue(seen.movedUp)
        XCTAssertFalse(seen.atBottom)
    }

    /// New text can land in the middle of a gesture, and a lazy stack corrects its height as it is scrolled.
    func testAUsersOwnScrollCountsWhateverElseChanged() {
        var t = tracker(top: 3453, visible: 487, document: 3955)
        XCTAssertTrue(t.observe(top: 3300, visible: 487, document: 4010, userScrolled: true).movedUp)
    }

    func testTheFirstLookAndAMoveDownAreNotAScrollUp() {
        var t = LiveScrollTracker()
        XCTAssertFalse(t.observe(top: 0, visible: 487, document: 900, userScrolled: true).movedUp)
        let seen = t.observe(top: 413, visible: 487, document: 900, userScrolled: true)
        XCTAssertFalse(seen.movedUp)
        XCTAssertTrue(seen.atBottom)
    }
}
