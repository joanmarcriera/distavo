import XCTest
@testable import DistavoCore

/// Free-space floor when a recording starts (Vikunja #6670).
final class RecordingStartCheckTests: XCTestCase {
    private let full = RecordingStorageFormat.full.bytesPerHour(sampleRate: 48_000)     // 1.38 GB/h
    private let compact = RecordingStorageFormat.int16.bytesPerHour(sampleRate: 48_000) // 0.69 GB/h

    private func verdict(_ free: Int64?, bph: Int? = nil, cap: Int = 8) -> RecordingStartCheck.Verdict {
        RecordingStartCheck.evaluate(freeBytes: free, bytesPerHour: bph ?? full, capHours: cap)
    }

    func testUnknownFreeSpaceStarts() {
        XCTAssertEqual(verdict(nil), .ok)
    }

    func testPlentyOfRoomIsOk() {
        XCTAssertEqual(verdict(50_000_000_000), .ok)
        XCTAssertEqual(verdict(Int64(full)), .ok, "exactly one hour left is not under the soft floor")
    }

    func testUnderOneHourIsLowWithTheMinutesLeft() {
        XCTAssertEqual(verdict(Int64(full / 2)), .low(minutesLeft: 30))
    }

    func testUnderTenMinutesIsRefused() {
        XCTAssertEqual(verdict(Int64(full / 7)), .refuse(minutesLeft: 8))
        XCTAssertEqual(verdict(0), .refuse(minutesLeft: 0))
    }

    func testTenMinutesExactlyStartsWithTheNotice() {
        XCTAssertEqual(verdict(Int64(full / 6)), .low(minutesLeft: 10), "10 min is low, not refused")
    }

    func testTheCompactFormatHasTwiceTheMinutesForTheSameBytes() {
        let free = Int64(full / 2)
        XCTAssertEqual(verdict(free), .low(minutesLeft: 30))
        // The same bytes are 60 min at 0.69 GB/h, exactly the soft floor: not low.
        XCTAssertEqual(verdict(free, bph: compact), .ok)
        XCTAssertEqual(verdict(free / 2, bph: compact), .low(minutesLeft: 30))
    }

    func testAShortCapLowersTheSoftFloor() {
        // A cap of one hour is the most the take can ever need; with 90 min of room nothing is low.
        XCTAssertEqual(verdict(Int64(full) * 3 / 2, cap: 1), .ok)
    }

    func testNonsenseInputsStart() {
        XCTAssertEqual(verdict(1_000, bph: 0), .ok)
        XCTAssertEqual(verdict(-5), .ok, "a negative figure is a read error, not a full disk")
    }

    func testWordingNamesTheCompactFormatOnlyWhenItHelps() {
        let refuseFull = RecordingStartCheck.refuseText(minutesLeft: 3, format: .full)
        XCTAssertTrue(refuseFull.body.contains("Compact"))
        let refuseCompact = RecordingStartCheck.refuseText(minutesLeft: 3, format: .int16)
        XCTAssertFalse(refuseCompact.body.contains("Compact"))
        let low = RecordingStartCheck.lowText(minutesLeft: 40, format: .full)
        XCTAssertTrue(low.body.contains("40 minutes"))
    }

    func testNoticeThrottle() {
        XCTAssertTrue(RecordingStartCheck.noticeDue(refused: true, last: nil, now: 100))
        XCTAssertFalse(RecordingStartCheck.noticeDue(refused: true, last: 100, now: 130))
        XCTAssertTrue(RecordingStartCheck.noticeDue(refused: true, last: 100, now: 100 + 121))
        XCTAssertFalse(RecordingStartCheck.noticeDue(refused: false, last: 100, now: 100 + 601), "a low-space notice waits an hour")
        XCTAssertTrue(RecordingStartCheck.noticeDue(refused: false, last: 100, now: 100 + 3601))
        XCTAssertTrue(RecordingStartCheck.noticeDue(refused: false, last: 5_000, now: 10), "a clock that went back never silences it for good")
    }
}
