// LiveBehindNoticeTests - when the panel says that live text is behind (fake clock).
import XCTest
@testable import DistavoCore

final class LiveBehindNoticeTests: XCTestCase {
    func testNothingLostSaysNothing() {
        var n = LiveBehindNotice()
        for t in 0..<120 { XCTAssertFalse(n.observe(lostSeconds: 0, now: Double(t))) }
    }

    func testASecondOrMoreLostShowsTheLineAndItClearsAfterAQuietMinute() {
        var n = LiveBehindNotice()
        XCTAssertFalse(n.observe(lostSeconds: 0, now: 100))
        XCTAssertTrue(n.observe(lostSeconds: 4, now: 101))
        XCTAssertTrue(n.observe(lostSeconds: 4, now: 160), "the counter stays up; the line stays a minute")
        XCTAssertFalse(n.observe(lostSeconds: 4, now: 161))
        XCTAssertFalse(n.observe(lostSeconds: 4, now: 500), "a total that does not move never brings it back")
    }

    func testMoreLossKeepsItUp() {
        var n = LiveBehindNotice()
        XCTAssertTrue(n.observe(lostSeconds: 2, now: 0))
        XCTAssertTrue(n.observe(lostSeconds: 5, now: 50))
        XCTAssertTrue(n.observe(lostSeconds: 5, now: 100))
        XCTAssertFalse(n.observe(lostSeconds: 5, now: 110))
    }

    /// One block dropped because the ring's lock was busy is not "behind", however often it happens over a day.
    func testTinyDropsFarApartNeverShowIt() {
        var n = LiveBehindNotice()
        for i in 1...2_000 { XCTAssertFalse(n.observe(lostSeconds: Double(i) * 0.01, now: Double(i) * 30)) }
    }

    func testDropsCloseTogetherAddUp() {
        var n = LiveBehindNotice()
        var shown: [Bool] = []
        for i in 1...10 { shown.append(n.observe(lostSeconds: Double(i) * 0.25, now: Double(i))) }
        XCTAssertEqual(shown.firstIndex(of: true), 3, "at the fourth quarter second")
    }

    func testCountersThatStartAgainAreANewStart() {
        var n = LiveBehindNotice()
        XCTAssertTrue(n.observe(lostSeconds: 30, now: 0))
        XCTAssertTrue(n.observe(lostSeconds: 0, now: 10), "still within the minute")
        XCTAssertFalse(n.observe(lostSeconds: 0, now: 61))
        XCTAssertTrue(n.observe(lostSeconds: 2, now: 62), "counted from zero, not against the old 30")
    }

    func testGarbageIsIgnored() {
        var n = LiveBehindNotice()
        XCTAssertFalse(n.observe(lostSeconds: .nan, now: 0))
        XCTAssertFalse(n.observe(lostSeconds: 5, now: .nan))
        XCTAssertTrue(n.observe(lostSeconds: 5, now: 1))
    }

    /// A decode that hangs skips nothing until it returns: the audio moving on without one is behind too.
    func testHalfAMinuteOfAudioWithoutADecodeIsBehindUntilOneFinishes() {
        var n = LiveBehindNotice()
        XCTAssertFalse(n.observe(lostSeconds: 0, now: 0, decodes: 4, heardSeconds: 10))
        XCTAssertFalse(n.observe(lostSeconds: 0, now: 29, decodes: 4, heardSeconds: 39))
        XCTAssertTrue(n.observe(lostSeconds: 0, now: 30, decodes: 4, heardSeconds: 40))
        XCTAssertFalse(n.observe(lostSeconds: 0, now: 31, decodes: 5, heardSeconds: 41))
    }

    func testDecodesAtTheWidestHopAreNotBehind() {
        var n = LiveBehindNotice()
        for t in 0..<600 {
            XCTAssertFalse(n.observe(lostSeconds: 0, now: Double(t), decodes: t / 24, heardSeconds: Double(t)))
        }
    }

    func testTimePassingWithoutNewAudioIsNotBehind() {
        var n = LiveBehindNotice()
        for t in 0..<300 {
            XCTAssertFalse(n.observe(lostSeconds: 0, now: Double(t), decodes: 7, heardSeconds: 120))
        }
    }

    func testTheWordsOfTheLine() {
        XCTAssertEqual(LiveBehindNotice.line,
                       "Live text is behind; the recording is complete and will be transcribed in full.")
    }
}
