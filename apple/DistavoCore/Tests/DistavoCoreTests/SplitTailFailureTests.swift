import XCTest
import AVFoundation
@testable import DistavoCore

/// When the second half cannot take its name, no audio may end up where neither the pipeline nor start-up
/// recovery (`.wav.part` only) looks.
final class SplitTailFailureTests: XCTestCase {
    private var dir: URL!
    private let rate = 8_000.0
    private struct Refused: Error {}

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private let takeName = "Meeting 2031-01-01 10.00.00.wav.part"
    private let tailName = "Meeting 2031-01-01 10.00.40.wav.part"
    private var part: URL { dir.appendingPathComponent(takeName) }
    private var second: URL { dir.appendingPathComponent(tailName) }
    private let cut = RecordingSplit.Cut(first: 0...40, second: 40...60)

    private func makeTake() throws {
        let pcm = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: part, settings: RecordingStorageFormat.int16.fileSettings(sampleRate: rate),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(rate))!
        for s in 0..<60 {
            buffer.frameLength = AVAudioFrameCount(rate)
            for ch in 0..<2 {
                for i in 0..<Int(rate) { buffer.floatChannelData![ch][i] = Float((s * Int(rate) + i + ch) % 20_000) / 32_768 }
            }
            try file.write(from: buffer)
        }
    }
    private func frames(_ url: URL) throws -> Int64 { try AVAudioFile(forReading: url).length }
    private var names: [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()) ?? [] }

    /// Refuses to publish anything under the planned name.
    private func plannedNameRefused() -> TwoMeetingsSplit.FileSteps {
        var steps = TwoMeetingsSplit.FileSteps()
        let planned = tailName
        steps.publish = { from, to in
            if to.lastPathComponent == planned { throw Refused() }
            try FileManager.default.moveItem(at: from, to: to)
        }
        return steps
    }

    private func split(_ steps: TwoMeetingsSplit.FileSteps) -> TwoMeetingsSplit.SplitError? {
        do { try TwoMeetingsSplit.splitPart(part: part, cut: cut, secondPart: second, steps: steps); return nil }
        catch { return error as? TwoMeetingsSplit.SplitError }
    }

    func testAFailureThatPassesIsRetried() throws {
        try makeTake()
        final class Count: @unchecked Sendable { var n = 0 }
        let count = Count()
        var steps = TwoMeetingsSplit.FileSteps()
        steps.publish = { from, to in
            count.n += 1
            if count.n == 1 { throw Refused() }
            try FileManager.default.moveItem(at: from, to: to)
        }
        XCTAssertNil(split(steps))
        XCTAssertEqual(names, [takeName, tailName])
        XCTAssertEqual(try frames(part) + frames(second), Int64(60 * rate))
    }

    func testTheTakeIsPutBackWholeWhenTheTailCannotBeNamed() throws {
        try makeTake()
        XCTAssertEqual(split(plannedNameRefused()), .takeRestored)
        XCTAssertEqual(names, [takeName])
        XCTAssertEqual(try frames(part), Int64(60 * rate))
    }

    func testWhenTheTakeCannotBePutBackTheTailGetsAVisibleNameOfItsOwn() throws {
        try makeTake()
        var steps = plannedNameRefused()
        steps.keepWhole = { _, _ in throw Refused() }   // a volume without hard links
        let own = "Meeting 2031-01-01 10.00.41.wav.part"
        XCTAssertEqual(split(steps), .tailRenamed(dir.appendingPathComponent(own)))
        XCTAssertEqual(names, [own, takeName].sorted())
        XCTAssertEqual(try frames(part) + frames(dir.appendingPathComponent(own)), Int64(60 * rate))
    }

    func testAFinishedRecordingWithTheNextNameIsNeverTouched() throws {
        try makeTake()
        let taken = dir.appendingPathComponent("Meeting 2031-01-01 10.00.41.wav")
        try Data([1]).write(to: taken)
        var steps = plannedNameRefused()
        steps.keepWhole = { _, _ in throw Refused() }
        XCTAssertEqual(split(steps), .tailRenamed(dir.appendingPathComponent("Meeting 2031-01-01 10.00.42.wav.part")))
        XCTAssertEqual(try Data(contentsOf: taken), Data([1]))
    }

    func testAReplaceThatLosesTheTakeGetsItBack() throws {
        try makeTake()
        var steps = TwoMeetingsSplit.FileSteps()
        steps.replace = { part, _ in
            try FileManager.default.removeItem(at: part)
            throw Refused()
        }
        XCTAssertNil(split(steps))   // the replace's own error, not a split error
        XCTAssertEqual(names, [takeName])
        XCTAssertEqual(try frames(part), Int64(60 * rate))
    }

    func testWhenNothingCanBeNamedEveryFrameStaysOnDisk() throws {
        try makeTake()
        var steps = TwoMeetingsSplit.FileSteps()
        steps.publish = { _, _ in throw Refused() }
        steps.restore = { _, _ in throw Refused() }
        XCTAssertEqual(split(steps), .tailNotPublished)
        XCTAssertEqual(names.count, 3, "\(names)")   // the head, the hidden tail and the hidden whole take
        XCTAssertTrue(names.contains { $0.hasPrefix(".split-whole-") }, "\(names)")
        XCTAssertTrue(names.contains { $0.hasPrefix(".split-second-") }, "\(names)")
    }

    func testAFailedCutIsNotCountedAndLosesNothing() throws {
        try makeTake()
        let plan = SplitPlan(cuts: [20, 40], duration: 60)
        let tails = [dir.appendingPathComponent("Meeting 2031-01-01 10.00.20.wav.part"), second]
        var steps = TwoMeetingsSplit.FileSteps()
        steps.publish = { from, to in
            if to.lastPathComponent == tails[0].lastPathComponent { throw Refused() }
            try FileManager.default.moveItem(at: from, to: to)
        }
        let result = plan.cutParts(part: part, secondParts: tails, steps: steps)
        XCTAssertEqual(result.done, 1)
        XCTAssertEqual(result.error as? TwoMeetingsSplit.SplitError, .takeRestored)
        XCTAssertEqual(try frames(part), Int64(40 * rate), "the first part still holds what was not cut")
        XCTAssertEqual(try frames(part) + frames(second), Int64(60 * rate))
    }

    func testTheOwnerIsToldOnlyWhenAudioWasAtRisk() {
        for error in [TwoMeetingsSplit.SplitError.takeRestored, .tailRenamed(second), .tailNotPublished] {
            XCTAssertNotNil(TwoMeetingsSplit.atRiskNotice(for: error), "\(error)")
        }
        XCTAssertNil(TwoMeetingsSplit.atRiskNotice(for: TwoMeetingsSplit.SplitError.clockMismatch))
        XCTAssertNil(TwoMeetingsSplit.atRiskNotice(for: Refused()))
        XCTAssertTrue(TwoMeetingsSplit.atRiskNotice(for: TwoMeetingsSplit.SplitError.tailRenamed(second))!.body
            .contains("Meeting 2031-01-01 10.00.40.wav"))
        XCTAssertFalse(TwoMeetingsSplit.atRiskNotice(for: TwoMeetingsSplit.SplitError.tailRenamed(second))!.body
            .contains(".part"))
    }
}
