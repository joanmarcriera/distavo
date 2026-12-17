import XCTest
@testable import DistavoCore

/// Recorder write errors (Vikunja #7048): a failed `AVAudioFile.write` used to be dropped by `try?`.
final class RecordingWriteMonitorTests: XCTestCase {
    private let buffer = 0.02   // one 1 024-frame buffer at 48 kHz, about 21 ms

    func testGoodWritesNeverStopOrLog() {
        var m = RecordingWriteMonitor()
        for _ in 0..<5_000 { m.record(success: true, seconds: buffer) }
        XCTAssertFalse(m.stopDue)
        XCTAssertEqual(m.failedWrites, 0)
        XCTAssertNil(m.takeLogLine())
    }

    func testOneFailedWriteFollowedByGoodOnesStopsNothingAndIsLoggedOnce() {
        var m = RecordingWriteMonitor()
        m.record(success: true, seconds: buffer)
        m.record(success: false, seconds: buffer)
        for _ in 0..<1_000 { m.record(success: true, seconds: buffer) }
        XCTAssertFalse(m.stopDue)
        XCTAssertEqual(m.failedWrites, 1)
        let line = m.takeLogLine()
        XCTAssertNotNil(line)
        XCTAssertTrue(line?.contains("1 ") == true, "the line carries the count: \(line ?? "nil")")
        XCTAssertNil(m.takeLogLine(), "one line per recording, however often it is polled")
        m.record(success: false, seconds: buffer)
        XCTAssertNil(m.takeLogLine(), "a later failure does not log again")
    }

    func testFailuresInARowAreStopDueOnlyAfterThreeSecondsOfAudio() {
        var m = RecordingWriteMonitor()
        // 3.0 s = 150 buffers of 0.02 s: 149 failures are still tolerated.
        for _ in 0..<149 { m.record(success: false, seconds: buffer) }
        XCTAssertFalse(m.stopDue)
        m.record(success: false, seconds: buffer)
        m.record(success: false, seconds: buffer)
        XCTAssertTrue(m.stopDue)
    }

    func testAGoodWriteBreaksTheRun() {
        var m = RecordingWriteMonitor()
        for _ in 0..<100 { m.record(success: false, seconds: buffer) }
        m.record(success: true, seconds: buffer)
        for _ in 0..<100 { m.record(success: false, seconds: buffer) }
        XCTAssertFalse(m.stopDue, "two 2-second runs are not one 4-second run")
        XCTAssertEqual(m.failedWrites, 200)
        XCTAssertEqual(m.failedSeconds, 4.0, accuracy: 0.001)
    }

    func testStopDueStaysDueAndTheSummaryIsNumbersOnly() {
        var m = RecordingWriteMonitor()
        for _ in 0..<200 { m.record(success: false, seconds: buffer) }
        XCTAssertTrue(m.stopDue)
        m.record(success: true, seconds: buffer)
        XCTAssertTrue(m.stopDue, "once the stop is due a late good write does not withdraw it")
        let s = m.summary
        XCTAssertTrue(s.contains("200"), s)
        XCTAssertFalse(s.contains("/"), "no path in a log line: \(s)")
    }

    func testGarbageDurationsNeverCrashOrStopByThemselves() {
        var m = RecordingWriteMonitor()
        for bad in [Double.nan, -1, .infinity, 0] { m.record(success: false, seconds: bad) }
        XCTAssertFalse(m.stopDue)
        XCTAssertEqual(m.failedWrites, 4)
    }
}
