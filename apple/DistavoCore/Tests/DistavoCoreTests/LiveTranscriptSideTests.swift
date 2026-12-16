// LiveTranscriptSideTests - per-side revision and settling of the live log (the live transcriber's updates are
// per side: a revision of one side must never remove or block the other side's lines).
import XCTest
@testable import DistavoCore

final class LiveTranscriptSideTests: XCTestCase {
    private func l(_ s: Double, _ e: Double, _ t: String, _ side: LiveSide) -> LiveTranscriptLine {
        LiveTranscriptLine(start: s, end: e, text: t, side: side)
    }

    func testRevisingOneSideKeepsTheOtherSidesLines() {
        var log = LiveTranscriptLog()
        log.append(l(10, 12, "their words", .them))
        XCTAssertTrue(log.revise(side: .me, from: 9, with: [l(9.5, 11, "my words", .me)]))
        XCTAssertEqual(log.lines.map(\.text), ["my words", "their words"])
    }

    func testRevisionReplacesOnlyItsOwnSideFromTheTime() {
        var log = LiveTranscriptLog()
        log.append(l(1, 2, "me early", .me))
        log.append(l(3, 4, "them a", .them))
        log.append(l(5, 6, "me late", .me))
        log.append(l(7, 8, "them b", .them))
        log.revise(side: .me, from: 4, with: [l(5, 6.5, "me late fixed", .me)])
        XCTAssertEqual(log.lines.map(\.text), ["me early", "them a", "me late fixed", "them b"])
        XCTAssertEqual(log.wordCount, 2 + 2 + 3 + 2)
    }

    func testInterleavedSidesStayOrderedByStart() {
        var log = LiveTranscriptLog()
        log.revise(side: .them, from: 0, with: [l(2, 3, "t2", .them), l(6, 7, "t6", .them)])
        log.revise(side: .me, from: 0, with: [l(1, 2, "m1", .me), l(4, 5, "m4", .me), l(8, 9, "m8", .me)])
        log.revise(side: .them, from: 6, with: [l(6.5, 7, "t6b", .them), l(7.5, 8, "t7", .them)])
        XCTAssertEqual(log.lines.map(\.text), ["m1", "t2", "m4", "t6b", "t7", "m8"])
        XCTAssertEqual(log.lastEnd, 9)
    }

    func testAReplacementLineTakesTheSideOfTheRevision() {
        var log = LiveTranscriptLog()
        log.revise(side: .them, from: 0, with: [l(1, 2, "x", .me)])
        XCTAssertEqual(log.lines.map(\.side), [.them])
    }

    func testSettlingOneSideDoesNotBlockTheOtherSidesLateLines() {
        var log = LiveTranscriptLog()
        log.revise(side: .me, from: 0, with: [l(1, 10, "me", .me)])
        log.settle(side: .me, upTo: 10)
        XCTAssertEqual(log.settledUntil(side: .me), 10)
        XCTAssertEqual(log.settledUntil(side: .them), 0)
        // The system side is slower: its line at 5 s arrives after the microphone settled at 10 s.
        XCTAssertTrue(log.append(l(5, 6, "them late", .them)))
        XCTAssertTrue(log.revise(side: .them, from: 4, with: [l(5, 6.5, "them later", .them)]))
        XCTAssertEqual(log.lines.map(\.text), ["me", "them later"])
        // The settled side itself refuses and clamps as before.
        XCTAssertFalse(log.append(l(9, 9.5, "too late", .me)))
        log.revise(side: .me, from: 2, with: [l(3, 12, "clamped", .me)])
        XCTAssertEqual(log.lines.filter { $0.side == .me }.map(\.text), ["me", "clamped"])
        XCTAssertEqual(log.lines.first { $0.text == "clamped" }?.start, 10)
    }

    func testSideSettleMovesForwardOnlyAndIgnoresGarbage() {
        var log = LiveTranscriptLog()
        log.settle(side: .them, upTo: 5)
        log.settle(side: .them, upTo: 3)
        log.settle(side: .them, upTo: .nan)
        log.settle(side: .them, upTo: .infinity)
        XCTAssertEqual(log.settledUntil(side: .them), 5)
    }

    func testNonFiniteRevisionTimeChangesNothing() {
        var log = LiveTranscriptLog()
        log.append(l(1, 2, "a", .me))
        XCTAssertFalse(log.revise(side: .me, from: .nan, with: []))
        XCTAssertEqual(log.lines.count, 1)
    }
}
