import XCTest
@testable import DistavoCore

/// `day_mode.skip_silent_takes`: a day-mode take in which the detector heard nobody is set aside, recording kept,
/// before any speech model runs. Everything else is transcribed exactly as before.
final class SpeechGatePipelineTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_799_000_000)

    /// Counts the calls through the two seams.
    private final class Calls: @unchecked Sendable { var detector = 0; var transcribe = 0 }

    private struct Env {
        var cfg: Config
        var input: URL
        var deps: PipelineDeps
        var work: URL
        var notes: URL
        let calls: Calls
    }

    /// 600 s of take.
    private static let silent = SpeechActivity(probabilities: Array(repeating: 0.02, count: 1200), chunkSeconds: 0.5)
    private static let talk = SpeechActivity(probabilities: Array(repeating: 0.98, count: 1200), chunkSeconds: 0.5)

    private func env(daySession: Bool = true, activity: SpeechActivity? = SpeechGatePipelineTests.silent,
                     deleting: Bool = false) throws -> Env {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let rec = root.appendingPathComponent("recordings"), work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = work.path
        cfg.dayMode.skipSilentTakes = true
        cfg.dayMode.deleteWithoutMyVoice = deleting
        if daySession { try DaySession(take: 1, dayStarted: t0).save(workDir: work, base: "demo") }
        let calls = Calls()
        var deps = PipelineDeps(
            convertToWav: { _, dest in try Data([0]).write(to: dest) },
            transcribe: { _, _ in
                calls.transcribe += 1
                return ["segments": [["speaker": "SPEAKER_00", "start": 0.0, "end": 30.0,
                                      // Well over the word floor (`isNearWordless`), which is a different rule.
                                      "text": Array(repeating: "word", count: 150).joined(separator: " ")]],
                        "language": "en"]
            },
            ollamaReachable: { _ in true },
            summarise: { _, _, _, _ in PipelineTests.validNote },
            audioDurationSeconds: { _ in 600 },
            recordingStart: { [t0] _ in t0 })
        deps.dayModeAllowed = { _ in true }
        deps.speechActivity = { _ in calls.detector += 1; return activity }
        return Env(cfg: cfg, input: input, deps: deps, work: work,
                   notes: URL(fileURLWithPath: cfg.notesDir), calls: calls)
    }

    private func run(_ e: Env, variant: ProcessVariant? = nil) async -> ProcessResult {
        await Pipeline.processOne(path: e.input, config: e.cfg, deps: e.deps, stableChecks: 1, stableDelay: 0,
                                  variant: variant)
    }

    private func store(_ e: Env) throws -> DistavoState.Store {
        try DistavoState.Store(stateDir: e.work.appendingPathComponent(".state"), notesDir: e.notes)
    }

    private func assertTranscribed(_ e: Env, _ r: ProcessResult, detector: Int = 0,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.status, .done, r.message, file: file, line: line)
        XCTAssertEqual(e.calls.transcribe, 1, file: file, line: line)
        XCTAssertEqual(e.calls.detector, detector, "detector calls", file: file, line: line)
    }

    // MARK: Nobody spoke

    func testATakeNobodySpokeInIsSetAsideBeforeTranscriptionAndKept() async throws {
        let e = try env()
        let r = await run(e)
        XCTAssertEqual(r.status, .tooShort, r.message)
        XCTAssertEqual(r.message, DayModeDisposal.keptNoSpeechDetected)
        XCTAssertTrue(r.dayModeNoWords, "no notification, like the other day-mode set-asides")
        XCTAssertEqual(r.dayModeCheck, SpeechGate.logLine(.init(speechSeconds: 0, longestRunSeconds: 0), takeSeconds: 600))
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertEqual(e.calls.transcribe, 0, "no speech model is loaded")
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        let marker = e.work.appendingPathComponent(".state/demo.tooshort")
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8).split(separator: "\n").first.map(String.init),
                       DayModeDisposal.keptNoSpeechDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: try store(e).notePath("demo").path))
        XCTAssertFalse(try store(e).isProcessing("demo"))
        XCTAssertNotEqual(DayModeDisposal.keptNoSpeechDetected, DayModeDisposal.keptWithoutWords)
    }

    func testItIsKeptEvenWithDeletingSwitchedOn() async throws {
        let e = try env(deleting: true)
        let r = await run(e)
        XCTAssertEqual(r.status, .tooShort, r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
    }

    /// The owner can force a transcript ("Process now" clears the marker): the gate does not take it again, the
    /// session is never deleted afterwards, and the note says the voices were not checked.
    func testAskingAgainTranscribesItAndNeverDeletesIt() async throws {
        let e = try env(deleting: true)
        _ = await run(e)
        try store(e).clearTooShort("demo")
        let r = await run(e)
        assertTranscribed(e, r, detector: 1)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains(DayModeDisposal.noSpeechKeptNote), note)
    }

    // MARK: A work WAV that is not the whole take

    /// `wavIsFresh` trusts any WAV newer than the recording, so one cut short by a crash is reused. The detector
    /// covering THAT file says nothing about the rest of the take.
    func testATruncatedWorkWavIsTranscribedNotSetAside() async throws {
        var e = try env()   // silent activity for 600 s
        e.deps.audioDurationSeconds = { $0.pathExtension == "wav" ? 600 : 3600 }
        assertTranscribed(e, await run(e), detector: 1)
    }

    func testAnUnknownSourceLengthIsTranscribed() async throws {
        var e = try env()
        e.deps.audioDurationSeconds = { $0.pathExtension == "wav" ? 600 : nil }
        assertTranscribed(e, await run(e), detector: 1)
    }

    // MARK: The session cannot be marked kept

    /// Set aside without the "kept" flag, asking again would be gated again and the take could later be deleted.
    func testATakeWhoseSessionCannotBeSavedIsTranscribed() async throws {
        let e = try env()
        let sidecar = DaySession.url(workDir: e.work, base: "demo")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: sidecar.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: sidecar.path) }
        XCTAssertThrowsError(try DaySession(take: 1, dayStarted: t0).save(workDir: e.work, base: "demo"),
                             "precondition: the sidecar cannot be replaced")
        assertTranscribed(e, await run(e), detector: 1)
    }

    // MARK: Retries the owner did not ask for

    /// `retryFailed` also runs on every Settings save and on "Retry failed": that must not send the empty rooms to a
    /// speech model. Only "Process now" asks for them.
    func testARetryThatIsNotProcessNowLeavesTheSilentTakeSetAside() async throws {
        let e = try env()
        _ = await run(e)
        let rec = Config.resolvePath(e.cfg.recordingsDir)
        let s = try store(e)
        s.markTooShort("other", "4 s of audio, below the 15 s minimum")
        s.retryFailed()
        XCTAssertTrue(DistavoState.iterPending(recordingsDir: rec, state: s).isEmpty, "still set aside")
        XCTAssertFalse(s.isTooShort("other"), "an ordinary too-short marker is cleared as before")
        s.retryFailed(includingNoSpeech: true)   // Process now
        XCTAssertEqual(DistavoState.iterPending(recordingsDir: rec, state: s).map(\.lastPathComponent), ["demo.opus"])
    }

    // MARK: Transcribed as usual

    func testSpeechIsTranscribed() async throws {
        let e = try env(activity: Self.talk)
        assertTranscribed(e, await run(e), detector: 1)
    }

    func testNoAnswerOrShortCoverageIsTranscribed() async throws {
        for activity in [nil, SpeechActivity(probabilities: [0, 0, 0], chunkSeconds: 0.5),
                         SpeechActivity(probabilities: Array(repeating: .nan, count: 1200), chunkSeconds: 0.5)] {
            let e = try env(activity: activity)
            assertTranscribed(e, await run(e), detector: 1)
        }
    }

    func testAnUnknownLengthIsTranscribed() async throws {
        var e = try env()
        e.deps.audioDurationSeconds = { _ in nil }
        assertTranscribed(e, await run(e), detector: 1)
    }

    func testWithTheOptionOffTheDetectorIsNeverAsked() async throws {
        var e = try env()
        e.cfg.dayMode.skipSilentTakes = false
        assertTranscribed(e, await run(e))
    }

    func testWithoutADetectorNothingChanges() async throws {
        var e = try env()
        e.deps.speechActivity = nil
        assertTranscribed(e, await run(e))
        XCTAssertNil(PipelineDeps.live().speechActivity)
    }

    // MARK: Takes the gate never touches

    func testOnlyDaySessionsOnAMacWhereDayModeIsAllowed() async throws {
        let ordinary = try env(daySession: false)
        assertTranscribed(ordinary, await run(ordinary))

        var refused = try env()
        refused.deps.dayModeAllowed = { _ in false }
        assertTranscribed(refused, await run(refused))

        var otherEdition = try env()
        otherEdition.deps.dayModeAllowed = nil
        assertTranscribed(otherEdition, await run(otherEdition))
    }

    func testQuickNotesAKeyMomentOrAProtectedTakeAreTranscribed() async throws {
        let typed = try env()
        try ScratchpadNotes(lines: [.init(offsetSeconds: 1, text: "Ring the plumber")]).save(workDir: typed.work, base: "demo")
        assertTranscribed(typed, await run(typed))

        let marked = try env()
        try RecordingBookmarks(marks: [.init(offsetSeconds: 5)]).save(workDir: marked.work, base: "demo")
        assertTranscribed(marked, await run(marked))

        let part = try env()
        var session = DaySession(take: 1, dayStarted: t0)
        session.takeProtection = DayModeVoiceCheck.Reason.ownerNotes.rawValue
        try session.save(workDir: part.work, base: "demo")
        assertTranscribed(part, await run(part))
    }

    func testASessionAlreadyKeptOrWithANoteIsNotAsked() async throws {
        let kept = try env()
        try DaySession(take: 1, dayStarted: t0).keeping(note: nil).save(workDir: kept.work, base: "demo")
        assertTranscribed(kept, await run(kept))

        // A take with a note is done already and never reaches the gate.
        let noted = try env()
        try FileManager.default.createDirectory(at: noted.notes, withIntermediateDirectories: true)
        try Data("an earlier note".utf8).write(to: try store(noted).notePath("demo"))
        let r = await run(noted)
        XCTAssertEqual(r.status, .skipped, r.message)
        XCTAssertEqual(noted.calls.detector, 0)
    }

    func testAOneOffRunWithAChosenEngineIsNeverGated() async throws {
        let e = try env()
        let r = await run(e, variant: ProcessVariant(suffix: "small-en", transcribe: e.cfg.transcribe))
        assertTranscribed(e, r)
    }

    // MARK: The config key

    func testTheKeyIsOffForOldConfigsAndFreshInstallsAndRoundTrips() throws {
        XCTAssertFalse(DayModeConfig().skipSilentTakes)
        XCTAssertFalse(Config.recommendedForThisMac().dayMode.skipSilentTakes)
        for json in ["{}", "{\"skip_silent_takes\":\"yes\"}"] {
            XCTAssertFalse(try JSONDecoder().decode(DayModeConfig.self, from: Data(json.utf8)).skipSilentTakes, json)
        }
        let data = try JSONEncoder().encode(DayModeConfig(skipSilentTakes: true))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"skip_silent_takes\":true"))
        XCTAssertTrue(try JSONDecoder().decode(DayModeConfig.self, from: data).skipSilentTakes)
    }
}
