import XCTest
@testable import DistavoCore

/// The footer line of a day log (`DayMapNote.swift`). Invented times.
final class DayMapNoteTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private let start = Date(timeIntervalSince1970: 1_796_724_000)   // 10:00:00 UTC

    func testNamesEachStretchByItsClockTime() {
        let record = DayLogRecord(takeStart: start, stretches: [
            .init(offset: 0, takeOffset: 29 * 60, length: 147 * 60),
            .init(offset: 147 * 60, takeOffset: 238 * 60, length: 147 * 60),
        ])
        XCTAssertEqual(record.footerNote(timeZone: utc),
                       "Day log: 2 solo stretches of one recording joined (10:29-12:56, 13:58-16:25).")
    }

    func testOneStretchAndAnUnknownStart() {
        XCTAssertEqual(DayLogRecord(takeStart: start, stretches: [.init(offset: 0, takeOffset: 0, length: 600)])
                        .footerNote(timeZone: utc),
                       "Day log: 1 solo stretch of a longer recording (10:00-10:10).")
        XCTAssertEqual(DayLogRecord(takeStart: nil, stretches: [.init(offset: 0, takeOffset: 0, length: 600),
                                                                .init(offset: 600, takeOffset: 3000, length: 1200)])
                        .footerNote(timeZone: utc),
                       "Day log: 2 solo stretches of one recording joined (10 min, 20 min).")
    }

    func testALongDayIsCountedNotListed() {
        let many = (0..<11).map { DayLogRecord.Stretch(offset: Double($0) * 600, takeOffset: Double($0) * 1800, length: 600) }
        let note = DayLogRecord(takeStart: start, stretches: many).footerNote(timeZone: utc)
        XCTAssertEqual(note?.hasSuffix(", and 3 more)."), true)
        XCTAssertEqual(note?.hasPrefix("Day log: 11 solo stretches"), true)
    }

    func testNoStretchNoLine() {
        XCTAssertNil(DayLogRecord(takeStart: start, stretches: []).footerNote(timeZone: utc))
    }
}

/// The second look reaching the note (`DayMapNotes.secondLook`). Invented transcript.
final class DayMapNotesSecondLookTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func dir() throws -> URL {
        let d = TestTemp.root.appendingPathComponent("daymap-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// One voice dictating for twenty minutes, no question.
    private var monologue: [TranscriptSegments.Segment] {
        (0..<60).map { .init(start: Double($0) * 20, end: Double($0) * 20 + 15, text: "I am writing the report now.", speaker: "SPEAKER_00") }
    }

    func testNothingWithoutTheRecord() throws {
        XCTAssertEqual(DayMapNotes.secondLook(workDir: try dir(), base: "a", segments: monologue, timeZone: utc), [])
    }

    func testAConversationPartWithOneVoiceSaysSo() throws {
        let d = try dir()
        try DayMapRecord(take: "t.wav", takeStart: nil, kind: .conversation, ranges: [.init(start: 0, end: 1200)],
                         siblings: ["a"], unattended: false).save(workDir: d, base: "a")
        XCTAssertEqual(DayMapNotes.secondLook(workDir: d, base: "a", segments: monologue, timeZone: utc),
                       ["Day map: this looks like solo talk, not a conversation"])
        XCTAssertEqual(DayMapNotes.secondLook(workDir: d, base: "a", segments: [], timeZone: utc), [])
    }

    func testADayLogOfOneVoiceSaysNothing() throws {
        let d = try dir()
        try DayMapRecord(take: "t.wav", takeStart: nil, kind: .solo, ranges: [.init(start: 0, end: 1200)],
                         siblings: ["a"], unattended: false).save(workDir: d, base: "a")
        XCTAssertEqual(DayMapNotes.secondLook(workDir: d, base: "a", segments: monologue, timeZone: utc), [])
    }
}

/// The second look on a real transcript, treated as a day log. Skipped unless `DISTAVO_SECONDLOOK_SEGMENTS`
/// names a `.segments.json`; `DISTAVO_SECONDLOOK_START` is the clock time it began ("10:05:13"). Prints times only.
final class DayMapSecondLookLiveTests: XCTestCase {
    func testPrintFindings() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DISTAVO_SECONDLOOK_SEGMENTS"] else { throw XCTSkip("set DISTAVO_SECONDLOOK_SEGMENTS") }
        let url = URL(fileURLWithPath: path)
        let base = url.lastPathComponent.replacingOccurrences(of: ".segments.json", with: "")
        let timed = try XCTUnwrap(TranscriptSegments.load(workDir: url.deletingLastPathComponent(), base: base))
        let length = timed.segments.map(\.end).max() ?? 0
        let stretch = DayMapSecondLook.Stretch(offset: 0, length: length, clockLabel: env["DISTAVO_SECONDLOOK_START"] ?? "")
        for kind in [DayMap.Kind.solo, .conversation] {
            for f in DayMapSecondLook.judge(kind: kind, segments: timed.segments, dayLog: kind == .solo ? [stretch] : nil) {
                print("SECONDLOOK as", kind.rawValue, f.noteLine)
            }
        }
    }
}
