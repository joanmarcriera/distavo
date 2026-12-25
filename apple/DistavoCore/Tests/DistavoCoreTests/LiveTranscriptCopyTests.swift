// LiveTranscriptCopyTests - the text the panel's Copy puts on the clipboard: names only where the panel shows them.
import XCTest
@testable import DistavoCore

final class LiveTranscriptCopyTests: XCTestCase {
    private func line(_ start: Double, _ text: String, _ side: LiveSide, end: Double? = nil) -> LiveTranscriptLine {
        LiveTranscriptLine(start: start, end: end ?? start + 1, text: text, side: side)
    }

    private func log(_ lines: [LiveTranscriptLine]) -> LiveTranscriptLog {
        var out = LiveTranscriptLog()
        for l in lines { out.append(l) }
        return out
    }

    /// A call whose first 100 s are a room: the other side is first heard at 100.
    private func mixed() -> (LiveTranscriptLog, LiveRoomMode) {
        let mine = line(10, "can you hear me", .me)
        let call = line(100, "yes we can hear you", .them, end: 102)
        var room = LiveRoomMode()
        room.observe([call], now: 102, shownStart: 10, shownEnd: 11, lines: [mine, call])
        return (log([mine, call, line(120, "good then", .me)]), room)
    }

    func testARoomCopiesNoNames() {
        let l = log([line(5, "hello", .me), line(3_605, "goodbye", .them)])
        XCTAssertEqual(LiveTranscriptCopy.text(l.lines, room: LiveRoomMode()), "[00:05] hello\n[1:00:05] goodbye")
    }

    func testEachLineIsNamedAsThePanelShowsIt() {
        let (l, room) = mixed()
        XCTAssertEqual(LiveTranscriptCopy.text(l.lines, room: room),
                       "[00:10] can you hear me\n[01:40] them: yes we can hear you\n[02:00] me: good then")
    }

    func testAnUnknownSpeakerGetsNoName() {
        let (_, room) = mixed()
        XCTAssertEqual(LiveTranscriptCopy.text([line(200, "who is this", .unknown)], room: room), "[03:20] who is this")
    }

    func testTheLastMinutesOnly() {
        let (l, room) = mixed()
        XCTAssertEqual(LiveTranscriptCopy.text(l, room: room, lastMinutes: 1, now: 150),
                       "[01:40] them: yes we can hear you\n[02:00] me: good then")
        XCTAssertEqual(LiveTranscriptCopy.text(l, room: room, lastMinutes: 5, now: 150),
                       LiveTranscriptCopy.text(l.lines, room: room))
        XCTAssertEqual(LiveTranscriptCopy.text(l, room: room, lastMinutes: 1, now: 500), "")
        XCTAssertEqual(LiveTranscriptCopy.text(l, room: room, lastMinutes: 0, now: 150), "")
    }

    /// A clock that cannot be read means "the end of the log", as for Catch me up.
    func testANonFiniteNowIsTheEndOfTheLog() {
        let (l, room) = mixed()
        XCTAssertEqual(LiveTranscriptCopy.text(l, room: room, lastMinutes: 1, now: .nan),
                       "[01:40] them: yes we can hear you\n[02:00] me: good then")
    }

    func testNothingToCopy() {
        XCTAssertEqual(LiveTranscriptCopy.text([], room: LiveRoomMode()), "")
        XCTAssertEqual(LiveTranscriptCopy.bullets([]), "")
    }

    func testCatchUpLinesAreCopiedAsShown() {
        XCTAssertEqual(LiveTranscriptCopy.bullets(["They agreed.", "Friday."]), "\u{2022} They agreed.\n\u{2022} Friday.")
    }

    func testTheMenuMinutesAreWithinCatchUpsRange() {
        XCTAssertEqual(LiveCatchUp.menuMinutes, [1, 5, 10])
        XCTAssertTrue(LiveCatchUp.menuMinutes.allSatisfy(LiveCatchUp.minutesRange.contains))
        XCTAssertEqual(LiveCatchUp.minutesLabel(1), "Last 1 Minute")
        XCTAssertEqual(LiveCatchUp.minutesLabel(5), "Last 5 Minutes")
    }
}
