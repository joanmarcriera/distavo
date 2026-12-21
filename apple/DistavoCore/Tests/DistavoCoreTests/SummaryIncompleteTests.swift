import XCTest
@testable import DistavoCore

/// 2026-12-18: a facts-first answer that spends its whole output budget on the facts ledger is not a note.
/// Reproduced on invented text with gemma4:12b (9 000 words, num_predict 6144): 303 ledger rows, `done_reason`
/// "length", no section after the ledger. Synthetic text only.
final class SummaryIncompleteTests: XCTestCase {

    // MARK: Fixtures

    private static func ledgerOnly(rows: Int, cutMidRow: Bool = false) -> String {
        var out = "# Meeting notes\n\n## Speakers\n- SPEAKER_00 | Anneke | \"I am Anneke from the depot\" | owner\n\n## Facts ledger\n"
        for i in 0..<rows { out += "- fact \(i) | SPEAKER_01 | \"the invented crate number is \(i + 100)\" | crate\n" }
        if cutMidRow { out += "- review with" }
        return out
    }

    /// A valid facts-first note (all stock sections after the ledger, with Tasks).
    private static func fullNote(ledgerRows: Int = 3) -> String {
        var out = ledgerOnly(rows: ledgerRows)
        for h in ["Executive summary", "Context", "Tasks", "Open questions for next call"] {
            out += "\n## \(h)\n\nThe depot meeting covered crate numbers, the pallet count and who writes to the carrier before the end of the week, with the owner chasing the invoice.\n"
        }
        return out
    }

    private func factsFirstContext(actionItems: Bool = true) -> NoteContext {
        var c = NoteContext(noteOwner: "Anneke", userSpeaker: "SPEAKER_00", promptStyle: .factsFirst)
        if actionItems { c.template = ActionItemsPrompt.effectiveTemplate(nil, style: .factsFirst, enabled: true) }
        return c
    }

    // MARK: The verdict

    func testLedgerWithNoSectionAfterItIsIncomplete() {
        let v = SummaryCompleteness.verdict(Self.ledgerOnly(rows: 20), context: factsFirstContext(), hitLimit: false)
        XCTAssertTrue(v.incomplete)
        XCTAssertTrue(v.ledgerOnly)
        XCTAssertEqual(v.sections, 0)
    }

    func testTheSameCutOffByTheLimitIsIncomplete() {
        let v = SummaryCompleteness.verdict(Self.ledgerOnly(rows: 20, cutMidRow: true), context: factsFirstContext(), hitLimit: true)
        XCTAssertTrue(v.incomplete)
    }

    func testAFullNoteIsComplete() {
        let v = SummaryCompleteness.verdict(Self.fullNote(), context: factsFirstContext(), hitLimit: false)
        XCTAssertFalse(v.incomplete)
        XCTAssertFalse(v.endMayBeCut)
    }

    func testHittingTheLimitBeforeTheTasksSectionIsIncomplete() {
        // The ledger and the first sections exist, the answer ends before `## Tasks`.
        let cut = Self.fullNote().components(separatedBy: "## Tasks")[0] + "## Tas"
        let v = SummaryCompleteness.verdict(cut, context: factsFirstContext(), hitLimit: true)
        XCTAssertTrue(v.incomplete)
        XCTAssertFalse(v.ledgerOnly)
        XCTAssertTrue(v.missing.contains("Tasks"), "\(v.missing)")
        XCTAssertGreaterThan(v.sections, 0)
    }

    func testHittingTheLimitInTheLastSectionKeepsTheNoteAndSaysTheEndMayBeCut() {
        let v = SummaryCompleteness.verdict(Self.fullNote() + "\n## Highest-ROI follow-up\n\nCall the", context: factsFirstContext(actionItems: false), hitLimit: true)
        // Every stock heading the prompt asked for is NOT there (follow-up email etc.), so this one is incomplete;
        // the all-headings case is covered below with a template that lists only what the answer has.
        XCTAssertTrue(v.incomplete)
    }

    func testAllAskedSectionsPresentAndLimitHitIsOnlyAWarningInTheFooter() {
        var c = factsFirstContext(actionItems: false)
        c.template = SummaryTemplate(id: "t", name: "t", sections: [
            .init(heading: "## Executive summary", instruction: ""), .init(heading: "## Tasks", instruction: "")])
        let note = Self.ledgerOnly(rows: 3) + "\n## Executive summary\n\nShort.\n\n## Tasks\n\n- Anneke: send the invoi"
        let v = SummaryCompleteness.verdict(note, context: c, hitLimit: true)
        XCTAssertFalse(v.incomplete)
        XCTAssertTrue(v.endMayBeCut)
        XCTAssertTrue(SummaryCompleteness.notes(v, stage: .first).contains { $0.contains("output limit") })
    }

    func testClassicStyleAndNoLedgerAreNeverJudged() {
        var classic = factsFirstContext()
        classic.promptStyle = .classic
        XCTAssertFalse(SummaryCompleteness.verdict(Self.ledgerOnly(rows: 20), context: classic, hitLimit: true).incomplete)
        // facts-first with no ledger and no limit hit: the validator's business, not ours.
        XCTAssertFalse(SummaryCompleteness.verdict("# Meeting notes\n\n## Executive summary\n\nText.", context: factsFirstContext(), hitLimit: false).incomplete)
    }

    func testTypedHighlightsAreNotASummarySection() {
        let note = "# Meeting notes\n\n## Highlights\n- x\n\n## Speakers\n- a | b | c\n\n## Facts ledger\n- a | b | \"c\" | d\n"
        XCTAssertTrue(SummaryCompleteness.verdict(note, context: factsFirstContext(), hitLimit: false).incomplete)
    }

    // MARK: Capping a ledger

    func testCapLedgerKeepsTheFirstRowsAndEverythingElse() {
        let capped = SummaryCompleteness.capLedger(Self.fullNote(ledgerRows: 50), rows: 20)
        XCTAssertEqual(capped.removed, 30)
        let lines = capped.text.components(separatedBy: "\n")
        XCTAssertEqual(lines.filter { $0.hasPrefix("- fact ") }.count, 20)
        XCTAssertTrue(lines.contains("- fact 19 | SPEAKER_01 | \"the invented crate number is 119\" | crate"))
        XCTAssertFalse(lines.contains { $0.hasPrefix("- fact 20 ") })
        XCTAssertTrue(capped.text.contains("## Tasks"), "sections after the ledger stay")
        XCTAssertTrue(capped.text.contains("## Speakers"), "other bullets before the ledger stay")
        XCTAssertEqual(SummaryCompleteness.capLedger(Self.fullNote(ledgerRows: 5), rows: 20).removed, 0)
    }

    // MARK: The prompt

    func testLedgerCapChangesOnlyTheRetryPrompt() {
        var c = factsFirstContext()
        let normal = c.prompt(transcript: "TRANSCRIPT BODY")
        XCTAssertTrue(normal.contains("List every number, money amount"))
        XCTAssertFalse(normal.contains("at most 20"))
        c.ledgerRowCap = 20
        let capped = c.prompt(transcript: "TRANSCRIPT BODY")
        XCTAssertFalse(capped.contains("List every number, money amount"))
        XCTAssertTrue(capped.contains("at most 20 rows"), capped)
        XCTAssertTrue(capped.contains("Executive summary"))
        // Live finding (gemma4:12b, 9 000 invented words): the sentence at the START alone was ignored (238 rows, cut at
        // the output limit again); the same request AFTER the transcript produced 25 rows and every section.
        let tail = String(capped[capped.range(of: "TRANSCRIPT BODY")!.upperBound...])
        XCTAssertTrue(tail.contains("AT MOST 20 rows"), tail)
        XCTAssertTrue(tail.contains("Executive summary") && tail.contains("Tasks"), tail)
        XCTAssertFalse(normal.contains("AT MOST"))
        // Same sections, same rules: the cap sentence replaces one sentence, nothing else is lost.
        XCTAssertEqual(capped.components(separatedBy: "\n## ").count, normal.components(separatedBy: "\n## ").count)
    }

    func testLedgerCapAlsoReachesATemplateAndNeverTheClassicPrompt() {
        var c = factsFirstContext(actionItems: false)
        c.template = SummaryTemplateCatalog.template(id: SummaryTemplateCatalog.projectMeetingID, config: Config())
        c.ledgerRowCap = 20
        XCTAssertTrue(c.prompt(transcript: "T").contains("at most 20 rows"))
        c.promptStyle = .classic
        let classic = c.prompt(transcript: "T")
        c.ledgerRowCap = nil
        XCTAssertEqual(classic, c.prompt(transcript: "T"))
    }

    // MARK: Pipeline

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var _caps: [Int?] = [], _prompts: [String] = [], _ledgerless: [Bool] = []
        func record(_ ctx: NoteContext) {
            lock.lock(); _caps.append(ctx.ledgerRowCap); _ledgerless.append(ctx.ledgerless)
            _prompts.append(ctx.prompt(transcript: "X")); lock.unlock()
        }
        var caps: [Int?] { lock.lock(); defer { lock.unlock() }; return _caps }
        var ledgerless: [Bool] { lock.lock(); defer { lock.unlock() }; return _ledgerless }
        var prompts: [String] { lock.lock(); defer { lock.unlock() }; return _prompts }
    }

    private func makeEnv(notes: NotesConfig = NotesConfig()) throws -> (Config, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-incomplete-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.summarise.promptStyle = .factsFirst
        cfg.notes = notes
        return (cfg, input)
    }

    private func deps(_ answers: [String], limit: [Bool] = [], seen: Seen) -> PipelineDeps {
        let n = Counter()
        return PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in ["segments": (0..<400).map { ["speaker": "SPEAKER_01", "text": "the invented crate number is \($0 + 100) and the depot closes on Friday"] }] },
            ollamaReachable: { _ in true },
            summarise: { _, _, _, context in
                let i = n.next()
                seen.record(context)
                context.outputProbe.record(hitLimit: i < limit.count ? limit[i] : false, outputTokens: nil)
                return answers[min(i, answers.count - 1)]
            },
            audioDurationSeconds: { _ in nil })
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var v = 0
        func next() -> Int { lock.lock(); defer { lock.unlock() }; v += 1; return v - 1 }
    }

    private func note(_ cfg: Config) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: cfg.notesDir).appendingPathComponent("demo.md"), encoding: .utf8)
    }

    func testLedgerOnlyAnswerIsRetriedOnceWithACappedLedgerAndTheRetryIsTheNote() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), Self.fullNote()], limit: [true, false], seen: seen),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 2, "exactly one retry")
        XCTAssertNil(seen.caps[0])
        XCTAssertEqual(seen.caps[1], SummaryCompleteness.retryLedgerRows)
        XCTAssertTrue(seen.prompts[1].contains("at most \(SummaryCompleteness.retryLedgerRows) rows"))
        let text = try note(cfg)
        XCTAssertTrue(text.contains("## Executive summary") && text.contains("## Tasks"))
        XCTAssertTrue(text.contains("capped at \(SummaryCompleteness.retryLedgerRows)"), "the footer says the ledger was capped")
        XCTAssertFalse(text.contains("is incomplete"))
        XCTAssertFalse(text.contains(NoteWarnings.header))
    }

    func testStillLedgerOnlyIsWrittenWithAWarningAndAFooterLineNeverSilently() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), Self.ledgerOnly(rows: 20, cutMidRow: true)], limit: [true, true, true], seen: seen),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 3, "a capped retry, one attempt without a ledger, never a fourth")
        XCTAssertEqual(seen.ledgerless, [false, false, true])
        let text = try note(cfg)
        // Visible at the top, with the default notes settings (the warnings-on-top option is off).
        XCTAssertTrue(text.contains(NoteWarnings.header), text)
        XCTAssertTrue(text.contains("The summary is incomplete"), text)
        XCTAssertTrue(text.contains("_Summary: "), "footer line")
        XCTAssertTrue(text.range(of: "is incomplete", options: .backwards)!.lowerBound > text.range(of: "## Facts ledger")!.lowerBound, "footer line sits after the note")
    }

    func testACompleteAnswerIsNotRetriedAndCarriesNothingNew() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps([Self.fullNote()], seen: seen), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 1)
        let text = try note(cfg)
        XCTAssertFalse(text.contains("capped at"))
        XCTAssertFalse(text.contains("incomplete"))
        XCTAssertFalse(text.contains(NoteWarnings.header))
    }

    func testAFailedRetryKeepsTheFirstNote() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        // The retry comes back as one line: the validator rejects it, the first (incomplete) note is kept and flagged.
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps([Self.ledgerOnly(rows: 40), "too short"], limit: [true, false], seen: seen), stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        let text = try note(cfg)
        XCTAssertTrue(text.contains("## Facts ledger") && text.contains("The summary is incomplete"))
    }

    // MARK: Regenerate

    private func regenEnv() throws -> (Config, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-incomplete-regen-\(UUID().uuidString)")
        var cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        cfg.summarise.promptStyle = .factsFirst
        let notes = URL(fileURLWithPath: cfg.notesDir), work = URL(fileURLWithPath: cfg.workDir)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try ("[SPEAKER_01]\n" + (0..<400).map { "the invented crate number is \($0 + 100) and the depot closes on Friday." }.joined(separator: " ")).write(
            to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), atomically: true, encoding: .utf8)
        try "# Meeting notes\n\nOLD NOTE BODY".write(to: notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        return (cfg, notes)
    }

    func testRegenerateRetriesALedgerOnlyAnswerAndWritesTheCompleteOne() async throws {
        let (cfg, notes) = try regenEnv()
        let seen = Seen()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
                                               deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), Self.fullNote()], limit: [true, false], seen: seen))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 2)
        XCTAssertEqual(seen.caps[1], SummaryCompleteness.retryLedgerRows)
        let text = try String(contentsOf: notes.appendingPathComponent("demo.md"), encoding: .utf8)
        XCTAssertTrue(text.contains("## Tasks"))
        XCTAssertTrue(text.contains("capped at"))
    }

    func testRegenerateStillIncompleteIsWrittenWithTheWarning() async throws {
        let (cfg, notes) = try regenEnv()
        let seen = Seen()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
                                               deps: deps([Self.ledgerOnly(rows: 60)], limit: [true, true, true], seen: seen))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 3)
        let text = try String(contentsOf: notes.appendingPathComponent("demo.md"), encoding: .utf8)
        XCTAssertTrue(text.contains(NoteWarnings.header))
        XCTAssertTrue(text.contains("The summary is incomplete"))
    }

    // MARK: Long transcripts summarised in parts

    func testAPartThatIsOnlyALedgerIsRetriedAndCannotCrowdOutTheMerge() async throws {
        let seen = Seen()
        let context = factsFirstContext()
        let target = SummariseTarget.ollama(url: "http://x", model: "m")
        let call = Counter()
        let merged = try await Pipeline.summariseInParts(
            ["part one text", "part two text"], target: target, options: SummariseOptions(), context: context,
            summarise: { part, _, _, ctx in
                seen.record(ctx)
                _ = call.next()
                // Part one never gets past its ledger, even capped; part two is fine.
                if part == "part one text" { return Self.ledgerOnly(rows: 300) }
                return Self.fullNote()
            })
        let text = try XCTUnwrap(merged)
        // part one: first try, one capped retry, one attempt without a ledger; part two: one call.
        XCTAssertEqual(seen.caps.count, 4)
        XCTAssertEqual(seen.ledgerless, [false, false, true, false])
        XCTAssertEqual(seen.caps[1], SummaryCompleteness.retryLedgerRows)
        let rows = text.components(separatedBy: "\n").filter { $0.hasPrefix("- fact ") }
        XCTAssertLessThanOrEqual(rows.count, SummaryCompleteness.retryLedgerRows + 3, "300 rows of part one are capped; part two keeps its 3")
        XCTAssertTrue(text.contains("## Tasks"), "the second part's sections are still in the merge")
    }

    // MARK: One last attempt without a ledger (2026-12-18, second round)

    private func participantsContext() -> NoteContext {
        var c = factsFirstContext()
        c.participants = "Anneke (owner), Bruno from the depot"
        c.meetingDate = Date(timeIntervalSince1970: 1_800_000_000)
        return c
    }

    func testLedgerlessPromptKeepsSectionsAndBlocksButAsksForNoLedger() {
        var c = participantsContext()
        let normal = c.prompt(transcript: "TRANSCRIPT BODY")
        c.ledgerless = true
        let p = c.prompt(transcript: "TRANSCRIPT BODY")
        XCTAssertFalse(p.contains("## Facts ledger"), p)
        XCTAssertFalse(p.contains("List every number"))
        XCTAssertFalse(p.contains("Rules for the ledger"))
        XCTAssertFalse(p.contains("Every section must agree with the ledger"))
        XCTAssertFalse(p.contains("the ledger go into"))
        for keep in ["Meeting metadata (from the recording, authoritative):", "Bruno from the depot", "## Speakers",
                     "## Executive summary", "## Tasks", "## Highest-ROI follow-up", "Do not invent facts."] {
            XCTAssertTrue(p.contains(keep), keep)
        }
        // The same sections in the same order as the normal prompt, minus the ledger.
        let heads: (String) -> [String] = { $0.components(separatedBy: "\n").filter { $0.hasPrefix("## ") && !$0.hasPrefix("## Step") } }
        XCTAssertEqual(heads(p), heads(normal).filter { $0 != "## Facts ledger" })
        let tail = String(p[p.range(of: "TRANSCRIPT BODY")!.upperBound...])
        XCTAssertTrue(tail.contains("do not write a facts ledger"), tail)
        // Never for the classic style, and off means byte-identical.
        c.promptStyle = .classic
        let classic = c.prompt(transcript: "T")
        c.ledgerless = false
        XCTAssertEqual(classic, c.prompt(transcript: "T"))
    }

    func testLedgerlessPromptFromACustomLayoutStillAsksForNoLedgerAtTheEnd() {
        var c = factsFirstContext(actionItems: false)
        c.template = SummaryTemplate(id: "t", name: "t", sections: [.init(heading: "## Executive summary", instruction: "")])
        c.ledgerless = true
        let p = c.prompt(transcript: "TRANSCRIPT BODY")
        XCTAssertFalse(p.contains("## Facts ledger"))
        XCTAssertTrue(p.contains("do not write a facts ledger"))
    }

    func testAnAnswerWithoutALedgerIsJudgedOnItsSectionsAlone() {
        var c = factsFirstContext()
        c.ledgerless = true
        let speakersOnly = "# Meeting notes\n\n## Speakers\n- SPEAKER_00 | Anneke | \"x\" | owner\n"
        XCTAssertTrue(SummaryCompleteness.verdict(speakersOnly, context: c, hitLimit: false).incomplete)
        let full = Self.fullNote().replacingOccurrences(of: "## Facts ledger", with: "## Context notes")
        XCTAssertFalse(SummaryCompleteness.verdict(full, context: c, hitLimit: false).incomplete)
        // Not ledgerless: no ledger and no limit hit stays the validator's business.
        XCTAssertFalse(SummaryCompleteness.verdict(speakersOnly, context: factsFirstContext(), hitLimit: false).incomplete)
    }

    func testLedgerVerifierAddsNothingToANoteWithoutALedger() {
        let note = "# Meeting notes\n\n## Speakers\n- SPEAKER_00 | Anneke | \"x\" | owner\n\n## Executive summary\n\nText.\n"
        let transcript = (0..<40).map { "[SPEAKER_00]\nword\($0) of the invented depot talk" }.joined(separator: "\n\n")
        let r = LedgerVerifier.verify(note, transcript: transcript)
        XCTAssertEqual(r.text, note)
        XCTAssertTrue(LedgerVerifier.notes(for: r).isEmpty)
        let checked = SummaryChecks.apply(summary: note, transcript: transcript, context: factsFirstContext())
        XCTAssertEqual(checked.text, note)
        XCTAssertFalse(checked.notes.contains { $0.contains("ledger") }, "\(checked.notes)")
    }

    func testThirdAttemptWithoutALedgerIsTheNoteWhenTheCappedRetryStillFails() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), Self.ledgerOnly(rows: 20, cutMidRow: true), Self.noLedgerNote()],
                       limit: [true, true, false], seen: seen),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.caps.count, 3)
        XCTAssertEqual(seen.ledgerless, [false, false, true])
        XCTAssertFalse(seen.prompts[2].contains("## Facts ledger"))
        let text = try note(cfg)
        XCTAssertTrue(text.contains("## Executive summary") && text.contains("## Tasks"))
        XCTAssertFalse(text.contains("## Facts ledger"))
        XCTAssertTrue(text.contains("The facts ledger was left out because the model could not finish it"), text)
        XCTAssertFalse(text.contains(NoteWarnings.header), "complete without a ledger: no warning block")
        XCTAssertFalse(text.contains("is incomplete"))
    }

    func testTheAttemptWithoutALedgerAlsoRunsWhenTheCappedRetryWasRefused() async throws {
        let (cfg, input) = try makeEnv()
        let seen = Seen()
        // Second answer is one line (rejected by the validator): the ledgerless attempt still follows.
        let result = await Pipeline.processOne(
            path: input, config: cfg,
            deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), "too short", Self.noLedgerNote()], limit: [true, false, false], seen: seen),
            stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.ledgerless, [false, false, true])
        XCTAssertTrue(try note(cfg).contains("## Tasks"))
    }

    func testRegenerateFallsBackToAnAnswerWithoutALedger() async throws {
        let (cfg, notes) = try regenEnv()
        let seen = Seen()
        let result = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg,
            deps: deps([Self.ledgerOnly(rows: 300, cutMidRow: true), Self.ledgerOnly(rows: 20, cutMidRow: true), Self.noLedgerNote()],
                       limit: [true, true, false], seen: seen))
        XCTAssertEqual(result.status, .done, result.message)
        XCTAssertEqual(seen.ledgerless, [false, false, true])
        let text = try String(contentsOf: notes.appendingPathComponent("demo.md"), encoding: .utf8)
        XCTAssertTrue(text.contains("## Tasks") && !text.contains("## Facts ledger"))
        XCTAssertTrue(text.contains("The facts ledger was left out"))
        XCTAssertFalse(text.contains(NoteWarnings.header))
    }

    func testAPartThatNeedsNoLedgerStopsAfterThreeAttemptsAndKeepsItsSections() async throws {
        let seen = Seen()
        let call = Counter()
        let merged = try await Pipeline.summariseInParts(
            ["only part", "second part"], target: .ollama(url: "http://x", model: "m"), options: SummariseOptions(), context: factsFirstContext(),
            summarise: { part, _, _, ctx in
                seen.record(ctx); _ = call.next()
                if part == "second part" { return Self.fullNote() }
                return ctx.ledgerless ? Self.noLedgerNote() : Self.ledgerOnly(rows: 300)
            })
        let text = try XCTUnwrap(merged)
        XCTAssertEqual(seen.ledgerless, [false, false, true, false])
        XCTAssertTrue(text.contains("Notes from part 1 of 2"))
        XCTAssertEqual(text.components(separatedBy: "## Tasks").count - 1, 2, "both parts keep their Tasks")
    }

    private static func noLedgerNote() -> String {
        var out = "# Meeting notes\n\n## Speakers\n- SPEAKER_00 | Anneke | \"I am Anneke from the depot\" | owner\n"
        for h in ["Executive summary", "Context", "Tasks", "Open questions for next call"] {
            out += "\n## \(h)\n\nThe depot meeting covered crate numbers, the pallet count and who writes to the carrier before the end of the week, with the owner chasing the invoice.\n"
        }
        return out
    }
}
