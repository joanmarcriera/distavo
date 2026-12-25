import XCTest
@testable import DistavoCore

/// The name a note is shown by (`NoteEntry.displayTitle`): frontmatter title, heading, calendar title, what the
/// note says, and only then the file name. No file is renamed and `title` is unchanged.
final class NoteDisplayTitleTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private var notes: URL!, work: URL!
    private let base = "Meeting_2026-12-17_09.10.00"
    private let baseName = "Meeting 2026-12-17 09.10.00"

    override func setUpWithError() throws {
        let root = TestTemp.root.appendingPathComponent("distavo-displaytitle-\(UUID().uuidString)")
        notes = root.appendingPathComponent("notes"); work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    private func write(_ text: String, base: String? = nil) throws -> URL {
        let url = notes.appendingPathComponent("\(base ?? self.base).md")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func calendar(_ title: String) throws {
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        let match = CalendarMatch(title: title, start: start, end: start.addingTimeInterval(3600),
                                  attendees: [], recordingStart: start)
        try CalendarMatchStore.save(match, workDir: work, base: base)
    }

    private func entry() throws -> NoteEntry {
        try XCTUnwrap(NotesLibrary.scan(notesDir: notes, workDir: work, timeZone: utc).first)
    }

    private let highlights = "# Meeting notes\n\n## Highlights\n\n- The **GPU quota** moves to January.\n- Second.\n"

    func testAnUntitledNoteIsShownByWhatItSays() throws {
        _ = try write(highlights)
        let e = try entry()
        XCTAssertEqual(e.displayTitle, "The GPU quota moves to January.")
        XCTAssertEqual(e.title, baseName, "title is unchanged: the day board depends on it")
        XCTAssertEqual(e.base, base)
    }

    func testAFrontmatterTitleAHeadingAndACalendarTitleAllComeFirst() throws {
        _ = try write("---\ntitle: Budget round\n---\n# Roadmap\n\n## Highlights\n\n- x y z\n")
        XCTAssertEqual(try entry().displayTitle, "Budget round")
        _ = try write("# Roadmap review\n\n## Highlights\n\n- x y z\n")
        XCTAssertEqual(try entry().displayTitle, "Roadmap review")
        _ = try write(highlights)
        try calendar("Standup 2026-12-17")   // looks like a base name, but it is the calendar's title
        XCTAssertEqual(try entry().displayTitle, "Standup 2026-12-17")
    }

    func testAGistIsCutToAboutSixtyCharactersAtAWord() throws {
        _ = try write("# Meeting notes\n\n## Highlights\n\n- We agreed that the new cluster arrives before the summer and the old one is returned to the vendor.\n")
        let title = try entry().displayTitle
        XCTAssertEqual(title, "We agreed that the new cluster arrives before the summer…")
        XCTAssertLessThanOrEqual(title.count, NotesLibrary.displayTitleLimit)
    }

    func testANoteThatSaysNothingKeepsTheFileName() throws {
        _ = try write("# Meeting notes\n\n## Highlights\n\n- None stated.\n")
        XCTAssertEqual(try entry().displayTitle, baseName)
    }

    /// A line that only says nothing is known would give many notes the same useless name: the next line is used.
    func testANonAnswerIsNeverTheName() throws {
        for nonAnswer in ["Unclear.", "Unknown", "Not stated in the recording at all.",
                          "The transcript does not say who this is about.", "Role: unclear from what was said.",
                          "Employer"] {
            _ = try write("# Meeting notes\n\n## Candidate and role\n\n- \(nonAnswer)\n\n## Strengths\n\n- Knows the scheduler well.\n")
            XCTAssertEqual(try entry().displayTitle, "Knows the scheduler well.", nonAnswer)
        }
        _ = try write("# Meeting notes\n\n## Candidate and role\n\n- Unclear.\n")
        XCTAssertEqual(try entry().displayTitle, baseName, "nothing to say: the file name, as before")
    }

    /// A model that echoed the prompt's steps must not name the note after an instruction.
    func testAnEchoedPromptStepIsNotTheName() throws {
        _ = try write("# Meeting notes\n\n## Step 1: identify the speakers\n\n- List each speaker with evidence.\n\n## Step 3: the notes\n\n- The rollout starts on Monday.\n")
        XCTAssertEqual(try entry().displayTitle, "The rollout starts on Monday.")
    }

    /// The day board's own gist is not changed by the rules for names.
    func testTheDayBoardsGistStillTakesTheFirstLine() {
        XCTAssertEqual(DayBoard.gist(ofNote: "## Candidate and role\n\n- Unclear.\n\n## Strengths\n\n- Knows it well.\n"),
                       "Unclear.")
    }

    func testAnEntryBuiltWithoutAGistShowsItsTitle() {
        let e = NoteEntry(base: "b", notePath: URL(fileURLWithPath: "/b.md"), title: "T", date: Date(), modified: Date(),
                          wordCount: 0, hasCleanTranscript: false, hasSegments: false, speakerCount: 0,
                          namedSpeakers: 0, versionCount: 1, keyMoments: 0, isVariant: false)
        XCTAssertEqual(e.displayTitle, "T")
    }

    func testTheTitleFilterFindsTheShownNameAndStillTheFileName() throws {
        _ = try write(highlights)
        let entries = NotesLibrary.scan(notesDir: notes, workDir: work, timeZone: utc)
        XCTAssertEqual(NotesLibrary.filter(entries, query: "gpu quota").map(\.base), [base])
        XCTAssertEqual(NotesLibrary.filter(entries, query: "2026-12-17").map(\.base), [base])
        XCTAssertEqual(NotesLibrary.filter(entries, query: "nothing here"), [])
    }

    // MARK: Notes with no summary

    /// A rejected summary leaves a transcript-only note: a line of what was said is not its name (it would reach
    /// the notification too).
    func testATranscriptOnlyNoteIsNeverNamedByASpokenLine() throws {
        let note = try write(Pipeline.transcriptOnlyNote(
            reason: "repetition collapse", transcript: "SPEAKER_00: the password is on the yellow paper"))
        XCTAssertEqual(try entry().displayTitle, baseName)
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), baseName)
    }

    /// A turn of the real cleaned transcript carries no speaker on its line, so one that begins like Markdown
    /// ("#1 …") would open a "section" of its own inside the transcript: nothing under the heading is read.
    func testNothingUnderTheTranscriptHeadingCanBecomeTheName() throws {
        for opener in ["#1 is the budget for next year", "**Right then**", "## and another thing"] {
            let transcript = TranscriptCleaner.clean([
                .init(speaker: "SPEAKER_00", text: "Hello."), .init(speaker: "SPEAKER_01", text: opener),
                .init(speaker: "SPEAKER_00", text: "The password is on the yellow paper."),
            ])
            let note = try write(Pipeline.transcriptOnlyNote(reason: "repetition collapse", transcript: transcript))
            XCTAssertEqual(try entry().displayTitle, baseName, opener)
            XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), baseName, opener)
        }
    }

    /// The "not a meeting" note's heading says "Recording" for every one of them: the shown name tells them apart,
    /// `title` stays as it was.
    func testANotAMeetingNoteIsNotShownAsRecording() throws {
        let note = try write(MeetingShapeGate.notAMeetingNote(
            reason: "one voice reading", transcript: "SPEAKER_00: and then the knight rode home"))
        XCTAssertEqual(try entry().title, "Recording")
        XCTAssertEqual(try entry().displayTitle, baseName)
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), baseName)
        try calendar("Film club")
        XCTAssertEqual(try entry().displayTitle, "Film club")
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), "Film club")
    }

    /// The provenance footer is in the last section: it is not what the note says.
    func testTheFooterIsNeverTheName() throws {
        let footer = NoteFooterLines.footer(
            provenance: NoteProvenance.footer(engine: "Whisper large v3", detections: []),
            summaryNotes: ["The template was picked automatically"])
        _ = try write("# Meeting notes\n\n## Decisions\n\n- None stated." + footer)
        XCTAssertEqual(try entry().displayTitle, baseName)
        _ = try write("# Meeting notes\n\n## Decisions\n\n- None stated."
                      + NoteFooterLines.footer(provenance: "", summaryNotes: ["Transcribed in three long parts"]))
        XCTAssertEqual(try entry().displayTitle, baseName)
    }

    /// Two versions of one meeting must not look alike in a list where one is picked to regenerate or split.
    func testAVariantNamedByItsContentKeepsItsSuffixInTheList() throws {
        _ = try write(highlights, base: base + "@bsc-ca")
        XCTAssertEqual(try entry().displayTitle, "The GPU quota moves to January. (bsc-ca)")
    }

    // MARK: The notification

    /// A line of what was said never reaches a notification (lock screen, shared screen): an untitled note
    /// is named by its file there, and by its content only in the Notes window.
    func testTheNotificationNameNeverCarriesWhatWasSaid() throws {
        let note = try write(highlights)
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), baseName)
        XCTAssertEqual(try entry().displayTitle, "The GPU quota moves to January.")
    }

    func testTheNotificationNameIsTheNotesOwnTitle() throws {
        let note = try write("# Quota review\n\n" + highlights)
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), "Quota review")
    }

    func testTheNotificationNameHasNoControlOrBidiCharacters() throws {
        let note = try write("# Plan \u{202E}live\u{0007} now\n\ntext\n")
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: note, workDir: work), "Plan live now")
    }

    func testTheNotificationNameFallsBackToTheBaseWithoutANote() {
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: nil, workDir: work), baseName)
        XCTAssertEqual(NotesLibrary.notificationName(base: base, note: notes.appendingPathComponent("gone.md"),
                                                     workDir: work), baseName)
    }

    /// A bigger-model or other-language run says which version it is.
    func testAVariantsNotificationNameKeepsItsSuffix() throws {
        let variant = base + "@bsc-ca"
        let note = try write(highlights, base: variant)
        XCTAssertEqual(NotesLibrary.notificationName(base: variant, note: note, workDir: work),
                       baseName + " (bsc-ca)")
    }
}
