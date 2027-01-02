import XCTest
@testable import DistavoCore

/// A recording whose summariser is away or fails is transcribed once, and its note is the one an undisturbed run writes.
final class WaitingTranscriptTests: XCTestCase {

    /// One folder set with one recording and counted dependencies.
    private final class Rig: @unchecked Sendable {
        var cfg = Config()
        let recording: URL
        let state: DistavoState.Store
        var reachable = true
        var onDevice = EmbeddedReadiness.ready
        var failure: Error?
        var answer = PipelineTests.validNote
        var hold: String?
        var transcribed: [String] = []
        var asked: [(transcript: String, context: String)] = []
        var written: [String] = []
        var result: [String: Any] = ["segments": [["start": 0.0, "end": 4.25, "text": "hello there everyone", "speaker": "SPEAKER_00"],
                                                  ["start": 4.5, "end": 9.1, "text": "good morning to you", "speaker": "SPEAKER_01"]]]
        var work: URL { URL(fileURLWithPath: cfg.workDir) }

        init(file: String = "demo.m4a") throws {
            let root = TestTemp.root.appendingPathComponent("distavo-waiting-\(UUID().uuidString)")
            cfg.recordingsDir = root.appendingPathComponent("recordings").path
            cfg.notesDir = root.appendingPathComponent("notes").path
            cfg.workDir = root.appendingPathComponent("work").path
            cfg.minRecordingSeconds = 0
            try FileManager.default.createDirectory(atPath: cfg.recordingsDir, withIntermediateDirectories: true)
            recording = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent(file)
            try Data("audio".utf8).write(to: recording)
            state = try .init(stateDir: URL(fileURLWithPath: cfg.workDir).appendingPathComponent(".state"),
                              notesDir: URL(fileURLWithPath: cfg.notesDir))
        }

        func deps() -> PipelineDeps {
            var d = PipelineDeps(
                convertToWav: { _, dest in try Data("wav".utf8).write(to: dest) },
                transcribe: { wav, _ in self.transcribed.append(wav.lastPathComponent); return self.result },
                ollamaReachable: { _ in self.reachable },
                summarise: { transcript, _, _, context in
                    self.asked.append((transcript, String(reflecting: context)))
                    if let failure = self.failure { throw failure }
                    return self.answer
                },
                audioDurationSeconds: { _ in nil })
            d.containerCreationDate = { _ in Date(timeIntervalSince1970: 1_790_000_000) }
            d.dayModeAllowed = { _ in true }
            d.embeddedReadiness = { _ in self.onDevice }
            d.noteGate = NoteGate(holdReason: { _ in self.hold }, noteWritten: { self.written.append($0) })
            return d
        }

        @discardableResult
        func run(_ url: URL? = nil) async -> ProcessResult {
            await Pipeline.processOne(path: url ?? recording, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        }

        func note(_ base: String = "demo") -> String {
            (try? String(contentsOf: URL(fileURLWithPath: cfg.notesDir).appendingPathComponent("\(base).md"), encoding: .utf8)) ?? ""
        }
        func transcript(_ base: String = "demo") -> URL { Pipeline.cachedTranscriptURL(workDir: work, base: base) }
        var waiting: [String] { Pipeline.waitingTranscripts(config: cfg, store: state) }
        var wait: TimeInterval { state.deferredUntil("demo")?.timeIntervalSinceNow ?? -1 }
    }

    // MARK: The summariser is away

    func testTheTranscriptIsThereAtOnceAndTheNoteFollowsFromIt() async throws {
        let rig = try Rig(); rig.reachable = false
        let first = await rig.run()
        XCTAssertEqual(first.status, .deferredNeedLocal)
        XCTAssertNotNil(first.transcriptPath)
        XCTAssertTrue(rig.state.heldBases().isEmpty, "a held note is the unlock's affair")
        XCTAssertFalse(rig.state.isProcessing("demo"))
        for _ in 0..<4 {
            let again = await rig.run()
            XCTAssertEqual(again.status, .deferredNeedLocal)
            XCTAssertNotNil(again.transcriptPath)
        }
        XCTAssertEqual(rig.waiting, ["demo"])
        XCTAssertTrue((0...60).contains(rig.wait), "the wait does not grow")
        XCTAssertEqual(rig.written, [], "no free note is used")

        rig.reachable = true
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertEqual(rig.transcribed.count, 1)
        XCTAssertEqual(rig.written, ["demo"])
        XCTAssertEqual(rig.waiting, [])
        XCTAssertNil(WaitingTranscript.result(workDir: rig.work, base: "demo"), "nothing is left behind")
        XCTAssertFalse(WaitingTranscript.exists(workDir: rig.work, base: "demo"))
    }

    /// The one that matters: everything the prompt and the note are made of survives the wait.
    func testTheNoteIsTheOneAnUndisturbedRunWrites() async throws {
        func rig() throws -> Rig {
            let rig = try Rig()
            rig.cfg.summarise.noteLanguage = "auto"
            rig.cfg.notes.warningsOnTop = true
            rig.cfg.transcribe.replacements = [ReplacementRule(from: "everyone", to: "Everybody")]
            rig.cfg.dayMode.deleteWithoutMyVoice = false
            let line = "hello there everyone we open the new shop on the fifteenth and the posters are ready before then "
            rig.result["segments"] = (0..<8).map { i in
                ["start": Double(i) * 7.3, "end": Double(i) * 7.3 + 6.9, "text": line + "\(i)", "speaker": "SPEAKER_0\(i % 2)"] as [String: Any]
            }
            rig.result["detections"] = [["code": "ca", "probability": 0.55], ["code": "es", "probability": 0.45]]
            rig.result[LongRecording.notesKey] = ["Transcribed in 2 parts"]
            try Data(#"{"count":2,"participants":"Marta Puig, Emma","terms":["Tankmate"]}"#.utf8)
                .write(to: rig.recording.deletingLastPathComponent().appendingPathComponent("demo.speakers.json"))
            var session = DaySession(take: 1, dayStarted: Date(timeIntervalSince1970: 1_790_000_000))
            session = session.keeping(note: "Kept because your voice may be in it")
            try session.save(workDir: rig.work, base: "demo")
            return rig
        }
        let straight = try rig(), late = try rig()
        await straight.run()
        late.reachable = false
        await late.run(); await late.run()
        late.reachable = true
        await late.run()
        for part in ["Kept because your voice", "Transcribed in 2 parts"] {
            XCTAssertTrue(straight.note().contains(part), "the fixture reaches the note: \(part)\n\(straight.note())")
        }
        XCTAssertEqual(late.note(), straight.note())
        XCTAssertEqual(late.asked.count, 1)
        XCTAssertEqual(late.asked.first?.transcript, straight.asked.first?.transcript)
        XCTAssertEqual(late.asked.first?.context, straight.asked.first?.context)
        XCTAssertTrue(straight.asked.first?.context.contains("Marta Puig") ?? false, "the fixture reaches the prompt")
        XCTAssertEqual(late.transcribed.count, 1)
    }

    func testTwoFilesWithOneNameAreNotTranscribedInTurns() async throws {
        let rig = try Rig(); rig.reachable = false
        let video = rig.recording.deletingPathExtension().appendingPathExtension("mp4")
        try Data("another, longer audio".utf8).write(to: video)
        for _ in 0..<3 {
            await rig.run()
            let other = await rig.run(video)
            XCTAssertEqual(other.status, .skipped)
        }
        XCTAssertEqual(rig.transcribed.count, 1)
        try FileManager.default.removeItem(at: rig.recording)
        let alone = await rig.run(video)
        XCTAssertEqual(alone.status, .deferredNeedLocal, "the first one is gone")
        XCTAssertEqual(rig.transcribed.count, 2)
    }

    func testAnotherRecordingUnderTheSameNameIsTranscribed() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        try Data("a different recording".utf8).write(to: rig.recording)
        await rig.run()
        XCTAssertEqual(rig.transcribed.count, 2)
    }

    // MARK: The summariser is there and fails

    func testAServerErrorAfterALongAbsenceBacksOffAndOnlyThenFails() async throws {
        let rig = try Rig(); rig.reachable = false
        for _ in 0..<8 { await rig.run() }
        rig.reachable = true
        rig.failure = RetryableDependencyError("Ollama request failed: HTTP 500", server: "Ollama", retryLimit: 3)
        var waits: [TimeInterval] = []
        for _ in 0..<3 {
            let r = await rig.run()
            XCTAssertEqual(r.status, .deferred)
            XCTAssertNotNil(r.transcriptPath)
            waits.append(rig.wait)
        }
        XCTAssertGreaterThan(waits[1], waits[0] + 30)
        XCTAssertGreaterThan(waits[2], waits[1] + 30)
        XCTAssertEqual(rig.waiting, ["demo"])
        let last = await rig.run()
        XCTAssertEqual(last.status, .failed)
        XCTAssertEqual(rig.waiting, [], "listed as failed instead")
        rig.state.clearFailed("demo"); rig.failure = nil
        let retried = await rig.run()
        XCTAssertEqual(retried.status, .done)
        XCTAssertEqual(rig.transcribed.count, 1)
    }

    /// Backend "local" is never asked beforehand whether it is there.
    func testALocalOllamaThatIsOffCostsOneTranscription() async throws {
        let rig = try Rig(); rig.cfg.summarise.backend = "local"
        rig.failure = RetryableDependencyError("Ollama cannot be reached", server: "Ollama")
        for _ in 0..<3 { await rig.run() }
        XCTAssertEqual(rig.transcribed.count, 1)
        XCTAssertEqual(rig.waiting, ["demo"])
    }

    func testAModelOllamaDoesNotHaveYetIsNoVerdict() async {
        let client = OllamaClient(session: MockURLProtocol.session { req in
            (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!,
             Data(#"{"error":"model 'gemma4' not found"}"#.utf8))
        })
        do {
            _ = try await client.generate(url: "http://localhost:11434", model: "gemma4", prompt: "x", options: SummariseOptions())
            XCTFail("no error")
        } catch let error as RetryableDependencyError {
            XCTAssertTrue(error.message.contains("ollama pull gemma4"), error.message)
            XCTAssertNil(error.retryLimit)
        } catch { XCTFail("\(error)") }
    }

    // MARK: Changes made while the note waits

    func testACorrectedTranscriptIsKeptAndSummarised() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        let corrected = "Marta: hello there everyone\nSPEAKER_01: good morning to you"
        try (corrected + "\n").write(to: rig.transcript(), atomically: true, encoding: .utf8)
        rig.cfg.transcribe.vocabulary = ["Marta"]   // "Learn from this transcript" changes the settings too
        await rig.run()
        rig.reachable = true
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertEqual(rig.asked.first?.transcript, corrected)
        XCTAssertEqual(try String(contentsOf: rig.transcript(), encoding: .utf8), corrected + "\n")
        XCTAssertNotNil(TranscriptSegments.load(workDir: rig.work, base: "demo"))
        XCTAssertEqual(rig.transcribed.count, 1)
    }

    func testALanguageOrANumberOfSpeakersGivenLateIsUsed() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        try SpeakerHints(count: 3).save(workDir: rig.work, base: "demo")
        await rig.run(); await rig.run()
        XCTAssertEqual(rig.transcribed.count, 2, "once with the answer, not every minute")
        rig.cfg.transcribe.language = "ca"
        await rig.run()
        XCTAssertEqual(rig.transcribed.count, 3)
        rig.cfg.summarise.backend = "local"
        await rig.run()
        rig.cfg.transcribe.vocabulary = ["Tankmate"]; rig.cfg.transcribe.fuzzyVocabulary = true
        await rig.run()
        XCTAssertEqual(rig.transcribed.count, 3, "a change of summariser or of the general word list is no reason")
    }

    /// Day mode promises that nothing of a deleted session stays.
    func testDeletingADaySessionTakesTheKeptAnswerWithIt() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        XCTAssertTrue(WaitingTranscript.exists(workDir: rig.work, base: "demo"))
        try DayModeDisposal.delete(source: rig.recording, base: "demo", workDir: rig.work)
        let left = try FileManager.default.contentsOfDirectory(atPath: rig.work.path).filter { $0.hasPrefix("demo") }
        XCTAssertEqual(left, [])
    }

    // MARK: The unlock and variants

    func testFreeNotesUsedUpMeanwhileEndsAsAHeldNoteCountedOnce() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        rig.hold = "used up"; rig.reachable = true
        let held = await rig.run()
        XCTAssertEqual(held.status, .held)
        XCTAssertEqual(rig.state.heldBases(), ["demo"])
        XCTAssertEqual(rig.waiting, [])
        XCTAssertEqual(rig.transcribed.count, 1)
        rig.hold = nil
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertEqual(rig.transcribed.count, 1)
        XCTAssertEqual(rig.written, ["demo"])
    }

    /// No scan returns to a variant: a model that is not there has to be said at once.
    func testAVariantWhoseModelIsMissingFailsWithItsMessage() async throws {
        let rig = try Rig()
        rig.failure = RetryableDependencyError("Ollama does not have the model big yet", server: "Ollama")
        let r = await Pipeline.processOne(path: rig.recording, config: rig.cfg, deps: rig.deps(), stableChecks: 1, stableDelay: 0,
                                          variant: ProcessVariant(suffix: "big", transcribe: rig.cfg.transcribe))
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.message.contains("does not have the model"))
    }

    /// A long model download: asked again every minute, however often, and nobody is told to check the URL.
    func testAModelStillDownloadingIsAskedForEveryMinute() async throws {
        let rig = try Rig()
        rig.failure = RetryableDependencyError("Ollama does not have the model big yet", server: "Ollama", awaitsModel: true)
        for _ in 0..<4 {
            rig.state.clearDeferred("demo")
            let r = await rig.run()
            XCTAssertEqual(r.status, .deferred); XCTAssertNil(r.deferralNotice)
            XCTAssertEqual(rig.state.deferredAttempt("demo"), 0)
            XCTAssertLessThanOrEqual(try XCTUnwrap(rig.state.deferredUntil("demo")).timeIntervalSinceNow, 61)
        }
        rig.failure = nil
        rig.state.clearDeferred("demo")
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
    }

    /// (A name given by a remembered voice and taken back is filtered in `processOne`; no test here has voices.)
    func testSpeakersRenamedWhileWaitingStayRenamed() async throws {
        let rig = try Rig(); rig.reachable = false
        await rig.run()
        try "Berta: hello there everyone\n".write(to: rig.transcript(), atomically: true, encoding: .utf8)
        try SpeakerNames(names: ["SPEAKER_00": "Berta"], byVoice: []).encoded()
            .write(to: SpeakerNames.url(workDir: rig.work, base: "demo"))
        rig.reachable = true
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertEqual(SpeakerNames.load(workDir: rig.work, base: "demo")?.names, ["SPEAKER_00": "Berta"])
    }

    /// The chosen on-device model can never run on this Mac: the transcript is there all the same, and the note follows
    /// when another way is chosen.
    func testAModelThatCannotRunHereStillGivesTheTranscript() async throws {
        let rig = try Rig()
        rig.cfg.summarise.backend = "embedded"
        rig.cfg.summarise.embeddedEnabled = true
        rig.onDevice = .unsupported("needs macOS 26")
        for _ in 0..<2 {
            let r = await rig.run()
            XCTAssertEqual(r.status, .deferredNeedLocal)
            XCTAssertEqual(r.message, "needs macOS 26")
            XCTAssertTrue(r.needsAnotherSummariser)
            XCTAssertNotNil(r.transcriptPath)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: rig.transcript().path))
        XCTAssertFalse(rig.state.isFailed("demo"))
        XCTAssertEqual(rig.waiting, ["demo"])
        XCTAssertEqual(rig.written, [], "no free note is used")

        rig.cfg.summarise.backend = "server"
        let done = await rig.run()
        XCTAssertEqual(done.status, .done, done.message)
        XCTAssertFalse(done.needsAnotherSummariser)
        XCTAssertEqual(rig.transcribed.count, 1)
        XCTAssertEqual(rig.written, ["demo"])
    }

    func testAVariantWhoseModelCannotRunHereFails() async throws {
        let rig = try Rig()
        rig.cfg.summarise.backend = "embedded"
        rig.cfg.summarise.embeddedEnabled = true
        rig.onDevice = .unsupported("needs macOS 26")
        let r = await Pipeline.processOne(path: rig.recording, config: rig.cfg, deps: rig.deps(), stableChecks: 1, stableDelay: 0,
                                          variant: ProcessVariant(suffix: "other", transcribe: rig.cfg.transcribe))
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(rig.transcribed, [])
    }

    func testAVariantStillWaitsUntranscribed() async throws {
        let rig = try Rig(); rig.reachable = false
        let r = await Pipeline.processOne(path: rig.recording, config: rig.cfg, deps: rig.deps(), stableChecks: 1, stableDelay: 0,
                                          variant: ProcessVariant(suffix: "other", transcribe: rig.cfg.transcribe))
        XCTAssertEqual(r.status, .deferredNeedLocal)
        XCTAssertEqual(rig.transcribed, [])
    }
}
