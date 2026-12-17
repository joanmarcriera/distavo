import XCTest
@testable import DistavoCore

/// Thread-safe call/phase/prompt recorder for the fake dependencies.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var _convert = 0, _transcribe = 0, _summarise = 0
    private var _phases: [ProcessingPhase] = []
    private var _contexts: [NoteContext] = []
    private var _targets: [SummariseTarget] = []
    func convert() { lock.lock(); _convert += 1; lock.unlock() }
    func transcribe() { lock.lock(); _transcribe += 1; lock.unlock() }
    func summarise(_ c: NoteContext, _ t: SummariseTarget) {
        lock.lock(); _summarise += 1; _contexts.append(c); _targets.append(t); lock.unlock()
    }
    func phase(_ p: ProcessingPhase) { lock.lock(); _phases.append(p); lock.unlock() }
    var converts: Int { lock.lock(); defer { lock.unlock() }; return _convert }
    var transcribes: Int { lock.lock(); defer { lock.unlock() }; return _transcribe }
    var summarises: Int { lock.lock(); defer { lock.unlock() }; return _summarise }
    var phases: [ProcessingPhase] { lock.lock(); defer { lock.unlock() }; return _phases }
    var contexts: [NoteContext] { lock.lock(); defer { lock.unlock() }; return _contexts }
    var targets: [SummariseTarget] { lock.lock(); defer { lock.unlock() }; return _targets }
}

/// The last transcript the fake summariser saw.
private final class SeenTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?
    func set(_ v: String) { lock.lock(); _value = v; lock.unlock() }
    var value: String? { lock.lock(); defer { lock.unlock() }; return _value }
}

/// Vikunja #2947: regenerate re-summarises from the cached transcript only and
/// keeps the previous note.
final class RegenerateTests: XCTestCase {

    private static let newNote = PipelineTests.validNote.replacingOccurrences(of: "project timelines", with: "REGENERATED timelines")
    private let oldNote = "# Meeting notes\n\nOLD NOTE BODY"

    private func makeEnv(transcript: String? = "SPEAKER_00: hello there",
                         note: String? = "# Meeting notes\n\nOLD NOTE BODY") throws -> (Config, URL, URL) {
        let root = TestTemp.root
            .appendingPathComponent("distavo-regen-\(UUID().uuidString)")
        var cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        let notes = URL(fileURLWithPath: cfg.notesDir), work = URL(fileURLWithPath: cfg.workDir)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        if let transcript {
            try transcript.write(to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"),
                                 atomically: true, encoding: .utf8)
        }
        if let note { try note.write(to: notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8) }
        return (cfg, notes, work)
    }

    private func deps(_ calls: Calls, reachable: Bool = true,
                      summarise: @escaping (String) async throws -> String = { _ in RegenerateTests.newNote }) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, _ in calls.convert() },
            transcribe: { _, _ in calls.transcribe(); return [:] },
            ollamaReachable: { _ in reachable },
            summarise: { transcript, target, _, context in
                calls.summarise(context, target)
                return try await summarise(transcript)
            },
            onPhase: { calls.phase($0) })
    }

    private func read(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private func backups(_ notes: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil)) ?? [])
            .filter { NoteVersions.isBackupName($0.lastPathComponent) }
    }

    func testRegenerateNeverTranscribesAndKeepsPreviousNote() async throws {
        let (cfg, notes, _) = try makeEnv()
        let calls = Calls()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(calls))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(calls.converts, 0)
        XCTAssertEqual(calls.transcribes, 0)
        XCTAssertEqual(calls.summarises, 1)
        // Only the summarising stage is reported: no converting / transcribing step.
        XCTAssertEqual(calls.phases, [.summarising])
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), Self.newNote)
        let kept = backups(notes)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(read(kept[0]), oldNote)
        XCTAssertTrue(result.message.contains(kept[0].lastPathComponent))
        // The cached transcript is what was summarised.
        XCTAssertEqual(calls.contexts.count, 1)
    }

    func testRegenerateTwiceKeepsBothBackupsEvenInTheSameSecond() async throws {
        let (cfg, notes, _) = try makeEnv()
        let calls = Calls()
        let now = Date()
        _ = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(calls), now: now)
        let second = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(calls), now: now)
        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(backups(notes).count, 2, "an existing backup must never be overwritten")
        XCTAssertTrue(backups(notes).contains { read($0) == oldNote })
    }

    /// #3951 review: a transcript cached BEFORE the guard existed (the recording that reported the bug) must not
    /// reach the summary prompt unmarked when the note is regenerated.
    func testRegenerateGuardsATranscriptCachedBeforeTheGuard() async throws {
        let slur = ["n", "i", "g", "g", "e", "r"].joined()   // rebuilt so the repository does not contain it
        let (cfg, _, _) = try makeEnv(transcript: "SPEAKER_00: I wrote the \(slur)s plugins. Then he said \(slur).")
        let seen = SeenTranscript()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
                                               deps: deps(Calls(), summarise: { t in seen.set(t); return RegenerateTests.newNote }))
        XCTAssertEqual(result.status, .done, result.message)
        let input = try XCTUnwrap(seen.value)
        XCTAssertFalse(input.lowercased().contains(slur), input)
        XCTAssertTrue(input.contains("Nagios plugins"), input)
        XCTAssertTrue(input.contains(OffensiveWordGuard.placeholder), input)
    }

    func testMissingTranscriptIsAClearErrorAndTouchesNothing() async throws {
        let (cfg, notes, work) = try makeEnv(transcript: nil)
        let calls = Calls()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(calls))
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.message.contains("no saved transcript"), result.message)
        XCTAssertEqual(calls.summarises + calls.transcribes + calls.converts, 0)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote)
        XCTAssertTrue(backups(notes).isEmpty)
        // No `.failed` marker: iterPending would skip the recording forever.
        let state = try DistavoState.Store(stateDir: work.appendingPathComponent(".state"), notesDir: notes)
        XCTAssertFalse(state.isFailed("demo"))
    }

    func testDeferredSummariserLeavesNoteUntouched() async throws {
        let (cfg, notes, work) = try makeEnv()
        let calls = Calls()
        // Server Ollama offline, local fallback off => chooseSummariser defers.
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
                                               deps: deps(calls, reachable: false))
        XCTAssertEqual(result.status, .deferredNeedLocal)
        XCTAssertEqual(calls.summarises, 0)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote)
        XCTAssertTrue(backups(notes).isEmpty)
        let state = try DistavoState.Store(stateDir: work.appendingPathComponent(".state"), notesDir: notes)
        XCTAssertFalse(state.isFailed("demo"))
    }

    func testRetryableErrorDefersAndSummariserErrorKeepsNote() async throws {
        let (cfg, notes, work) = try makeEnv()
        let retry = await Pipeline.regenerate(
            base: "demo", options: .init(), config: cfg,
            deps: deps(Calls(), summarise: { _ in throw RetryableDependencyError("model downloading") }))
        XCTAssertEqual(retry.status, .deferredNeedLocal)
        let boom = await Pipeline.regenerate(
            base: "demo", options: .init(), config: cfg,
            deps: deps(Calls(), summarise: { _ in throw OllamaError("boom") }))
        XCTAssertEqual(boom.status, .failed)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote)
        XCTAssertTrue(backups(notes).isEmpty)
        let state = try DistavoState.Store(stateDir: work.appendingPathComponent(".state"), notesDir: notes)
        XCTAssertFalse(state.isFailed("demo"))
    }

    func testInvalidSummaryIsQuarantinedAndNoteKept() async throws {
        let (cfg, notes, work) = try makeEnv()
        let result = await Pipeline.regenerate(
            base: "demo", options: .init(), config: cfg, deps: deps(Calls(), summarise: { _ in "x" }))
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.message.contains("rejected"), result.message)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: work.appendingPathComponent("demo.regenerate-rejected.md").path))
    }

    func testOptionsReachTheSummariser() async throws {
        let (cfg, _, _) = try makeEnv()
        let calls = Calls()
        let options = RegenerateOptions(promptStyle: .factsFirst, model: "big-model:1b", backend: "server",
                                        customInstruction: "  Focus on action items only.  ", templateID: "t1")
        let result = await Pipeline.regenerate(base: "demo", options: options, config: cfg, deps: deps(calls))
        XCTAssertEqual(result.status, .done, result.message)
        let context = try XCTUnwrap(calls.contexts.first)
        XCTAssertEqual(context.promptStyle, .factsFirst)
        XCTAssertEqual(context.customInstruction, "  Focus on action items only.  ")
        XCTAssertTrue(context.prompt(transcript: "T").contains("Focus on action items only."))
        XCTAssertEqual(calls.targets.first, .ollama(url: cfg.summarise.server.url, model: "big-model:1b"))
    }

    /// #4013: a regenerate recomputes the "recording stops mid-conversation" flag from the
    /// saved timed transcript and the source audio length, like `processOne`.
    func testRegenerateFlagsATruncatedRecording() async throws {
        let (cfg, _, work) = try makeEnv()
        let cut = TranscriptSegments.Segment(start: 1850, end: 1859.5, text: "and the rate is what we will not accept averages", speaker: "SPEAKER_00")
        try TranscriptSegments(segments: [cut]).save(workDir: work, base: "demo")
        let source = work.appendingPathComponent("demo.wav")
        try Data().write(to: source)
        func run(duration: Double) async -> NoteContext? {
            let calls = Calls()
            var d = deps(calls)
            d.audioDurationSeconds = { _ in duration }
            let r = await Pipeline.regenerate(base: "demo", options: RegenerateOptions(), config: cfg, deps: d, sourcePath: source)
            XCTAssertEqual(r.status, .done, r.message)
            return calls.contexts.first
        }
        let flagged = await run(duration: 1860)
        XCTAssertEqual(flagged?.recordingMayBeTruncated, true)
        XCTAssertTrue(flagged?.summaryNotes.contains(TruncationCheck.banner) ?? false)
        let silent = await run(duration: 1900)   // trailing silence: the speaker stopped first
        XCTAssertEqual(silent?.recordingMayBeTruncated, false)
    }

    /// Kill switch: "embedded" with on-device summaries off means Ollama, and a
    /// typed model name lands on the Ollama server target (never `embeddedModel`).
    func testOnDeviceBackendOffFallsBackToOllama() async throws {
        var (cfg, notes, _) = try makeEnv()
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = false
        let calls = Calls()
        let result = await Pipeline.regenerate(base: "demo", options: .init(model: "big:1b"),
                                               config: cfg, deps: deps(calls))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(calls.targets.first, .ollama(url: cfg.summarise.server.url, model: "big:1b"))
        // An explicit "embedded" choice with the switch off resolves to the same path.
        XCTAssertEqual(Pipeline.regenerateConfig(Config(), options: .init(backend: "embedded")).summarise.backend, "server")
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), Self.newNote)
    }

    func testWriteFailureRestoresPreviousNote() async throws {
        let (cfg, notes, _) = try makeEnv()
        struct Boom: Error {}
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
                                               deps: deps(Calls()), writeNote: { _, _ in throw Boom() })
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote)
        XCTAssertTrue(backups(notes).isEmpty, "the backup must be moved back, not left behind")
    }

    func testVariantBaseRegenerates() async throws {
        let (cfg, notes, work) = try makeEnv()
        try "SPEAKER_00: variant words".write(
            to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo@m-auto"), atomically: true, encoding: .utf8)
        try "# Meeting notes\n\nVARIANT OLD".write(
            to: notes.appendingPathComponent("demo@m-auto.md"), atomically: true, encoding: .utf8)
        let result = await Pipeline.regenerate(base: "demo@m-auto", options: .init(), config: cfg, deps: deps(Calls()))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(read(notes.appendingPathComponent("demo@m-auto.md")), Self.newNote)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), oldNote, "the plain note is untouched")
        XCTAssertEqual(backups(notes).count, 1)
        XCTAssertTrue(backups(notes)[0].lastPathComponent.hasPrefix("demo@m-auto.prev-"))
    }

    // MARK: Note language parity with processOne (detected language sidecar)

    private func detectingTranscribe(_ code: String?) -> (URL, TranscribeConfig) async throws -> [String: Any] {
        { _, _ in
            var r: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "text": "hola"]]]
            if let code { r["detections"] = [["code": code, "probability": 0.9]] }
            return r
        }
    }

    private func processOneEnv(language: String = "auto") throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-meta-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.summarise.noteLanguage = language
        return (cfg, input, URL(fileURLWithPath: cfg.workDir))
    }

    private func processDeps(_ calls: Calls, code: String?) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: detectingTranscribe(code), ollamaReachable: { _ in true },
            summarise: { _, target, _, context in calls.summarise(context, target); return PipelineTests.validNote },
            audioDurationSeconds: { _ in nil })
    }

    func testProcessOneWritesOverwritesAndRemovesTranscriptMeta() async throws {
        let (cfg, input, work) = try processOneEnv()
        let calls = Calls()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "ca")
        TranscriptMeta.store(dominant: "es", workDir: work, base: "demo")   // simulate a stale value
        // Reprocess (clear the done markers) with a detection of English: overwritten.
        try FileManager.default.removeItem(at: work.appendingPathComponent(".state"))
        try FileManager.default.removeItem(at: URL(fileURLWithPath: cfg.notesDir).appendingPathComponent("demo.md"))
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: "en"),
                                      stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "en")
        // And with no detection the stale file is removed.
        try FileManager.default.removeItem(at: work.appendingPathComponent(".state"))
        try FileManager.default.removeItem(at: URL(fileURLWithPath: cfg.notesDir).appendingPathComponent("demo.md"))
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: nil),
                                      stableChecks: 1, stableDelay: 0)
        XCTAssertNil(TranscriptMeta.load(workDir: work, base: "demo"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "demo").path))
    }

    // MARK: The template actually used is recorded per recording (Vikunja #6667)

    func testProcessOneRecordsTheTemplateRequestedAndResolved() async throws {
        var (cfg, input, work) = try processOneEnv()
        cfg.summarise.template = "interview"
        let calls = Calls()
        let r = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: "ca"),
                                          stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let rec = try XCTUnwrap(TemplateRecord.load(workDir: work, base: "demo"))
        XCTAssertEqual(rec, TemplateRecord(requested: "interview", resolved: "interview", source: "settings"))
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "ca", "the language is kept beside it")
        XCTAssertEqual(r.templateLine, "Summary template for demo: Interview")
    }

    func testProcessOneKeepsBothTheRequestAndTheAutoPick() async throws {
        var (cfg, input, work) = try processOneEnv()
        cfg.summarise.template = "interview"
        cfg.summarise.untouchedSheetAuto = true
        try SpeakerHints(participants: "Anna (Acme), Bernat; onboarding project kickoff").save(workDir: work, base: "demo")
        let r = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: nil),
                                          stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "demo"),
                       TemplateRecord(requested: "auto", resolved: "project_meeting", source: "settings"))
        XCTAssertTrue(try XCTUnwrap(r.templateLine).hasPrefix("Summary template for demo: Project meeting (auto, matched"), r.templateLine ?? "")
        // No language detection and no owner label: the file holds the template alone, and `load` still says nil.
        XCTAssertNil(TranscriptMeta.load(workDir: work, base: "demo"))
    }

    func testNoTemplateMeansNoRecordAndNoLogLine() async throws {
        let (cfg, input, work) = try processOneEnv()
        let r = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: nil),
                                          stableChecks: 1, stableDelay: 0)
        XCTAssertNil(TemplateRecord.load(workDir: work, base: "demo"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "demo").path))
        XCTAssertEqual(r.templateLine, "Summary template for demo: standard notes", "the log still says what was used")
    }

    func testRegenerateRecordsTheTemplateAndKeepsTheLanguage() async throws {
        let (cfg, input, work) = try processOneEnv()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        let result = await Pipeline.regenerate(base: "demo", options: .init(templateID: "standup"), config: cfg, deps: deps(Calls()))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "demo"),
                       TemplateRecord(requested: "standup", resolved: "standup", source: "recording"))
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "ca",
                       "writing the record must not wipe what the next regenerate needs")
        XCTAssertEqual(result.templateLine, "Summary template for demo: Stand-up")
        // A regenerate that rejects its summary changes nothing and says nothing.
        let again = await Pipeline.regenerate(base: "demo", options: .init(templateID: "interview"), config: cfg,
                                              deps: deps(Calls(), summarise: { _ in "x" }))
        XCTAssertNotEqual(again.status, .done)
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "demo")?.resolved, "standup")
        XCTAssertNil(again.templateLine)
    }

    func testRegenerateKeepsTheRecordedTemplateWhateverSettingsSayNow() async throws {
        var (cfg, input, work) = try processOneEnv()
        cfg.summarise.template = "interview"
        try SpeakerHints(participants: "Anna (Acme); onboarding project kickoff").save(workDir: work, base: "demo")
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        // Settings changed and the key is on: the existing note keeps its shape.
        var later = cfg
        later.summarise.template = "standup"
        later.summarise.untouchedSheetAuto = true
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: later, deps: deps(Calls()))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(r.templateLine, "Summary template for demo: Interview")
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "demo")?.resolved, "interview")
        // An explicit choice still wins; the recording's own pick too.
        let explicit = await Pipeline.regenerate(base: "demo", options: .init(templateID: "standup"), config: later, deps: deps(Calls()))
        XCTAssertEqual(explicit.templateLine, "Summary template for demo: Stand-up")
        try LanguageOverride(template: "project_meeting").save(workDir: work, base: "demo")
        TranscriptMeta.storeTemplate(TemplateRecord(requested: "interview", resolved: "interview", source: "settings"),
                                     workDir: work, base: "demo")
        let picked = await Pipeline.regenerate(base: "demo", options: .init(), config: later, deps: deps(Calls()))
        XCTAssertEqual(picked.templateLine, "Summary template for demo: Project meeting", "a pick made since beats the record")
    }

    func testRegenerateWithoutARecordResolvesAsBefore() async throws {
        var (cfg, input, work) = try processOneEnv()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        XCTAssertNil(TemplateRecord.load(workDir: work, base: "demo"))
        cfg.summarise.template = "standup"
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(Calls()))
        XCTAssertEqual(r.templateLine, "Summary template for demo: Stand-up")
        // The meta file exists (it holds the language), so the regenerate records what this note now has.
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "demo")?.resolved, "standup")
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "ca")
    }

    func testRegenerateNeverCreatesAMetaFileOrOneForAVariant() async throws {
        let (cfg, notes, work) = try makeEnv()
        var c = cfg
        c.summarise.template = "interview"
        let r = await Pipeline.regenerate(base: "demo", options: .init(templateID: "standup"), config: c, deps: deps(Calls()))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "demo").path),
                       "work files that were cleared are not recreated by a regenerate")
        try "SPEAKER_00: variant words".write(
            to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo@m-auto"), atomically: true, encoding: .utf8)
        try "# Meeting notes\n\nVARIANT OLD".write(to: notes.appendingPathComponent("demo@m-auto.md"), atomically: true, encoding: .utf8)
        TranscriptMeta.store(dominant: "ca", workDir: work, base: "demo@m-auto")
        _ = await Pipeline.regenerate(base: "demo@m-auto", options: .init(templateID: "standup"), config: c, deps: deps(Calls()))
        XCTAssertNil(TemplateRecord.load(workDir: work, base: "demo@m-auto"))
    }

    func testTheTemplateLineIsOnlyOnANoteThatWasWritten() async throws {
        var (cfg, input, _) = try processOneEnv()
        cfg.summarise.template = "interview"
        var deferred = processDeps(Calls(), code: nil)
        deferred.summarise = { _, _, _, _ in throw RetryableDependencyError("Ollama is away") }
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deferred, stableChecks: 1, stableDelay: 0)
        XCTAssertNotEqual(r.status, .done)
        XCTAssertNil(r.templateLine, "a deferred retry does not log the template again")
    }

    func testKeyOffAndNothingNamedWritesNothingNew() async throws {
        var (cfg, input, work) = try processOneEnv()
        cfg.summarise.neutralDefault = true   // the neutral layout applies, but nothing named a template
        let r = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(Calls(), code: nil),
                                          stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "demo").path))
    }

    func testTemplateFieldsAreAdditive() throws {
        let work = TestTemp.root.appendingPathComponent("distavo-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // A file written before the template fields existed still loads, and has no record.
        try Data(#"{"version":1,"dominant_language":"ca","owner_speaker":"SPEAKER_00"}"#.utf8)
            .write(to: TranscriptMeta.url(workDir: work, base: "old"))
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "old")?.dominantLanguage, "ca")
        XCTAssertNil(TemplateRecord.load(workDir: work, base: "old"))
        // Storing a record into it keeps the language and the owner.
        TranscriptMeta.storeTemplate(.init(requested: "auto", resolved: "interview", source: "settings"), workDir: work, base: "old")
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "old")?.ownerSpeaker, "SPEAKER_00")
        XCTAssertEqual(TemplateRecord.load(workDir: work, base: "old")?.resolved, "interview")
        // Clearing it removes a file that holds nothing else.
        TranscriptMeta.storeTemplate(nil, workDir: work, base: "only")
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "only").path))
        TranscriptMeta.storeTemplate(.init(requested: "x", resolved: nil, source: "recording"), workDir: work, base: "only")
        TranscriptMeta.storeTemplate(nil, workDir: work, base: "only")
        XCTAssertFalse(FileManager.default.fileExists(atPath: TranscriptMeta.url(workDir: work, base: "only").path))
        // An unknown version is not read.
        try Data(#"{"version":2,"template_requested":"auto"}"#.utf8).write(to: TranscriptMeta.url(workDir: work, base: "v2"))
        XCTAssertNil(TemplateRecord.load(workDir: work, base: "v2"))
    }

    func testRegenerateResolvesAutoNoteLanguageLikeProcessOne() async throws {
        let (cfg, input, work) = try processOneEnv()
        let calls = Calls()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        let first = try XCTUnwrap(calls.contexts.first)
        XCTAssertEqual(first.noteLanguage, "ca")
        let regen = Calls()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(regen))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(regen.contexts.first?.noteLanguage, "ca", "Catalan note must stay Catalan")
        // No meta (a note processed before this change): the old fallback.
        try FileManager.default.removeItem(at: TranscriptMeta.url(workDir: work, base: "demo"))
        let legacy = Calls()
        _ = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(legacy))
        XCTAssertNil(legacy.contexts.first?.noteLanguage)
    }

    func testProcessOnePromptUnchangedByRegenerateFields() async throws {
        let (cfg, input, _) = try processOneEnv(language: "en")
        let calls = Calls()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: processDeps(calls, code: "ca"),
                                      stableChecks: 1, stableDelay: 0)
        let c = try XCTUnwrap(calls.contexts.first)
        XCTAssertNil(c.noteLanguage)
        XCTAssertNil(c.customInstruction)
        XCTAssertEqual(c.prompt(transcript: "T"),
                       Prompt.build(transcript: "T", noteOwner: c.noteOwner, userSpeaker: c.userSpeaker,
                                    participants: c.participants, style: c.promptStyle, meetingDate: c.meetingDate))
    }

    func testProvenanceFooterIsCarriedOver() async throws {
        let footer = NoteProvenance.footer(engine: "Parakeet", detections: [])
        let (cfg, notes, _) = try makeEnv(note: "# Meeting notes\n\nOLD" + footer)
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(Calls()))
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), Self.newNote + footer)
    }

    func testNoPreviousNoteStillWritesOneAndMarksDone() async throws {
        let (cfg, notes, work) = try makeEnv(note: nil)
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(Calls()))
        XCTAssertEqual(result.status, .done)
        XCTAssertTrue(backups(notes).isEmpty)
        let state = try DistavoState.Store(stateDir: work.appendingPathComponent(".state"), notesDir: notes)
        XCTAssertTrue(state.isDone("demo"))
    }

    func testBackupsAreNotNotesOrVariants() throws {
        XCTAssertTrue(NoteVersions.isBackupName("demo.prev-20261005-143000.md"))
        XCTAssertTrue(NoteVersions.isBackupName("demo@x-auto.prev-20261005-143000-2.md"))
        XCTAssertFalse(NoteVersions.isBackupName("demo.md"))
        XCTAssertFalse(NoteVersions.isBackupName("prev-20261005-143000.md"))
        let (cfg, notes, work) = try makeEnv()
        try "x".write(to: notes.appendingPathComponent("demo@m-auto.md"), atomically: true, encoding: .utf8)
        try "x".write(to: notes.appendingPathComponent("demo@m-auto.prev-20261005-143000.md"),
                      atomically: true, encoding: .utf8)
        _ = cfg
        let labels = RecordingVariants.list(base: "demo", notesDir: notes, workDir: work).map(\.label)
        XCTAssertEqual(labels, ["Automatic", "m-auto"])
        // The newest-note seed must not pick a backup even when it is newest.
        let backup = notes.appendingPathComponent("zzz.prev-20261005-143000.md")
        try "x".write(to: backup, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                              ofItemAtPath: backup.path)
        XCTAssertNotEqual(DistavoState.newestNote(inNotesDir: notes)?.lastPathComponent, backup.lastPathComponent)
    }

    // MARK: Prompt

    func testCustomInstructionLeavesPromptByteIdenticalWhenAbsent() {
        for style in [Prompt.Style.classic, .factsFirst] {
            let plain = Prompt.build(transcript: "T", noteOwner: "Marc", userSpeaker: "S0", style: style)
            XCTAssertEqual(plain, Prompt.build(transcript: "T", noteOwner: "Marc", userSpeaker: "S0",
                                               style: style, customInstruction: nil))
            XCTAssertEqual(plain, Prompt.build(transcript: "T", noteOwner: "Marc", userSpeaker: "S0",
                                               style: style, customInstruction: " \n "))
            let with = Prompt.build(transcript: "T", noteOwner: "Marc", userSpeaker: "S0",
                                    style: style, customInstruction: "Be brief.")
            XCTAssertTrue(with.hasPrefix(plain))
            XCTAssertTrue(with.contains("Additional instruction from the user"))
            XCTAssertTrue(with.contains("Be brief."))
        }
    }

    func testCustomInstructionIsCappedAndCountedInTheOnDeviceBudget() {
        let long = String(repeating: "x", count: 5000)
        let block = Prompt.customInstructionBlock(long)
        XCTAssertLessThan(block.count, Prompt.maxCustomInstructionChars + 300)
        let plain = EmbeddedSummaryBudget.final(contextSize: 4096, noteOwner: "M", userSpeaker: "S")
        let with = EmbeddedSummaryBudget.final(contextSize: 4096, noteOwner: "M", userSpeaker: "S",
                                               customInstruction: "Focus on risks.")
        XCTAssertEqual(plain.instructionTokens, EmbeddedSummaryBudget
            .final(contextSize: 4096, noteOwner: "M", userSpeaker: "S", customInstruction: nil).instructionTokens)
        XCTAssertGreaterThan(with.instructionTokens, plain.instructionTokens)
        // And it reaches the driver's final prompt.
        let request = SummaryRequest(transcript: "T", noteOwner: "M", userSpeaker: "S",
                                     customInstruction: "Focus on risks.")
        XCTAssertTrue(SummaryDriver.finalPrompt(request, transcript: "T").contains("Focus on risks."))
        XCTAssertFalse(SummaryDriver.finalPrompt(
            SummaryRequest(transcript: "T", noteOwner: "M", userSpeaker: "S"), transcript: "T")
            .contains("Additional instruction"))
    }

    func testRegenerateConfigAppliesChoices() {
        var cfg = Config()
        cfg.summarise.embeddedEnabled = true
        let a = Pipeline.regenerateConfig(cfg, options: .init(promptStyle: .factsFirst, model: "m", backend: "local"))
        XCTAssertEqual(a.summarise.backend, "local")
        XCTAssertEqual(a.summarise.local.model, "m")
        XCTAssertEqual(a.summarise.promptStyle, .factsFirst)
        let b = Pipeline.regenerateConfig(cfg, options: .init(model: "gemma-x", backend: "embedded"))
        XCTAssertEqual(b.summarise.embeddedModel, "gemma-x")
        XCTAssertEqual(Pipeline.regenerateConfig(cfg, options: .init()), cfg)
    }
}
