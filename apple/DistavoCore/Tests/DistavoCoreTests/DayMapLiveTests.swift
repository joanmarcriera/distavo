import XCTest
@testable import DistavoCore

/// The day-map rule on the levels of a real recording. Skipped unless `DISTAVO_DAYMAP_LEVELS` names a CSV
/// with one `mic,system` RMS pair per line, one line per second (made by `tools/noise-study/daymap.py`).
/// Prints times and kinds only.
final class DayMapLiveTests: XCTestCase {
    func testPrintTheMapOfARealDay() throws {
        guard let path = ProcessInfo.processInfo.environment["DISTAVO_DAYMAP_LEVELS"] else {
            throw XCTSkip("set DISTAVO_DAYMAP_LEVELS=<levels.csv>")
        }
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let samples: [TwoMeetingsSplit.Sample] = text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",").compactMap { Float($0) }
            return f.count == 2 ? .init(seconds: 1, mic: f[0], system: f[1]) : nil
        }
        let map = try XCTUnwrap(DayMap.map(samples: samples), "no map for \(samples.count) s")
        print("DAYMAP", map.logLine)
        for b in map.blocks { print("DAYMAP block", b.kind.rawValue, TwoMeetingsSplit.clock(b.start), TwoMeetingsSplit.clock(b.end)) }
        for p in map.parts {
            print("DAYMAP part ", p.kind.rawValue, TwoMeetingsSplit.clock(p.start), TwoMeetingsSplit.clock(p.end),
                  "silence", Int(p.silence / 60), "min")
        }
        XCTAssertEqual(map.parts.first?.start, 0)
        XCTAssertEqual(map.parts.last?.end, map.duration)
    }
}
