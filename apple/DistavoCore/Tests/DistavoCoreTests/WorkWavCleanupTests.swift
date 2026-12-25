import AVFoundation
import XCTest
@testable import DistavoCore

/// Transcription copies (`<workDir>/<base>.wav`): what may be removed, what is kept and why. Real folders in a
/// temporary directory, injected durations and "is it on this Mac" probes, injected clock and injected remove.
final class WorkWavCleanupTests: XCTestCase {

    private var root: URL!, work: URL!, rec: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Seconds of audio by "folder/name" (the walk may spell the temporary folder `/private/var`); unlisted = 100 s.
    private var seconds: [String: Double?] = [:]
    private var dataless: Set<String> = []
    private var opened: [String] = []

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("workwav-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        work = root.appendingPathComponent("work"); rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: work.appendingPathComponent(".state"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        seconds = [:]; dataless = []; opened = []
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    // MARK: Helpers

    @discardableResult
    private func write(_ url: URL, bytes: Int = 1000, age: TimeInterval = 48 * 3600) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }
    @discardableResult
    private func copy(_ base: String, bytes: Int = 1000, age: TimeInterval = 48 * 3600) throws -> URL {
        try write(work.appendingPathComponent("\(base).wav"), bytes: bytes, age: age)
    }
    @discardableResult
    private func recording(_ name: String, bytes: Int = 4000) throws -> URL {
        try write(rec.appendingPathComponent(name), bytes: bytes)
    }
    private func mark(_ base: String, _ suffix: String, _ text: String = "done\n") throws {
        try text.write(to: work.appendingPathComponent(".state/\(base).\(suffix)"), atomically: true, encoding: .utf8)
    }
    /// A finished recording with its copy: the ordinary deletable case.
    private func finished(_ base: String, bytes: Int = 1000) throws {
        try recording("\(base).wav"); try copy(base, bytes: bytes); try mark(base, "done")
    }
    private static func key(_ url: URL) -> String {
        url.deletingLastPathComponent().lastPathComponent + "/" + url.lastPathComponent
    }
    private var probes: WorkWavCleanup.Probes {
        WorkWavCleanup.Probes(
            seconds: { url in
                self.opened.append(Self.key(url))
                if let known = self.seconds[Self.key(url)] { return known }
                return 100
            },
            isMaterialised: { !self.dataless.contains(Self.key($0)) })
    }
    private func plan(queued: Set<String> = []) -> WorkWavCleanup.Plan {
        WorkWavCleanup.plan(workDir: work, recordingsDir: rec, queued: queued, now: now, probes: probes)
    }
    private func assertKept(_ reason: WorkWavCleanup.Keep, _ p: WorkWavCleanup.Plan,
                            file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(p.delete.map(\.base), [], file: file, line: line)
        XCTAssertEqual(p.kept, [reason: 1], file: file, line: line)
        XCTAssertEqual(p.totalFiles, 1, file: file, line: line)
    }

    // MARK: What may go

    func testAFinishedRecordingsCopyIsDeletable() throws {
        try finished("Meeting_2026-12-01", bytes: 1234)
        let p = plan()
        XCTAssertEqual(p.delete.map(\.base), ["Meeting_2026-12-01"])
        XCTAssertEqual(p.delete.map(\.bytes), [1234])
        XCTAssertEqual(p.totalFiles, 1)
        XCTAssertEqual(p.totalBytes, 1234)
        XCTAssertEqual(p.deletableBytes, 1234)
        XCTAssertTrue(p.kept.isEmpty)
    }

    func testATooShortMarkerCountsToo() throws {
        try recording("tiny.wav", bytes: 4000); try copy("tiny"); try mark("tiny", "tooshort", "4 s of audio\n4000\n")
        XCTAssertEqual(plan().delete.map(\.base), ["tiny"])
    }

    func testARecordingInASubfolderIsFoundByItsBase() throws {
        try recording("Client A/call one.m4a"); try copy("Client_A__call_one"); try mark("Client_A__call_one", "done")
        XCTAssertEqual(plan().delete.map(\.base), ["Client_A__call_one"])
    }

    // MARK: What stays

    /// `<base>@<suffix>` is not the base of any recording (`ProcessVariant.base`): its copy is not ours to remove,
    /// even when the variant run is finished and the plain recording is there.
    func testAVariantCopyStaysAndIsCounted() throws {
        try recording("demo.wav"); try copy("demo@bsc-ca"); try mark("demo@bsc-ca", "done")
        assertKept(.variant, plan())
    }

    func testNoMarkerStaysEvenWhenANoteExists() throws {
        try recording("x.wav"); try copy("x")
        try "# note".write(to: work.appendingPathComponent("x.md"), atomically: true, encoding: .utf8)
        assertKept(.notFinished, plan())
    }

    func testProcessingDeferredAndFailedMarkersAllBlock() throws {
        // A `.deferred` marker blocks even when it is long expired or unreadable.
        for (suffix, text) in [("processing", "processing\n1\n"), ("deferred", "2001-01-01T00:00:00Z 1\n"),
                               ("deferred", "garbage"), ("failed", "boom\n")] {
            try finished("x"); try mark("x", suffix, text)
            assertKept(.unfinished, plan())
            try FileManager.default.removeItem(at: work.appendingPathComponent(".state/x.\(suffix)"))
        }
    }

    func testAQueuedBaseStays() throws {
        try finished("x")
        assertKept(.queued, plan(queued: ["x"]))
    }

    func testAYoungCopyStays() throws {
        try recording("x.wav"); try copy("x", age: 23 * 3600); try mark("x", "done")
        assertKept(.recent, plan())
    }

    func testACopyFromTheFutureStays() throws {
        try recording("x.wav"); try copy("x", age: -3600); try mark("x", "done")
        assertKept(.recent, plan())
    }

    func testAMissingRecordingKeepsItsCopyAndIsCounted() throws {
        try copy("gone"); try mark("gone", "done")
        assertKept(.sourceMissing, plan())
    }

    func testAnUnlistableRecordingsFolderRemovesNothing() throws {
        try finished("x")
        let p = WorkWavCleanup.plan(workDir: work, recordingsDir: root.appendingPathComponent("unmounted"),
                                    queued: [], now: now, probes: probes)
        assertKept(.sourceMissing, p)
    }

    func testAReplacedTooShortRecordingIsPendingAgainSoItsCopyStays() throws {
        try recording("tiny.wav", bytes: 9999); try copy("tiny"); try mark("tiny", "tooshort", "4 s\n4000\n")
        assertKept(.unfinished, plan())
    }

    func testTwoRecordingsWithOneBaseStay() throws {
        try recording("a b.wav"); try recording("a_b.wav"); try copy("a_b"); try mark("a_b", "done")
        assertKept(.sourceAmbiguous, plan())
    }

    func testTheSameStemWithTwoExtensionsStays() throws {
        try recording("x.wav"); try recording("x.m4a"); try copy("x"); try mark("x", "done")
        assertKept(.sourceAmbiguous, plan())
    }

    /// `recordings_dir` pointed at the work folder: the "copy" IS the recording.
    func testTheRecordingItselfIsNeverRemoved() throws {
        try write(work.appendingPathComponent("x.wav")); try mark("x", "done")
        let p = WorkWavCleanup.plan(workDir: work, recordingsDir: work, queued: [], now: now, probes: probes)
        assertKept(.sourceIsTheCopy, p)
    }

    func testARecordingThatOnlyLinksIntoTheWorkFolderStays() throws {
        try copy("x"); try mark("x", "done")
        try FileManager.default.createSymbolicLink(at: rec.appendingPathComponent("x.wav"),
                                                   withDestinationURL: work.appendingPathComponent("x.wav"))
        let p = plan()
        XCTAssertEqual(p.delete.map(\.base), [])
        XCTAssertEqual(p.totalFiles, 1)
        XCTAssertEqual(p.kept.values.reduce(0, +), 1)
    }

    /// Opening an iCloud placeholder would download it: it is kept without being opened.
    func testARecordingThatIsNotOnThisMacStaysAndIsNeverOpened() throws {
        try finished("x")
        dataless = ["recordings/x.wav"]
        assertKept(.notDownloaded, plan())
        XCTAssertEqual(opened, [])
    }

    func testAnUnknownOrZeroLengthStays() throws {
        try finished("x")
        seconds["recordings/x.wav"] = .some(nil)
        assertKept(.lengthUnknown, plan())
        seconds["recordings/x.wav"] = 0
        assertKept(.lengthUnknown, plan())
        seconds = ["work/x.wav": nil]
        assertKept(.lengthUnknown, plan())
    }

    func testTheLengthMustMatchWithinOnePercent() throws {
        try finished("x")
        for ok in [99.0, 100.9, 101.0] {
            seconds["work/x.wav"] = ok
            XCTAssertEqual(plan().delete.map(\.base), ["x"], "\(ok)")
        }
        for bad in [98.9, 101.1, 50.0] {
            seconds["work/x.wav"] = bad
            assertKept(.lengthDiffers, plan())
        }
    }

    // MARK: What is not a transcription copy at all

    func testOtherFilesAreNeitherCountedNorTouched() throws {
        try recording("x.wav")
        for name in ["x.part-01.wav", "benchmark-fixture.wav", ".hidden.wav", "x.m4a", "x.transcript.clean.txt", "x.WAV.bak"] {
            try write(work.appendingPathComponent(name))
        }
        for base in ["x.part-01", "benchmark-fixture", ".hidden", "x"] { try mark(base, "done") }
        try FileManager.default.createDirectory(at: work.appendingPathComponent("dir.wav"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: work.appendingPathComponent("link.wav"),
                                                   withDestinationURL: rec.appendingPathComponent("x.wav"))
        let p = plan()
        XCTAssertEqual(p.totalFiles, 0)
        XCTAssertEqual(p.totalBytes, 0)
        XCTAssertTrue(p.delete.isEmpty)
        XCTAssertTrue(p.kept.isEmpty)
    }

    func testAWorkFolderWithoutMarkersRemovesNothing() throws {
        try recording("x.wav"); try copy("x")
        try FileManager.default.removeItem(at: work.appendingPathComponent(".state"))
        assertKept(.notFinished, plan())
        XCTAssertFalse(FileManager.default.fileExists(atPath: work.appendingPathComponent(".state").path),
                       "planning writes nothing")
    }

    func testAMissingWorkFolderIsAnEmptyPlan() {
        let p = WorkWavCleanup.plan(workDir: root.appendingPathComponent("nope"), recordingsDir: rec,
                                    queued: [], now: now, probes: probes)
        XCTAssertEqual(p, WorkWavCleanup.Plan())
    }

    // MARK: Removing

    func testRunRemovesOnlyWhatThePlanNamed() throws {
        try finished("a", bytes: 10); try finished("b", bytes: 20); try copy("gone", bytes: 30); try mark("gone", "done")
        var removed: [String] = []
        let out = WorkWavCleanup.run(plan(), workDir: work) { removed.append($0.lastPathComponent) }
        XCTAssertEqual(removed.sorted(), ["a.wav", "b.wav"])
        XCTAssertEqual(out.removed, 2)
        XCTAssertEqual(out.removedBytes, 30)
        XCTAssertEqual(out.failed, 0)
        XCTAssertEqual(out.skipped, 0)
    }

    /// Another edition shares the folder: a marker that appeared since the plan was made still protects.
    func testRunLooksAtTheMarkersAgain() throws {
        try finished("a"); try finished("b")
        let p = plan()
        try mark("a", "processing", "processing\n999\n")
        try FileManager.default.removeItem(at: work.appendingPathComponent(".state/b.done"))
        var removed: [String] = []
        let out = WorkWavCleanup.run(p, workDir: work) { removed.append($0.lastPathComponent) }
        XCTAssertEqual(removed, [])
        XCTAssertEqual(out.skipped, 2)
        XCTAssertEqual(out.removed, 0)
    }

    /// The plan opens many audio files before the first removal: a recording deleted, replaced or rewritten since
    /// then keeps its copy, which may now be the only one.
    func testRunLooksAtTheRecordingAndTheCopyAgain() throws {
        try finished("gone"); try finished("replaced"); try finished("rewritten"); try finished("fine")
        let p = plan()
        XCTAssertEqual(p.delete.count, 4)
        try FileManager.default.removeItem(at: rec.appendingPathComponent("gone.wav"))
        try recording("replaced.wav", bytes: 7777)
        try copy("rewritten", bytes: 5555)
        var removed: [String] = []
        let out = WorkWavCleanup.run(p, workDir: work) { removed.append($0.lastPathComponent) }
        XCTAssertEqual(removed, ["fine.wav"])
        XCTAssertEqual(out.removed, 1)
        XCTAssertEqual(out.skipped, 3)
    }

    func testRunKeepsTheCopyOfARecordingEvictedSinceThePlan() throws {
        try finished("x")
        let p = plan()
        dataless = ["recordings/x.wav"]
        var removed: [String] = []
        let out = WorkWavCleanup.run(p, workDir: work, probes: probes) { removed.append($0.lastPathComponent) }
        XCTAssertEqual(removed, [])
        XCTAssertEqual(out.skipped, 1)
    }

    /// A copy made BEFORE the recording was last written is not a copy of this recording (the rule
    /// `Pipeline.wavIsFresh` uses): a reused name, so the copy may be the only one of the older take.
    func testACopyOlderThanItsRecordingStays() throws {
        try write(rec.appendingPathComponent("memo.m4a"), age: 30 * 3600)
        try copy("memo", age: 48 * 3600); try mark("memo", "done")
        let p = plan()
        XCTAssertEqual(p.delete.map(\.base), [])
        XCTAssertEqual(p.kept.values.reduce(0, +), 1)
    }

    /// Compacting the recording after its note puts the copy's own bytes in its place: the copy stays removable.
    func testACompactedRecordingsCopyIsStillDeletable() throws {
        let source = rec.appendingPathComponent("big.wav")
        try write(source, bytes: 9000, age: 50 * 3600)
        try copy("big", bytes: 1000, age: 48 * 3600); try mark("big", "done")
        XCTAssertNotNil(Pipeline.compactRecording(source: source, compactWav: work.appendingPathComponent("big.wav")))
        XCTAssertEqual(plan().delete.map(\.base), ["big"])
    }

    func testAFailedRemoveIsCountedAndTheRestGoOn() throws {
        try finished("a"); try finished("b")
        struct Nope: Error {}
        let out = WorkWavCleanup.run(plan(), workDir: work) { url in
            if url.lastPathComponent == "a.wav" { throw Nope() }
        }
        XCTAssertEqual(out.removed, 1)
        XCTAssertEqual(out.failed, 1)
    }

    func testTheLogLineCarriesNumbersOnly() throws {
        try finished("Secret_Client"); try copy("Other_Secret"); try mark("Other_Secret", "done")
        let p = plan()
        let out = WorkWavCleanup.run(p, workDir: work) { _ in }
        let line = WorkWavCleanup.logLine(plan: p, outcome: out)
        XCTAssertFalse(line.contains("Secret"), line)
        XCTAssertFalse(line.contains(".wav"), line)
        XCTAssertEqual(line, "Transcription copies: removed 1 (1 KB), kept 1 (recording missing 1)")
    }

    func testTheSummaryForSettings() throws {
        try finished("a", bytes: 2_000_000); try copy("gone", bytes: 1_000_000); try mark("gone", "done")
        let p = plan()
        XCTAssertEqual(p.summaryLine, "Transcription copies: 2 files, 3 MB")
        XCTAssertEqual(p.freeButtonTitle, "Free 2 MB")
        XCTAssertEqual(p.keptCaption, "1 kept: the recording is no longer there, so the copy may be the only one.")
    }

    // MARK: The live probes

    /// The real duration probe on real files: a 2 s source and its 16 kHz copy.
    func testTheLiveProbesReadRealAudio() async throws {
        let source = rec.appendingPathComponent("tone.wav")
        try Self.writeTone(source, rate: 48_000, seconds: 2)
        let wav = work.appendingPathComponent("tone.wav")
        try await AudioConverter.convertToWav(source: source, dest: wav)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-90_000)], ofItemAtPath: wav.path)
        try mark("tone", "done")
        let p = WorkWavCleanup.plan(workDir: work, recordingsDir: rec, queued: [], now: now)
        XCTAssertEqual(p.delete.map(\.base), ["tone"])
    }

    private static func writeTone(_ url: URL, rate: Double, seconds: Double) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(rate * seconds)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try file.write(from: buffer)
    }

    // MARK: Config

    func testRemovingIsOffForOldConfigsFreshInstallsAndWrongTypes() throws {
        XCTAssertFalse(Config().storage.removeWorkWavs)
        XCTAssertFalse(Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30).storage.removeWorkWavs)
        for json in ["{}", "{\"storage\": {}}", "{\"storage\": 3}", "{\"storage\": {\"remove_work_wavs\": \"yes\"}}"] {
            XCTAssertFalse(try JSONDecoder().decode(Config.self, from: Data(json.utf8)).storage.removeWorkWavs, json)
        }
        let on = try JSONDecoder().decode(Config.self, from: Data("{\"storage\": {\"remove_work_wavs\": true}}".utf8))
        XCTAssertTrue(on.storage.removeWorkWavs)
        let back = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(back.storage.removeWorkWavs)
    }
}
