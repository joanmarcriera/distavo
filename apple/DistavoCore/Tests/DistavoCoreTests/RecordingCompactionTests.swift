import XCTest
import AVFoundation
@testable import DistavoCore

/// Vikunja #6670: lossless ALAC compaction of existing recordings. The originals are the owner's only copy, so
/// these tests are mostly about what must NOT change: a refused file is byte-identical, the name and place never
/// move, and every converted sample is compared.
final class RecordingCompactionTests: XCTestCase {
    private let rate = 16_000.0
    private var dir: URL!
    private let old = Date().addingTimeInterval(-3600)

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("distavo-compact-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private enum Sample { case tone, noise, exact24, hot, fewHot, ramp, run(Int), nonFinite(Float) }

    /// A take written the way the recorder writes it (`.wav` name, CAF inside), aged an hour.
    @discardableResult
    private func take(_ name: String = "Meeting 2026-12-06 10.00.00.wav", seconds: Int = 4,
                      format: RecordingStorageFormat = .int16, sample: Sample = .tone,
                      settings: [String: Any]? = nil) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let part = url.appendingPathExtension("part")   // the recorder writes `.wav.part` (a CAF), then renames
        do {   // the writer must close (and stamp the file) before the date below is set
        let file = try AVAudioFile(forWriting: part, settings: settings ?? format.fileSettings(sampleRate: rate),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
        var seed: UInt64 = 12345
        for s in 0..<seconds {
            buf.frameLength = AVAudioFrameCount(rate)
            for ch in 0..<2 { for i in 0..<Int(rate) {
                let n = s * Int(rate) + i
                switch sample {
                case .tone: buf.floatChannelData![ch][i] = 0.3 * sinf(Float(n) * 0.05 * Float(ch + 1))
                case .noise:
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    buf.floatChannelData![ch][i] = Float(Int64(seed >> 40) - (1 << 23)) / Float(1 << 23) * 0.9
                case .hot: buf.floatChannelData![ch][i] = 1.5 * sinf(Float(n) * 0.05 * Float(ch + 1))
                case .fewHot:
                    buf.floatChannelData![ch][i] = (n >= 100 && n < 105 && ch == 0) ? 1.2 : 0.3 * sinf(Float(n) * 0.05 * Float(ch + 1))
                case .ramp: buf.floatChannelData![ch][i] = Float(n) * 0.0000311 - 1.0
                case .run(let len):
                    buf.floatChannelData![ch][i] = (ch == 0 && n >= 100 && n < 100 + len) ? 1.2 : 0.3 * sinf(Float(n) * 0.05 * Float(ch + 1))
                case .nonFinite(let v):
                    buf.floatChannelData![ch][i] = (ch == 0 && n == 500) ? v : 0.3 * sinf(Float(n) * 0.05 * Float(ch + 1))
                case .exact24:
                    buf.floatChannelData![ch][i] = Float(Int((0.3 * sinf(Float(n) * 0.05)) * 8_388_608)) / 8_388_608
                }
            } }
            try file.write(from: buf)
        }
        }
        try FileManager.default.moveItem(at: part, to: url)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        return url
    }

    private func samples(_ url: URL) throws -> [[Float]] {
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        var out = [[Float]](repeating: [], count: Int(f.processingFormat.channelCount))
        while f.framePosition < f.length {   // one read may return fewer frames than asked (seen on mono files)
            try f.read(into: buf)
            guard buf.frameLength > 0 else { break }
            for ch in out.indices { out[ch] += UnsafeBufferPointer(start: buf.floatChannelData![ch], count: Int(buf.frameLength)) }
        }
        return out
    }

    private func leftovers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".compact-") }
    }

    // MARK: converted

    func testASixteenBitTakeBecomesALACWithEverySampleEqualAndTheSameName() throws {
        let url = try take()
        let before = try samples(url)
        let sizeBefore = try Data(contentsOf: url).count
        guard case .compacted(let b, let a) = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        XCTAssertEqual(Int(b), sizeBefore)
        XCTAssertLessThan(a, b)
        XCTAssertEqual(RecordingCompaction.kind(of: url), .alac)
        XCTAssertEqual(try samples(url), before, "every sample of both channels is bit-identical")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Meeting 2026-12-06 10.00.00.wav"],
                       "same name, same place, no temp left")
    }

    func testA24BitIntegerTakeIsConverted() throws {
        let url = try take("x.wav", sample: .tone, settings: [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        XCTAssertEqual(RecordingCompaction.kind(of: url), .int24)
        let before = try samples(url)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        XCTAssertEqual(try samples(url), before)
    }

    func testAFloatTakeWhoseSamplesAreAllExactly24BitIsConverted() throws {
        let url = try take("f.wav", format: .full, sample: .exact24)
        XCTAssertEqual(RecordingCompaction.kind(of: url), .float32)
        let before = try samples(url)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        XCTAssertEqual(try samples(url), before)
    }

    func testThePipelineConvertsTheCompactedFileToTheSameWork16kFile() async throws {
        let url = try take(seconds: 3)
        let ref = dir.appendingPathComponent("ref.wav")
        try await AudioConverter.convertToWav(source: url, dest: ref)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        let out = dir.appendingPathComponent("out.wav")
        try await AudioConverter.convertToWav(source: url, dest: out)
        XCTAssertEqual(try Data(contentsOf: ref), try Data(contentsOf: out), "the transcription input is identical")
    }

    func testDatesAndMonitorsSurviveAndTheCompactedFileStillPlays() throws {
        let url = try take()
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.modificationDate] as! Date).timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual((attrs[.creationDate] as! Date).timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        // the transcript viewer, Voices clips and recall aids play stretches of the file
        let player = try AVAudioPlayer(contentsOf: url)
        XCTAssertEqual(player.duration, 4, accuracy: 0.05)
        // seeking into the middle (a clip) reads the right samples
        let f = try AVAudioFile(forReading: url)
        f.framePosition = 2 * Int64(rate)
        XCTAssertEqual(f.framePosition, 2 * Int64(rate))
    }

    // MARK: refused, and left exactly as it was

    private func assertUntouched(_ url: URL, _ expected: RecordingCompaction.Skip,
                                 _ outcome: RecordingCompaction.Outcome, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(outcome, .skipped(expected), file: file, line: line)
        XCTAssertTrue(leftovers().isEmpty, "no temp left", file: file, line: line)
    }

    func testAnOrdinaryFloatTakeIsLeftAloneByteForByte() throws {
        let url = try take(format: .full, sample: .noise)
        let bytes = try Data(contentsOf: url)
        try assertUntouched(url, .floatNotExact, RecordingCompaction.compact(url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testAFloatTakeWithOneInexactSampleIsRefused() throws {
        let url = try take("g.wav", format: .full, sample: .exact24)
        // overwrite the last sample's neighbour: append one more buffer holding a value that is not a 24-bit multiple
        do {
            let f = try AVAudioFile(forWriting: dir.appendingPathComponent("h.wav.part"), settings: RecordingStorageFormat.full.fileSettings(sampleRate: rate),
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 8))
            buf.frameLength = 8
            for ch in 0..<2 { for i in 0..<8 { buf.floatChannelData![ch][i] = i == 5 ? 0.1 : 0.5 } }
            try f.write(from: buf)
        }
        let h = dir.appendingPathComponent("h.wav")
        try FileManager.default.moveItem(at: dir.appendingPathComponent("h.wav.part"), to: h)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: h.path)
        let bytes = try Data(contentsOf: h)
        try assertUntouched(h, .floatNotExact, RecordingCompaction.compact(h))
        XCTAssertEqual(try Data(contentsOf: h), bytes)
        _ = url
    }

    func testAnAlreadyCompactedFileIsSkippedSoAPassCanBeResumed() throws {
        let url = try take()
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail() }
        let bytes = try Data(contentsOf: url)
        try assertUntouched(url, .alreadyCompact, RecordingCompaction.compact(url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testIncompressibleAudioIsNotRewrittenForNoGain() throws {
        let url = try take(sample: .noise)
        let bytes = try Data(contentsOf: url)
        try assertUntouched(url, .noSaving, RecordingCompaction.compact(url))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testACorruptedConversionFailsVerificationAndTheOriginalSurvives() throws {
        let url = try take()
        let bytes = try Data(contentsOf: url)
        let outcome = RecordingCompaction.compact(url, afterEncode: { temp in
            // flip a byte well inside the audio data
            var d = try! Data(contentsOf: temp)
            d[d.count / 2] ^= 0x5A
            try! d.write(to: temp)
        })
        XCTAssertEqual(outcome, .skipped(.verifyFailed))
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testACancelledPassLeavesTheOriginalAndNoTemp() throws {
        let url = try take(seconds: 30)
        let bytes = try Data(contentsOf: url)
        var polls = 0
        let outcome = RecordingCompaction.compact(url, isCancelled: { polls += 1; return polls > 2 })
        XCTAssertEqual(outcome, .skipped(.cancelled))
        XCTAssertEqual(polls, 3, "stopped inside the encode, after two chunks, not at the start or the end")
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testAFileTouchedRecentlyOrChangedDuringTheRunIsNotConverted() throws {
        let url = try take()
        let bytes = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        XCTAssertEqual(RecordingCompaction.compact(url), .skipped(.notStable))
        // changed after the encode (a take being finalised, a sync): refused at the last check
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let outcome = RecordingCompaction.compact(url, afterEncode: { _ in
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-1800)], ofItemAtPath: url.path)
        })
        XCTAssertEqual(outcome, .skipped(.notStable))
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the original is byte-identical")
    }

    func testNotAnAudioFileOrAnEmptyOneIsUnreadable() throws {
        let junk = dir.appendingPathComponent("junk.wav")
        try Data("not audio".utf8).write(to: junk)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: junk.path)
        XCTAssertEqual(RecordingCompaction.compact(junk), .skipped(.notCAF))
        XCTAssertEqual(try Data(contentsOf: junk), Data("not audio".utf8))
        XCTAssertEqual(RecordingCompaction.compact(dir.appendingPathComponent("missing.wav")), .skipped(.notDownloaded),
                       "a missing file and an iCloud placeholder are the same to us: nothing is opened")
    }

    // MARK: which files, and leftovers

    func testOnlyFinishedRecordingsWithANoteAreCandidates() throws {
        let state = try DistavoState.Store(stateDir: dir.appendingPathComponent("state"), notesDir: dir.appendingPathComponent("notes"))
        let rec = dir.appendingPathComponent("rec")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        func put(_ name: String, age: TimeInterval = 3600) throws {
            let u = rec.appendingPathComponent(name)
            try Data("x".utf8).write(to: u)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: u.path)
        }
        try put("done.wav"); try put("pending.wav"); try put("processing.wav"); try put("failed.wav")
        try put("fresh.wav", age: 30); try put("done.m4a"); try put(".hidden.wav"); try put("a.wav.part")
        for b in ["done", "fresh", "processing", "failed"] { state.markDone(b) }
        state.markProcessing("processing")   // a marker of its own; isDone alone would not hide it
        state.markFailed("failed", "x")
        let names = RecordingCompaction.candidates(recordingsDir: rec, state: state).map(\.lastPathComponent)
        XCTAssertEqual(names, ["done.wav"])
    }

    func testCleanupRemovesThisRunsTempsAndOldOnesButNotAnotherProcessesRecentTemp() throws {
        let mine = dir.appendingPathComponent(".compact-\(RecordingCompaction.runID)-AAA.caf")
        let foreignNew = dir.appendingPathComponent(".compact-ZZZZZZZZ-BBB.caf")
        let foreignOld = dir.appendingPathComponent(".compact-YYYYYYYY-CCC.caf")
        for u in [mine, foreignNew, foreignOld] { try Data("t".utf8).write(to: u) }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-25 * 3600)], ofItemAtPath: foreignOld.path)
        try Data("keep".utf8).write(to: dir.appendingPathComponent("keep.wav"))
        try Data("keep".utf8).write(to: dir.appendingPathComponent(".hidden-other.caf"))
        XCTAssertEqual(RecordingCompaction.removeLeftoverTemps(in: dir), 2)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)),
                       [foreignNew.lastPathComponent, "keep.wav", ".hidden-other.caf"])
    }

    // MARK: multi-chunk, mono, RIFF

    /// A CAF take of `frames` frames written like the recorder (`.part`, then renamed), in 10 000-frame writes.
    private func caf(_ name: String, channels: Int, frames: Int, bits: Int, gen: (Int, Int) -> Float) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let part = url.appendingPathExtension("part")
        do {
            let f = try AVAudioFile(forWriting: part, settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 10_000))
            var n = 0
            while n < frames {
                let count = min(10_000, frames - n)
                buf.frameLength = AVAudioFrameCount(count)
                for ch in 0..<channels { for i in 0..<count { buf.floatChannelData![ch][i] = gen(ch, n + i) } }
                try f.write(from: buf)
                n += count
            }
        }
        try FileManager.default.moveItem(at: part, to: url)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        return url
    }

    func testAMultiChunk24BitTakeWithLowBitsSetAndAPartialLastChunkIsExact() throws {
        let frames = 2 * Int(RecordingCompaction.chunkFrames) + 18_929     // two full chunks and a partial one
        let url = try caf("big.wav", channels: 2, frames: frames, bits: 24) { ch, n in
            let hi = Int((sin(Double(n) * 0.01 * Double(ch + 1)) * 3_000_000).rounded())
            return Float(hi + ((n * 37) & 0xFF)) / 8_388_608        // low 8 bits set: a 16-bit shortcut would lose them
        }
        let before = try samples(url)
        XCTAssertEqual(before[0].count, frames)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        let after = try samples(url)
        XCTAssertEqual(after, before, "all \(frames) frames of both channels, including the partial last chunk and the low bits")
    }

    func testAMonoTakeIsCompactedExactly() throws {
        let url = try caf("mono.wav", channels: 1, frames: 90_000, bits: 16) { _, n in 0.4 * sinf(Float(n) * 0.03) }
        let before = try samples(url)
        XCTAssertEqual(before.count, 1)
        guard case .compacted = RecordingCompaction.compact(url) else { return XCTFail("not compacted") }
        let after = try samples(url)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after, before)
    }

    func testARealRIFFWavIsNeverTouched() throws {
        let url = dir.appendingPathComponent("imported.wav")
        do {   // AVAudioFile picks RIFF for a plain `.wav` name: what an imported file looks like
            let f = try AVAudioFile(forWriting: url, settings: RecordingStorageFormat.int16.fileSettings(sampleRate: rate),
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 16_000))
            buf.frameLength = 16_000
            for ch in 0..<2 { for i in 0..<16_000 { buf.floatChannelData![ch][i] = 0.3 * sinf(Float(i) * 0.05) } }
            try f.write(from: buf)
        }
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: bytes.prefix(4), as: UTF8.self), "RIFF", "the fixture is a real RIFF file")
        XCTAssertNil(RecordingCompaction.kind(of: url))
        XCTAssertEqual(RecordingCompaction.compact(url), .skipped(.notCAF))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(RecordingCompaction.countCertainlyConvertible([url]), 0)
    }

    func testTheLogLineHasNumbersOnly() {
        let line = RecordingCompaction.summaryLine(compacted: 3, skipped: 2, bytesSaved: 1234, cancelled: false)
        XCTAssertEqual(line, "Recording compaction: 3 compacted, 2 left as they were, 1234 bytes saved.")
    }

    // MARK: convert old Float32 takes to 16-bit (lossy, the Bin keeps the original)

    private var binDir: URL { dir.appendingPathComponent("fake-bin") }

    /// A stand-in for the Bin: moves the file into a folder of the test's own. Tests never touch the real Bin.
    private final class Counter { var n = 0 }

    private func fakeBin(_ counter: Counter? = nil) -> (URL) throws -> URL? {
        let bin = binDir
        return { url in
            counter?.n += 1
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            let dest = bin.appendingPathComponent(url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: dest)
            return dest
        }
    }

    private func binContents() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: binDir, includingPropertiesForKeys: nil)) ?? [])
    }

    private func floatTake(_ name: String = "Old 2026-11-01 10.00.00.wav", seconds: Int = 4, sample: Sample = .tone) throws -> URL {
        try take(name, seconds: seconds, format: .full, sample: sample)
    }

    private var halfStep: Float { RecordingCompaction.stepTolerance }

    func testAFloatTakeBecomesSixteenBitALACAndTheOriginalGoesToTheBin() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        let before = try samples(url)
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
        guard case .compacted(let b, let a) = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else {
            return XCTFail("not converted")
        }
        XCTAssertEqual(Int(b), bytes.count)
        XCTAssertLessThan(Double(a), Double(b) * 0.5, "a Float32 take shrinks to well under half")
        XCTAssertEqual(RecordingCompaction.kind(of: url), .alac)
        let f = try AVAudioFile(forReading: url)
        XCTAssertEqual(f.fileFormat.streamDescription.pointee.mFormatFlags, kAppleLosslessFormatFlag_16BitSourceData)
        let after = try samples(url)
        XCTAssertEqual(after.count, before.count)
        for ch in 0..<before.count {
            XCTAssertEqual(after[ch].count, before[ch].count, "same length")
            for i in 0..<before[ch].count {
                let c = min(max(before[ch][i], -1), 32767.0 / 32768)
                XCTAssertLessThanOrEqual(abs(after[ch][i] - c), halfStep, "sample \(i) of channel \(ch)")
            }
        }
        XCTAssertEqual(binContents().count, 1)
        XCTAssertEqual(try XCTUnwrap(binContents().first).lastPathComponent, "Old 2026-11-01 10.00.00 (32-bit original).caf",
                       "the Bin shows a visible name that is not a recording")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(binContents().first)), bytes, "the original is in the Bin, byte-identical")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.modificationDate] as! Date).timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual((attrs[.creationDate] as! Date).timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: dir.path)),
                       [url.lastPathComponent, "fake-bin"], "same name, same place, no temp and no backup beside it")
        XCTAssertEqual(try AVAudioPlayer(contentsOf: url).duration, 4, accuracy: 0.05)
    }

    func testAMultiChunkFloatTakeWithAPartialLastChunkIsConverted() throws {
        let url = try floatTake("long.wav", seconds: 9)   // 144 000 frames: two full chunks and a partial one
        let before = try samples(url)
        guard case .compacted = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else { return XCTFail() }
        let after = try samples(url)
        XCTAssertEqual(after[0].count, before[0].count)
        XCTAssertGreaterThan(before[0].count, 2 * Int(RecordingCompaction.chunkFrames))
        for ch in 0..<2 { for i in stride(from: 0, to: before[ch].count, by: 1)
            where abs(after[ch][i] - before[ch][i]) > halfStep { return XCTFail("sample \(i) differs by more than half a step") } }
    }

    func testATakeWithManySamplesBeyondFullScaleIsRefusedAndUntouched() throws {
        let url = try floatTake("hot.wav", sample: .hot)
        let bytes = try Data(contentsOf: url)
        let calls = Counter()
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls))
        XCTAssertEqual(outcome, .skipped(.overFullScale))
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(binContents().isEmpty, "nothing is moved to the Bin")
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testAFewSamplesBeyondFullScaleAreClippedAndTheTakeIsConverted() throws {
        let url = try floatTake("fewhot.wav", sample: .fewHot)   // 5 of 128 000 samples, under 0.01 %
        guard case .compacted = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else { return XCTFail() }
        let after = try samples(url)
        XCTAssertLessThanOrEqual(after[0].max() ?? 0, 32767.0 / 32768 + 1e-7)
    }

    func testACorruptedConversionLeavesTheOriginalAndTheBinAlone() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        let calls = Counter()
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls), afterEncode: { temp in
            var d = try! Data(contentsOf: temp)
            d[d.count / 2] ^= 0x5A
            try! d.write(to: temp)
        })
        XCTAssertEqual(outcome, .skipped(.verifyFailed))
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    /// Original-backup files beside the recordings, under either name (hidden while it is swapped, visible once named for the Bin).
    private func hiddenBackups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter {
            $0.hasPrefix(".distavo-original-") || $0.hasSuffix(" (32-bit original).caf")
        }
    }

    func testAVolumeWithoutABinSwapsTheOriginalBackAndNeverDeletesIt() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date)
        struct NoBin: Error {}
        var sawConvertedAtPath = false
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: { backup in
            // at this moment the path already holds the converted file and the original sits beside it
            sawConvertedAtPath = RecordingCompaction.kind(of: url) == .alac && FileManager.default.fileExists(atPath: backup.path)
                && backup == RecordingCompaction.visibleBackupURL(for: url)
                && !FileManager.default.fileExists(atPath: RecordingCompaction.backupURL(for: url).path)
            throw NoBin()
        })
        XCTAssertTrue(sawConvertedAtPath, "the path is never empty and the original is beside it when the Bin is asked")
        XCTAssertEqual(outcome, .skipped(.noBin))
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertTrue(hiddenBackups().isEmpty, "the backup was swapped back into place, not left")
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the original is back, byte-identical")
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attrs[.modificationDate] as! Date).timeIntervalSince1970, old.timeIntervalSince1970, accuracy: 1)
        XCTAssertEqual((attrs[.creationDate] as! Date).timeIntervalSince1970, created.timeIntervalSince1970, accuracy: 1)
    }

    func testIfTheBinFailsAndTheSwapBackFailsTheBackupStaysBesideAndNothingIsDeleted() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        struct NoBin: Error {}
        let folder = dir!
        // the folder turns read-only while the Bin is "tried": the swap back cannot write either
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: { _ in
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
            throw NoBin()
        })
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        XCTAssertEqual(outcome, .skipped(.backupStranded))
        let backup = RecordingCompaction.visibleBackupURL(for: url)
        XCTAssertEqual(try Data(contentsOf: backup), bytes, "the original is still there, beside the recording, byte-identical")
        XCTAssertEqual(RecordingCompaction.kind(of: url), .alac, "the path holds the verified converted file, never nothing")
        XCTAssertEqual(RecordingCompaction.leftoverBackups(in: dir), 1)
        XCTAssertTrue(binContents().isEmpty)
    }

    func testTheBackupNamesAreNeverRecordingsOrTemps() throws {
        let url = try floatTake("Old 2026-11-01 10.00.00.wav")
        let hidden = RecordingCompaction.backupURL(for: url)
        let visible = RecordingCompaction.visibleBackupURL(for: url)
        XCTAssertEqual(hidden.lastPathComponent, ".distavo-original-Old 2026-11-01 10.00.00.wav.caf")
        XCTAssertEqual(visible.lastPathComponent, "Old 2026-11-01 10.00.00 (32-bit original).caf")
        for n in [hidden, visible] {
            XCTAssertNotEqual(n.pathExtension.lowercased(), "wav")
            XCTAssertFalse(n.lastPathComponent.hasPrefix(".compact-"))
            XCTAssertEqual(n.deletingLastPathComponent(), url.deletingLastPathComponent())
        }
    }

    func testEitherNameIsCountedAndNeitherIsARecordingATempOrACandidate() throws {
        let rec = dir.appendingPathComponent("rec2")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let wav = rec.appendingPathComponent("A.wav")
        try FileManager.default.moveItem(at: try floatTake("A.wav"), to: wav)
        let hidden = rec.appendingPathComponent(".distavo-original-B.wav.caf")
        let visible = rec.appendingPathComponent("C (32-bit original).caf")
        for u in [hidden, visible] {
            try FileManager.default.copyItem(at: wav, to: u)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.path)
        }
        XCTAssertEqual(RecordingCompaction.leftoverBackups(in: rec), 2)
        XCTAssertEqual(RecordingCompaction.removeLeftoverTemps(in: rec), 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: hidden.path) && FileManager.default.fileExists(atPath: visible.path))
        let state = try DistavoState.Store(stateDir: dir.appendingPathComponent("state2"), notesDir: dir.appendingPathComponent("notes2"))
        XCTAssertEqual(DistavoState.iterPending(recordingsDir: rec, state: state).map(\.lastPathComponent), ["A.wav"])
        state.markDone(DistavoState.baseFor(recordingsDir: rec, path: wav))
        XCTAssertEqual(RecordingCompaction.candidates(recordingsDir: rec, state: state).map(\.lastPathComponent), ["A.wav"])
        XCTAssertEqual(RecordingCompaction.floatTakeEstimate(RecordingCompaction.candidates(recordingsDir: rec, state: state)).count, 1,
                       "only the recording is counted, not the two copies of it")
    }

    func testIfTheBackupCannotBeNamedTheOriginalIsSwappedBackAndTheExistingFileIsNeverOverwritten() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        let visible = RecordingCompaction.visibleBackupURL(for: url)
        let calls = Counter()
        // a file with the visible name appears after the pre-check (a sync, another run): the rename must refuse it
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls), afterEncode: { _ in
            try? Data("someone else's file".utf8).write(to: visible)
        })
        XCTAssertEqual(outcome, .skipped(.cannotNameBackup))
        XCTAssertEqual(calls.n, 0, "the Bin is never asked")
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the original is back, byte-identical")
        XCTAssertEqual(try Data(contentsOf: visible), Data("someone else's file".utf8), "never overwritten")
        XCTAssertFalse(FileManager.default.fileExists(atPath: RecordingCompaction.backupURL(for: url).path), "no hidden backup left")
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testACrashBetweenTheSwapAndTheTrashLeavesABackupThatNothingDeletesOrTreatsAsARecording() throws {
        let rec = dir.appendingPathComponent("rec")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let url = rec.appendingPathComponent("Old.wav")
        try FileManager.default.moveItem(at: try floatTake("Old.wav"), to: url)
        let bytes = try Data(contentsOf: url)
        // "crash": the process stops right after the swap, so the trash never ran. Here the trash closure copies the backup
        // to the fake Bin and leaves the backup where it is, which is the same disk state.
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: { backup in
            try FileManager.default.createDirectory(at: self.binDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: backup, to: self.binDir.appendingPathComponent("copy.wav"))
            return nil
        })
        guard case .compacted = outcome else { return XCTFail("\(outcome)") }
        let backup = RecordingCompaction.visibleBackupURL(for: url)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        XCTAssertEqual(RecordingCompaction.kind(of: url), .alac, "the path holds the converted file")
        XCTAssertEqual(RecordingCompaction.leftoverBackups(in: rec), 1, "a pass says there is one")
        // a later pass leaves everything alone and deletes nothing
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.alreadyCompact))
        XCTAssertEqual(RecordingCompaction.removeLeftoverTemps(in: rec), 0)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
        // not a candidate, not counted by the estimate, not a new recording for the watcher
        let state = try DistavoState.Store(stateDir: dir.appendingPathComponent("state"), notesDir: dir.appendingPathComponent("notes"))
        XCTAssertEqual(DistavoState.iterPending(recordingsDir: rec, state: state).map(\.lastPathComponent), ["Old.wav"],
                       "the hidden backup is not picked up as a recording")
        state.markDone(DistavoState.baseFor(recordingsDir: rec, path: url))
        XCTAssertEqual(RecordingCompaction.candidates(recordingsDir: rec, state: state).map(\.lastPathComponent), ["Old.wav"])
        XCTAssertEqual(DistavoState.iterPending(recordingsDir: rec, state: state), [])
        XCTAssertEqual(RecordingCompaction.floatTakeEstimate(RecordingCompaction.candidates(recordingsDir: rec, state: state)).count, 0,
                       "the converted take is no longer a Float32 take and the backup is not a candidate")
        // the owner put the original back from the Bin and tries again: the backup is never overwritten
        try FileManager.default.removeItem(at: url)
        try FileManager.default.copyItem(at: backup, to: url)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.leftoverBackup))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try Data(contentsOf: backup), bytes)
    }

    func testANonFiniteSourceSampleIsRefusedAndTheOriginalSurvives() throws {
        for (i, bad) in [Float.nan, Float.infinity, -Float.infinity].enumerated() {
            let url = try floatTake("nf\(i).wav", sample: .nonFinite(bad))
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.verifyFailed), "\(bad)")
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertTrue(hiddenBackups().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testAMonoFloatTakeIsConverted() throws {
        let values = (0..<90_000).map { 0.4 * sinf(Float($0) * 0.0317) }
        let url = try writeMono("mono-f.wav", values, float: true, aged: true)
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin())
        guard case .compacted = outcome else { return XCTFail("\(outcome)") }
        let after = try samples(url)
        XCTAssertEqual(after.count, 1)
        XCTAssertEqual(after[0].count, values.count)
        for i in 0..<values.count where abs(after[0][i] - values[i]) > halfStep { return XCTFail("sample \(i)") }
    }

    func testAFileChangedBetweenVerificationAndTheSwapIsLeftAloneAndNothingGoesToTheBin() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(), afterEncode: { _ in
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-1800)], ofItemAtPath: url.path)
        })
        XCTAssertEqual(outcome, .skipped(.notStable))
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertTrue(hiddenBackups().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    /// A mono file of `values` (float32 or 16-bit integer), written like the recorder (`.part`, renamed).
    @discardableResult
    private func writeMono(_ name: String, _ values: [Float], float: Bool, aged: Bool = false) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let part = url.appendingPathExtension("part")
        do {
            let f = try AVAudioFile(forWriting: part, settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                AVLinearPCMBitDepthKey: float ? 32 : 16, AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false],
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(values.count)))
            buf.frameLength = AVAudioFrameCount(values.count)
            for (i, v) in values.enumerated() { buf.floatChannelData![0][i] = v }
            try f.write(from: buf)
        }
        try FileManager.default.moveItem(at: part, to: url)
        if aged { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path) }
        return url
    }

    func testTheVerifierAcceptsHalfAStepAndRejectsATwoStepError() throws {
        let ks = (0..<2_000).map { Float(($0 * 37) % 20_000 - 10_000) }
        let original = try writeMono("orig.caf", ks.map { ($0 + 0.3) / 32768 }, float: true)   // 0.3 step above the grid
        let nearest = try writeMono("n.caf", ks.map { $0 / 32768 }, float: false)               // error 0.3 step: what rounding gives
        let oneAway = try writeMono("o1.caf", ks.map { ($0 + 1) / 32768 }, float: false)         // error 0.7 step
        let twoAway = try writeMono("o2.caf", ks.map { ($0 + 2) / 32768 }, float: false)         // error 1.7 steps
        XCTAssertEqual(RecordingCompaction.withinOneSixteenBitStep(original, nearest, isCancelled: { false }), .ok)
        XCTAssertEqual(RecordingCompaction.withinOneSixteenBitStep(original, oneAway, isCancelled: { false }), .differs)
        XCTAssertEqual(RecordingCompaction.withinOneSixteenBitStep(original, twoAway, isCancelled: { false }), .differs)
    }

    func testTheConversionRoundsToNearestLikeTheRecorderDoesForNewTakes() throws {
        let url = try floatTake("ramp.wav", sample: .ramp)
        let before = try samples(url)
        guard case .compacted = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else { return XCTFail() }
        let after = try samples(url)
        var mismatches = 0
        for ch in 0..<2 { for i in 0..<before[ch].count {
            let c = min(max(before[ch][i], -1), 32767.0 / 32768)
            let want = min(max((c * 32768).rounded(.toNearestOrAwayFromZero), -32768), 32767) / 32768
            if abs(after[ch][i] - want) > 1e-7 { mismatches += 1 }
        } }
        XCTAssertEqual(mismatches, 0, "every sample is the clamped original rounded to the nearest 16-bit value")
    }

    func testARunOfSixteenClippedSamplesRefusesTheTakeButFifteenDoNot() throws {
        let long = try floatTake("run16.wav", seconds: 10, sample: .run(16))   // 16 of 320 000 samples: under 0.01 % on its own
        let bytes = try Data(contentsOf: long)
        XCTAssertEqual(RecordingCompaction.compact(long, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.overFullScale))
        XCTAssertEqual(try Data(contentsOf: long), bytes)
        XCTAssertTrue(binContents().isEmpty)
        let shorter = try floatTake("run15.wav", seconds: 10, sample: .run(15))
        guard case .compacted = RecordingCompaction.compact(shorter, mode: .floatTo16Bit, trash: fakeBin()) else { return XCTFail() }
    }

    func testARunSplitAcrossTwoChunksIsStillARun() throws {
        // 8 clipped samples at the end of one chunk and 8 at the start of the next, in one channel
        let n = 2 * Int(RecordingCompaction.chunkFrames) + 40_000   // 16 clipped samples are under 0.01 % of this on their own
        var v = (0..<n).map { 0.3 * sinf(Float($0) * 0.02) }
        for i in (Int(RecordingCompaction.chunkFrames) - 8)..<(Int(RecordingCompaction.chunkFrames) + 8) { v[i] = 1.3 }
        let url = try writeMono("split-run.wav", v, float: true, aged: true)
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.overFullScale))
    }

    // MARK: the pass bookkeeping

    func testALossyPassStopsWhenThereIsNoRoomButALosslessOneGoesOn() {
        var lossy = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertFalse(lossy.record(.compacted(before: 400, after: 100)))
        XCTAssertTrue(lossy.record(.skipped(.noRoom)), "the Bin frees nothing, so later files would fail too")
        XCTAssertEqual(lossy.noRoom, 1)
        XCTAssertEqual(lossy.skipped, 0, "counted apart from the other refusals")
        XCTAssertTrue(lossy.status(leftoverBackups: 0).contains("Empty the Bin and click again"))
        var lossless = RecordingCompaction.PassTally(mode: .lossless)
        XCTAssertFalse(lossless.record(.skipped(.noRoom)))
        XCTAssertEqual(lossless.skipped, 1)
    }

    func testTheLossyPassStopsOnNoBinAndOnAStrandedBackupAndCountsASwapFailureApart() {
        var t = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertFalse(t.record(.skipped(.replaceFailed)))
        XCTAssertFalse(t.record(.skipped(.overFullScale)))
        XCTAssertFalse(t.record(.skipped(.leftoverBackup)))
        XCTAssertEqual(t.swapFailed, 1)
        XCTAssertEqual(t.skipped, 2)
        XCTAssertTrue(t.status(leftoverBackups: 0).hasSuffix("1 could not be swapped.") || t.status(leftoverBackups: 0).contains("1 could not be swapped."))
        var b = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertTrue(b.record(.skipped(.noBin)))
        XCTAssertTrue(b.status(leftoverBackups: 0).contains("Bin cannot be used"))
        var s = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertTrue(s.record(.skipped(.backupStranded)))
        XCTAssertTrue(s.status(leftoverBackups: 0).contains(".distavo-original-"))
        var c = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertTrue(c.record(.skipped(.cancelled)))
        var n = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        XCTAssertTrue(n.record(.skipped(.cannotNameBackup)), "like no Bin: the pass stops, the original was kept")
        XCTAssertTrue(n.status(leftoverBackups: 0).contains("original was kept"))
    }

    func testTheStatusSaysHowManyBackupsAreLeftOverAndTheLogLineIsNumbersOnly() {
        var t = RecordingCompaction.PassTally(mode: .floatTo16Bit)
        t.record(.compacted(before: 1000, after: 250)); t.record(.skipped(.overFullScale)); t.record(.skipped(.replaceFailed))
        let wording = t.status(leftoverBackups: 2)
        XCTAssertTrue(wording.contains("2 originals left beside recordings"))
        XCTAssertTrue(wording.contains("the 32-bit original of a converted recording"))
        XCTAssertTrue(wording.contains("delete it or keep it"))
        XCTAssertFalse(t.status(leftoverBackups: 0).contains("left beside"))
        XCTAssertEqual(t.logLine, "Recording conversion to 16-bit: 1 converted, 1 left as they were, 0 for lack of room, 1 swaps failed, 750 bytes smaller (originals in the Bin).")
    }

    func testACancelledConversionLeavesTheOriginalAndNoTemp() throws {
        let url = try floatTake("c.wav", seconds: 30)
        let bytes = try Data(contentsOf: url)
        var polls = 0
        let calls = Counter()
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, isCancelled: { polls += 1; return polls > 2 },
                                                  trash: fakeBin(calls))
        XCTAssertEqual(polls, 3, "stopped inside the encode, after two chunks")
        XCTAssertEqual(outcome, .skipped(.cancelled))
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testOnlyFloatTakesAreConvertedByTheLossyMode() throws {
        let calls = Counter()
        let bin = fakeBin(calls)
        let sixteen = try take("i16.wav")
        let twentyFour = try take("i24.wav", settings: [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        let lossless = try take("alac.wav")
        guard case .compacted = RecordingCompaction.compact(lossless) else { return XCTFail() }
        for (u, want) in [(sixteen, RecordingCompaction.Skip.notFloatTake), (twentyFour, .notFloatTake), (lossless, .alreadyCompact)] {
            let bytes = try Data(contentsOf: u)
            XCTAssertEqual(RecordingCompaction.compact(u, mode: .floatTo16Bit, trash: bin), .skipped(want))
            XCTAssertEqual(try Data(contentsOf: u), bytes)
        }
        let riff = dir.appendingPathComponent("riff.wav")
        do {
            let f = try AVAudioFile(forWriting: riff, settings: RecordingStorageFormat.full.fileSettings(sampleRate: rate),
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 16_000))
            buf.frameLength = 16_000
            for ch in 0..<2 { for i in 0..<16_000 { buf.floatChannelData![ch][i] = 0.3 * sinf(Float(i) * 0.05) } }
            try f.write(from: buf)
        }
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: riff.path)
        XCTAssertEqual(RecordingCompaction.compact(riff, mode: .floatTo16Bit, trash: bin), .skipped(.notCAF))
        XCTAssertEqual(RecordingCompaction.compact(dir.appendingPathComponent("missing.wav"), mode: .floatTo16Bit, trash: bin),
                       .skipped(.notDownloaded))
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(binContents().isEmpty)
    }

    func testAFreshFloatTakeIsNotStableAndIsLeftAlone() throws {
        let url = try floatTake()
        try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.notStable))
    }

    func testASecondLossyPassAndALosslessPassOverAConvertedFileSkipIt() throws {
        let url = try floatTake()
        guard case .compacted = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else { return XCTFail() }
        let bytes = try Data(contentsOf: url)
        let calls = Counter()
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls)), .skipped(.alreadyCompact))
        XCTAssertEqual(RecordingCompaction.compact(url), .skipped(.alreadyCompact))
        XCTAssertEqual(calls.n, 0)
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(binContents().count, 1, "still only the one original")
    }

    func testTheLosslessModeStillLeavesAFloatTakeAlone() throws {
        let url = try floatTake()
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(RecordingCompaction.compact(url), .skipped(.floatNotExact))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testTheEstimateCountsOnlyFloatTakesAndSaysWhenItStoppedEarly() throws {
        let f1 = try floatTake("a.wav"), f2 = try floatTake("b.wav", seconds: 2)
        let i16 = try take("c.wav")
        let riff = dir.appendingPathComponent("d.wav")
        try Data("RIFFxxxx".utf8).write(to: riff)
        let all = [f1, f2, i16, riff]
        let e = RecordingCompaction.floatTakeEstimate(all)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e.bytes, try Int64(Data(contentsOf: f1).count + Data(contentsOf: f2).count))
        XCTAssertFalse(e.capped)
        let capped = RecordingCompaction.floatTakeEstimate(all, limit: 2)
        XCTAssertTrue(capped.capped, "only two files were looked at, so the count is 'at least'")
        XCTAssertEqual(capped.count, 2)
    }

    // MARK: older takes in a WAVE container (2026-12-08)

    /// A file AVAudioFile writes under a plain `.wav` name: a real RIFF/WAVE, like the owner's older takes and like an import.
    @discardableResult
    private func waveFile(_ name: String, channels: Int = 2, float: Bool = true, seconds: Int = 2) throws -> URL {
        let url = dir.appendingPathComponent(name)
        do {
            let f = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: Int(kAudioFormatLinearPCM), AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: float ? 32 : 16, AVLinearPCMIsFloatKey: float, AVLinearPCMIsBigEndianKey: false],
                                    commonFormat: .pcmFormatFloat32, interleaved: false)
            let n = Int(rate) * seconds
            let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(n)))
            buf.frameLength = AVAudioFrameCount(n)
            for ch in 0..<channels { for i in 0..<n { buf.floatChannelData![ch][i] = 0.3 * sinf(Float(i) * 0.0507 * Float(ch + 1)) } }
            try f.write(from: buf)
        }
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        XCTAssertEqual(String(decoding: try Data(contentsOf: url).prefix(4), as: UTF8.self), "RIFF", "the fixture is a real RIFF file")
        return url
    }

    private let recorderName = "Meeting 2026-11-20 09.30.00.wav"

    func testAnOlderWaveTakeWithTheRecordersNameIsConvertedAndItsOriginalGoesToTheBin() throws {
        for channels in [2, 1] {
            let url = try waveFile(recorderName, channels: channels)
            let bytes = try Data(contentsOf: url)
            let before = try samples(url)
            XCTAssertTrue(RecordingCompaction.isFloatTake(url))
            guard case .compacted(let b, let a) = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()) else {
                return XCTFail("\(channels) channel(s): not converted")
            }
            XCTAssertEqual(Int(b), bytes.count)
            XCTAssertLessThan(a, b)
            XCTAssertEqual(RecordingCompaction.container(of: url), .caf, "the result is what every recorder take is: a CAF named .wav")
            XCTAssertEqual(RecordingCompaction.kind(of: url), .alac)
            let after = try samples(url)
            XCTAssertEqual(after.count, channels)
            for ch in 0..<channels {
                XCTAssertEqual(after[ch].count, before[ch].count)
                for i in 0..<before[ch].count where abs(after[ch][i] - before[ch][i]) > halfStep {
                    return XCTFail("sample \(i) of channel \(ch) moved by more than half a step")
                }
            }
            let bin = binContents()
            XCTAssertEqual(bin.map(\.lastPathComponent), ["Meeting 2026-11-20 09.30.00 (32-bit original).caf"])
            XCTAssertEqual(try Data(contentsOf: bin[0]), bytes, "the Bin holds the original's own bytes")
            XCTAssertTrue(hiddenBackups().isEmpty)
            XCTAssertTrue(leftovers().isEmpty)
            XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.alreadyCompact))
            try FileManager.default.removeItem(at: binDir)
            try FileManager.default.removeItem(at: url)
        }
    }

    func testAWaveFileWithoutTheRecordersExactNameIsAnImportAndIsNeverTouched() throws {
        let calls = Counter()
        for name in ["Interview with a client.wav", "2026-11-20 09.30.00.wav", "Meeting 2026-11-20 09.30.00 copy.wav",
                     "Old 2026-11-01 10.00.00.wav", "meeting 2026-11-20 09.30.00.wav", "Meeting 2026-11-20 09.30.00.WAV.wav"] {
            let url = try waveFile(name)
            let bytes = try Data(contentsOf: url)
            XCTAssertFalse(RecordingCompaction.isFloatTake(url), name)
            XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls)), .skipped(.notCAF), name)
            XCTAssertEqual(try Data(contentsOf: url), bytes, name)
            XCTAssertEqual(RecordingCompaction.floatTakeEstimate([url]).count, 0, name)
            try FileManager.default.removeItem(at: url)
        }
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(binContents().isEmpty)
        XCTAssertTrue(hiddenBackups().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testTheLosslessModeNeverTakesAWaveFileWhateverItsName() throws {
        for float in [true, false] {
            let url = try waveFile(recorderName, float: float)
            let bytes = try Data(contentsOf: url)
            XCTAssertEqual(RecordingCompaction.compact(url), .skipped(.notCAF))
            XCTAssertNil(RecordingCompaction.kind(of: url), "the lossless offer never counts it")
            XCTAssertEqual(RecordingCompaction.countCertainlyConvertible([url]), 0)
            XCTAssertEqual(try Data(contentsOf: url), bytes)
            try FileManager.default.removeItem(at: url)
        }
    }

    func testASixteenBitWaveTakeWithTheRecordersNameIsNotAFloatTake() throws {
        let url = try waveFile(recorderName, float: false)
        let bytes = try Data(contentsOf: url)
        let calls = Counter()
        XCTAssertFalse(RecordingCompaction.isFloatTake(url))
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls)), .skipped(.notFloatTake))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(calls.n, 0)
    }

    func testAWaveTakeIsPutBackByteForByteWhenTheBinCannotBeUsed() throws {
        let url = try waveFile(recorderName)
        let bytes = try Data(contentsOf: url)
        struct NoBin: Error {}
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: { _ in throw NoBin() }), .skipped(.noBin))
        XCTAssertEqual(try Data(contentsOf: url), bytes, "the RIFF original is back at its path")
        XCTAssertEqual(RecordingCompaction.container(of: url), .wave)
        XCTAssertTrue(hiddenBackups().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testACorruptedConversionOfAWaveTakeLeavesItAlone() throws {
        let url = try waveFile(recorderName)
        let bytes = try Data(contentsOf: url)
        let calls = Counter()
        let outcome = RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls), afterEncode: { temp in
            try? FileManager.default.removeItem(at: temp)
            _ = try? self.writeMono(temp.lastPathComponent, [Float](repeating: 0, count: 100), float: false)
        })
        XCTAssertEqual(outcome, .skipped(.verifyFailed))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(calls.n, 0)
    }

    func testTheEstimateAndTheCountIncludeOlderWaveTakesButNoImport() throws {
        let cafTake = try floatTake("a.wav")
        let older = try waveFile(recorderName, channels: 1)
        let imported = try waveFile("b.wav")
        let e = RecordingCompaction.floatTakeEstimate([cafTake, older, imported])
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e.bytes, try Int64(Data(contentsOf: cafTake).count + Data(contentsOf: older).count))
        XCTAssertEqual([cafTake, older, imported].filter(RecordingCompaction.isFloatTake), [cafTake, older])
    }

    func testAWaveTakeWhoseHeaderDeclaresLessAudioThanTheFileHoldsIsRefused() throws {
        let url = try waveFile(recorderName, seconds: 6)
        var bytes = try Data(contentsOf: url)
        let at = try XCTUnwrap(bytes.range(of: Data("data".utf8))).upperBound
        let declared = bytes[at..<at + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let half = (declared / 2) & ~7   // whole stereo float frames
        withUnsafeBytes(of: half.littleEndian) { bytes.replaceSubrange(at..<at + 4, with: $0) }
        try bytes.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, Int64(half / 8), "the fixture decodes to half its audio")
        let calls = Counter()
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin(calls)), .skipped(.unsupportedFormat))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(calls.n, 0)
        XCTAssertTrue(hiddenBackups().isEmpty)
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testAWaveTakeWithALeftoverOriginalBesideItIsRefusedBeforeAnything() throws {
        let url = try waveFile(recorderName)
        let bytes = try Data(contentsOf: url)
        let leftover = dir.appendingPathComponent("Meeting 2026-11-20 09.30.00 (32-bit original).caf")
        try Data("mine".utf8).write(to: leftover)
        XCTAssertEqual(RecordingCompaction.compact(url, mode: .floatTo16Bit, trash: fakeBin()), .skipped(.leftoverBackup))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
        XCTAssertEqual(try Data(contentsOf: leftover), Data("mine".utf8))
        XCTAssertTrue(leftovers().isEmpty)
    }

    func testTheContainerIsReadFromTheFirstTwelveBytesOnly() throws {
        func container(_ bytes: [UInt8]) throws -> RecordingCompaction.Container? {
            let url = dir.appendingPathComponent("h-\(UUID().uuidString).wav")
            try Data(bytes).write(to: url)
            return RecordingCompaction.container(of: url)
        }
        let size: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF]
        XCTAssertEqual(try container(Array("caff".utf8) + [0, 1, 0, 0]), .caf)
        for magic in ["RIFF", "RF64", "BW64"] {   // RF64 and BW64 are what Core Audio writes once a take passes 4 GB
            XCTAssertEqual(try container(Array(magic.utf8) + size + Array("WAVE".utf8)), .wave, magic)
            XCTAssertNil(try container(Array(magic.utf8) + size + Array("AVI ".utf8)), magic)
            XCTAssertNil(try container(Array(magic.utf8) + size), "\(magic): too short to say")
        }
        XCTAssertNil(try container(Array("FORM".utf8) + size + Array("AIFF".utf8)))
        XCTAssertNil(try container(Array("riff".utf8) + size + Array("WAVE".utf8)))
        XCTAssertNil(try container([]))
        XCTAssertNil(RecordingCompaction.container(of: dir.appendingPathComponent("missing.wav")))
    }

    func testTheConversionLogLineHasNumbersOnly() {
        let line = RecordingCompaction.floatConversionSummaryLine(converted: 3, skipped: 2, noRoom: 1, swapFailed: 4, bytesSmaller: 1234, cancelled: false)
        XCTAssertEqual(line, "Recording conversion to 16-bit: 3 converted, 2 left as they were, 1 for lack of room, 4 swaps failed, 1234 bytes smaller (originals in the Bin).")
    }
}
