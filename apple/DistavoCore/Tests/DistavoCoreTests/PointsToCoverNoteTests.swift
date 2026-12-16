import XCTest
@testable import DistavoCore

/// `notes.points_to_cover` and the three `live_assist` coach keys: the keys, the place of the section in the note,
/// and the whole path through `NoteAssembly`, `Pipeline.processOne` and `Pipeline.regenerate`. Off, every note and
/// every config is byte-identical to what was there before.
final class PointsToCoverNoteTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!
    private let body = "# Meeting notes\n\n## Executive summary\nWe agreed.\n\n## Key moments\n- 00:10 start\n"
    private let footer = "\n\n---\n_Transcribed on this Mac with Test engine._\n"
    private let turns = [TrackedTerms.Turn(seconds: 75, speaker: "Ana", text: "The budget is tight this quarter.")]
    private let pad = ScratchpadNotes(lines: [
        .init(typed: "[ ] pricing per seat", offsetSeconds: 5),
        .init(typed: "- [ ] contract length", offsetSeconds: 20),
        .init(typed: "![ ] notice period", offsetSeconds: 30),
        .init(typed: "decision: go with option B", offsetSeconds: 40),
    ])

    private var segments: TranscriptSegments {
        TranscriptSegments(segments: [
            ConvFixtures.seg(0, 10, "Anna", "How are you doing today my friend?"),
            ConvFixtures.seg(12, 30, "Ben", "I am doing well thanks for asking, the pricing is per seat and it has been a busy week."),
            ConvFixtures.seg(31, 41, "Anna", "Good to hear that. What did you work on this week?"),
            ConvFixtures.seg(43, 63, "Ben", "Mostly the migration of the billing service, and the notice period of the old platform."),
        ])
    }

    private func assemble(_ notes: NotesConfig, segments: TranscriptSegments? = nil, scratchpad: ScratchpadNotes? = nil,
                          useDefaults: Bool = true) -> String {
        var i = NoteAssembly.Inputs(body: body, footer: footer, turns: turns, languageCode: "en",
                                    segments: useDefaults ? (segments ?? self.segments) : segments, noteOwner: "", ownerSpeaker: nil)
        i.scratchpad = scratchpad
        i.durationSeconds = 75
        return NoteAssembly.assemble(i, notes: notes, timeZone: utc)
    }

    // MARK: The note key

    func testTheNoteKeyIsOffForOldConfigsAndFreshInstalls() throws {
        let old = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"frontmatter":true,"questions_asked":true}"#.utf8))
        XCTAssertFalse(old.pointsToCover)
        XCTAssertTrue(old.questionsAsked)
        XCTAssertFalse(Config.recommendedForThisMac().notes.pointsToCover)
        XCTAssertFalse(Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30).notes.pointsToCover)
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).notes, NotesConfig())
        let wrong = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"points_to_cover":"yes"}"#.utf8))
        XCTAssertFalse(wrong.pointsToCover)
    }

    func testTheNoteKeyRoundTripsUnderItsName() throws {
        let data = try JSONEncoder().encode(NotesConfig(pointsToCover: true))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"points_to_cover\":true"))
        XCTAssertTrue(try JSONDecoder().decode(NotesConfig.self, from: data).pointsToCover)
    }

    func testAnOldNotesSectionRoundTripsUnchanged() throws {
        let json = #"{"frontmatter":true,"tracked_terms":["x"],"conversation_stats":true}"#
        let decoded = try JSONDecoder().decode(NotesConfig.self, from: Data(json.utf8))
        let again = try JSONDecoder().decode(NotesConfig.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(decoded, again)
        XCTAssertEqual(decoded, NotesConfig(frontmatter: true, trackedTerms: ["x"], conversationStats: true))
    }

    // MARK: Assembly

    func testOffIsByteIdenticalWithPointsAndSegmentsAtHand() {
        XCTAssertEqual(assemble(NotesConfig(), scratchpad: pad), body + footer)
        XCTAssertEqual(assemble(NotesConfig(questionsAsked: true), scratchpad: pad),
                       assemble(NotesConfig(questionsAsked: true), scratchpad: nil), "the scratchpad alone changes nothing")
    }

    func testTheSectionIsWrittenAfterQuestionsAskedAndBeforeStatisticsAndTheFooter() throws {
        let out = assemble(NotesConfig(trackedTerms: ["budget"], conversationStats: true, questionsAsked: true, pointsToCover: true),
                           scratchpad: pad)
        let marks = ["## Executive summary", "## Key moments", "## Tracked terms", "## Questions asked", "## Points to cover",
                     "## Conversation statistics", "_Transcribed on this Mac"]
        var last = out.startIndex
        for m in marks {
            let r = try XCTUnwrap(out.range(of: m), m)
            XCTAssertGreaterThanOrEqual(r.lowerBound, last, "\(m) is out of order")
            last = r.lowerBound
        }
        XCTAssertTrue(out.hasSuffix(footer))
        XCTAssertEqual(out.components(separatedBy: "## Points to cover").count, 2, "once")
        XCTAssertTrue(out.contains("\n\n## Points to cover\n\n"))
        XCTAssertTrue(out.contains("- Matched: pricing per seat (00:12; pricing, seat) (Ben)"), out)
        XCTAssertTrue(out.contains("- Not matched: contract length"), out)
        XCTAssertTrue(out.contains("- Matched: notice period (00:43; notice, period) (Ben)"), out)
        XCTAssertTrue(out.contains("_Matched by keyword; check the transcript before relying on it._"))
    }

    func testItIsIndependentOfTheOtherTwoSwitches() {
        let only = assemble(NotesConfig(pointsToCover: true), scratchpad: pad)
        XCTAssertTrue(only.contains("## Points to cover"))
        XCTAssertFalse(only.contains("## Questions asked") || only.contains("## Conversation statistics"))
    }

    func testNoPointsNoTimedSegmentsNoSection() {
        XCTAssertEqual(assemble(NotesConfig(pointsToCover: true), scratchpad: nil), body + footer)
        let other = ScratchpadNotes(lines: [.init(typed: "decision: go with B", offsetSeconds: 1), .init(typed: "[x] done", offsetSeconds: 2)])
        XCTAssertEqual(assemble(NotesConfig(pointsToCover: true), scratchpad: other), body + footer)
        XCTAssertEqual(assemble(NotesConfig(pointsToCover: true), segments: nil, scratchpad: pad, useDefaults: false), body + footer)
        XCTAssertEqual(assemble(NotesConfig(pointsToCover: true), segments: TranscriptSegments(segments: []), scratchpad: pad), body + footer)
    }

    func testTheSectionAddsNoActionItemsToTheNote() throws {
        let out = assemble(NotesConfig(questionsAsked: true, pointsToCover: true), scratchpad: pad)
        for line in out.components(separatedBy: "\n") { XCTAssertNil(ActionItems.parseLine(line), line) }
        XCTAssertEqual(SummaryValidator.validate(PipelineTests.validNote + PointsToCover.section(points: PointsToCover.parse(pad), segments: segments)), [])
    }

    func testTheQuickNotesLinesStillReachThePromptAsTyped() {
        let block = pad.promptBlock()
        XCTAssertTrue(block.contains("00:05 - [ ] pricing per seat"), block)
        XCTAssertTrue(block.contains("[MUST INCLUDE] 00:30 - [ ] notice period"), block)
    }

    // MARK: processOne

    private let recordingName = "Meeting 2026-10-05 10.00.00.opus"

    private func env(_ tweak: (inout Config) -> Void) throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-points-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent(recordingName)
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        tweak(&cfg)
        return (cfg, input, rec)
    }

    private let timedResult: [String: Any] = [
        "engine": "Test engine",
        "detections": [["code": "en", "probability": 0.9]],
        "segments": [
            ["speaker": "SPEAKER_00", "text": "Could you walk me through your last project in detail?", "start": 0.0, "end": 12.0],
            ["speaker": "SPEAKER_01", "text": "Of course, the pricing was per seat and it was a data platform for a bank.", "start": 14.0, "end": 40.0],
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

    func testProcessOneWritesTheSectionFromTheScratchpadSidecar() async throws {
        let (cfg, input, rec) = try env { $0.notes = NotesConfig(pointsToCover: true) }
        let base = DistavoState.baseFor(recordingsDir: rec, path: input)
        try pad.save(workDir: URL(fileURLWithPath: cfg.workDir), base: base)
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps(timedResult), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let note = read(r.notePath)
        XCTAssertTrue(note.contains("## Points to cover"), note)
        XCTAssertTrue(note.contains("- Matched: pricing per seat (00:14; pricing, seat) (SPEAKER_01)"), note)
        XCTAssertTrue(note.contains("- Not matched: contract length"), note)
        XCTAssertTrue(note.hasSuffix(Pipeline.provenanceFooter(from: timedResult)), "the provenance footer stays last")
    }

    func testProcessOneWithTheKeyOffOrNoPointsIsTheOldNote() async throws {
        let off = try env { _ in }
        try pad.save(workDir: URL(fileURLWithPath: off.0.workDir), base: DistavoState.baseFor(recordingsDir: off.2, path: off.1))
        let r1 = await Pipeline.processOne(path: off.1, config: off.0, deps: deps(timedResult), stableChecks: 1, stableDelay: 0)
        XCTAssertFalse(read(r1.notePath).contains("## Points to cover"))
        // The note with the key off is the same as the note of a run without any scratchpad, apart from Quick Notes' own highlights.
        let on = try env { $0.notes = NotesConfig(pointsToCover: true) }
        let r2 = await Pipeline.processOne(path: on.1, config: on.0, deps: deps(timedResult), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(read(r2.notePath), PipelineTests.validNote + Pipeline.provenanceFooter(from: timedResult), "no Quick Notes, no section")
    }

    // MARK: Regenerate

    private func regenEnv(_ notesConfig: NotesConfig) throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-points-regen-\(UUID().uuidString)")
        var cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.notes = notesConfig
        let notes = URL(fileURLWithPath: cfg.notesDir), work = URL(fileURLWithPath: cfg.workDir)
        for d in [notes, work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try "[Anna]\nHello there.".write(to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), atomically: true, encoding: .utf8)
        try "# Meeting notes\nOLD\n\n---\n_Transcribed on this Mac with Test engine._\n"
            .write(to: notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        try segments.save(workDir: work, base: "demo")
        try pad.save(workDir: work, base: "demo")
        return (cfg, notes, work)
    }

    func testRegenerateWritesTheSectionAndIsIdempotent() async throws {
        let (cfg, notes, _) = try regenEnv(NotesConfig(questionsAsked: true, pointsToCover: true))
        let d = deps([:])
        let first = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: d)
        XCTAssertEqual(first.status, .done, first.message)
        let n1 = read(notes.appendingPathComponent("demo.md"))
        let second = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: d)
        XCTAssertEqual(second.status, .done, second.message)
        let n2 = read(notes.appendingPathComponent("demo.md"))
        XCTAssertEqual(n1, n2, "regenerating twice yields the same note")
        XCTAssertEqual(n2.components(separatedBy: "## Points to cover").count, 2)
        XCTAssertTrue(n2.contains("- Matched: pricing per seat (00:12; pricing, seat) (Ben)"), n2)
        XCTAssertTrue(n2.contains("- Not matched: contract length"), n2)
        let q = try XCTUnwrap(n2.range(of: "## Questions asked")), p = try XCTUnwrap(n2.range(of: "## Points to cover"))
        XCTAssertLessThan(q.lowerBound, p.lowerBound)
        XCTAssertTrue(n2.hasSuffix("_Transcribed on this Mac with Test engine._\n"), "footer carried over, still last")
    }

    func testTheKeyAddsExactlyTheSectionAndNothingElse() async throws {
        func collapsed(_ s: String) -> String {
            s.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.joined(separator: "\n")
        }
        let off = try regenEnv(NotesConfig())
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: off.0, deps: deps([:]))
        XCTAssertEqual(r.status, .done, r.message)
        let withKeyOff = read(off.1.appendingPathComponent("demo.md"))
        XCTAssertFalse(withKeyOff.contains("## Points to cover"))
        let on = try regenEnv(NotesConfig(pointsToCover: true))
        let r2 = await Pipeline.regenerate(base: "demo", options: .init(), config: on.0, deps: deps([:]))
        XCTAssertEqual(r2.status, .done, r2.message)
        let withKeyOn = read(on.1.appendingPathComponent("demo.md"))
        let section = PointsToCover.section(points: PointsToCover.parse(pad), segments: segments)
        XCTAssertFalse(section.isEmpty)
        XCTAssertTrue(withKeyOn.contains(section.trimmingCharacters(in: .whitespacesAndNewlines)), withKeyOn)
        let stripped = withKeyOn.replacingOccurrences(of: section.trimmingCharacters(in: .whitespacesAndNewlines), with: "")
        XCTAssertEqual(collapsed(stripped), collapsed(withKeyOff), "the key adds the section and changes nothing else")
    }
}
