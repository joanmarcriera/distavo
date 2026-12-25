import AVFoundation
import XCTest
@testable import DistavoCore

/// Distavo quit or killed while a recording was being converted. The unfinished work WAV is newer than the recording
/// and opens as 0 s (AVAudioFile writes the length when it closes), so the next launch trusted it and set a whole
/// meeting aside as "0 s of audio", again after every "Process now".
final class InterruptedConversionTests: XCTestCase {

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func add() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// Runs one recording whose work WAV was left behind; `left` = what that WAV measures, `source` = the recording.
    private func run(left: Double?, source: Double?) async throws -> (result: ProcessResult, conversions: Int) {
        let root = TestTemp.root.appendingPathComponent("distavo-interrupted-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings"), work = root.appendingPathComponent("work")
        for d in [rec, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let input = rec.appendingPathComponent("demo.m4a")
        try Data([0, 1, 2, 3]).write(to: input)
        try Data("left behind".utf8).write(to: work.appendingPathComponent("demo.wav"))
        var cfg = Config()
        cfg.recordingsDir = rec.path; cfg.workDir = work.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        let calls = Calls()
        let deps = PipelineDeps(
            convertToWav: { _, dest in calls.add(); try Data("whole".utf8).write(to: dest) },
            transcribe: { _, _ in ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]] },
            ollamaReachable: { _ in true }, summarise: { _, _, _, _ in PipelineTests.validNote },
            audioDurationSeconds: { url in
                guard url.pathExtension == "wav" else { return source }
                return (try? Data(contentsOf: url)) == Data("whole".utf8) ? (source ?? 3600) : left
            })
        return (await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0), calls.count)
    }

    func testAnUnfinishedWorkWavIsConvertedAgainNotSetAsideAsTooShort() async throws {
        let r = try await run(left: 0, source: 3600)
        XCTAssertEqual(r.result.status, .done, r.result.message)
        XCTAssertEqual(r.conversions, 1)
    }

    /// A video cannot be measured before the conversion: the empty WAV alone says it is unfinished.
    func testAnEmptyWorkWavOfAnUnmeasurableSourceIsConvertedAgain() async throws {
        let r = try await run(left: 0, source: nil)
        XCTAssertEqual(r.result.status, .done, r.result.message)
        XCTAssertEqual(r.conversions, 1)
    }

    func testAWorkWavMuchShorterThanItsRecordingIsConvertedAgain() async throws {
        let r = try await run(left: 600, source: 3600)
        XCTAssertEqual(r.conversions, 1)
    }

    /// The point of keeping the WAV: a retry does not convert a whole copy again. Unknown lengths prove nothing.
    func testAWholeOrUnmeasurableWorkWavIsStillReused() async throws {
        for (left, source) in [(3599.0, 3600.0), (3600, nil), (nil, 3600), (nil, nil)] as [(Double?, Double?)] {
            let r = try await run(left: left, source: source)
            XCTAssertEqual(r.conversions, 0, "\(String(describing: left)) of \(String(describing: source))")
            XCTAssertEqual(r.result.status, .done, r.result.message)
        }
    }

    // MARK: The converter never shows an unfinished file under the final name

    func testAFailedConversionLeavesNothingUnderEitherName() async throws {
        let dir = TestTemp.root.appendingPathComponent("distavo-staging-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("broken.m4a"), dest = dir.appendingPathComponent("out.wav")
        try Data("not audio".utf8).write(to: source)
        do { try await AudioConverter.convertToWav(source: source, dest: dest); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["broken.m4a"])
    }

    /// The hidden name an interrupted run leaves is taken over by the next run, so leftovers never pile up.
    func testALeftoverStagingFileIsReplacedByTheNextConversion() async throws {
        let dir = TestTemp.root.appendingPathComponent("distavo-staging-\(UUID().uuidString)")
        let work = dir.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("in.wav"), dest = work.appendingPathComponent("out.wav")
        try TestTone.write(to: source, seconds: 2)
        let staging = AudioConverter.stagingURL(for: dest)
        XCTAssertTrue(staging.lastPathComponent.hasPrefix("."))
        try Data("left by a crash".utf8).write(to: staging)
        try await AudioConverter.convertToWav(source: source, dest: dest)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: work.path), ["out.wav"])
        XCTAssertEqual(try XCTUnwrap(AudioConverter.durationSeconds(of: dest)), 2, accuracy: 0.1)
    }
}

private enum TestTone {
    static func write(to url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(48000 * seconds))!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = Float(sin(Double(i) * 0.05)) * 0.5 }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}
