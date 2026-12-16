import AVFoundation
import XCTest
@testable import DistavoCore

/// The file side of the day map: one pass over the held-back take into its conversations and the day log, the
/// records that make the cut reversible, and the routing of what was typed and marked. Generated audio and
/// invented text only; nothing here reads a real recording or the owner's folders.
final class DayMapCutTests: XCTestCase {

    private var dir: URL!

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("distavo-daymap-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private let rate = 8_000.0

    /// The value of frame `i` on channel `ch`: exact in 16-bit and in Float32, different on every frame nearby.
    private func value(_ i: Int, _ ch: Int) -> Float { Float((i + ch * 7) % 20_000 - 10_000) / 32_768 }

    private func take(_ name: String, seconds: Int, format: RecordingStorageFormat) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.fileSettings(sampleRate: rate),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(rate))!
        for s in 0..<seconds {
            buffer.frameLength = AVAudioFrameCount(rate)
            for ch in 0..<2 { for i in 0..<Int(rate) { buffer.floatChannelData![ch][i] = value(s * Int(rate) + i, ch) } }
            try file.write(from: buffer)
        }
        return url
    }

    private func frames(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (0..<2).map { ch in Array(UnsafeBufferPointer(start: buffer.floatChannelData![ch], count: Int(buffer.frameLength))) }
    }

    private func bitDepth(_ url: URL) throws -> (bits: UInt32, float: Bool, rate: Double) {
        let format = try AVAudioFile(forReading: url).fileFormat   // kept alive: the description points into it
        let d = format.streamDescription.pointee
        return (d.mBitsPerChannel, d.mFormatFlags & kAudioFormatFlagIsFloat != 0, d.mSampleRate)
    }

    private func names() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() }

    private func dest(_ name: String) -> URL { dir.appendingPathComponent(name) }

    /// Six parts of a 150 s take: three conversations and three solo stretches, so three conversation files and
    /// one day log of three ranges. Boundaries that are not whole frames on purpose.
    private func sixPartMap(duration: Double = 150) -> DayMap.Map {
        let b = [0.0, 20, 35.00006, 70.0001, 85, 120.5, duration]
        let kinds: [DayMap.Kind] = [.conversation, .solo, .conversation, .solo, .conversation, .solo]
        let parts = (0..<6).map { DayMap.Part(kind: kinds[$0], start: b[$0], end: b[$0 + 1]) }
        return DayMap.Map(duration: duration, blocks: [], parts: parts)
    }

    private func frameRange(_ r: ClosedRange<Double>) -> Range<Int> {
        Int((r.lowerBound * rate).rounded())..<Int((r.upperBound * rate).rounded())
    }

    private func destinations(_ n: Int) -> [URL] { (0..<n).map { dest("out\($0).wav.part") } }

    // MARK: One pass, sample exact

    private func checkSixParts(_ format: RecordingStorageFormat) throws {
        let part = try take("Meeting 2031-01-01 10.00.00.wav.part", seconds: 150, format: format)
        let map = sixPartMap()
        let outputs = map.outputs
        XCTAssertEqual(outputs.map(\.kind), [.conversation, .solo, .conversation, .conversation])
        XCTAssertEqual(outputs[1].ranges.count, 3, "the day log holds three stretches")
        let out = destinations(outputs.count)

        let written = try DayMapCut.write(part: part, outputs: outputs, destinations: out, tickDuration: 150)

        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path), "the take goes only after every part is published")
        let total = Int(150 * rate)
        for (k, output) in outputs.enumerated() {
            let got = try frames(out[k])
            for ch in 0..<2 {
                let want = output.ranges.flatMap { r in frameRange(r).map { value($0, ch) } }
                XCTAssertEqual(got[ch], want, "output \(k) channel \(ch)")
            }
            XCTAssertEqual(written.files[k].destination, out[k])
            XCTAssertEqual(written.files[k].frames, Int64(got[0].count))
            let f = try bitDepth(out[k])
            XCTAssertEqual(f.bits, UInt32(format.bitDepth))
            XCTAssertEqual(f.float, format == .full)
            XCTAssertEqual(f.rate, rate)
        }
        XCTAssertEqual(written.totalFrames, Int64(total), "every frame of the take is in exactly one output")
        XCTAssertEqual(written.sampleRate, rate)
        // No temporary file is left where recovery of interrupted recordings or the scanner could find it.
        XCTAssertEqual(try names(), out.map(\.lastPathComponent).sorted())
    }

    func testSixPartsWithADayLogOfThreeRangesAreSampleExactInFullQuality() throws { try checkSixParts(.full) }
    func testSixPartsWithADayLogOfThreeRangesAreSampleExactInCompactStorage() throws { try checkSixParts(.int16) }

    func testTheDayLogReportsWhereEachRangeBeginsInsideItsFile() throws {
        let part = try take("t.wav.part", seconds: 150, format: .int16)
        let outputs = sixPartMap().outputs
        let written = try DayMapCut.write(part: part, outputs: outputs, destinations: destinations(4), tickDuration: 150)
        let log = written.files[1]
        let first = Double(frameRange(20...35.00006).count) / rate
        let second = first + Double(frameRange(70.0001...85).count) / rate
        XCTAssertEqual(log.rangeOffsets.count, 3)
        XCTAssertEqual(log.rangeOffsets[0], 0)
        XCTAssertEqual(log.rangeOffsets[1], first, accuracy: 1e-9)
        XCTAssertEqual(log.rangeOffsets[2], second, accuracy: 1e-9)
        // The seconds-based helper the sidecar routing uses agrees to within a frame.
        for (a, b) in zip(DayMapCut.rangeOffsets(of: outputs[1]), log.rangeOffsets) { XCTAssertEqual(a, b, accuracy: 2 / rate) }
        XCTAssertEqual(written.files[0].rangeOffsets, [0])
    }

    func testTheLastRangeRunsToTheRealEndOfTheFile() throws {
        // The tick clock said 148 s; the file holds 150. Nothing is left in no output.
        let part = try take("t.wav.part", seconds: 150, format: .int16)
        let outputs = sixPartMap(duration: 148).outputs
        let written = try DayMapCut.write(part: part, outputs: outputs, destinations: destinations(4), tickDuration: 148)
        XCTAssertEqual(written.totalFrames, Int64(150 * rate))
        let log = try frames(dest("out1.wav.part"))
        XCTAssertEqual(log[0].last, value(150 * Int(rate) - 1, 0))
    }

    func testAFileShorterThanTheTicksIsClampedNotShortChanged() throws {
        let part = try take("t.wav.part", seconds: 150, format: .int16)
        let outputs = sixPartMap(duration: 153).outputs
        let written = try DayMapCut.write(part: part, outputs: outputs, destinations: destinations(4), tickDuration: 153)
        XCTAssertEqual(written.totalFrames, Int64(150 * rate))
    }

    func testAnOutputWithOneRangeIsTheWholeTake() throws {
        let part = try take("t.wav.part", seconds: 30, format: .full)
        let only = [DayMap.Output(kind: .conversation, ranges: [0...30])]
        let written = try DayMapCut.write(part: part, outputs: only, destinations: [dest("one.wav.part")], tickDuration: 30)
        XCTAssertEqual(written.totalFrames, Int64(30 * rate))
        XCTAssertEqual(try frames(dest("one.wav.part"))[1], (0..<Int(30 * rate)).map { value($0, 1) })
    }

    // MARK: Refusals change nothing

    private func assertRefused(_ expected: DayMapCut.CutError, seconds: Int = 60, outputs: [DayMap.Output],
                               destinations out: [URL], tick: Double, preExisting: [String] = [],
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let part = try take("a.wav.part", seconds: seconds, format: .int16)
        let before = try Data(contentsOf: part)
        let others = try preExisting.map { try Data(contentsOf: dest($0)) }
        XCTAssertThrowsError(try DayMapCut.write(part: part, outputs: outputs, destinations: out, tickDuration: tick),
                             file: file, line: line) {
            XCTAssertEqual($0 as? DayMapCut.CutError, expected, file: file, line: line)
        }
        XCTAssertEqual(try Data(contentsOf: part), before, "the take is byte-identical", file: file, line: line)
        XCTAssertEqual(try names(), (["a.wav.part"] + preExisting).sorted(), "nothing was written", file: file, line: line)
        for (name, data) in zip(preExisting, others) { XCTAssertEqual(try Data(contentsOf: dest(name)), data, file: file, line: line) }
        try FileManager.default.removeItem(at: part)
    }

    private let halves = [DayMap.Output(kind: .conversation, ranges: [0...30]), DayMap.Output(kind: .solo, ranges: [30...60])]

    func testADifferentNumberOfDestinationsChangesNothing() throws {
        try assertRefused(.countMismatch, outputs: halves, destinations: [dest("x.wav.part")], tick: 60)
        try assertRefused(.countMismatch, outputs: halves, destinations: destinations(3), tick: 60)
    }

    func testATakenDestinationChangesNothing() throws {
        let existing = try take("x.wav.part", seconds: 1, format: .int16)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path))
        try assertRefused(.nameTaken, outputs: halves, destinations: [dest("y.wav.part"), existing], tick: 60,
                          preExisting: ["x.wav.part"])
    }

    func testTwoOutputsForOneDestinationChangeNothing() throws {
        try assertRefused(.nameTaken, outputs: halves, destinations: [dest("x.wav.part"), dest("x.wav.part")], tick: 60)
    }

    func testAClockThatDisagreesWithTheFileChangesNothing() throws {
        for said in [50.0, 66.0] {
            try assertRefused(.clockMismatch, outputs: halves, destinations: destinations(2), tick: said)
        }
    }

    func testRangesThatDoNotCoverTheTakeChangeNothing() throws {
        let d = destinations(2)
        // A hole in the middle.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [0...29]), .init(kind: .solo, ranges: [30...60])],
                          destinations: d, tick: 60)
        // An overlap.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [0...31]), .init(kind: .solo, ranges: [30...60])],
                          destinations: d, tick: 60)
        // Not starting at zero.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [2...30]), .init(kind: .solo, ranges: [30...60])],
                          destinations: d, tick: 60)
        // Stopping short of the end of the file by more than the clock may drift.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [0...30]), .init(kind: .solo, ranges: [30...50])],
                          destinations: d, tick: 60)
        // An empty range, and no outputs at all.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [0...0]), .init(kind: .solo, ranges: [0...60])],
                          destinations: d, tick: 60)
        try assertRefused(.rangesDoNotCover, outputs: [], destinations: [], tick: 60)
        // A range that begins beyond the end of the file.
        try assertRefused(.rangesDoNotCover, outputs: [.init(kind: .conversation, ranges: [0...61]), .init(kind: .solo, ranges: [61...62])],
                          destinations: d, tick: 60)
    }

    func testTheOutputsMayBeGivenInAnyOrderAsLongAsTheirRangesCover() throws {
        let part = try take("t.wav.part", seconds: 60, format: .int16)
        let outputs = [DayMap.Output(kind: .solo, ranges: [30...60]), DayMap.Output(kind: .conversation, ranges: [0...30])]
        let written = try DayMapCut.write(part: part, outputs: outputs, destinations: destinations(2), tickDuration: 60)
        XCTAssertEqual(written.files[0].frames, Int64(30 * rate))
        XCTAssertEqual(try frames(dest("out0.wav.part"))[0], (Int(30 * rate)..<Int(60 * rate)).map { value($0, 0) })
    }

    // MARK: Cancelling and failing

    func testCancellingInTheMiddleOfThePassRemovesTheTempsAndKeepsTheTake() throws {
        let part = try take("a.wav.part", seconds: 60, format: .int16)
        let before = try Data(contentsOf: part)
        var polls = 0
        XCTAssertThrowsError(try DayMapCut.write(part: part, outputs: halves, destinations: destinations(2), tickDuration: 60,
                                                 cancelled: { polls += 1; return polls > 5 })) {
            XCTAssertTrue($0 is CancellationError)
        }
        XCTAssertGreaterThan(polls, 5, "it was polled per chunk, mid-pass")
        XCTAssertEqual(try Data(contentsOf: part), before)
        XCTAssertEqual(try names(), ["a.wav.part"])
    }

    func testCancellingBeforeTheFirstChunkWritesNothing() throws {
        let part = try take("a.wav.part", seconds: 60, format: .int16)
        XCTAssertThrowsError(try DayMapCut.write(part: part, outputs: halves, destinations: destinations(2), tickDuration: 60,
                                                 cancelled: { true })) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(try names(), ["a.wav.part"])
    }

    func testAFailedPublishRemovesWhatWasPublishedAndKeepsTheTake() throws {
        let part = try take("a.wav.part", seconds: 150, format: .int16)
        let before = try Data(contentsOf: part)
        let outputs = sixPartMap().outputs
        var calls = 0
        XCTAssertThrowsError(try DayMapCut.perform(part: part, outputs: outputs, destinations: destinations(4), tickDuration: 150,
                                                   cancelled: { false },
                                                   rename: { from, to in
                                                       calls += 1
                                                       if calls == 3 { throw CocoaError(.fileWriteNoPermission) }
                                                       try FileManager.default.moveItem(at: from, to: to)
                                                   },
                                                   removeTake: { try FileManager.default.removeItem(at: $0) })) {
            guard case .publishFailed = $0 as? DayMapCut.CutError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(calls, 3)
        XCTAssertEqual(try Data(contentsOf: part), before)
        XCTAssertEqual(try names(), ["a.wav.part"], "the two published parts and every temp are gone")
    }

    func testATakeThatCannotBeRemovedMeansTheCutIsUndoneAndTheTakeStays() throws {
        let part = try take("a.wav.part", seconds: 60, format: .int16)
        let before = try Data(contentsOf: part)
        XCTAssertThrowsError(try DayMapCut.perform(part: part, outputs: halves, destinations: destinations(2), tickDuration: 60,
                                                   cancelled: { false },
                                                   rename: { try FileManager.default.moveItem(at: $0, to: $1) },
                                                   removeTake: { _ in throw CocoaError(.fileWriteNoPermission) })) {
            guard case .takeNotRemoved = $0 as? DayMapCut.CutError else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try Data(contentsOf: part), before)
        XCTAssertEqual(try names(), ["a.wav.part"])
    }

    func testATakeThatIsGoneAfterAFailedRemoveCountsAsRemoved() throws {
        let part = try take("a.wav.part", seconds: 60, format: .int16)
        let written = try DayMapCut.perform(part: part, outputs: halves, destinations: destinations(2), tickDuration: 60,
                                            cancelled: { false },
                                            rename: { try FileManager.default.moveItem(at: $0, to: $1) },
                                            removeTake: { try FileManager.default.removeItem(at: $0); throw CocoaError(.fileWriteUnknown) })
        XCTAssertEqual(written.totalFrames, Int64(60 * rate))
        XCTAssertEqual(try names(), ["out0.wav.part", "out1.wav.part"])
    }

    // MARK: The records

    func testTheRecordOfEveryOutputRoundTripsAndNamesItsSiblings() throws {
        let takeStart = Date(timeIntervalSince1970: 1_925_000_000)
        let outputs = sixPartMap().outputs
        let bases = ["Meeting A", "Meeting B", "Meeting C", "Meeting D"]
        let records = DayMapCut.records(take: "Meeting 2031-01-01 10.00.00.wav", takeStart: takeStart, outputs: outputs,
                                        bases: bases, unattended: true)
        XCTAssertEqual(records.count, 4)
        XCTAssertEqual(records.map(\.kind), [.conversation, .solo, .conversation, .conversation])
        XCTAssertEqual(records[1].ranges.count, 3)
        XCTAssertEqual(records[1].ranges[2].start, 120.5)
        XCTAssertEqual(records[0].siblings, bases, "all outputs of the cut, in time order, the output itself included")
        XCTAssertTrue(records.allSatisfy(\.unattended))

        try DayMapCut.saveRecords(records, workDir: dir, bases: bases)
        for (record, base) in zip(records, bases) {
            XCTAssertEqual(DayMapRecord.load(workDir: dir, base: base), record)
        }
        XCTAssertTrue(try names().contains("Meeting B.daymap.json"))
        XCTAssertEqual(DayMapRecord.load(workDir: dir, base: "Meeting A")?.takeStart, takeStart)
    }

    func testSiblingsAreInTimeOrderWhateverOrderTheOutputsComeIn() throws {
        let outputs = [DayMap.Output(kind: .solo, ranges: [30...60]), DayMap.Output(kind: .conversation, ranges: [0...30])]
        let records = DayMapCut.records(take: "t.wav", takeStart: nil, outputs: outputs, bases: ["late", "early"], unattended: false)
        XCTAssertEqual(records.map(\.kind), [.solo, .conversation], "one record per output, in the order given")
        XCTAssertEqual(records.map(\.siblings), [["early", "late"], ["early", "late"]])
        XCTAssertEqual(DayMapCut.records(take: "t.wav", takeStart: nil, outputs: outputs, bases: ["one"], unattended: false), [])
    }

    func testARecordThatCannotBeWrittenTakesTheOthersBackWithIt() throws {
        let bases = ["a", "b", "c"]
        let outputs = [DayMap.Output(kind: .conversation, ranges: [0...10]), DayMap.Output(kind: .solo, ranges: [10...20]),
                       DayMap.Output(kind: .conversation, ranges: [20...30])]
        try FileManager.default.createDirectory(at: DayMapRecord.url(workDir: dir, base: "c"), withIntermediateDirectories: true)
        let records = DayMapCut.records(take: "t.wav", takeStart: nil, outputs: outputs, bases: bases, unattended: false)
        XCTAssertThrowsError(try DayMapCut.saveRecords(records, workDir: dir, bases: bases))
        XCTAssertNil(DayMapRecord.load(workDir: dir, base: "a"))
        XCTAssertEqual(try names(), ["c.daymap.json"], "only the obstruction is left")
    }

    func testTheDayLogRecordKnowsTheClockTimeOfEveryStretch() throws {
        let start = Date(timeIntervalSince1970: 1_925_000_000)
        let outputs = sixPartMap().outputs
        let log = DayLogRecord(output: outputs[1], rangeOffsets: DayMapCut.rangeOffsets(of: outputs[1]), takeStart: start)
        XCTAssertEqual(log.stretches.count, 3)
        XCTAssertEqual(log.stretches[0].offset, 0)
        XCTAssertEqual(log.stretches[1].takeOffset, 70.0001, accuracy: 1e-9)
        XCTAssertEqual(log.stretches[1].length, 85 - 70.0001, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(log.clockStart(of: log.stretches[2])).timeIntervalSince(start), 120.5, accuracy: 1e-9)
        try log.save(workDir: dir, base: "Day")
        XCTAssertEqual(DayLogRecord.load(workDir: dir, base: "Day"), log)
        XCTAssertTrue(try names().contains("Day.daylog.json"))
        XCTAssertNil(DayLogRecord(output: outputs[1], rangeOffsets: [0, 1, 2], takeStart: nil).clockStart(of: log.stretches[0]))
    }

    func testTheRecordsAreSidecarsOfTheDayModeDisposal() {
        XCTAssertTrue(DayModeDisposal.isSidecar("Meeting x.daymap.json", of: "Meeting x"))
        XCTAssertTrue(DayModeDisposal.isSidecar("Meeting x.daylog.json", of: "Meeting x"))
    }

    // MARK: What was typed and marked during the recording

    private let routedOutputs = [
        DayMap.Output(kind: .conversation, ranges: [0...20]),
        DayMap.Output(kind: .solo, ranges: [20...35, 70...85, 120...150]),
        DayMap.Output(kind: .conversation, ranges: [35...70]),
        DayMap.Output(kind: .conversation, ranges: [85...120]),
    ]
    private let routedBases = ["first", "log", "second", "third"]
    private let routedSources = ["first.wav", "log.wav", "second.wav", "third.wav"]

    private func writeTakeSidecars(base: String = "take") throws {
        try ScratchpadNotes(lines: [
            .init(offsetSeconds: 5, text: "in the first conversation", flagged: true),
            .init(offsetSeconds: 25, text: "in the first stretch of the day log"),
            .init(offsetSeconds: 50, text: "in the second conversation"),
            .init(offsetSeconds: 75, text: "in the second stretch of the day log"),
            .init(offsetSeconds: 90, text: "in the third conversation"),
            .init(offsetSeconds: 130, text: "in the third stretch of the day log", flagged: true),
        ], people: "Ada, Grace").save(workDir: dir, base: base)
        try RecordingBookmarks(marks: [.init(offsetSeconds: 80, label: "log"), .init(offsetSeconds: 100.5, label: "third")],
                               source: "take.wav").save(workDir: dir, base: base)
    }

    func testTypedNotesAndKeyMomentsGoToTheOutputHoldingTheirTimeRetimedThroughTheDayLog() throws {
        try writeTakeSidecars()
        let moved = try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases,
                                        sources: routedSources)
        XCTAssertEqual(moved.lines, 6)
        XCTAssertEqual(moved.marks, 2)

        func lines(_ base: String) -> [(Int, String)] {
            (ScratchpadNotes.load(workDir: dir, base: base)?.lines ?? []).map { ($0.offsetSeconds, $0.text) }
        }
        XCTAssertEqual(lines("first").map(\.0), [5])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "first")?.lines.first?.flagged, true)
        // Day log: ranges start at 0, 15 and 30 inside the file.
        XCTAssertEqual(lines("log").map(\.0), [5, 20, 40])
        XCTAssertEqual(lines("log").map(\.1), ["in the first stretch of the day log", "in the second stretch of the day log",
                                                "in the third stretch of the day log"])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "log")?.lines.last?.flagged, true)
        XCTAssertEqual(lines("second").map(\.0), [15])
        XCTAssertEqual(lines("third").map(\.0), [5])

        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "log"),
                       RecordingBookmarks(marks: [.init(offsetSeconds: 25, label: "log")], source: "log.wav"))
        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "third"),
                       RecordingBookmarks(marks: [.init(offsetSeconds: 15.5, label: "third")], source: "third.wav"))
        XCTAssertNil(RecordingBookmarks.load(workDir: dir, base: "first"))
        XCTAssertNil(RecordingBookmarks.load(workDir: dir, base: "second"))

        // Typed people stay with the first conversation and are never copied.
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "first")?.people, "Ada, Grace")
        for base in ["log", "second", "third"] { XCTAssertNil(ScratchpadNotes.load(workDir: dir, base: base)?.people, base) }

        // The take's own sidecars are consumed.
        XCTAssertFalse(FileManager.default.fileExists(atPath: ScratchpadNotes.url(workDir: dir, base: "take").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordingBookmarks.url(workDir: dir, base: "take").path))
    }

    func testAnOutputThatReceivesNothingGetsNoSidecar() throws {
        try ScratchpadNotes(lines: [.init(offsetSeconds: 90, text: "late")]).save(workDir: dir, base: "take")
        try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases, sources: routedSources)
        XCTAssertEqual(try names(), ["third.scratchpad.json"])
    }

    func testPeopleGoToTheFirstConversationEvenWhenSoloTalkComesFirst() throws {
        let outputs = [DayMap.Output(kind: .solo, ranges: [0...30, 60...90]), DayMap.Output(kind: .conversation, ranges: [30...60]),
                       DayMap.Output(kind: .conversation, ranges: [90...120])]
        try ScratchpadNotes(lines: [], people: "Ada").save(workDir: dir, base: "take")
        try DayMapCut.route(workDir: dir, takeBase: "take", outputs: outputs, bases: ["log", "c1", "c2"], sources: ["a", "b", "c"])
        XCTAssertEqual(try names(), ["c1.scratchpad.json"])
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "c1")?.people, "Ada")
    }

    func testPeopleGoToTheFirstOutputWhenThereIsNoConversation() throws {
        let outputs = [DayMap.Output(kind: .solo, ranges: [0...120])]
        try ScratchpadNotes(lines: [.init(offsetSeconds: 10, text: "x")], people: "Ada").save(workDir: dir, base: "take")
        try DayMapCut.route(workDir: dir, takeBase: "take", outputs: outputs, bases: ["log"], sources: ["a"])
        let notes = try XCTUnwrap(ScratchpadNotes.load(workDir: dir, base: "log"))
        XCTAssertEqual(notes.people, "Ada")
        XCTAssertEqual(notes.lines.count, 1)
    }

    func testATimeBeyondTheEndOfTheTickClockStaysInTheLastOutputAtItsEnd() throws {
        try RecordingBookmarks(marks: [.init(offsetSeconds: 151)]).save(workDir: dir, base: "take")
        try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases, sources: routedSources)
        XCTAssertEqual(RecordingBookmarks.load(workDir: dir, base: "log")?.marks.map(\.offsetSeconds), [60])
    }

    func testNoSidecarsIsNotAnError() throws {
        let moved = try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases, sources: routedSources)
        XCTAssertEqual(moved.lines + moved.marks, 0)
        XCTAssertEqual(try names(), [])
    }

    func testAnOutputNamedLikeTheTakeKeepsItsOwnShareAndLosesNothing() throws {
        try writeTakeSidecars()
        try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: ["take", "log", "second", "third"],
                            sources: routedSources)
        let own = try XCTUnwrap(ScratchpadNotes.load(workDir: dir, base: "take"))
        XCTAssertEqual(own.lines.map(\.text), ["in the first conversation"])
        XCTAssertEqual(own.people, "Ada, Grace")
        XCTAssertNil(RecordingBookmarks.load(workDir: dir, base: "take"), "its marks went to the outputs that hold them")
        XCTAssertEqual(ScratchpadNotes.load(workDir: dir, base: "log")?.lines.count, 3)
    }

    func testAFailedWriteLeavesTheTakesSidecarsAsTheyWereAndRemovesWhatWasWritten() throws {
        try writeTakeSidecars()
        let notes = try Data(contentsOf: ScratchpadNotes.url(workDir: dir, base: "take"))
        let marks = try Data(contentsOf: RecordingBookmarks.url(workDir: dir, base: "take"))
        // The third output's file name is taken by a folder: the write to it fails after two others were made.
        try FileManager.default.createDirectory(at: ScratchpadNotes.url(workDir: dir, base: "second"), withIntermediateDirectories: true)

        XCTAssertThrowsError(try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases,
                                                 sources: routedSources))
        XCTAssertEqual(try Data(contentsOf: ScratchpadNotes.url(workDir: dir, base: "take")), notes)
        XCTAssertEqual(try Data(contentsOf: RecordingBookmarks.url(workDir: dir, base: "take")), marks)
        XCTAssertEqual(try names(), ["second.scratchpad.json", "take.bookmarks.json", "take.scratchpad.json"])
    }

    func testAFailedWriteGivesBackWhatAnOutputNamedLikeTheTakeHeld() throws {
        try writeTakeSidecars()
        let notes = try Data(contentsOf: ScratchpadNotes.url(workDir: dir, base: "take"))
        try FileManager.default.createDirectory(at: ScratchpadNotes.url(workDir: dir, base: "third"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs,
                                                 bases: ["take", "log", "second", "third"], sources: routedSources))
        XCTAssertEqual(try Data(contentsOf: ScratchpadNotes.url(workDir: dir, base: "take")), notes, "the first output overwrote it, then gave it back")
    }

    func testADifferentNumberOfBasesOrSourcesIsRefused() throws {
        XCTAssertThrowsError(try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: ["a"], sources: routedSources)) {
            XCTAssertEqual($0 as? DayMapCut.CutError, .countMismatch)
        }
        XCTAssertThrowsError(try DayMapCut.route(workDir: dir, takeBase: "take", outputs: routedOutputs, bases: routedBases, sources: ["a"])) {
            XCTAssertEqual($0 as? DayMapCut.CutError, .countMismatch)
        }
    }
}
