import XCTest
@testable import DistavoCore

/// `PipelineDeps.noteGate`: a note that has to wait is held AFTER its transcript is saved, and is written later from
/// that transcript. nil gate = the pipeline as it was.
final class HeldNoteTests: XCTestCase {

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var _transcribes = 0, _summarises = 0, _written: [String] = [], _asked: [String] = [], _hold: String?
        private var _seen: [String] = []
        func with<T>(_ f: (Box) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(self) }
        var transcribes: Int { with { $0._transcribes } }
        var summarises: Int { with { $0._summarises } }
        var written: [String] { with { $0._written } }
        var asked: [String] { with { $0._asked } }
        var seen: [String] { with { $0._seen } }
        var hold: String? { get { with { $0._hold } } set { with { $0._hold = newValue } } }
        func transcribed() { with { $0._transcribes += 1 } }
        func summarised(_ t: String) { with { $0._summarises += 1; $0._seen.append(t) } }
        func wrote(_ b: String) { with { $0._written.append(b) } }
        func ask(_ b: String) -> String? { with { $0._asked.append(b); return $0._hold } }
    }

    private var cfg = Config()
    private var recording: URL!
    private var state: DistavoState.Store!
    private var work: URL { URL(fileURLWithPath: cfg.workDir) }
    private var note: URL { URL(fileURLWithPath: cfg.notesDir).appendingPathComponent("demo.md") }

    override func setUpWithError() throws {
        let root = TestTemp.root.appendingPathComponent("distavo-held-\(UUID().uuidString)")
        cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.minRecordingSeconds = 0
        try FileManager.default.createDirectory(atPath: cfg.recordingsDir, withIntermediateDirectories: true)
        recording = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("demo.m4a")
        try Data("audio".utf8).write(to: recording)
        state = try .init(stateDir: work.appendingPathComponent(".state"), notesDir: URL(fileURLWithPath: cfg.notesDir))
    }

    private func deps(_ box: Box, gate: Bool = true, reachable: Bool = true, answer: String = PipelineTests.validNote) -> PipelineDeps {
        var d = PipelineDeps(
            convertToWav: { _, dest in try Data("wav".utf8).write(to: dest) },
            transcribe: { _, _ in
                box.transcribed()
                return ["segments": [["start": 0.0, "end": 4.0, "text": "hello there everyone", "speaker": "SPEAKER_00"]]]
            },
            ollamaReachable: { _ in reachable },
            summarise: { transcript, _, _, _ in box.summarised(transcript); return answer },
            audioDurationSeconds: { _ in nil })
        if gate { d.noteGate = NoteGate(holdReason: { box.ask($0) }, noteWritten: { box.wrote($0) }) }
        return d
    }
    private func run(_ d: PipelineDeps, variant: ProcessVariant? = nil) async -> ProcessResult {
        await Pipeline.processOne(path: recording, config: cfg, deps: d, stableChecks: 1, stableDelay: 0, variant: variant)
    }
    private func pending(skippingHeld: Bool) -> [URL] {
        DistavoState.iterPending(recordingsDir: URL(fileURLWithPath: cfg.recordingsDir), state: state, skippingHeld: skippingHeld)
    }

    func testAHeldRecordingIsTranscribedItsTranscriptSavedAndNoNoteWritten() async throws {
        let box = Box(); box.hold = "later"
        let r = await run(deps(box))
        XCTAssertEqual(r.status, .held)
        XCTAssertEqual(r.message, "later")
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(box.summarises, 0)
        XCTAssertEqual(box.written, [])
        XCTAssertTrue(try String(contentsOf: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), encoding: .utf8).contains("hello there"))
        XCTAssertNotNil(TranscriptSegments.load(workDir: work, base: "demo"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recording.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        XCTAssertFalse(state.isProcessing("demo"))
        XCTAssertFalse(state.isFailed("demo"))
        XCTAssertEqual(state.heldBases(), ["demo"])
        XCTAssertEqual(pending(skippingHeld: true), [])
        XCTAssertEqual(pending(skippingHeld: false).count, 1)
    }

    /// The transcript is promised even when the summariser is away: the choice of a summariser must not come first.
    func testHeldIsTranscribedWithTheSummariserOffline() async {
        let box = Box(); box.hold = "later"
        let r = await run(deps(box, reachable: false))
        XCTAssertEqual(r.status, .held)
        XCTAssertEqual(box.transcribes, 1)
    }

    func testAskingAgainWhileHeldDoesNoWork() async {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        state.retryFailed(includingNoSpeech: true)   // "Process now"
        let again = await run(deps(box))
        XCTAssertEqual(again.status, .held)
        XCTAssertEqual(box.transcribes, 1)
    }

    func testReleasedNoteIsWrittenFromTheSavedTranscriptWithoutTranscribingAgain() async throws {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        try "SPEAKER_00: corrected by hand\n".write(to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), atomically: true, encoding: .utf8)
        box.hold = nil
        let r = await run(deps(box))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(r.message, "note written")
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(box.seen, ["SPEAKER_00: corrected by hand"])
        XCTAssertEqual(box.written, ["demo"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
        XCTAssertEqual(state.heldBases(), [])
        XCTAssertTrue(state.isDone("demo"))
    }

    /// A build without the gate (a rollback) must not strand the notes an earlier build held.
    func testWithoutAGateAHeldNoteIsWritten() async {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        let r = await run(deps(box, gate: false))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(state.heldBases(), [])
    }

    func testReleaseWaitsForAnOfflineSummariserAndKeepsTheNoteHeld() async {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        box.hold = nil
        let r = await run(deps(box, reachable: false))
        XCTAssertEqual(r.status, .deferredNeedLocal)
        XCTAssertEqual(state.heldBases(), ["demo"])
        XCTAssertFalse(state.isProcessing("demo"))
        XCTAssertNotNil(state.deferredUntil("demo"), "not asked again at every scan")
        XCTAssertEqual(box.written, [])
    }

    // MARK: The summariser is away (nothing is held back)

    /// A new user without Ollama: the transcript is there at once, the note follows from it.
    func testWithNoSummariserTheRecordingIsTranscribedAndTheNoteFollows() async throws {
        let box = Box()
        let r = await run(deps(box, reachable: false))
        XCTAssertEqual(r.status, .deferredNeedLocal, "not .held: that one speaks of the free notes")
        XCTAssertNotNil(r.transcriptPath)
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(box.summarises, 0)
        XCTAssertEqual(box.written, [], "no free note is used")
        XCTAssertEqual(state.heldBases(), ["demo"])
        XCTAssertFalse(state.isFailed("demo"))
        XCTAssertFalse(state.isProcessing("demo"))
        let until = try XCTUnwrap(state.deferredUntil("demo"))
        XCTAssertLessThanOrEqual(until.timeIntervalSinceNow, 60)

        for _ in 0..<4 {
            let again = await run(deps(box, reachable: false))
            XCTAssertEqual(again.status, .deferredNeedLocal)
            XCTAssertNotNil(again.transcriptPath)
        }
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertLessThanOrEqual(try XCTUnwrap(state.deferredUntil("demo")).timeIntervalSinceNow, 60, "the wait does not grow")

        let done = await run(deps(box))
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(box.written, ["demo"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
        XCTAssertEqual(state.heldBases(), [])
    }

    func testWithNoSummariserAndNoGateTheTranscriptIsSavedToo() async {
        let box = Box()
        let r = await run(deps(box, gate: false, reachable: false))
        XCTAssertEqual(r.status, .deferredNeedLocal)
        XCTAssertEqual(state.heldBases(), ["demo"])
    }

    func testAVariantStillWaitsUntranscribedForTheSummariser() async {
        let box = Box()
        let r = await run(deps(box, reachable: false), variant: ProcessVariant(suffix: "other", transcribe: cfg.transcribe))
        XCTAssertEqual(r.status, .deferredNeedLocal)
        XCTAssertEqual(box.transcribes, 0)
        XCTAssertEqual(state.heldBases(), [])
    }

    /// "Automatic" note language: the language heard at the first run is still known when the note is written later.
    func testTheNoteWrittenLaterKeepsTheMeetingsLanguage() async {
        cfg.summarise.noteLanguage = "auto"
        let box = Box(), languages = Box()
        func catalan(_ reachable: Bool) -> PipelineDeps {
            var d = deps(box, reachable: reachable)
            d.transcribe = { _, _ in
                box.transcribed()
                return ["segments": [["start": 0.0, "end": 4.0, "text": "bon dia a tothom", "speaker": "SPEAKER_00"]],
                        "detections": [["code": "ca", "probability": 0.97]]]
            }
            d.summarise = { _, _, _, context in languages.wrote(context.noteLanguage ?? "none"); return PipelineTests.validNote }
            return d
        }
        _ = await run(catalan(false))
        _ = await run(catalan(true))
        XCTAssertEqual(languages.written.first, "ca")
        XCTAssertEqual(box.transcribes, 1)
    }

    func testAFailedReleaseIsAnOrdinaryFailureThatRetryRunsFromTheTranscript() async {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        box.hold = nil
        let failed = await run(deps(box, answer: ""))
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(state.isFailed("demo"))
        XCTAssertEqual(box.written, [], "a failed note does not count")
        XCTAssertEqual(state.heldBases(), [], "it is listed as failed, not as waiting")
        state.retryFailed()
        let r = await run(deps(box))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(box.transcribes, 1)
        XCTAssertEqual(box.written, ["demo"])
    }

    func testAHeldNoteWhoseRecordingWasDeletedCanStillBeWritten() async throws {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        try FileManager.default.removeItem(at: recording)
        let still = await Pipeline.writeHeldNote(base: "demo", sourcePath: nil, config: cfg, deps: deps(box))
        XCTAssertEqual(still.status, .held)
        box.hold = nil
        let r = await Pipeline.writeHeldNote(base: "demo", sourcePath: nil, config: cfg, deps: deps(box))
        XCTAssertEqual(r.status, .done, r.message)
    }

    func testAReplacedRecordingIsANewOne() async throws {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        try Data("another, longer recording".utf8).write(to: recording)
        XCTAssertEqual(pending(skippingHeld: true).count, 1)
        _ = await run(deps(box))
        XCTAssertEqual(box.transcribes, 2)
    }

    func testRegenerateIsNoWayRoundAHeldNoteAndNeverCounts() async throws {
        let box = Box(); box.hold = "later"
        _ = await run(deps(box))
        let refused = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(box))
        XCTAssertEqual(refused.status, .skipped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        box.hold = nil
        _ = await run(deps(box))
        box.hold = "later"
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(box))
        XCTAssertEqual(r.status, .done, "an existing note can always be regenerated")
        XCTAssertEqual(box.written, ["demo"])
    }

    func testAnotherVersionOfARecordingThatHasItsNoteIsFreeAndOneWithoutIsHeld() async {
        let box = Box(); box.hold = "later"
        let variant = ProcessVariant(suffix: "big", transcribe: cfg.transcribe)
        let held = await run(deps(box), variant: variant)
        XCTAssertEqual(held.status, .held)
        XCTAssertEqual(box.transcribes, 0)
        XCTAssertEqual(state.heldBases(), [])
        box.hold = nil
        _ = await run(deps(box))
        box.hold = "later"
        let r = await run(deps(box), variant: variant)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(box.written, ["demo"])
    }

    func testAnOrdinaryNoteCountsOnceAndAFailedOneDoesNot() async {
        let box = Box()
        let failed = await run(deps(box, answer: ""))
        XCTAssertEqual(failed.status, .failed)
        XCTAssertEqual(box.written, [])
        state.retryFailed()
        let r = await run(deps(box))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(box.written, ["demo"])
    }

    func testTheProvenanceFooterReachesTheReleasedNote() throws {
        state.markHeld("x", HeldNote(fileSize: 5, footer: "\n\n---\n_Transcribed on this Mac with Whisper_", notes: ["part 2 is missing"]))
        let back = try XCTUnwrap(state.held("x"))
        XCTAssertEqual(back.notes, ["part 2 is missing"])
        XCTAssertTrue(state.isHeld("x", currentSize: 5))
        XCTAssertFalse(state.isHeld("x", currentSize: 6))
        state.markDone("x")
        XCTAssertNil(state.held("x"))
    }

    func testTheQueueShowsAHeldRecordingUntilItIsReleased() {
        let t = Date()
        var q = ProcessingQueue()
        q.begin(base: "demo", sourcePath: "/r/demo.m4a", now: t)
        q.finish(ProcessResult(status: .held, base: "demo", message: "later"), now: t)
        XCTAssertEqual(q.item("demo")?.state, .held)
        q.sync(pending: [], failed: [], tooShort: [], held: [(base: "demo", reason: "later")], takenAt: t.addingTimeInterval(5))
        XCTAssertEqual(q.item("demo")?.state, .held)
        q.sync(pending: [.init(base: "demo", path: "/r/demo.m4a")], failed: [], tooShort: [], takenAt: t.addingTimeInterval(6))
        XCTAssertEqual(q.item("demo")?.state, .waiting)
    }
}
