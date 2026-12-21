import XCTest
@testable import DistavoCore

/// 2026-12-17: with `note_language` = auto and "Languages I speak" set, a detection outside the list ("nn" for accented
/// English) made the router transcribe in English but still wrote the NOTE in Norwegian, and stored `nn` as the
/// dominant language (Regenerate repeated it). The note language follows the language the transcription used.
final class NoteLanguageSpokenListTests: XCTestCase {
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock(); private var _c: [NoteContext] = []
        func add(_ c: NoteContext) { lock.lock(); _c.append(c); lock.unlock() }
        var contexts: [NoteContext] { lock.lock(); defer { lock.unlock() }; return _c }
    }

    private func env(spoken: [String]) throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-spoken-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.summarise.noteLanguage = "auto"
        cfg.transcribe.spokenLanguages = spoken
        return (cfg, input, URL(fileURLWithPath: cfg.workDir))
    }

    private func deps(_ seen: Seen, detected: String, used: String?) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in
                var r: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "text": "hello there"]],
                                        "detections": [["code": detected, "probability": 0.8]]]
                if let used { r["language_code"] = used }
                return r
            },
            ollamaReachable: { _ in true },
            summarise: { _, _, _, context in seen.add(context); return PipelineTests.validNote },
            audioDurationSeconds: { _ in nil })
    }

    private func run(spoken: [String], detected: String, used: String?) async throws -> (NoteContext?, TranscriptMeta?, ProcessResult) {
        let (cfg, input, work) = try env(spoken: spoken)
        let seen = Seen()
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps(seen, detected: detected, used: used),
                                          stableChecks: 1, stableDelay: 0)
        return (seen.contexts.first, TranscriptMeta.load(workDir: work, base: "demo"), r)
    }

    func testDetectionOutsideTheListFollowsTheLanguageTheEngineUsed() async throws {
        let (ctx, meta, r) = try await run(spoken: ["en", "ca", "es"], detected: "nn", used: "en")
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertNil(ctx?.noteLanguage, "an English transcript gets the English note")
        XCTAssertEqual(meta?.dominantLanguage, "en")
        XCTAssertEqual(r.dominantLanguageCode, "en")
    }

    func testDetectionOutsideTheListFollowsCatalanWhenTheRouterChoseCatalan() async throws {
        let (ctx, meta, _) = try await run(spoken: ["en", "ca", "es"], detected: "nn", used: "ca")
        XCTAssertEqual(ctx?.noteLanguage, "ca")
        XCTAssertEqual(meta?.dominantLanguage, "ca")
    }

    func testDetectionOutsideTheListWithoutAnEngineCodeIsEnglish() async throws {
        let (ctx, meta, r) = try await run(spoken: ["ca", "es", "en"], detected: "nn", used: nil)
        XCTAssertNil(ctx?.noteLanguage)
        XCTAssertEqual(meta?.dominantLanguage, "en")
        XCTAssertEqual(r.dominantLanguageCode, "en")
    }

    func testDetectionInsideTheListIsUnchanged() async throws {
        let (ctx, meta, _) = try await run(spoken: ["en", "ca", "es"], detected: "ca", used: "ca")
        XCTAssertEqual(ctx?.noteLanguage, "ca")
        XCTAssertEqual(meta?.dominantLanguage, "ca")
    }

    func testEmptyListChangesNothing() async throws {
        let (ctx, meta, r) = try await run(spoken: [], detected: "nn", used: "en")
        XCTAssertEqual(ctx?.noteLanguage, "nn", "no list = the detection decides, as before")
        XCTAssertEqual(meta?.dominantLanguage, "nn")
        XCTAssertEqual(r.dominantLanguageCode, "nn")
    }

    func testListEntriesAreNormalisedLikeTheRouterDoes() {
        XCTAssertEqual(Pipeline.dominantLanguageCode(from: ["detections": [["code": "ca", "probability": 0.9]]],
                                                     spokenLanguages: [" CA ", "en"]), "ca")
    }

    func testRegenerateOfAnOldNoteWhoseStoredLanguageIsOutsideTheListGivesEnglish() async throws {
        var (cfg, input, work) = try env(spoken: [])
        // Processed before the fix / without a list: the meta says nn.
        let first = Seen()
        _ = await Pipeline.processOne(path: input, config: cfg, deps: deps(first, detected: "nn", used: "en"), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(TranscriptMeta.load(workDir: work, base: "demo")?.dominantLanguage, "nn")
        // The owner has since listed their languages: regenerate applies the rule at read time.
        cfg.transcribe.spokenLanguages = ["en", "ca", "es"]
        let regen = Seen()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(regen, detected: "nn", used: nil))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertNil(regen.contexts.first?.noteLanguage)
        // Without the list the stored value still decides, byte for byte as before.
        cfg.transcribe.spokenLanguages = []
        let again = Seen()
        _ = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps(again, detected: "nn", used: nil))
        XCTAssertEqual(again.contexts.first?.noteLanguage, "nn")
    }

    func testReadTimeRuleKeepsAStoredLanguageThatIsInTheList() {
        XCTAssertEqual(TranscriptMeta.effectiveLanguage("ca", spokenLanguages: ["en", "ca"]), "ca")
        XCTAssertEqual(TranscriptMeta.effectiveLanguage("nn", spokenLanguages: ["en", "ca"]), "en")
        XCTAssertEqual(TranscriptMeta.effectiveLanguage("nn", spokenLanguages: []), "nn")
        XCTAssertNil(TranscriptMeta.effectiveLanguage(nil, spokenLanguages: ["en"]))
    }
}
