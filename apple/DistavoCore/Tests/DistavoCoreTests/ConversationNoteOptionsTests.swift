import XCTest
@testable import DistavoCore

/// `notes.conversation_stats` and `notes.questions_asked`: the two keys, their place in the note, and the whole
/// path through `NoteAssembly`, `Pipeline.processOne` and `Pipeline.regenerate`. Off, every note is byte-identical.
final class ConversationNoteOptionsTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!
    private let body = "# Meeting notes\n\n## Executive summary\nWe agreed.\n\n## Key moments\n- 00:10 start\n"
    private let footer = "\n\n---\n_Transcribed on this Mac with Test engine._\n"
    private let turns = [TrackedTerms.Turn(seconds: 75, speaker: "Ana", text: "The budget is tight this quarter.")]

    private func assemble(_ notes: NotesConfig, segments: TranscriptSegments? = ConvFixtures.interview,
                          owner: String = "", ownerSpeaker: String? = nil, language: String? = "en") -> String {
        var i = NoteAssembly.Inputs(body: body, footer: footer, turns: turns, languageCode: language,
                                    segments: segments, noteOwner: owner, ownerSpeaker: ownerSpeaker)
        i.durationSeconds = 75
        return NoteAssembly.assemble(i, notes: notes, timeZone: utc)
    }

    // MARK: The two keys

    func testBothKeysAreOffForAnOldConfigAndForAFreshInstall() throws {
        let old = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"frontmatter":true,"tracked_terms":["x"]}"#.utf8))
        XCTAssertFalse(old.conversationStats)
        XCTAssertFalse(old.questionsAsked)
        XCTAssertFalse(Config.recommendedForThisMac().notes.conversationStats)
        XCTAssertFalse(Config.recommendedForThisMac().notes.questionsAsked)
        let whole = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertEqual(whole.notes, NotesConfig(), "a config without a notes section changes nothing")
    }

    func testWrongTypedValuesFallBackToOff() throws {
        let n = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"conversation_stats":"yes","questions_asked":1}"#.utf8))
        XCTAssertFalse(n.conversationStats)
        XCTAssertFalse(n.questionsAsked)
    }

    func testKeysRoundTripUnderTheirNames() throws {
        let data = try JSONEncoder().encode(NotesConfig(conversationStats: true, questionsAsked: true))
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"conversation_stats\":true"))
        XCTAssertTrue(json.contains("\"questions_asked\":true"))
        let back = try JSONDecoder().decode(NotesConfig.self, from: data)
        XCTAssertTrue(back.conversationStats && back.questionsAsked)
    }

    func testSettingsSearchFindsTheNotesPaneForTheTwoOptions() {
        let all = SettingsPane.visible(hasUpdates: true)
        for q in ["conversation statistics", "talk time", "fillers", "questions asked", "words per minute"] {
            XCTAssertTrue(SettingsPane.filter(all, query: q).contains(.notes), q)
        }
    }

    // MARK: Assembly

    func testOffIsByteIdenticalEvenWithSegmentsAtHand() {
        XCTAssertEqual(assemble(NotesConfig()), body + footer)
        XCTAssertEqual(assemble(NotesConfig(trackedTerms: ["nothing-matches"])), body + footer)
    }

    func testSectionOrderIsKeyMomentsTrackedTermsQuestionsStatisticsFooter() throws {
        let out = assemble(NotesConfig(trackedTerms: ["budget"], conversationStats: true, questionsAsked: true))
        let marks = ["## Executive summary", "## Key moments", "## Tracked terms", "## Questions asked",
                     "## Conversation statistics", "_Transcribed on this Mac"]
        var last = out.startIndex
        for m in marks {
            let r = try XCTUnwrap(out.range(of: m), m)
            XCTAssertGreaterThanOrEqual(r.lowerBound, last, "\(m) is out of order")
            last = r.lowerBound
        }
        XCTAssertTrue(out.hasSuffix(footer))
        XCTAssertEqual(out.components(separatedBy: "## Questions asked").count, 2, "each section appears once")
        XCTAssertTrue(out.contains("\n\n## Questions asked\n\n"), "one blank line round the heading")
        XCTAssertTrue(out.contains("\n\n## Conversation statistics\n\n"))
    }

    func testEachSwitchIsIndependent() {
        let q = assemble(NotesConfig(questionsAsked: true))
        XCTAssertTrue(q.contains("## Questions asked"))
        XCTAssertFalse(q.contains("## Conversation statistics"))
        let s = assemble(NotesConfig(conversationStats: true))
        XCTAssertTrue(s.contains("## Conversation statistics"))
        XCTAssertFalse(s.contains("## Questions asked"))
    }

    func testNoTimedSegmentsNoSections() {
        XCTAssertEqual(assemble(NotesConfig(conversationStats: true, questionsAsked: true), segments: nil), body + footer)
        let empty = TranscriptSegments(segments: [])
        XCTAssertEqual(assemble(NotesConfig(conversationStats: true, questionsAsked: true), segments: empty), body + footer)
    }

    func testFrontmatterStaysFirstAndTheSectionsKeepTheirOrder() {
        let out = assemble(NotesConfig(frontmatter: true, conversationStats: true, questionsAsked: true))
        XCTAssertTrue(out.hasPrefix("---\n"))
        let rest = NoteFrontmatter.strip(out)
        let k = rest.range(of: "## Key moments"), q = rest.range(of: "## Questions asked"), st = rest.range(of: "## Conversation statistics")
        XCTAssertNotNil(q); XCTAssertNotNil(st)
        XCTAssertLessThan(k?.lowerBound ?? rest.endIndex, q?.lowerBound ?? rest.startIndex)
        XCTAssertLessThan(q?.lowerBound ?? rest.endIndex, st?.lowerBound ?? rest.startIndex)
    }

    func testOwnerMarkAndLanguageReachTheSections() {
        let out = assemble(NotesConfig(conversationStats: true, questionsAsked: true), owner: "Anna", language: "fr")
        XCTAssertTrue(out.contains("Anna (you): \"How are you doing today my friend?\""))
        XCTAssertTrue(out.contains("| – |\n"), "no filler list for French")
    }

    func testSectionsDoNotTripTheValidatorOrTheTaskScanner() throws {
        let out = assemble(NotesConfig(conversationStats: true, questionsAsked: true))
        XCTAssertEqual(SummaryValidator.validate(out), [])
        for line in out.components(separatedBy: "\n") where line.hasPrefix("- [") {
            XCTAssertNil(ActionItems.parseLine(line), "a question line is not a task: \(line)")
        }
    }

    // MARK: processOne

    private let recordingName = "Meeting 2026-10-05 10.00.00.opus"

    private func env(_ tweak: (inout Config) -> Void) throws -> (Config, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-conv-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent(recordingName)
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.noteOwner = "Marc"; cfg.userSpeaker = "SPEAKER_01"
        tweak(&cfg)
        return (cfg, input)
    }

    private let timedResult: [String: Any] = [
        "engine": "Test engine",
        "detections": [["code": "en", "probability": 0.9]],
        "segments": [
            ["speaker": "SPEAKER_00", "text": "Could you walk me through your last project in detail?", "start": 0.0, "end": 12.0],
            ["speaker": "SPEAKER_01", "text": "Of course, it was a data platform for a bank that we built over two years.", "start": 14.0, "end": 40.0],
            ["speaker": "SPEAKER_00", "text": "That sounds interesting. What was the hardest part of the whole thing?", "start": 41.0, "end": 55.0],
            ["speaker": "SPEAKER_01", "text": "Honestly the migration of the old billing data was the hardest part for us.", "start": 57.0, "end": 90.0],
            ["speaker": "SPEAKER_01", "text": "Do you want me to go into the details of that migration now?", "start": 92.0, "end": 100.0],
        ],
    ]

    private func deps(_ result: [String: Any]) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in result },
            ollamaReachable: { _ in true },
            summarise: { _, _, _, _ in PipelineTests.validNote },
            audioDurationSeconds: { _ in nil })
    }

    private func read(_ url: URL?) -> String { url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "" }

    func testProcessOneWritesBothSectionsBeforeTheFooter() async throws {
        let (cfg, input) = try env { $0.notes = NotesConfig(conversationStats: true, questionsAsked: true) }
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps(timedResult), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let note = read(r.notePath)
        let footer = Pipeline.provenanceFooter(from: timedResult)
        XCTAssertTrue(note.hasPrefix(PipelineTests.validNote), "the model's note comes first, untouched")
        XCTAssertTrue(note.hasSuffix(footer), "provenance footer still last")
        let q = try XCTUnwrap(note.range(of: "## Questions asked"))
        let s = try XCTUnwrap(note.range(of: "## Conversation statistics"))
        XCTAssertLessThan(q.lowerBound, s.lowerBound)
        XCTAssertTrue(note.contains("- [00:00] SPEAKER_00: \"Could you walk me through your last project in detail?\" — answered"), note)
        XCTAssertTrue(note.contains("- [00:41] SPEAKER_00: \"What was the hardest part of the whole thing?\" — answered"), note)
        XCTAssertTrue(note.contains("- [01:32] SPEAKER_01 (you): \"Do you want me to go into the details of that migration now?\" — no answer heard"), note)
        XCTAssertTrue(note.contains("| SPEAKER_01 |"))
        XCTAssertTrue(note.contains("Whole call: 01:40 long, 3 speaker changes."), note)
    }

    func testProcessOneWithTheKeysOffIsTheOldNote() async throws {
        let (cfg, input) = try env { _ in }
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps(timedResult), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(read(r.notePath), PipelineTests.validNote + Pipeline.provenanceFooter(from: timedResult))
    }

    func testProcessOneWithoutTimingsGetsNeitherSection() async throws {
        let (cfg, input) = try env { $0.notes = NotesConfig(conversationStats: true, questionsAsked: true) }
        let untimed: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "text": "Is this really going to work for us?"]]]
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps(untimed), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let note = read(r.notePath)
        XCTAssertFalse(note.contains("## Questions asked"))
        XCTAssertFalse(note.contains("## Conversation statistics"))
    }

    // MARK: Regenerate

    private func regenEnv(_ notesConfig: NotesConfig, previous: String) throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-conv-regen-\(UUID().uuidString)")
        var cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.noteOwner = "Marc Riera"
        cfg.notes = notesConfig
        let notes = URL(fileURLWithPath: cfg.notesDir), work = URL(fileURLWithPath: cfg.workDir)
        for d in [notes, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try "[Anna]\nHello there.".write(to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), atomically: true, encoding: .utf8)
        try previous.write(to: notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        // The sidecar after "Rename Speakers": the note owner has a real name.
        try TranscriptSegments(segments: [
            ConvFixtures.seg(0, 10, "Anna", "How are you doing today my friend?"),
            ConvFixtures.seg(12, 30, "Marc Riera", "I am doing well thanks for asking, it has been a busy week."),
            ConvFixtures.seg(31, 41, "Anna", "Good to hear that. What did you work on this week?"),
            ConvFixtures.seg(43, 63, "Marc Riera", "Mostly the migration of the billing service to the new platform."),
            ConvFixtures.seg(64, 70, "Marc Riera", "Is there anything else you would like to know from me?"),
        ]).save(workDir: work, base: "demo")
        return (cfg, notes, work)
    }

    func testRegenerateComputesTheSectionsFromTheSidecarAndIsIdempotent() async throws {
        let oldFooter = "\n\n---\n_Transcribed on this Mac with Test engine._\n"
        let (cfg, notes, _) = try regenEnv(NotesConfig(conversationStats: true, questionsAsked: true),
                                           previous: "# Meeting notes\nOLD" + oldFooter)
        let d = deps([:])
        let first = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: d)
        XCTAssertEqual(first.status, .done, first.message)
        let n1 = read(notes.appendingPathComponent("demo.md"))
        let second = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: d)
        XCTAssertEqual(second.status, .done, second.message)
        let n2 = read(notes.appendingPathComponent("demo.md"))
        XCTAssertEqual(n1, n2, "regenerating twice yields the same note: no section is doubled")
        XCTAssertEqual(n2.components(separatedBy: "## Questions asked").count, 2)
        XCTAssertEqual(n2.components(separatedBy: "## Conversation statistics").count, 2)
        XCTAssertTrue(n2.hasPrefix(PipelineTests.validNote))
        XCTAssertTrue(n2.hasSuffix(oldFooter), "provenance footer carried over, still last")
        XCTAssertTrue(n2.contains("- [00:00] Anna: \"How are you doing today my friend?\" — answered"), n2)
        XCTAssertTrue(n2.contains("- [01:04] Marc Riera (you): \"Is there anything else you would like to know from me?\" — no answer heard"), n2)
        let q = try XCTUnwrap(n2.range(of: "## Questions asked"))
        let st = try XCTUnwrap(n2.range(of: "## Conversation statistics"))
        XCTAssertLessThan(q.lowerBound, st.lowerBound)
    }

    func testRegenerateWithTheKeysOffStaysByteIdentical() async throws {
        let oldFooter = "\n\n---\n_Transcribed on this Mac with Test engine._\n"
        let (cfg, notes, _) = try regenEnv(NotesConfig(), previous: "# Meeting notes\nOLD" + oldFooter)
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps([:]))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), PipelineTests.validNote + oldFooter)
    }

    func testRegenerateWithoutASidecarGetsNeitherSection() async throws {
        let (cfg, notes, work) = try regenEnv(NotesConfig(conversationStats: true, questionsAsked: true), previous: "# Meeting notes\nOLD")
        try FileManager.default.removeItem(at: TranscriptSegments.url(workDir: work, base: "demo"))
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: deps([:]))
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertEqual(read(notes.appendingPathComponent("demo.md")), PipelineTests.validNote)
    }
}
