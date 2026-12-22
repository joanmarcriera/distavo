import Foundation

/// A timestamped, append-only activity log the user can read ("what was
/// processed, and when"). Persists to ~/Library/Logs/Distavo/distavo.log and
/// keeps recent lines available for in-app display.
public final class ActivityLog {
    public let url: URL
    private let queue = DispatchQueue(label: "es.joanmarcriera.distavo.activitylog")
    private let formatter: DateFormatter

    public init(url: URL = ActivityLog.defaultURL) {
        self.url = url
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        self.formatter = formatter
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    }

    /// The owner's log. A unit-test process never gets it: `StereoBalancer.balance` and
    /// `TrailingSilence.trim` default to `ActivityLog()`, and every test run that reached them appended
    /// lines to the real log (found 2026-12-22: lines stamped in the test process's time zone, an hour
    /// off, between the app's own). Under XCTest the default is a file in the temporary folder.
    public static var defaultURL: URL {
        defaultURL(underTests: isUnitTestProcess)
    }

    static func defaultURL(underTests: Bool) -> URL {
        if underTests {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("DistavoTests-\(ProcessInfo.processInfo.processIdentifier)/distavo.log")
        }
        return Config.homeDir.appendingPathComponent("Library/Logs/Distavo/distavo.log")
    }

    /// True inside an XCTest run (`swift test` or Xcode). The app never loads XCTest.
    static let isUnitTestProcess: Bool =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil

    /// Format a single line without writing it (testable).
    public func line(_ message: String, at date: Date = Date()) -> String {
        "[\(formatter.string(from: date))] \(message)"
    }

    /// Append a timestamped line; returns the formatted entry.
    @discardableResult
    public func append(_ message: String, at date: Date = Date()) -> String {
        let entry = line(message, at: date)
        queue.sync {
            let data = Data((entry + "\n").utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                handle.write(data)
            } else {
                try? data.write(to: url)
            }
        }
        return entry
    }

    /// The most recent `count` lines (oldest first).
    public func recent(_ count: Int = 50) -> [String] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        return Array(lines.suffix(count))
    }
}
