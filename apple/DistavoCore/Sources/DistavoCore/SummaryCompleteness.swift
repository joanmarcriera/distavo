import Foundation

// SummaryCompleteness (2026-12-18): a facts-first answer that never got past its facts ledger is not a note.
//
// Seen on three real recordings of 67-143 minutes (structure only): the note held `## Speakers`, `## Facts
// ledger` (about 20 rows) and the footer, nothing else, and the footer said "237 trivial ledger rows dropped" and
// "163 ledger rows removed as unsupported": the model had written about 420 rows. The prompt asks for EVERY
// number, date, company, person and place and sets no limit, the ledger comes before the sections, and Ollama
// stops at `num_predict`: the whole output went into the ledger, the answer ended inside it (`done_reason`
// "length"), `LedgerVerifier` then shrank it to its 15 rows, and what was left passed `SummaryValidator` (not
// empty, over 40 words, has a `## ` heading). Reproduced on invented text with gemma4:12b, think off, 9 000 words,
// num_predict 6144: 6144 tokens out, `done_reason` "length", 303 rows, no section after the ledger.
//
// The rules (facts-first only, the style that has a ledger in front of the notes):
//   * incomplete = a ledger and no section of the notes after it (whatever the reason), or the answer hit the
//     output limit and at least one section the prompt asked for is missing;
//   * the answer hit the limit but every asked section is there = complete, with a footer line that the end of
//     the last section may be cut;
//   * incomplete gets ONE retry with `NoteContext.ledgerRowCap`: the prompt's "list every ..." sentence becomes
//     "at most `retryLedgerRows` rows" and says the notes are the point (`capLedgerInstructions`);
//   * still incomplete after the retry: the note is written anyway (the ledger and what exists are worth
//     keeping) with a "Check this note" block at the top whatever `notes.warnings_on_top` says, and a footer line.
// Why 20: `LedgerVerifier` keeps at most `maxRows` = 15 rows and removes the ones it cannot verify (163 of about
// 420 in the field), so 15 survive from 20 with a little to spare; 20 short rows are about 700 tokens, which
// leaves nearly the whole 6144 for the ~19 sections the template asks for.
// Pure: no I/O. Used by `Pipeline.processOne`, `Pipeline.regenerate` and `Pipeline.summariseInParts`.

/// How the summariser's last answer ended. The Ollama client fills it from `done_reason`; a summariser that does
/// not know leaves it false. Reference type so it travels in a `NoteContext` passed by value to the closure.
public final class SummaryOutputProbe: Equatable, @unchecked Sendable {
    private let lock = NSLock()
    private var _hitLimit = false
    private var _tokens: Int?
    public init() {}
    public func reset() { lock.lock(); _hitLimit = false; _tokens = nil; lock.unlock() }
    public func record(hitLimit: Bool, outputTokens: Int?) {
        lock.lock(); _hitLimit = hitLimit; _tokens = outputTokens; lock.unlock()
    }
    public var hitLimit: Bool { lock.lock(); defer { lock.unlock() }; return _hitLimit }
    public var outputTokens: Int? { lock.lock(); defer { lock.unlock() }; return _tokens }
    /// The probe is not part of what a context says about the note.
    public static func == (a: SummaryOutputProbe, b: SummaryOutputProbe) -> Bool { true }
}

public enum SummaryCompleteness {

    public struct Verdict: Equatable, Sendable {
        public var incomplete = false
        /// A ledger and no section of the notes after it.
        public var ledgerOnly = false
        /// The answer hit the output limit although every asked section is there.
        public var endMayBeCut = false
        /// Titles the prompt asked for that the answer does not have (only judged when the limit was hit).
        public var missing: [String] = []
        /// Sections of the notes (anything but the working sections) in the answer.
        public var sections = 0
        public static let complete = Verdict()
    }

    /// Rows a retry asks for; see the header for why 20.
    public static let retryLedgerRows = LedgerVerifier.maxRows + 5

    /// Headings that are the model's working, not the notes.
    private static let working: Set<String> = ["speakers", "facts ledger", "highlights"]

    private static func title(of line: String) -> String? {
        guard line.hasPrefix("## ") else { return nil }
        return line.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: " *_:\t")).lowercased()
    }

    /// The section titles the prompt asked for after the working ones (display form).
    static func askedSections(for context: NoteContext) -> [String] {
        let template = context.template ?? ActionItemsPrompt.stockTemplate(for: context.promptStyle)
        return (template?.headings ?? []).map { String($0.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
            .filter { !working.contains($0.lowercased()) }
    }

    public static func verdict(_ text: String, context: NoteContext, hitLimit: Bool) -> Verdict {
        guard context.promptStyle == .factsFirst else { return .complete }
        let titles = text.components(separatedBy: "\n").compactMap(title(of:))
        var v = Verdict()
        v.sections = titles.filter { !working.contains($0) }.count
        v.ledgerOnly = titles.contains("facts ledger") && v.sections == 0
        if hitLimit {
            let have = Set(titles)
            v.missing = askedSections(for: context).filter { !have.contains($0.lowercased()) }
        }
        // An answer asked to have no ledger must still have sections: speakers alone is not a note either.
        let noSections = context.ledgerless && v.sections == 0
        v.incomplete = v.ledgerOnly || noSections || (hitLimit && !v.missing.isEmpty)
        v.endMayBeCut = hitLimit && !v.incomplete
        return v
    }

    /// Which attempt an answer came from.
    public enum Stage: Equatable, Sendable {
        case first
        /// The retry with the ledger capped at `retryLedgerRows`.
        case capped
        /// The last attempt, asked for the notes with no facts ledger at all.
        case withoutLedger
    }

    static func stage(of context: NoteContext) -> Stage {
        context.ledgerless ? .withoutLedger : (context.ledgerRowCap != nil ? .capped : .first)
    }

    /// Footer sentences (`NoteFooterLines`) for an answer that came from `stage`.
    public static func notes(_ v: Verdict, stage: Stage) -> [String] {
        let capped = stage == .capped
        if v.incomplete {
            let why = v.ledgerOnly
                ? "the model's answer ended after the facts ledger, before any section of the notes (it ran out of output or stopped early)"
                : "the model reached its output limit before writing " + v.missing.prefix(4).joined(separator: ", ")
                    + (v.missing.count > 4 ? " and more" : "")
            return ["The summary is incomplete: \(why)"
                    + (capped ? ", also on a second attempt with a ledger of at most \(retryLedgerRows) rows" : "")
                    + (stage == .withoutLedger ? ", also on a third attempt without a facts ledger" : "")
                    + ". Regenerate the note with another model or a larger output limit"]
        }
        var out: [String] = []
        if capped {
            out.append("The facts ledger was capped at \(retryLedgerRows) rows on a second attempt, because the first answer used its whole output limit before the notes")
        }
        if stage == .withoutLedger {
            out.append("The facts ledger was left out because the model could not finish it within its output limit")
        }
        if v.endMayBeCut { out.append("The model reached its output limit, so the end of the last section may be cut") }
        return out
    }

    /// Whether the capped-ledger retry should run: the answer is incomplete, it has not been retried, and nothing
    /// structurally broken (a repetition collapse, an overlong note) was found, which has its own handling.
    static func worthALedgerRetry(_ v: Verdict, failures: [String], alreadyCapped: Bool) -> Bool {
        v.incomplete && !alreadyCapped
            && !failures.contains { $0.contains("repetition collapse") || $0.contains("unusually long") }
    }

    /// Whether the last attempt, without a ledger, should run: still incomplete after the capped retry, not yet
    /// asked without a ledger, and nothing structurally broken.
    static func worthALedgerlessRetry(_ v: Verdict, failures: [String], context: NoteContext) -> Bool {
        v.incomplete && !context.ledgerless
            && !failures.contains { $0.contains("repetition collapse") || $0.contains("unusually long") }
    }

    /// The retry replaces the first answer only when it passes the validator and is complete, or at least has
    /// more sections than the first, or the first did not pass the validator at all.
    static func retryIsBetter(failures: [String], verdict: Verdict, than firstFailures: [String], verdict first: Verdict) -> Bool {
        guard failures.isEmpty else { return false }
        return !firstFailures.isEmpty || !verdict.incomplete || verdict.sections > first.sections
    }

    /// The bullet of the "Check this note" block (`NoteWarnings`).
    public static let warning = "The summary is incomplete: the model's answer ended before the notes were written (see the last line of the note). Regenerate the note, or use a model with a larger output limit."

    // MARK: The capped prompt

    private static let listEverything = "List every number, money amount, rate, percentage, date, day, duration, deadline, company, product, technology, person and place that is spoken, one per line, as:"
    private static let workInOrder = "Work in this order and show your working in the first two sections."

    /// `base` (a facts-first template text, placeholders still in it) with the ledger limited to `rows` rows and the
    /// notes put first in priority. Anchors are sentences of `Prompt.factsFirstTemplate`; when neither is found
    /// (a custom layout) the same request is added in front of the transcript, so the cap is never silently lost.
    static func capLedgerInstructions(_ base: String, rows: Int) -> String {
        var text = base
        let list = "List at most \(rows) rows: only the numbers, money amounts, rates, dates and deadlines, commitments, and the companies and people that matter most for the notes, each row short, one per line, as:"
        let order = "\(workInOrder) The ledger is only an aid and the notes below are the point: stop the ledger after \(rows) rows, then write every section below it, starting with the Executive summary, and finish the Tasks section. An answer that ends after the ledger is wrong."
        var changed = false
        if text.contains(listEverything) { text = text.replacingOccurrences(of: listEverything, with: list); changed = true }
        if text.contains(workInOrder) { text = text.replacingOccurrences(of: workInOrder, with: order); changed = true }
        if !changed, let at = text.range(of: "Transcript:\n\n{transcript_text}") {
            text.insert(contentsOf: "Limit the facts ledger to at most \(rows) short rows and write every section of the notes after it; the notes matter more than a long ledger.\n\n", at: at.lowerBound)
        }
        return text
    }

    /// The same request again AFTER the transcript, where a long-context model weighs it most. Measured live
    /// (gemma4:12b, think off, `num_predict` 6144, 9 000 invented words): with the cap only in the instructions
    /// the model ignored it (238 rows, `done_reason` "length", no section); with this reminder as well it wrote
    /// 25 rows and every section (3455 tokens, `done_reason` "stop").
    static func capReminder(rows: Int) -> String {
        "\nFinal instruction: the facts ledger has AT MOST \(rows) rows, then you write the section \"## Executive summary\" and every section after it. Do not list every number, date or name; a ledger longer than \(rows) rows is wrong. The answer is only useful if the Executive summary and the Tasks section are written.\n"
    }

    // MARK: The prompt without a ledger

    /// `base` (a facts-first template text, placeholders still in it) asking for the notes with NO facts ledger:
    /// Step 2 and the `## Facts ledger` section are removed, the sentences that tie the notes to the ledger say
    /// what they meant without it. Everything else stays: the metadata block, the participants block (added
    /// after this, by `Prompt.build`), the speaker step, every section and the rules. Chosen over the classic
    /// prompt, which has no metadata block, no speaker step and different rules. Anchors are sentences of
    /// `Prompt.factsFirstTemplate`; one that is missing leaves its text (the closing reminder covers it).
    static func removeLedgerInstructions(_ base: String) -> String {
        var text = base
        if let s = text.range(of: "## Step 2: facts ledger"),
           let e = text.range(of: "## Step 3: the notes", range: s.upperBound..<text.endIndex) {
            text.replaceSubrange(s.lowerBound..<e.lowerBound,
                                 with: "## Step 2: no ledger\nDo not write a facts ledger in this answer. After the speakers, go straight to the notes.\n\n")
        }
        let pairs: [(String, String)] = [
            ("## Facts ledger\n\n", ""),
            ("Every section must agree with the ledger: if the ledger has a rate, the commercial section states it; if it has a start date or an availability date, the timeline states it with who said it.",
             "Every section states the numbers, dates and deadlines that belong in it, with who said them."),
            ("every ledger fact that belongs in one of the sections below is stated there, with who said it.",
             "every number, date and deadline that belongs in one of the sections below is stated there, with who said it."),
            (workInOrder, "Work in this order and show your working in the first section."),
            ("the speaker identification and the ledger go into their sections inside the notes",
             "the speaker identification goes into its section inside the notes"),
        ]
        for (old, new) in pairs { text = text.replacingOccurrences(of: old, with: new) }
        return text
    }

    static func ledgerlessReminder() -> String {
        "\nFinal instruction: do not write a facts ledger. After the speakers, write the section \"## Executive summary\" and every section after it. The answer is only useful if the Executive summary and the Tasks section are written.\n"
    }

    // MARK: Capping a finished answer

    /// `text` with at most `rows` rows kept in its facts ledger (the first ones), and how many were removed.
    /// Used on the notes of one part of a long transcript so a ledger-only part cannot fill the merged input.
    static func capLedger(_ text: String, rows: Int) -> (text: String, removed: Int) {
        let lines = text.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { LedgerVerifier.isLedgerHeading($0) }) else { return (text, 0) }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("#") } ?? lines.count
        var out = Array(lines[...start]), kept = 0, removed = 0
        for line in lines[(start + 1)..<end] {
            let t = line.trimmingCharacters(in: .whitespaces)
            let isRow = t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("|")
            if isRow {
                if kept >= rows { removed += 1; continue }
                kept += 1
            }
            out.append(line)
        }
        out.append(contentsOf: lines[end...])
        return (out.joined(separator: "\n"), removed)
    }
}
