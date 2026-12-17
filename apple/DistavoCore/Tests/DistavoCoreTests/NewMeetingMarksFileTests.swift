import AVFoundation
import XCTest
@testable import DistavoCore

/// The file side of "Mark New Meeting": cutting the held-back take at every mark (`SplitPlan.cutParts`, built
/// on `TwoMeetingsSplit.splitPart`) and sending what was typed and marked to the part its time falls in
/// (`SplitPlan.route`). Generated audio and invented text only.
final class NewMeetingMarksFileTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("distavo-marks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private let rate = 8_000.0
    private func value(_ i: Int, _ ch: Int) -> Float { Float((i + ch * 7) % 20_000 - 10_000) / 32_768 }

    private func take(_ name: String, seconds: Int) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: RecordingStorageFormat.full.fileSettings(sampleRate: rate),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(rate))!
        for s in 0..<seconds {
            buffer.frameLength = AVAudioFrameCount(rate)
            for ch in 0..<2 { for i in 0..<Int(rate) { buffer.floatChannelData![ch][i] = value(s * Int(rate) + i, ch) } }
            try file.write(from: buffer)
        }
        return url
    }

    private func channel(_ url: URL, _ ch: Int) throws -> [Float] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![ch], count: Int(buffer.frameLength)))
    }

    private func plan(_ marks: [Double], duration: Double) -> SplitPlan {
        var m = NewMeetingMarks()
        for t in marks { m.add(at: t) }
        return m.plan(duration: duration)
    }

    // MARK: Cutting

    func testTwoMarksCutTheTakeIntoThreePartsWithoutLosingAFrame() throws {
        let head = try take("a.wav.part", seconds: 120)
        let p2 = dir.appendingPathComponent("b.wav.part"), p3 = dir.appendingPathComponent("c.wav.part")
        let plan = plan([40, 85.5], duration: 120)
        let result = plan.cutParts(part: head, secondParts: [p2, p3])
        XCTAssertEqual(result.done, 2)
        XCTAssertNil(result.error)
        for ch in 0..<2 {
            let all = try channel(head, ch) + channel(p2, ch) + channel(p3, ch)
            XCTAssertEqual(all, (0..<Int(120 * rate)).map { value($0, ch) }, "channel \(ch)")
        }
        XCTAssertEqual(try channel(head, 0).count, Int(40 * rate))
        XCTAssertEqual(try channel(p2, 0).count, Int(45.5 * rate))
        XCTAssertEqual(try channel(p3, 0).count, Int(34.5 * rate))
        // No temporary file is left where the recovery of interrupted recordings or the scanner could find it.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(),
                       ["a.wav.part", "b.wav.part", "c.wav.part"])
    }

    func testAFailureOnTheNextCutKeepsWhatWasCutAndLosesNothing() throws {
        let head = try take("a.wav.part", seconds: 120)
        let p2 = dir.appendingPathComponent("b.wav.part"), p3 = dir.appendingPathComponent("c.wav.part")
        try Data("occupied".utf8).write(to: p2)   // the name for the middle part is taken
        let plan = plan([40, 85.5], duration: 120)
        let result = plan.cutParts(part: head, secondParts: [p2, p3])
        XCTAssertEqual(result.done, 1, "the last cut was made first and stays")
        XCTAssertNotNil(result.error)
        XCTAssertEqual(try Data(contentsOf: p2), Data("occupied".utf8), "somebody else's file is never touched")
        // What is left is the head up to the first remaining cut (85.5 s) and the last part: all of the take.
        for ch in 0..<2 {
            XCTAssertEqual(try channel(head, ch) + channel(p3, ch), (0..<Int(120 * rate)).map { value($0, ch) })
        }
        let kept = plan.keepingLast(result.done)
        XCTAssertEqual(kept.cuts, [85.5])
    }

    func testAFileThatDisagreesWithTheClockChangesNothing() throws {
        let head = try take("a.wav.part", seconds: 60)
        let before = try Data(contentsOf: head)
        let p2 = dir.appendingPathComponent("b.wav.part")
        let result = plan([35], duration: 75).cutParts(part: head, secondParts: [p2])   // clock says 75 s, file has 60
        XCTAssertEqual(result.done, 0)
        XCTAssertNotNil(result.error)
        XCTAssertEqual(try Data(contentsOf: head), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: p2.path))
    }

    func testTheWrongNumberOfFileNamesIsAnErrorNotACrash() throws {
        let head = try take("a.wav.part", seconds: 100)
        let result = plan([35], duration: 100).cutParts(part: head, secondParts: [])
        XCTAssertEqual(result.done, 0)
        XCTAssertEqual(result.error as? SplitPlan.PlanError, .countMismatch)
        XCTAssertThrowsError(try plan([35], duration: 100).route(workDir: dir, bases: ["one"], sources: [nil]))
    }

    func testNoCutsIsNothingToDo() throws {
        let head = try take("a.wav.part", seconds: 60)
        let result = plan([], duration: 60).cutParts(part: head, secondParts: [])
        XCTAssertEqual(result.done, 0)
        XCTAssertNil(result.error)
    }

    // MARK: Typed notes and key moments

    func testTypedNotesAndKeyMomentsGoToThePartTheirTimeFallsIn() throws {
        var notes = ScratchpadNotes(lines: [
            .init(offsetSeconds: 5, text: "first meeting"),
            .init(offsetSeconds: 700, text: "second meeting, opening"),
            .init(offsetSeconds: 900, text: "second meeting, later"),
            .init(offsetSeconds: 1700, text: "third meeting", flagged: true),
        ], people: "Ada")
        notes.version = 1
        try notes.save(workDir: dir, base: "one")
        try RecordingBookmarks(marks: [.init(offsetSeconds: 10, label: "a"), .init(offsetSeconds: 1000, label: "b"),
                                       .init(offsetSeconds: 1650.5, label: "c")], source: "one.wav").save(workDir: dir, base: "one")

        let plan = plan([600, 1500], duration: 2000)
        let moved = try plan.route(workDir: dir, bases: ["one", "two", "three"], sources: ["one.wav", "two.wav", "three.wav"])
        XCTAssertEqual(moved.lines, 3)
        XCTAssertEqual(moved.marks, 2)

        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "one")?.lines.map(\.text), ["first meeting"])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "one")?.people, "Ada", "the people typed stay with the first part")
        let two = try XCTUnwrap(ScratchpadNotes.load(workDir: dir, base: "two"))
        XCTAssertEqual(two.lines.map(\.text), ["second meeting, opening", "second meeting, later"])
        XCTAssertEqual(two.lines.map(\.offsetSeconds), [100, 300], "re-timed to the start of the second part")
        let three = try XCTUnwrap(ScratchpadNotes.load(workDir: dir, base: "three"))
        XCTAssertEqual(three.lines.map(\.offsetSeconds), [200])
        XCTAssertEqual(three.lines.map(\.flagged), [true])

        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "one"),
                       RecordingBookmarks(marks: [.init(offsetSeconds: 10, label: "a")], source: "one.wav"))
        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "two"),
                       RecordingBookmarks(marks: [.init(offsetSeconds: 400, label: "b")], source: "two.wav"))
        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "three"),
                       RecordingBookmarks(marks: [.init(offsetSeconds: 150.5, label: "c")], source: "three.wav"))
    }

    func testRoutingWithNothingTypedIsNotAnError() throws {
        let moved = try plan([600], duration: 2000).route(workDir: dir, bases: ["one", "two"], sources: [nil, nil])
        XCTAssertEqual(moved.lines + moved.marks, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testRoutingUsesOnlyTheCutsThatWereMade() throws {
        try ScratchpadNotes(lines: [.init(offsetSeconds: 700, text: "x"), .init(offsetSeconds: 1700, text: "y")])
            .save(workDir: dir, base: "one")
        // Only the last of two planned cuts was made: two parts, the cut at 1500.
        let kept = plan([600, 1500], duration: 2000).keepingLast(1)
        try kept.route(workDir: dir, bases: ["one", "three"], sources: [nil, nil])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "one")?.lines.map(\.text), ["x"])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "three")?.lines.map(\.text), ["y"])
    }
}

/// The option itself.
final class NewMeetingMarkerOptionTests: XCTestCase {

    func testOffForAConfigThatPredatesItAndForFreshInstalls() throws {
        let old = try JSONDecoder().decode(RecordingOptions.self, from: Data(#"{"mic_auto_switch": true}"#.utf8))
        XCTAssertFalse(old.newMeetingMarker)
        XCTAssertFalse(old.newMeetingHotkeyEnabled)
        XCTAssertFalse(RecordingOptions().newMeetingMarker)
        XCTAssertFalse(Config.recommendedForThisMac().recording.newMeetingMarker)
        XCTAssertFalse(Config.recommendedForThisMac().recording.newMeetingHotkeyEnabled)
    }

    func testRoundTripsAndAWrongTypeIsOff() throws {
        var on = RecordingOptions()
        on.newMeetingMarker = true
        on.newMeetingHotkeyEnabled = true
        on.newMeetingHotkey = HotkeySpec(keyCode: 45, modifiers: HotkeySpec.control | HotkeySpec.option)
        let back = try JSONDecoder().decode(RecordingOptions.self, from: JSONEncoder().encode(on))
        XCTAssertEqual(back, on)
        let wrong = try JSONDecoder().decode(RecordingOptions.self,
                                             from: Data(#"{"new_meeting_marker": "yes", "new_meeting_hotkey": {"key_code": 1, "modifiers": 0}}"#.utf8))
        XCTAssertFalse(wrong.newMeetingMarker)
        XCTAssertEqual(wrong.newMeetingHotkey, .newMeetingDefault, "an invalid shortcut falls back to the default")
    }

    func testTheShortcutMayNotBeTheOneOfAnotherShortcut() {
        var o = RecordingOptions()
        o.newMeetingMarker = true
        o.newMeetingHotkeyEnabled = true
        XCTAssertNil(o.newMeetingHotkeyProblem)
        o.bookmarkHotkeyEnabled = true
        o.bookmarkHotkey = o.newMeetingHotkey
        XCTAssertNotNil(o.newMeetingHotkeyProblem, "same as the key-moment shortcut")
        o.bookmarkHotkeyEnabled = false
        o.recordHotkeyEnabled = true
        o.recordHotkey = o.newMeetingHotkey
        XCTAssertNotNil(o.newMeetingHotkeyProblem, "same as the record shortcut")
        o.newMeetingHotkeyEnabled = false
        XCTAssertNil(o.newMeetingHotkeyProblem, "switched off: nothing to report")
    }

    func testTheDefaultShortcutIsNotTheOtherDefaults() {
        XCTAssertNotEqual(HotkeySpec.newMeetingDefault, HotkeySpec.default)
        XCTAssertNotEqual(HotkeySpec.newMeetingDefault, HotkeySpec.recordDefault)
        XCTAssertTrue(HotkeySpec.newMeetingDefault.isValid)
    }
}
