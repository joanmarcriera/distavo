import XCTest
@testable import DistavoCore

/// Thread-safe collector for the `@Sendable` phase callback.
private final class PhaseRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var phases: [ProcessingPhase] = []
    func append(_ phase: ProcessingPhase) { lock.lock(); phases.append(phase); lock.unlock() }
    var all: [ProcessingPhase] { lock.lock(); defer { lock.unlock() }; return phases }
}

/// Thread-safe capture of the target handed to the summarise dependency.
private final class TargetRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var target: SummariseTarget?
    func set(_ t: SummariseTarget) { lock.lock(); target = t; lock.unlock() }
    var value: SummariseTarget? { lock.lock(); defer { lock.unlock() }; return target }
}

final class PipelineTests: XCTestCase {

    /// A note shape that passes `SummaryValidator` on its own (a heading
    /// beyond the title, well over the minimum word count) — for tests with
    /// a custom `summarise` stub that just need a clean, valid note
    /// (Vikunja #2203 tightened the validator against truncated responses).
    /// `static` so it can also serve as a default parameter value below.
    static let validNote =
        "# Meeting notes\n\n## Executive summary\nThe meeting covered project timelines, budget " +
        "considerations, staffing needs, and next steps for the team going forward into the coming " +
        "quarter, with clear ownership assigned to each action item and deadline, plus a short recap " +
        "of decisions made and outstanding risks that require follow-up before the next session."

    private func tempDir() -> URL {
        let url = TestTemp.root
            .appendingPathComponent("distavo-pipe-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A config rooted at absolute temp dirs (so resolvePath returns them as-is),
    /// plus a recording file on disk. Returns (config, recordingURL).
    private func makeEnv() throws -> (Config, URL) {
        let root = tempDir()
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        return (cfg, input)
    }

    private func deps(
        transcribe: @escaping (URL, TranscribeConfig) async throws -> [String: Any] = { _, _ in
            ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]]
        },
        reachable: @escaping (String) async -> Bool = { _ in true },
        summarise: @escaping (String, SummariseTarget, SummariseOptions, NoteContext) async throws -> String = { _, _, _, _ in
            PipelineTests.validNote
        },
        onPhase: (@Sendable (ProcessingPhase) -> Void)? = nil,
        duration: @escaping (URL) async -> Double? = { _ in nil }
    ) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(
                    at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: transcribe, ollamaReachable: reachable, summarise: summarise,
            onPhase: onPhase, audioDurationSeconds: duration)
    }

    // MARK: Phase timings (Vikunja #4018)

    /// A finished file reports where the time went: convert, transcribe, summarise+note, in that order, as numbers only.
    func testDoneResultCarriesPhaseTimings() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        let names = result.timings?.steps.map(\.name)
        XCTAssertEqual(names, ["convert", "transcribe", "summarise+note"])
        XCTAssertTrue(result.timings?.logLine.hasPrefix("Timing: convert ") ?? false)
    }

    // MARK: Too-short recordings (Vikunja #2185)

    /// A 4-second take is set aside — no transcription, no note, no `.failed`
    /// marker — and the reason names both numbers so the menu can show it.
    func testShortRecordingIsSetAsideNotFailed() async throws {
        let (cfg, input) = try makeEnv()
        let transcribed = PhaseRecorder()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in transcribed.append(.transcribing); return [:] },
                       duration: { _ in 4 }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .tooShort)
        XCTAssertEqual(result.message, "4 s of audio, below the 15 s minimum")
        XCTAssertNil(result.notePath)
        XCTAssertTrue(transcribed.all.isEmpty, "must not transcribe a too-short file")
        let store = try DistavoState.Store(
            stateDir: URL(fileURLWithPath: cfg.workDir).appendingPathComponent(".state"),
            notesDir: URL(fileURLWithPath: cfg.notesDir))
        XCTAssertTrue(store.isTooShort("demo"))
        XCTAssertFalse(store.isFailed("demo"))
        XCTAssertEqual(store.tooShortBases().map(\.base), ["demo"])
        // And it is no longer pending — until "Process now" clears the marker…
        XCTAssertTrue(DistavoState.iterPending(
            recordingsDir: URL(fileURLWithPath: cfg.recordingsDir), state: store).isEmpty)
        // …or a different file lands under the same name: the marker is
        // fingerprinted with the measured file's size, so the newcomer is
        // pending again and is never what a "Delete" would trash.
        XCTAssertTrue(store.isTooShort("demo", currentSize: 4))
        XCTAssertFalse(store.isTooShort("demo", currentSize: 4_000_000))
        try Data(repeating: 1, count: 64).write(to: input)
        XCTAssertEqual(DistavoState.iterPending(
            recordingsDir: URL(fileURLWithPath: cfg.recordingsDir), state: store).map(\.lastPathComponent),
            ["demo.opus"])
        store.retryFailed()
        XCTAssertFalse(store.isTooShort("demo"))
    }

    /// A short file is set aside even while Ollama is offline — it must not
    /// hide behind a deferral (found on the live app, 2026-09-16).
    func testShortRecordingIsSetAsideEvenWhenSummariserOffline() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(reachable: { _ in false }, duration: { _ in 2 }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .tooShort)
    }

    /// The length check also runs on the converted WAV, for containers the
    /// source probe cannot measure (nil for the source, a number for the WAV).
    func testShortRecordingDetectedAfterConversion() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(duration: { url in url.pathExtension == "wav" ? 3 : nil }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .tooShort)
    }

    /// An unknown duration never counts as short; a long one proceeds; a zero
    /// minimum disables the check entirely.
    func testUnknownOrLongDurationProceeds() async throws {
        let (cfg, input) = try makeEnv()
        let long = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(duration: { _ in 600 }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(long.status, .done)

        var (off, input2) = try makeEnv()
        off.minRecordingSeconds = 0
        let disabled = await Pipeline.processOne(
            path: input2, config: off, deps: deps(duration: { _ in 1 }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(disabled.status, .done)

    }

    // MARK: Speaker hints (Vikunja #2182)

    /// The owner's post-recording description reaches the summariser verbatim
    /// and its speaker count overrides the config's for that recording only.
    func testSpeakerHintsReachTranscribeAndSummarise() async throws {
        let (cfg, input) = try makeEnv()
        try SpeakerHints(count: 3, participants: "Edward (Cambridge) — interviewer; Marc (me) — interviewee")
            .save(workDir: URL(fileURLWithPath: cfg.workDir), base: "demo")
        let seen = TargetRecorder()
        let counts = PhaseRecorder()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(
                transcribe: { _, tc in
                    XCTAssertEqual(tc.numSpeakers, 3)
                    counts.append(.transcribing)
                    return ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]]
                },
                summarise: { _, target, _, context in
                    XCTAssertEqual(context.noteOwner, "Me")
                    XCTAssertEqual(context.userSpeaker, "unknown")
                    XCTAssertEqual(context.promptStyle, .classic)
                    XCTAssertEqual(context.participants, "Edward (Cambridge) — interviewer; Marc (me) — interviewee")
                    seen.set(target)
                    return PipelineTests.validNote
                }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(counts.all.count, 1)
        XCTAssertNotNil(seen.value)
        XCTAssertEqual(cfg.transcribe.numSpeakers, 0, "the config itself is untouched (still the automatic default)")
    }

    func testNoSpeakerHintsMeansNilParticipants() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, context in
                XCTAssertNil(context.participants)
                return PipelineTests.validNote
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
    }

    // MARK: Recording compaction (Vikunja #2061)

    /// A bulky WAV source is replaced by the compact work WAV once the note is
    /// written; the message says so.
    func testBulkyWavIsReplacedByCompactCopyAfterNote() async throws {
        var (cfg, _) = try makeEnv()
        cfg.compactRecordingsAfterNote = true
        let rec = URL(fileURLWithPath: cfg.recordingsDir)
        let big = rec.appendingPathComponent("Meeting 2026-09-09 10.58.19.wav")
        try Data(repeating: 7, count: 100_000).write(to: big)
        let result = await Pipeline.processOne(
            path: big, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertTrue(result.message.hasPrefix("note written; recording compacted "), result.message)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: big.path)[.size] as? Int)
        XCTAssertEqual(size, 1, "the source now holds the compact WAV the fake converter wrote")
        XCTAssertTrue(FileManager.default.fileExists(atPath: big.path))
        // No staging leftovers beside the recording.
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: rec.path)
            .filter { $0.contains(".compact-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    /// Off by config, a non-WAV source, or a copy that is not materially
    /// smaller — the recording is left exactly as it was.
    func testCompactionLeavesOtherRecordingsAlone() async throws {
        // Non-WAV source (the default demo.opus) is untouched.
        let (cfg, input) = try makeEnv()
        let before = try Data(contentsOf: input)
        let r1 = await Pipeline.processOne(path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r1.status, .done)
        XCTAssertEqual(r1.message, "note written")
        XCTAssertEqual(try Data(contentsOf: input), before)

        // A WAV source with the feature off (the default for an existing
        // config) is untouched.
        var off = cfg
        off.compactRecordingsAfterNote = false
        let wav = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("big.wav")
        try Data(repeating: 1, count: 50_000).write(to: wav)
        let r2 = await Pipeline.processOne(path: wav, config: off, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r2.status, .done)
        XCTAssertEqual(try Data(contentsOf: wav).count, 50_000)

        // A WAV source barely larger than the compact copy is untouched.
        XCTAssertNil(Pipeline.compactRecording(
            source: wav, compactWav: URL(fileURLWithPath: cfg.workDir).appendingPathComponent("missing.wav")))
        let small = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("small.wav")
        try Data([1, 2]).write(to: small)
        let compact = URL(fileURLWithPath: cfg.workDir).appendingPathComponent("small.wav")
        try Data([1]).write(to: compact)
        XCTAssertNil(Pipeline.compactRecording(source: small, compactWav: compact))
        XCTAssertEqual(try Data(contentsOf: small).count, 2)
    }

    // MARK: "Process a recording with…" variants (Vikunja #2159)

    /// A variant run uses the chosen transcribe settings, writes its note as
    /// `<base>@<suffix>.md` with its own markers, leaves the automatic run's
    /// state alone, and never compacts the source.
    func testVariantRunWritesSuffixedNoteWithOwnMarkers() async throws {
        var (cfg, _) = try makeEnv()
        cfg.compactRecordingsAfterNote = true
        let wav = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("Meeting 2026-07-23 10.00.00.wav")
        try Data(repeating: 3, count: 100_000).write(to: wav)
        var chosen = cfg.transcribe
        chosen.embeddedModel = "bsc-los"
        chosen.language = "ca"
        let variant = ProcessVariant(suffix: ProcessVariant.suffix(model: "bsc-los", language: "ca"),
                                     transcribe: chosen)
        XCTAssertEqual(variant.suffix, "bsc-los-ca")

        let result = await Pipeline.processOne(
            path: wav, config: cfg,
            deps: deps(transcribe: { _, tc in
                XCTAssertEqual(tc.embeddedModel, "bsc-los")
                XCTAssertEqual(tc.language, "ca")
                return ["segments": [["speaker": "SPEAKER_00", "text": "bon dia"]]]
            }),
            stableChecks: 1, stableDelay: 0, variant: variant)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.base, "Meeting_2026-07-23_10.00.00@bsc-los-ca")
        XCTAssertEqual(result.message, "note written", "no compaction on a variant run")
        XCTAssertEqual(result.notePath?.lastPathComponent, "Meeting_2026-07-23_10.00.00@bsc-los-ca.md")
        XCTAssertEqual(try Data(contentsOf: wav).count, 100_000)

        // The automatic run is still pending and runs independently.
        let store = try DistavoState.Store(
            stateDir: URL(fileURLWithPath: cfg.workDir).appendingPathComponent(".state"),
            notesDir: URL(fileURLWithPath: cfg.notesDir))
        XCTAssertTrue(store.isDone("Meeting_2026-07-23_10.00.00@bsc-los-ca"))
        XCTAssertFalse(store.isDone("Meeting_2026-07-23_10.00.00"))
        XCTAssertEqual(DistavoState.iterPending(
            recordingsDir: URL(fileURLWithPath: cfg.recordingsDir), state: store).map(\.lastPathComponent),
            ["Meeting 2026-07-23 10.00.00.wav", "demo.opus"])
        let auto = await Pipeline.processOne(path: wav, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(auto.status, .done)
        XCTAssertEqual(auto.notePath?.lastPathComponent, "Meeting_2026-07-23_10.00.00.md")
        // Same variant again is idempotent, like any other base.
        let again = await Pipeline.processOne(path: wav, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0, variant: variant)
        XCTAssertEqual(again.status, .skipped)
    }

    func testVariantSuffixIsFilenameSafe() {
        XCTAssertEqual(ProcessVariant.suffix(model: "large-v3-turbo", language: ""), "large-v3-turbo-auto")
        XCTAssertEqual(ProcessVariant.suffix(model: "medium", language: "en"), "medium-en")
        XCTAssertEqual(ProcessVariant(suffix: "a/b c", transcribe: .init()).suffix, "a_b_c")
    }

    // MARK: "Re-summarise with a bigger model" (Vikunja #2205)

    /// A variant's `summariseOverride` forces that Ollama target directly,
    /// bypassing `chooseSummariser`'s reachability/deferral logic entirely —
    /// a server that would otherwise defer the run is never even asked.
    func testSummariseOverrideBypassesReachabilityAndForcesTarget() async throws {
        var (cfg, _) = try makeEnv()
        cfg.summarise.allowLocalFallback = false
        let wav = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("demo.wav")
        try Data(repeating: 4, count: 10).write(to: wav)
        let recorder = TargetRecorder()
        let variant = ProcessVariant(
            suffix: ProcessVariant.suffix(model: "resummarise", language: "gemma4:70b"),
            transcribe: cfg.transcribe,
            summariseOverride: OllamaTarget(url: "http://10.0.0.9:11434", model: "gemma4:70b"))

        let result = await Pipeline.processOne(
            path: wav, config: cfg,
            // `reachable` returning false would normally defer the run —
            // the override must skip that check entirely.
            deps: deps(reachable: { _ in false }, summarise: { _, target, _, _ in
                recorder.set(target)
                return Self.validNote
            }),
            stableChecks: 1, stableDelay: 0, variant: variant)

        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(recorder.value, .ollama(url: "http://10.0.0.9:11434", model: "gemma4:70b"))
    }

    // MARK: Meeting date for the prompt metadata (Vikunja #2063)

    func testMeetingDateFromRecorderFileNameElseCreationDate() throws {
        let dir = tempDir()
        let named = dir.appendingPathComponent("Meeting 2026-09-16 16.13.08.wav")
        try Data([0]).write(to: named)
        let date = try XCTUnwrap(Pipeline.meetingDate(for: named))
        var cal = Calendar(identifier: .gregorian); cal.timeZone = .current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        XCTAssertEqual([c.year, c.month, c.day, c.hour, c.minute, c.second], [2026, 9, 16, 16, 13, 8])

        let plain = dir.appendingPathComponent("voice memo.m4a")
        try Data([0]).write(to: plain)
        let created = try XCTUnwrap(Pipeline.meetingDate(for: plain))
        XCTAssertLessThan(abs(created.timeIntervalSinceNow), 60)

        XCTAssertNil(Pipeline.meetingDate(for: dir.appendingPathComponent("missing.wav")))
    }

    /// The context handed to the summariser carries the recording's date and
    /// the configured prompt style.
    func testSummariseContextCarriesDateAndStyle() async throws {
        var (cfg, _) = try makeEnv()
        cfg.summarise.promptStyle = .classic
        let wav = URL(fileURLWithPath: cfg.recordingsDir).appendingPathComponent("Meeting 2026-07-23 10.58.50.wav")
        try Data([0, 1]).write(to: wav)
        let result = await Pipeline.processOne(
            path: wav, config: cfg,
            deps: deps(summarise: { _, _, _, context in
                XCTAssertEqual(context.promptStyle, .classic)
                XCTAssertNotNil(context.meetingDate)
                return PipelineTests.validNote
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
    }

    // MARK: Detected languages on the result (Vikunja #2161)

    func testResultCarriesDetectedLanguagesWhenPresent() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]],
                 "engine": "Whisper large-v3-turbo",
                 "detections": [["code": "ca", "probability": 0.92], ["code": "en", "probability": 0.71],
                                ["code": "ca", "probability": 0.85]]]
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.detectedLanguages, "3 samples: Catalan ×2 (85%, 92%), English 71%")
        // The single highest-probability code, for `retryTranscribeBigger` to
        // resolve `EmbeddedModelCatalog.nextBigger(for:language:)` with
        // (Vikunja #2205) — independent of `summarise.note_language`.
        XCTAssertEqual(result.dominantLanguageCode, "ca")

        let plain = await Pipeline.processOne(
            path: try makeEnv().1, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertNil(plain.detectedLanguages)
        XCTAssertNil(plain.dominantLanguageCode)
    }

    // MARK: Note language (Vikunja #2147)

    /// With `summarise.note_language == "auto"`, a detected "ca" reaches the
    /// prompt built for the summariser (via `NoteContext.noteLanguage`).
    func testDetectedCatalanReachesPromptWhenNoteLanguageIsAuto() async throws {
        var (cfg, input) = try makeEnv()
        cfg.summarise.noteLanguage = "auto"
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                ["segments": [["speaker": "SPEAKER_00", "text": "hola"]],
                 "detections": [["code": "ca", "probability": 0.92], ["code": "en", "probability": 0.2]]]
            }, summarise: { _, _, _, context in
                XCTAssertEqual(context.noteLanguage, "ca")
                XCTAssertTrue(context.prompt(transcript: "hola").contains("Escriu les notes en català"))
                return PipelineTests.validNote
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
    }

    /// With `summarise.note_language == "en"` (the default for any config
    /// predating the key), the same Catalan detection does NOT reach the
    /// prompt — notes stay English regardless of what was detected.
    func testDetectedCatalanIsIgnoredWhenNoteLanguageIsEnglish() async throws {
        var (cfg, input) = try makeEnv()
        cfg.summarise.noteLanguage = "en"
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                ["segments": [["speaker": "SPEAKER_00", "text": "hola"]],
                 "detections": [["code": "ca", "probability": 0.92]]]
            }, summarise: { _, _, _, context in
                XCTAssertNil(context.noteLanguage)
                XCTAssertFalse(context.prompt(transcript: "hola").contains("Escriu les notes en català"))
                return PipelineTests.validNote
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
    }

    // MARK: Note language beyond Catalan/Spanish (Vikunja #2956)

    /// Runs one French-detected fixture meeting through the pipeline with the
    /// given setting (and optional per-recording sidecar) and returns the
    /// `NoteContext` the summariser received.
    private func summariserContext(
        noteLanguage: String, detected: String = "fr", sidecar: LanguageOverride? = nil,
        spokenLanguage: String? = nil, detections: Bool = true
    ) async throws -> NoteContext {
        var (cfg, input) = try makeEnv()
        cfg.summarise.noteLanguage = noteLanguage
        if let spokenLanguage { cfg.transcribe.language = spokenLanguage }
        if let sidecar {
            try sidecar.save(workDir: Config.resolvePath(cfg.workDir), base: "demo")
        }
        var seen: NoteContext?
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                var r: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "text": "bonjour"]]]
                if detections { r["detections"] = [["code": detected, "probability": 0.93]] }
                return r
            }, summarise: { _, _, _, context in
                seen = context
                return PipelineTests.validNote
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        return try XCTUnwrap(seen)
    }

    /// Acceptance: a French meeting set to "original language" yields a French
    /// prompt with English headings; set to English it yields the untouched prompt.
    func testFrenchMeetingAutoWritesFrenchAndEnglishSettingStaysEnglish() async throws {
        let auto = try await summariserContext(noteLanguage: "auto")
        XCTAssertEqual(auto.noteLanguage, "fr")
        let frenchPrompt = auto.prompt(transcript: "bonjour")
        XCTAssertTrue(frenchPrompt.contains("Write the notes in French; keep the section headings in English."))

        let english = try await summariserContext(noteLanguage: "en")
        XCTAssertNil(english.noteLanguage)
        XCTAssertTrue(english.prompt(transcript: "bonjour").contains("Use British English."))
    }

    func testFixedTargetLanguageIgnoresDetection() async throws {
        let ctx = try await summariserContext(noteLanguage: "es", detected: "fr")
        XCTAssertEqual(ctx.noteLanguage, "es")
        XCTAssertTrue(ctx.prompt(transcript: "x").contains("Escribe las notas en español"))
        // ... even with no detection at all (WhisperX).
        let noDetection = try await summariserContext(noteLanguage: "de", detections: false)
        XCTAssertEqual(noDetection.noteLanguage, "de")
    }

    func testUnknownNoteLanguageValueBehavesLikeEnglish() async throws {
        let ctx = try await summariserContext(noteLanguage: "klingon")
        XCTAssertNil(ctx.noteLanguage)
    }

    func testPerRecordingNoteLanguageBeatsTheSetting() async throws {
        let forcedEnglish = try await summariserContext(
            noteLanguage: "auto", sidecar: LanguageOverride(noteLanguage: "en"))
        XCTAssertNil(forcedEnglish.noteLanguage)
        let forcedGerman = try await summariserContext(
            noteLanguage: "en", sidecar: LanguageOverride(noteLanguage: "de"))
        XCTAssertEqual(forcedGerman.noteLanguage, "de")
        // A spoken-language-only sidecar (the pre-#2956 shape) changes nothing here.
        let spokenOnly = try await summariserContext(
            noteLanguage: "en", sidecar: LanguageOverride(code: "ca"))
        XCTAssertNil(spokenOnly.noteLanguage)
    }

    /// With no detection, "auto" follows a spoken language the owner fixed.
    func testAutoFallsBackToFixedSpokenLanguageWhenNothingWasDetected() async throws {
        let ctx = try await summariserContext(
            noteLanguage: "auto", spokenLanguage: "fr", detections: false)
        XCTAssertEqual(ctx.noteLanguage, "fr")
        let stillEnglish = try await summariserContext(noteLanguage: "auto", detections: false)
        XCTAssertNil(stillEnglish.noteLanguage)   // default spoken language "en"
    }

    /// A sidecar spoken code is ignored by transcription when the configured
    /// language is fixed, so it must not drive the note language either.
    func testSidecarSpokenCodeIgnoredForNoteLanguageWhenConfigLanguageIsFixed() async throws {
        let fixed = try await summariserContext(
            noteLanguage: "auto", sidecar: LanguageOverride(code: "ca"),
            spokenLanguage: "fr", detections: false)
        XCTAssertEqual(fixed.noteLanguage, "fr")
        let automatic = try await summariserContext(
            noteLanguage: "auto", sidecar: LanguageOverride(code: "ca"),
            spokenLanguage: EmbeddedModelCatalog.automaticID, detections: false)
        XCTAssertEqual(automatic.noteLanguage, "ca")
    }

    /// The Gemma (MLX) and Foundation Models paths build their prompt through
    /// `SummaryDriver` from the same `NoteContext.noteLanguage`; prove both
    /// carry the French rule (Gemma also the end-of-turn block).
    func testFrenchReachesGemmaAndFoundationModelsPrompts() async throws {
        let ctx = try await summariserContext(noteLanguage: "auto")
        // Gemma route (GemmaSummariser): language + end-of-turn block.
        let gemma = SummaryRequest(
            transcript: "bonjour", noteOwner: ctx.noteOwner, userSpeaker: ctx.userSpeaker,
            participants: ctx.participants, style: ctx.promptStyle, meetingDate: ctx.meetingDate,
            noteLanguage: ctx.noteLanguage,
            endOfTurnBlock: EndOfTurnBlock.build(
                noteLanguage: ctx.noteLanguage, style: ctx.promptStyle,
                noteOwner: ctx.noteOwner, ownerSpeaker: ctx.userSpeaker))
        let gemmaPrompt = SummaryDriver.finalPrompt(gemma, transcript: "bonjour")
        XCTAssertTrue(gemmaPrompt.contains("Write the notes in French; keep the section headings in English."))
        XCTAssertTrue(gemmaPrompt.contains("write ALL the prose of the notes in FRENCH"))
        // Foundation Models route (when the model supports French): language rule only.
        let apple = SummaryRequest(
            transcript: "bonjour", noteOwner: ctx.noteOwner, userSpeaker: ctx.userSpeaker,
            noteLanguage: "fr")
        let applePrompt = SummaryDriver.finalPrompt(apple, transcript: "bonjour")
        XCTAssertTrue(applePrompt.contains("Write the notes in French; keep the section headings in English."))
        // ... and unsupported -> nil -> the untouched English prompt.
        let appleEnglish = SummaryRequest(
            transcript: "bonjour", noteOwner: ctx.noteOwner, userSpeaker: ctx.userSpeaker, noteLanguage: nil)
        XCTAssertTrue(SummaryDriver.finalPrompt(appleEnglish, transcript: "bonjour").contains("Use British English."))
    }

    func testSuccessWritesNoteAndMarksDone() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.base, "demo")
        let note = try XCTUnwrap(result.notePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: note.path))
        XCTAssertTrue(try String(contentsOf: note, encoding: .utf8).contains("Meeting notes"))

        // A second pass is skipped (idempotent).
        let again = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(again.status, .skipped)
    }

    // MARK: Provenance footer (Part 1)

    /// A transcribe result carrying "engine"/"detections" (as the app layer's
    /// embedded path sets them) makes the written note end with the footer.
    func testNoteEndsWithFooterWhenEngineIsPresent() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]],
                 "engine": "Languages of Spain (BSC)",
                 "detections": [["code": "ca", "probability": 0.92], ["code": "en", "probability": 0.71]]]
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        let note = try String(contentsOf: XCTUnwrap(result.notePath), encoding: .utf8)
        XCTAssertTrue(note.hasSuffix(
            "\n\n---\n_Transcribed on this Mac with Languages of Spain (BSC). Detected language: Catalan 92%, English 71%._"))
    }

    /// "language_used"/"recommendation" keys (Vikunja #2667) extend the footer.
    func testNoteFooterCarriesLanguageUsedAndRecommendation() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in
                ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]],
                 "engine": "Best (Whisper large-v3 turbo)",
                 "detections": [["code": "ca", "probability": 0.92]],
                 "language_used": "Catalan (detected, 92% confidence)",
                 "recommendation": "Catalan detected \u{2014} the BSC model is recommended."]
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        let note = try String(contentsOf: XCTUnwrap(result.notePath), encoding: .utf8)
        XCTAssertTrue(note.hasSuffix(
            "\n\n---\n_Transcribed on this Mac with Best (Whisper large-v3 turbo). Detected language: Catalan 92% (used for transcription). Catalan detected \u{2014} the BSC model is recommended._"))
    }

    /// A transcribe result without "engine" (the WhisperX server path, and
    /// every existing test's default fake) writes a note with no footer at all
    /// — the existing tests above already cover this by using the default fake.
    func testNoteHasNoFooterWhenEngineIsAbsent() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        let note = try String(contentsOf: XCTUnwrap(result.notePath), encoding: .utf8)
        XCTAssertFalse(note.contains("Transcribed on this Mac"))
        XCTAssertFalse(note.contains("---"))
    }

    func testDeferredWhenServerDownAndNoFallback() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(reachable: { _ in false }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .deferredNeedLocal)
    }

    func testFallbackUsedWhenAllowed() async throws {
        var (cfg, input) = try makeEnv()
        cfg.summarise.allowLocalFallback = true
        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(reachable: { _ in false }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
    }

    func testEmptyTranscriptFails() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in ["segments": []] }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.message, "empty transcript")
    }

    func testValidationFailureMarksFailed() async throws {
        let (cfg, input) = try makeEnv()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, _ in repeated }),
            stableChecks: 1, stableDelay: 0)
        // #4011: a collapse is retried, then falls back to a transcript-only note instead of failing.
        XCTAssertEqual(result.status, .done)
        XCTAssertTrue(result.message.contains("repetition collapse"))
    }

    // MARK: Failed-summary quarantine (Vikunja #2669)

    /// A summary that fails validation must never land in the notes folder
    /// (where "open when done" / the user could mistake it for a real note):
    /// it is quarantined in the work dir as `<base>.failed-summary.md`, and
    /// the message says WHY.
    func testFailedSummaryIsQuarantinedInWorkDir() async throws {
        let (cfg, input) = try makeEnv()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, _ in repeated }),
            stableChecks: 1, stableDelay: 0)
        // #4011: no longer a failure: a transcript-only note is written; the looping text stays quarantined.
        XCTAssertEqual(result.status, .done)
        XCTAssertTrue(result.message.contains("repetition collapse"), result.message)

        let fm = FileManager.default
        let notesDir = URL(fileURLWithPath: cfg.notesDir)
        let notes = ((try? fm.contentsOfDirectory(atPath: notesDir.path)) ?? []).filter { $0.hasSuffix(".md") }
        XCTAssertEqual(notes.count, 1)
        let noteText = try String(contentsOf: notesDir.appendingPathComponent(notes[0]), encoding: .utf8)
        XCTAssertFalse(noteText.contains("the cat sat on mat the cat sat on mat"), "the looping text must not be in the note")
        XCTAssertTrue(noteText.contains("No summary"))

        let quarantined = URL(fileURLWithPath: cfg.workDir)
            .appendingPathComponent("\(result.base).failed-summary.md")
        let saved = try String(contentsOf: quarantined, encoding: .utf8)
        XCTAssertTrue(saved.contains("the cat sat on mat"))
    }

    /// #4011: the first collapse is retried with firmer options; a good second answer becomes the note.
    func testCollapseIsRetriedOnceWithStifferOptions() async throws {
        let (cfg, input) = try makeEnv()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let seen = OptionsLog()
        let good = fullLengthGoodNote
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, o, _ in
                seen.add(o)
                return seen.all.count == 1 ? repeated : good
            }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(seen.all.count, 2)
        XCTAssertGreaterThan(seen.all[1].repeatPenalty, seen.all[0].repeatPenalty)
        XCTAssertNotEqual(seen.all[1].seed, seen.all[0].seed)
        XCTAssertFalse(result.message.contains("transcript only"))
    }

    func testEmptySummaryMessageNamesReason() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, _ in "" }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .failed)
        XCTAssertTrue(result.message.hasPrefix("summary rejected"), result.message)
    }

    func testGoodSummaryStillLandsInNotesDir() async throws {
        let (cfg, input) = try makeEnv()
        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        let np = try XCTUnwrap(result.notePath)
        XCTAssertTrue(np.path.hasPrefix(cfg.notesDir))
        XCTAssertTrue(FileManager.default.fileExists(atPath: np.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: cfg.workDir)
            .appendingPathComponent("\(result.base).failed-summary.md").path))
    }

    // MARK: Truncated-note retry (Vikunja #2203)

    private var fullLengthGoodNote: String {
        "# Meeting notes\n\n## Executive summary\n" + (1...45).map { "point\($0)" }.joined(separator: " ")
    }

    /// A first response that stops mid-way (the live bug's shape) gets one
    /// retry through the same `PipelineDeps.summarise` seam; a good second
    /// response succeeds and `summarise` is called exactly twice.
    func testTruncatedFirstResponseIsRetriedOnceAndSucceeds() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let truncated = "# Meeting notes\n\n## Speakers\n* **Marat"
        let good = fullLengthGoodNote
        let summariseStub: (String, SummariseTarget, SummariseOptions, NoteContext) async throws -> String = { _, _, _, _ in
            calls.increment()
            if calls.count == 1 { return truncated }
            return good
        }
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: summariseStub),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 2)
        let note = try String(contentsOf: XCTUnwrap(result.notePath), encoding: .utf8)
        XCTAssertTrue(note.hasPrefix(good))
    }

    /// Two bad responses in a row: still fails, with the truncated message,
    /// after exactly one retry (not an unbounded loop).
    func testTruncatedResponseTwiceStillFails() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let truncated = "# Meeting notes\n\n## Speakers\n* **Marat"
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, _ in calls.increment(); return truncated }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(result.message.contains("summary is truncated"), result.message)
    }

    /// A fully-empty response is the other retryable kind (Ollama occasionally
    /// returns an empty string with no thrown error) — also retried once.
    func testEmptyResponseIsRetriedOnceThenSucceeds() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let good = fullLengthGoodNote
        let summariseStub: (String, SummariseTarget, SummariseOptions, NoteContext) async throws -> String = { _, _, _, _ in
            calls.increment()
            if calls.count == 1 { return "" }
            return good
        }
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: summariseStub),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 2)
    }

    /// #4011: a repetition collapse is retried exactly once (stiffer options), then the note is transcript-only.
    /// (Was: not retried.) Overlong failures still fail after one call.
    func testRepetitionCollapseIsRetriedOnceThenFallsBack() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(summarise: { _, _, _, _ in calls.increment(); return repeated }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 2)
    }

    /// #4011: a long recording whose whole-transcript summary loops twice gets a third, chunked attempt
    /// (one call per ~10-minute part, then one call over the merged part notes) before the transcript-only fallback.
    func testCollapseOnLongTranscriptFallsBackToChunkedSummary() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let segments: [[String: Any]] = (0..<400).map { i in
            ["speaker": "SPEAKER_0\(i % 2)", "start": Double(i) * 5, "end": Double(i) * 5 + 4,
             "text": "Turn \(i): we talked about item number \(i) and what it means for the plan."]
        }
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(
                transcribe: { _, _ in ["segments": segments] },
                summarise: { transcript, _, _, _ in
                    calls.increment()
                    // The model only loops on the whole transcript; a part or the merged part notes is fine.
                    return transcript.count > 12_000 ? repeated : PipelineTests.validNote
                }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertFalse(result.message.contains("transcript only"), result.message)
        // 2 whole-transcript attempts + at least 2 parts + 1 merge.
        XCTAssertGreaterThanOrEqual(calls.count, 5)
        let note = try String(contentsOf: try XCTUnwrap(result.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains("Executive summary"))
        XCTAssertFalse(note.contains("No summary:"))
    }

    private func longSegments() -> [[String: Any]] {
        (0..<400).map { i in
            ["speaker": "SPEAKER_0\(i % 2)", "start": Double(i) * 5, "end": Double(i) * 5 + 4,
             "text": "Turn \(i): we talked about item number \(i) and what it means for the plan."]
        }
    }

    /// #4011 review: a part that is cancelled or hits a transient outage must not become a permanent transcript-only note.
    func testChunkedFallbackDoesNotTurnAnOutageIntoADoneNote() async throws {
        let (cfg, input) = try makeEnv()
        let segments = longSegments()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(
                transcribe: { _, _ in ["segments": segments] },
                summarise: { transcript, _, _, _ in
                    if transcript.count > 12_000 { return repeated }
                    throw RetryableDependencyError("ollama dropped")
                }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertNotEqual(result.status, .done, result.message)
        XCTAssertNotEqual(result.status, .failed, result.message)
    }

    /// #4011 review: a merge that comes back truncated falls back to the transcript-only note, not a stuck `.failed`.
    func testChunkedMergeFailureStillWritesTranscriptOnlyNote() async throws {
        let (cfg, input) = try makeEnv()
        let segments = longSegments()
        let repeated = String(repeating: "the cat sat on mat ", count: 20)
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(
                transcribe: { _, _ in ["segments": segments] },
                summarise: { transcript, _, _, _ in
                    if transcript.count > 12_000 { return repeated }
                    return transcript.contains("Notes from part") ? "# Meeting notes\n\nShort." : PipelineTests.validNote
                }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertTrue(result.message.contains("transcript only"), result.message)
    }

    // MARK: Summariser selection

    func testChooseSummariserLocalBackend() async {
        var cfg = Config()
        cfg.summarise.backend = "local"
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .use(.ollama(url: cfg.summarise.local.url,
                                            model: cfg.summarise.local.model)))
    }

    func testChooseSummariserPrefersReachableServer() async {
        let cfg = Config()
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in true })
        XCTAssertEqual(choice, .use(.ollama(url: cfg.summarise.server.url,
                                            model: cfg.summarise.server.model)))
    }

    /// The deferral behaviour the app depends on: server offline + no fallback
    /// must defer, never fail.
    func testChooseSummariserDefersWhenServerOfflineAndNoFallback() async {
        let cfg = Config()
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .deferred("Ollama cannot be reached (Settings > Summaries)"))
    }

    func testChooseSummariserFallsBackToLocalWhenAllowed() async {
        var cfg = Config()
        cfg.summarise.allowLocalFallback = true
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .use(.ollama(url: cfg.summarise.local.url,
                                            model: cfg.summarise.local.model)))
    }

    func testChooseSummariserPicksEmbeddedWhenEnabled() async {
        var cfg = Config()
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = true
        // Unreachable server must not matter — the embedded engine needs no network.
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .use(.embedded(model: "apple")))
    }

    /// The feature flag is a kill switch: with it off, a config asking for
    /// "embedded" must fall through to the normal Ollama selection, not fail.
    func testEmbeddedBackendIgnoredWhenFlagOff() async {
        var cfg = Config()
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = false
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in true })
        XCTAssertEqual(choice, .use(.ollama(url: cfg.summarise.server.url,
                                            model: cfg.summarise.server.model)))
    }

    /// ...and with the flag off and no server, it must still DEFER (the
    /// pre-existing behaviour) rather than turn into a failure.
    func testEmbeddedBackendWithFlagOffStillDefers() async {
        var cfg = Config()
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = false
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .deferred("Ollama cannot be reached (Settings > Summaries)"))
    }

    // MARK: Embedded readiness (transient vs permanent)

    private func embeddedConfig() -> Config {
        var cfg = Config()
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = true
        return cfg
    }

    /// Apple Intelligence still downloading is the on-device analogue of
    /// "server offline": it resolves itself in minutes, so the recording must
    /// be DEFERRED and retried, never marked failed (a failed marker makes
    /// iterPending skip it forever).
    func testEmbeddedModelNotReadyDefersRatherThanFails() async {
        let choice = await Pipeline.chooseSummariser(
            embeddedConfig(), reachable: { _ in false },
            embeddedReadiness: { _ in .temporarilyUnavailable("model still downloading") })
        XCTAssertEqual(choice, .deferred("model still downloading"))
    }

    /// Apple Intelligence switched off is also user-fixable, so also a deferral.
    func testEmbeddedNotEnabledDefers() async {
        let choice = await Pipeline.chooseSummariser(
            embeddedConfig(), reachable: { _ in false },
            embeddedReadiness: { _ in .temporarilyUnavailable("Apple Intelligence is turned off") })
        XCTAssertEqual(choice, .deferred("Apple Intelligence is turned off"))
    }

    /// A condition that can never resolve on this Mac must NOT defer forever —
    /// it fails once, so the user is told to switch back to Ollama.
    func testEmbeddedUnsupportedOSFailsRatherThanDefersForever() async {
        let choice = await Pipeline.chooseSummariser(
            embeddedConfig(), reachable: { _ in false },
            embeddedReadiness: { _ in .unsupported("needs macOS 26 or later") })
        XCTAssertEqual(choice, .unavailable("needs macOS 26 or later"))
    }

    /// Readiness must not be consulted at all when the embedded backend is not
    /// selected — an Ollama user should never pay for an Apple Intelligence probe.
    func testEmbeddedReadinessNotConsultedForOllamaBackend() async {
        var probed = false
        let cfg = Config()  // default: server backend
        _ = await Pipeline.chooseSummariser(
            cfg, reachable: { _ in true },
            embeddedReadiness: { _ in probed = true; return .ready })
        XCTAssertFalse(probed)
    }

    /// End-to-end: a transient embedded failure leaves NO failed marker, so the
    /// next scan picks the recording up again. This is the whole point.
    func testTransientEmbeddedUnavailabilityLeavesRecordingRetryable() async throws {
        let (cfgBase, input) = try makeEnv()
        var cfg = cfgBase
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = true

        var d = deps()
        d.embeddedReadiness = { _ in .temporarilyUnavailable("model still downloading") }

        let result = await Pipeline.processOne(path: input, config: cfg, deps: d,
                                               stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .deferredNeedLocal)

        // The recording must still be pending — not silently stuck failed.
        let recordingsDir = Config.resolvePath(cfg.recordingsDir)
        let workDir = Config.resolvePath(cfg.workDir)
        let store = try DistavoState.Store(
            stateDir: workDir.appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        XCTAssertFalse(store.isFailed("demo"), "a deferral must not write a failed marker")
        // Compare by name: the directory enumerator resolves /var -> /private/var.
        // It is asked about again a minute later, not at every scan.
        let pending = DistavoState.iterPending(recordingsDir: recordingsDir, state: store, now: { Date().addingTimeInterval(61) })
            .map(\.lastPathComponent)
        XCTAssertTrue(pending.contains("demo.opus"), "deferred recording must remain pending")
    }

    /// End-to-end through processOne: the embedded target reaches the summarise
    /// dependency, and the note is written as usual.
    func testEmbeddedTargetReachesSummariseDependency() async throws {
        let (cfgBase, input) = try makeEnv()
        var cfg = cfgBase
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = true

        let seen = TargetRecorder()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(reachable: { _ in false },
                       summarise: { _, target, _, _ in
                           seen.set(target)
                           return PipelineTests.validNote
                       }),
            stableChecks: 1, stableDelay: 0)

        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(seen.value, .embedded(model: "apple"))
    }

    // MARK: Embedded model through the seam (Vikunja #2198 S2)

    /// Thread-safe recorder for the transcribe-call count and readiness probes.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        private var ids: [String] = []
        func bump() { lock.lock(); n += 1; lock.unlock() }
        func probe(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        var probed: [String] { lock.lock(); defer { lock.unlock() }; return ids }
    }

    private func gemmaConfig() -> Config {
        var cfg = embeddedConfig()
        cfg.summarise.embeddedModel = "gemma-4-e4b"
        return cfg
    }

    func testChooseSummariserCarriesConfiguredModelAndProbesItsReadiness() async {
        let seen = Counter()
        let choice = await Pipeline.chooseSummariser(
            gemmaConfig(), reachable: { _ in false },
            embeddedReadiness: { id in seen.probe(id); return .ready })
        XCTAssertEqual(choice, .use(.embedded(model: "gemma-4-e4b")))
        XCTAssertEqual(seen.probed, ["gemma-4-e4b"])
    }

    /// An unknown id in a hand-edited config resolves to Apple's model, so
    /// readiness is asked about a model that exists.
    func testUnknownEmbeddedModelResolvesToApple() async {
        var cfg = embeddedConfig()
        cfg.summarise.embeddedModel = "no-such-model"
        let choice = await Pipeline.chooseSummariser(cfg, reachable: { _ in false })
        XCTAssertEqual(choice, .use(.embedded(model: "apple")))
    }

    /// Kill switch: `embedded_enabled = false` falls back to Ollama whichever
    /// model the config names, and readiness is never probed.
    func testKillSwitchBeatsGemmaModel() async {
        var cfg = gemmaConfig()
        cfg.summarise.embeddedEnabled = false
        let seen = Counter()
        let choice = await Pipeline.chooseSummariser(
            cfg, reachable: { _ in true }, embeddedReadiness: { id in seen.probe(id); return .ready })
        XCTAssertEqual(choice, .use(.ollama(url: cfg.summarise.server.url,
                                            model: cfg.summarise.server.model)))
        XCTAssertTrue(seen.probed.isEmpty)
    }

    /// Readiness is per model: Apple can be ready while Gemma's weights are
    /// still downloading, and the deferral names the model that is not ready.
    func testReadinessIsKeyedByModel() async {
        let readiness: (String) async -> EmbeddedReadiness = { id in
            id == "gemma-4-e4b" ? .temporarilyUnavailable("Gemma is downloading") : .ready
        }
        var cfg = embeddedConfig()
        let apple = await Pipeline.chooseSummariser(cfg, reachable: { _ in false }, embeddedReadiness: readiness)
        XCTAssertEqual(apple, .use(.embedded(model: "apple")))
        cfg.summarise.embeddedModel = "gemma-4-e4b"
        let gemma = await Pipeline.chooseSummariser(cfg, reachable: { _ in false }, embeddedReadiness: readiness)
        XCTAssertEqual(gemma, .deferred("Gemma is downloading"))
    }

    /// Defer-never-fail end to end for Gemma: not ready defers BEFORE
    /// transcription (no minutes of work wasted), leaves no failed marker, and
    /// once readiness flips the next run reaches `.done` with the model id.
    func testGemmaNotReadyDefersBeforeTranscribeThenCompletes() async throws {
        let (cfgBase, input) = try makeEnv()
        var cfg = cfgBase
        cfg.summarise.backend = "embedded"
        cfg.summarise.embeddedEnabled = true
        cfg.summarise.embeddedModel = "gemma-4-e4b"

        let transcribeCalls = Counter()
        let seen = TargetRecorder()
        let state = ReadyFlag()
        var d = deps(reachable: { _ in false },
                     summarise: { _, target, _, _ in seen.set(target); return PipelineTests.validNote })
        let innerTranscribe = d.transcribe
        d.transcribe = { url, tc in transcribeCalls.bump(); return try await innerTranscribe(url, tc) }
        d.embeddedReadiness = { _ in state.ready ? .ready : .temporarilyUnavailable("downloading Gemma") }

        let first = await Pipeline.processOne(path: input, config: cfg, deps: d,
                                              stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(first.status, .deferredNeedLocal)
        XCTAssertEqual(transcribeCalls.count, 1, "the transcript does not wait for the model")
        let store = try DistavoState.Store(
            stateDir: Config.resolvePath(cfg.workDir).appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        XCTAssertFalse(store.isFailed("demo"))

        state.ready = true
        let second = await Pipeline.processOne(path: input, config: cfg, deps: d,
                                               stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(second.status, .done)
        XCTAssertEqual(transcribeCalls.count, 1, "and is not made twice")
        XCTAssertEqual(seen.value, .embedded(model: "gemma-4-e4b"))
    }

    /// `.unsupported` (e.g. under the RAM floor) fails once with the reason.
    func testGemmaUnsupportedFailsOnce() async {
        let choice = await Pipeline.chooseSummariser(
            gemmaConfig(), reachable: { _ in false },
            embeddedReadiness: { _ in .unsupported("needs 16 GB of memory") })
        XCTAssertEqual(choice, .unavailable("needs 16 GB of memory"))
    }

    private final class ReadyFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var ready: Bool {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    func testEmitsPhasesInPipelineOrder() async throws {
        let (cfg, input) = try makeEnv()
        let phases = PhaseRecorder()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(onPhase: { phases.append($0) }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(phases.all, [.converting, .transcribing, .summarising])
    }

    func testStopsEmittingPhasesAtFailedStage() async throws {
        let (cfg, input) = try makeEnv()
        let phases = PhaseRecorder()
        // Transcription throws → we should have passed .converting and .transcribing
        // but never reached .summarising.
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps(transcribe: { _, _ in throw URLError(.timedOut) },
                       onPhase: { phases.append($0) }),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(phases.all, [.converting, .transcribing])
    }

    /// A model download that fails because the Mac is offline must leave the
    /// recording pending: no `.failed` marker, retried on the next scan.
    func testRetryableTranscribeErrorDefersAndRetriesOnNextScan() async throws {
        let (cfg, input) = try makeEnv()
        final class Counter: @unchecked Sendable {
            private let lock = NSLock(); private var n = 0
            func next() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
        }
        let calls = Counter()
        let d = deps(transcribe: { _, _ in
            if calls.next() == 1 { throw RetryableDependencyError("No internet connection") }
            return ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]]
        })
        let first = await Pipeline.processOne(
            path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(first.status, .deferred)
        XCTAssertEqual(first.message, "No internet connection")

        let recordingsDir = Config.resolvePath(cfg.recordingsDir)
        let workDir = Config.resolvePath(cfg.workDir)
        let base = DistavoState.baseFor(recordingsDir: recordingsDir, path: input)
        let store = try DistavoState.Store(
            stateDir: workDir.appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        XCTAssertFalse(store.isFailed(base), "retryable errors must not write .failed")
        XCTAssertFalse(store.isProcessing(base), ".processing must be cleared so the next scan retries")

        let second = await Pipeline.processOne(
            path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(second.status, .done)
    }

    // MARK: WAV reuse (I2)

    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var n = 0
        func increment() { lock.lock(); n += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    }

    /// A prior attempt may already have produced a good WAV for this exact
    /// source (e.g. the run that later hit a RetryableDependencyError at the
    /// transcribe stage) — re-running AVFoundation's slow conversion on every
    /// retry would be wasted work.
    func testSkipsReconversionWhenWavIsFreshFromAPriorAttempt() async throws {
        let (cfg, input) = try makeEnv()
        let workDir = Config.resolvePath(cfg.workDir)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: workDir.appendingPathComponent("demo.wav"))

        let calls = CallCounter()
        var d = deps()
        d.convertToWav = { _, _ in calls.increment() }

        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 0, "a fresh existing WAV must not be reconverted")
    }

    func testConvertsWhenNoWavExistsYet() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        var d = deps()
        let original = d.convertToWav
        d.convertToWav = { src, dest in calls.increment(); try await original(src, dest) }

        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 1)
    }

    /// A WAV that predates the source recording (a stale leftover, or a
    /// re-recorded file reusing a base name) must still be reconverted.
    func testReconvertsWhenWavIsStaleRelativeToSource() async throws {
        let (cfg, input) = try makeEnv()
        let workDir = Config.resolvePath(cfg.workDir)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let wavPath = workDir.appendingPathComponent("demo.wav")
        try Data([1, 2, 3]).write(to: wavPath)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: wavPath.path)

        let calls = CallCounter()
        var d = deps()
        let original = d.convertToWav
        d.convertToWav = { src, dest in calls.increment(); try await original(src, dest) }

        let result = await Pipeline.processOne(
            path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(calls.count, 1, "a WAV older than the source must be reconverted")
    }

    // MARK: Deferral backoff (I2)

    /// The backoff must not strand a recording forever: "Process now"
    /// (`retryFailed`) clears the `.deferred` marker so the very next scan
    /// picks it up regardless of how far into the window it is.
    func testProcessNowClearsBackoffSoNextScanRetriesImmediately() async throws {
        let (cfg, input) = try makeEnv()
        let calls = CallCounter()
        let d = deps(transcribe: { _, _ in
            calls.increment()
            if calls.count == 1 { throw RetryableDependencyError("offline") }
            return ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]]
        })

        let first = await Pipeline.processOne(path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(first.status, .deferred)

        let recordingsDir = Config.resolvePath(cfg.recordingsDir)
        let workDir = Config.resolvePath(cfg.workDir)
        let base = DistavoState.baseFor(recordingsDir: recordingsDir, path: input)
        let store = try DistavoState.Store(
            stateDir: workDir.appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        XCTAssertNotNil(store.deferredUntil(base))

        // Immediately after deferring, the base must be excluded from a scan...
        let scanWhileBackedOff = DistavoState.iterPending(recordingsDir: recordingsDir, state: store)
        XCTAssertTrue(scanWhileBackedOff.isEmpty)

        // ...but "Process now" clears the backoff, and the next scan retries.
        store.retryFailed()
        XCTAssertNil(store.deferredUntil(base))
        let scanAfterProcessNow = DistavoState.iterPending(recordingsDir: recordingsDir, state: store)
        XCTAssertEqual(scanAfterProcessNow.map(\.lastPathComponent), ["demo.opus"])
    }

    func testScanOnceProcessesPending() async throws {
        let (cfg, _) = try makeEnv()
        let results = await Scanner.scanOnce(
            config: cfg, deps: deps(), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(results.map(\.status), [.done])
    }
}

/// Thread-safe log of the options the fake summariser was called with (#4011).
final class OptionsLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SummariseOptions] = []
    func add(_ o: SummariseOptions) { lock.lock(); items.append(o); lock.unlock() }
    var all: [SummariseOptions] { lock.lock(); defer { lock.unlock() }; return items }
}
