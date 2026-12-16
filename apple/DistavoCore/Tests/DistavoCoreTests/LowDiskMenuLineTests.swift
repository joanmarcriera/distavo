import XCTest
@testable import DistavoCore

/// The menu's low-disk line (Vikunja #6670): shown under 25 GB free on the recordings volume, hidden otherwise
/// and when the volume cannot be read; read at most once a minute.
final class LowDiskMenuLineTests: XCTestCase {
    func testHiddenAtOrAboveThresholdAndWhenUnknown() {
        XCTAssertNil(RecordingStorage.lowDiskMenuLine(freeBytes: nil))
        XCTAssertNil(RecordingStorage.lowDiskMenuLine(freeBytes: -1))
        XCTAssertNil(RecordingStorage.lowDiskMenuLine(freeBytes: 25_000_000_000))
        XCTAssertNil(RecordingStorage.lowDiskMenuLine(freeBytes: 400_000_000_000))
    }

    func testShownJustUnderTheThresholdRoundedDownNeverUp() {
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 24_999_999_999), "Low disk space: 24 GB free")
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 10_000_000_000), "Low disk space: 10 GB free")
    }

    func testUnderTenGigabytesOneDecimalAndAnEmptyDiskIsAReal0() {
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 9_960_000_000), "Low disk space: 9.9 GB free")
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 3_400_000_000), "Low disk space: 3.4 GB free")
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 40_000_000), "Low disk space: 0.0 GB free")
        XCTAssertEqual(RecordingStorage.lowDiskMenuLine(freeBytes: 0), "Low disk space: 0.0 GB free")
    }

    func testTheReadIsDueOncePerMinuteAndAClockThatWentBackNeverSilencesIt() {
        XCTAssertTrue(DiskLineThrottle.due(last: nil, now: 5))
        XCTAssertFalse(DiskLineThrottle.due(last: 100, now: 159.9))
        XCTAssertTrue(DiskLineThrottle.due(last: 100, now: 160))
        XCTAssertTrue(DiskLineThrottle.due(last: 500, now: 100), "last in the future")
    }
}
