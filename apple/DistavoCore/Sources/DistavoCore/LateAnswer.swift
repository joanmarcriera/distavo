// LateAnswer.swift — what to do with a participants answer that arrives AFTER the recording was handed to the
// pipeline: "Ask Me Later" (#4020) and the question for dropped files (#4012). Pure.
//
// The decision taken for #4020: the recording is processed at once without names (nothing is held back), and a
// late answer is applied to the note afterwards. The form has no label-to-name mapping (it asks who was there,
// not which `SPEAKER_nn` is whom), so `SpeakerRename` is not driven from it; the answer reaches the note through
// `Pipeline.regenerate`, which reads the same `<base>.speakers.json` and `.language.json` as a first run and keeps
// a `.prev-` backup. Labels are named in Rename Speakers as before.
//
// What a regenerate CAN apply: the participants line (names, the owner's role) and the meeting terms. What it
// cannot: a changed speaker COUNT or spoken language, which are inputs of the transcription; those are saved
// for a later reprocess and do not trigger a rewrite on their own.
//
// The pipeline reads the sheet once, before it transcribes. An answer saved before that is used as it stands;
// one saved while the recording is being processed can be missed, so the note is regenerated once it appears.
import Foundation

public enum LateAnswer {
    public enum Plan: Equatable, Sendable {
        /// Nothing the note could use changed: nothing to do.
        case nothing
        /// Saved; the recording has not started processing, so the pipeline will read it.
        case saveOnly
        /// The note exists: regenerate it now (under the scan lock, keeping a backup).
        case regenerate
        /// Processing has started but there is no note yet: regenerate when the note appears.
        case regenerateWhenNoteExists
    }

    /// Whether the new sheet differs from the old one in something a regenerate applies: the participants line,
    /// the meeting terms, and the note language and template of `.language.json` (the form shows both and
    /// `Pipeline.regenerate` reads them). The spoken language and the count are transcription inputs: not compared.
    public static func changed(before: SpeakerHints?, after: SpeakerHints?,
                               languageBefore: LanguageOverride? = nil, languageAfter: LanguageOverride? = nil) -> Bool {
        func key(_ h: SpeakerHints?, _ l: LanguageOverride?) -> (String, [String], String, String) {
            (h?.participants?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
             Vocabulary.normalisedTerms(h?.terms ?? []),
             l?.noteLanguage ?? "", l?.template ?? "")
        }
        return key(before, languageBefore) != key(after, languageAfter)
    }

    /// `processingStartedAt`: when THIS recording's `.processing` marker was written (nil = it has not started; a
    /// scan busy with another file does not count). `answeredAt`: when the answer was saved. The pipeline reads the
    /// sheet once, just after it starts: a recording that starts after the answer read it, so it is not regenerated.
    public static func plan(before: SpeakerHints?, after: SpeakerHints?,
                            languageBefore: LanguageOverride? = nil, languageAfter: LanguageOverride? = nil,
                            noteExists: Bool, processingStartedAt: Date?, answeredAt: Date) -> Plan {
        guard changed(before: before, after: after, languageBefore: languageBefore, languageAfter: languageAfter)
        else { return .nothing }
        if noteExists { return .regenerate }
        guard let started = processingStartedAt, started <= answeredAt else { return .saveOnly }
        return .regenerateWhenNoteExists
    }
}

/// A regenerate of the same note that is running or waiting makes `regenerateNote` return "skipped": the late
/// answer must not be dropped silently. Retry while it finishes (bounded), then tell the owner.
public enum RegenerateRetry: Equatable, Sendable {
    case done
    case retry(after: TimeInterval)
    case giveUp

    public static let maxAttempts = 8
    public static let delay: TimeInterval = 30

    /// `attempt`: how many tries have been made so far (1 after the first).
    public static func next(skipped: Bool, attempt: Int) -> RegenerateRetry {
        guard skipped else { return .done }
        return attempt < maxAttempts ? .retry(after: delay) : .giveUp
    }

    public static let giveUpNotice = (title: "Names saved", body: "Regenerate the note to apply them.")
}

extension LateAnswer {
    /// Whether the owner changed the role, the other participants or the in-person box from what the late form
    /// opened with (compared trimmed). Only then is the participants line rebuilt from the fields; otherwise the saved
    /// line is kept as it is (an edit of the terms alone must not rewrite it).
    public static func participantsEdited(openedRole: String, openedOthers: String, openedInPerson: Bool,
                                          role: String, others: String, inPerson: Bool) -> Bool {
        func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        return t(openedRole) != t(role) || t(openedOthers) != t(others) || openedInPerson != inPerson
    }

    /// A late Save MERGES into the sheet already on disk: the form shows the people, the terms, the count and the
    /// in-person box, but the sheet may also hold people typed in Quick Notes, a count and capture flag, which the
    /// form must not drop. A field the answer leaves empty keeps its saved value (a blank field means "leave it").
    public static func merged(existing: SpeakerHints?, answer: SpeakerHints) -> SpeakerHints {
        guard let e = existing else { return answer }
        func text(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : s
        }
        let terms = (answer.terms?.isEmpty ?? true) ? e.terms : answer.terms
        return SpeakerHints(count: answer.count ?? e.count, participants: text(answer.participants) ?? e.participants,
                            terms: terms, capture: answer.capture ?? e.capture)
    }

    /// Same for `.language.json`: a spoken-language code, note language or template the form did not set stays.
    public static func merged(existing: LanguageOverride?, answer: LanguageOverride) -> LanguageOverride {
        guard let e = existing else { return answer }
        return LanguageOverride(code: answer.code.isEmpty ? e.code : answer.code,
                                noteLanguage: answer.noteLanguage ?? e.noteLanguage,
                                template: answer.template ?? e.template,
                                settingsRow: answer.settingsRow ?? e.settingsRow)
    }
}

extension DroppedFileSheet {
    /// Largest batch of pending files in which each one is offered the question; above it nothing is asked
    /// (a folder of imports is not a stream of meetings to interrupt for) and the files are processed without names.
    public static let maxBatchForOffer = 3

    public enum OfferPlan: Equatable, Sendable {
        /// Nothing to do (option off, a recorder take, already answered or offered, or it cannot be presented).
        case ignore
        /// A batch of more than `maxBatchForOffer`: nobody is asked, and the file is marked so a later pass does
        /// not ask about days-old imports.
        case markOnly
        case offer
    }

    /// The whole decision for a file the watcher is about to process.
    public static func offerPlan(enabled: Bool, canPresent: Bool, url: URL, workDir: URL, base: String,
                                 pendingCount: Int, offeredThisSession: Bool) -> OfferPlan {
        guard enabled, !offeredThisSession, !isRecorderTake(url: url, workDir: workDir, base: base),
              decide(workDir: workDir, base: base, source: url, isLiveCapture: false) == .offer else { return .ignore }
        if pendingCount > maxBatchForOffer { return .markOnly }
        return canPresent ? .offer : .ignore
    }

    /// Every take the recorder saves is marked offered (while the option is on), whatever it ends up named: a
    /// calendar match renames it and a split names the second half by its own start. One place for all of them.
    @discardableResult
    public static func markRecorderTake(workDir: URL, base: String, enabled: Bool) -> Bool {
        guard enabled else { return false }
        return markOffered(workDir: workDir, base: base)
    }

    /// A file name safe to show in a notification or an alert: control, format and bidirectional-override
    /// characters removed (a name could otherwise reorder the text around it), and capped.
    public static func displayName(_ name: String, limit: Int = 80) -> String {
        let bad: Set<Unicode.GeneralCategory> = [.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse]
        var cleaned = String(String.UnicodeScalarView(name.unicodeScalars.filter { !bad.contains($0.properties.generalCategory) }))
        if cleaned.count > limit { cleaned = String(cleaned.prefix(limit - 1)) + "…" }
        return cleaned.isEmpty ? "this file" : cleaned
    }

    /// The recorder's own take, whose question is the recorder's, not this one: its exact file name, or a
    /// sidecar only the recorder, day mode or "Ask Me Later" writes (a calendar rename changes the name but
    /// `moveSidecars` carries those along).
    public static func isRecorderTake(url: URL, workDir: URL, base: String) -> Bool {
        if Pipeline.exactRecorderNameDate(url) != nil { return true }
        let fm = FileManager.default
        return ["bookmarks", "scratchpad", "day", "ask-later"].contains {
            fm.fileExists(atPath: workDir.appendingPathComponent("\(base).\($0).json").path)
        }
    }

    public static func notificationText(fileName: String) -> (title: String, body: String) {
        ("Who is in \(displayName(fileName))?",
         "Click to add the people. The recording is processed either way; your answer updates the note.")
    }
}
