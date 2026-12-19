import XCTest
@testable import DistavoCore

/// The day file `notes/days/YYYY-MM-DD.md` is the owner's list, not a meeting: it must be listed once by Action
/// Items and by nothing else that lists meetings. Where a feature takes its notes from a walk of the folder this
/// proves it; where it takes them from a note's base (VaultExport, ProjectSummary) the report cites the code.
final class DayFileNotAMeetingTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private var root: URL!, notes: URL!, work: URL!, day: Date!

    override func setUpWithError() throws {
        root = TestTemp.root.appendingPathComponent("distavo-dayfile-\(UUID().uuidString)")
        notes = root.appendingPathComponent("notes"); work = root.appendingPathComponent("work")
        for d in [notes!, work!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 17; c.hour = 12
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        day = cal.date(from: c)!
        try "# Supplier call\n\n- [ ] Send the quote - owner: Pere Vila\n\nThe walrus budget is approved.\n"
            .write(to: notes.appendingPathComponent("Meeting_2026-12-17_09.00.00.md"), atomically: true, encoding: .utf8)
        try SpeakerNames(names: ["S0": "Pere Vila"]).encoded().write(to: SpeakerNames.url(workDir: work, base: "Meeting_2026-12-17_09.00.00"))
        // The day file: a unique word, a person-looking name, a speaker label, a warning callout and two objectives.
        let loaded = DayPlan.load(day: day, notesDir: notes, timeZone: zone)
        var l = try DayPlan.append(objective: "Phone Gina Ross about the quokka contract", day: day, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        l = try DayPlan.append(objective: "Check SPEAKER_07 in the notes", day: day, notesDir: notes, timeZone: zone, expecting: l.stamp)
        let url = DayPlan.url(day: day, notesDir: notes, timeZone: zone)
        try (try String(contentsOf: url, encoding: .utf8) + "\n> [!warning] Check this note\n> - A warning-looking line\n").write(to: url, atomically: true, encoding: .utf8)
    }

    func testActionItemsListsTheDayFilesObjectivesExactlyOnce() {
        let groups = ActionItems.scan(notesDir: notes)
        let titles = groups.flatMap(\.items).map(\.title).sorted()
        XCTAssertEqual(titles, ["Check SPEAKER_07 in the notes", "Phone Gina Ross about the quokka contract", "Send the quote"])
        XCTAssertEqual(groups.filter { $0.path.hasSuffix("/days/2026-12-17.md") }.count, 1)
    }

    func testNotesLibraryDoesNotListItAsAMeeting() {
        let entries = NotesLibrary.scan(notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertEqual(entries.map(\.base), ["Meeting_2026-12-17_09.00.00"])
        XCTAssertFalse(entries.contains { $0.notePath.path.contains("/days/") })
    }

    func testTheDayLogHasNoRowForItNorItsTasksSpeakerLabelOrWarning() {
        let log = DayLog.render(day: day, notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertFalse(log.contains("quokka")); XCTAssertFalse(log.contains("SPEAKER_07")); XCTAssertFalse(log.contains("warning-looking"))
        XCTAssertEqual(log.components(separatedBy: "\n").filter { $0.hasPrefix("- 0") || $0.hasPrefix("- 1") }.count, 1, "one timeline row")
        // A day with only a day file is a day with no notes.
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        let other = cal.date(byAdding: .day, value: 1, to: day)!
        _ = try? DayPlan.append(objective: "Only a plan", day: other, notesDir: notes, timeZone: zone, expecting: nil)
        XCTAssertTrue(DayLog.render(day: other, notesDir: notes, workDir: work, timeZone: zone).contains(DayLog.noNotes))
    }

    func testPeoplePagesAndTheBriefNeverSeeIt() throws {
        let people = PeoplePages.collect(notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertEqual(people.map(\.name), ["Pere Vila"])
        XCTAssertEqual(people[0].meetings.count, 1)
        let s = try PeoplePages.update(notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertEqual(s.created, ["Pere Vila"])
        let e = MeetingBrief.entries(for: ["Pere Vila"], notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertEqual((e[0].theirs + e[0].others).map(\.title), ["Send the quote"], "the objectives are nobody's meeting tasks")
    }

    func testTheSearchIndexAndAskRetrievalNeverReturnIt() throws {
        let idx = SearchIndex(url: root.appendingPathComponent("support/search-index.sqlite"))
        _ = idx.reconcile(notesDir: notes, workDir: work)
        XCTAssertFalse(idx.search("walrus").isEmpty, "the meeting note is indexed")
        XCTAssertTrue(idx.search("quokka").isEmpty, "a word only the day file has")
        XCTAssertTrue(idx.passages(matching: "quokka contract Gina", matchAny: true).isEmpty)
        _ = idx.rebuild(notesDir: notes, workDir: work)
        XCTAssertTrue(idx.search("quokka").isEmpty)
        // Ask names people through the same collect.
        XCTAssertTrue(AskPeople.bases(for: "What did Gina Ross say?", notesDir: notes, workDir: work, timeZone: zone).isEmpty)
    }

    func testTheBoardCountsItOnlyAsObjectives() {
        let m = DayBoard.build(day: day, notesDir: notes, workDir: work, ownerName: "Dana Owner", timeZone: zone, now: day)
        XCTAssertEqual(m.sessions.count, 1)
        XCTAssertEqual(m.objectives.count, 2)
        XCTAssertEqual(m.openTasks.map(\.item.title), ["Send the quote"])
        XCTAssertTrue(m.unnamedVoices.isEmpty); XCTAssertTrue(m.warnings.isEmpty)
        XCTAssertEqual(m.people.map(\.name), ["Pere Vila"])
    }
}
