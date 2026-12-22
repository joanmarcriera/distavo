import XCTest
@testable import DistavoCore

/// A test run must never write to the owner's activity log (2026-12-22: `StereoBalancer` and
/// `TrailingSilence` tests appended to it through the default `ActivityLog()`).
final class ActivityLogDefaultURLTests: XCTestCase {
    func testATestProcessIsRecognised() {
        XCTAssertTrue(ActivityLog.isUnitTestProcess)
    }

    func testDefaultLogOfATestRunIsNotTheOwnersLog() {
        let real = Config.homeDir.appendingPathComponent("Library/Logs/Distavo/distavo.log").standardizedFileURL.path
        XCTAssertNotEqual(ActivityLog.defaultURL.standardizedFileURL.path, real)
        XCTAssertNotEqual(ActivityLog().url.standardizedFileURL.path, real)
        XCTAssertTrue(ActivityLog.defaultURL.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    func testTheAppKeepsItsLog() {
        XCTAssertEqual(ActivityLog.defaultURL(underTests: false).path,
                       Config.homeDir.appendingPathComponent("Library/Logs/Distavo/distavo.log").path)
    }
}
