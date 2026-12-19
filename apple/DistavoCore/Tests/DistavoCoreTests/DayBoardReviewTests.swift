import XCTest
@testable import DistavoCore

/// Second round on the day board (2026-12-17): people sharing a first name, the owner's own first name, DST days, the
/// refresh key at midnight, a cache that must not go stale, the gist of an untitled note, people recognised by a
/// remembered voice, and the open tasks grouped by session. Invented notes and names only.
final class DayBoardReviewTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private let owner = "Dana Owner"

    private func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12, year: Int = 2026) -> Date {
        var c = DateComponents(); c.year = year; c.month = month; c.day = d; c.hour = h; c.minute = m
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private var today: Date { at(17, 12) }

    private struct Fixture { var root: URL, notes: URL, work: URL }
    private func makeFixture() throws -> Fixture {
        let root = TestTemp.root.appendingPathComponent("distavo-board2-\(UUID().uuidString)")
        let f = Fixture(root: root, notes: root.appendingPathComponent("notes"), work: root.appendingPathComponent("work"))
        for d in [f.notes, f.work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return f
    }
    private func note(_ f: Fixture, _ base: String, _ body: String, names: [String: String]? = nil, byVoice: [String]? = nil,
                      minutes: Int? = nil) throws {
        let front = minutes.map { "---\nduration_minutes: \($0)\n---\n" } ?? ""
        try (front + body).write(to: f.notes.appendingPathComponent("\(base).md"), atomically: true, encoding: .utf8)
        if let names { try SpeakerNames(names: names, byVoice: byVoice).encoded().write(to: SpeakerNames.url(workDir: f.work, base: base)) }
    }
    private func build(_ f: Fixture, day: Date? = nil, remembered: Set<String> = [], extra: DayBoard.Extra = .init(),
                       cache: NotesLibraryCache? = nil) -> DayBoardModel {
        DayBoard.build(day: day ?? today, notesDir: f.notes, workDir: f.work, ownerName: owner, timeZone: zone,
                       extra: extra, cache: cache, now: at(17, 15), rememberedVoices: remembered)
    }
    private func all(_ p: DayBoard.Person) -> [String] { (p.theyOwe + p.youOwe + p.alsoOpen).map(\.item.title) }

    // MARK: Who owes what when names collide

    func testAGuestWhoSharesTheOwnersFirstNameDoesNotGetTheOwnersTasks() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", """
        # Supplier call

        - [ ] Fix the schedule - owner: Dana
        - [ ] Send the invoice - owner: Dana Smith
        - [ ] Call the plumber - owner: Dana Owner
        """, names: ["S0": "Dana Smith", "S1": "Dana Owner"])
        let dana = try XCTUnwrap(build(f).people.first { $0.name == "Dana Smith" })
        XCTAssertEqual(dana.theyOwe.map(\.item.title), ["Send the invoice"], "only the full name is unambiguous")
        XCTAssertEqual(Set(dana.youOwe.map(\.item.title)), ["Fix the schedule", "Call the plumber"])
        XCTAssertTrue(dana.alsoOpen.isEmpty)
    }

    func testAFirstNameAloneIsTheGuestsWhenTheOwnerDoesNotShareIt() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", "# Call\n\n- [ ] Send it - owner: Anna\n", names: ["S0": "Anna Berg", "S1": "Dana Owner"])
        XCTAssertEqual(try XCTUnwrap(build(f).people.first).theyOwe.map(\.item.title), ["Send it"])
    }

    func testAnAliasThatIsTheGuestsOwnFirstNameStaysTheirs() throws {
        let f = try makeFixture()
        let people = PeoplePages.folder(notesDir: f.notes)
        try FileManager.default.createDirectory(at: people, withIntermediateDirectories: true)
        try "---\ntype: person\nname: Dana Smith\naliases: [Dana]\n---\n".write(to: people.appendingPathComponent("Dana Smith.md"), atomically: true, encoding: .utf8)
        try note(f, "Meeting_2026-12-17_09.00.00", "# Call\n\n- [ ] Send it - owner: Dana\n", names: ["S0": "Dana Smith"])
        let dana = try XCTUnwrap(build(f).people.first { $0.name == "Dana Smith" })
        XCTAssertEqual(dana.theyOwe.map(\.item.title), ["Send it"], "the owner wrote that Dana is this person")
    }

    func testTwoPeopleWhoShareAFirstNameGetNeitherOfThemABareFirstNameTask() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", "# One\n\n- [ ] Send it - owner: Anna\n- [ ] Book it - owner: Anna Berg\n", names: ["S0": "Anna Berg"])
        try note(f, "Meeting_2026-12-17_11.00.00", "# Two\n\n- [ ] Call back - owner: Anna\n", names: ["S0": "Anna Costa"])
        let m = build(f)
        let berg = try XCTUnwrap(m.people.first { $0.name == "Anna Berg" })
        let costa = try XCTUnwrap(m.people.first { $0.name == "Anna Costa" })
        XCTAssertEqual(berg.theyOwe.map(\.item.title), ["Book it"])
        XCTAssertEqual(berg.alsoOpen.map(\.item.title), ["Send it"])
        XCTAssertTrue(costa.theyOwe.isEmpty)
        XCTAssertEqual(costa.alsoOpen.map(\.item.title), ["Call back"])
    }

    // MARK: Ribbon on the two clock-change days

    private func ribbonBlock(day d: Int, month: Int, hour: Int, minutes: Int, base: String) throws -> (DayBoard.Ribbon.Block, DayBoard.Ribbon) {
        let f = try makeFixture()
        let start = at(d, hour, month: month, year: 2026)
        let m = DayBoard.build(day: start, notesDir: f.notes, workDir: f.work, ownerName: owner, timeZone: zone,
                               extra: DayBoard.Extra(pending: [.init(base: base, title: nil, start: start, durationSeconds: Double(minutes * 60),
                                                                     state: .waiting, reason: nil)]), now: start)
        let r = DayBoard.ribbon(m, now: at(d, 20, month: month, year: 2026), timeZone: zone)
        return (try XCTUnwrap(r.blocks.first { $0.id == base }), r)
    }

    func testABlockLinesUpWithItsHourLabelOnTheSpringForwardDay() throws {
        // 29 March 2026: the day has 23 hours; 10:00 on the wall is 9 hours after midnight.
        let (b, r) = try ribbonBlock(day: 29, month: 3, hour: 10, minutes: 60, base: "Meeting 2026-03-29 10.00.00")
        let width = Double(r.endHour - r.startHour)
        XCTAssertEqual(b.start, (10.0 - Double(r.startHour)) / width, accuracy: 1e-9)
        XCTAssertEqual(b.end, (11.0 - Double(r.startHour)) / width, accuracy: 1e-9)
    }

    func testABlockLinesUpWithItsHourLabelOnTheFallBackDay() throws {
        // 25 October 2026: the day has 25 hours.
        let (b, r) = try ribbonBlock(day: 25, month: 10, hour: 14, minutes: 30, base: "Meeting 2026-10-25 14.00.00")
        let width = Double(r.endHour - r.startHour)
        XCTAssertEqual(b.start, (14.0 - Double(r.startHour)) / width, accuracy: 1e-9)
        XCTAssertEqual(b.end, (14.5 - Double(r.startHour)) / width, accuracy: 1e-9)
    }

    func testNotesAtMidnightEdgesFitTheRibbon() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_00.00.00", "# Night owl\n", minutes: 10)
        try note(f, "Meeting_2026-12-17_23.59.00", "# Late\n", minutes: 1)
        let m = build(f)
        XCTAssertEqual(m.sessions.map(\.title), ["Night owl", "Late"])
        let r = DayBoard.ribbon(m, now: at(17, 23, 59), timeZone: zone)
        XCTAssertEqual(r.startHour, 0); XCTAssertEqual(r.endHour, 24)
        XCTAssertTrue(r.blocks.allSatisfy { $0.start >= 0 && $0.end <= 1 && $0.end >= $0.start })
        XCTAssertEqual(try XCTUnwrap(r.now), (23.0 + 59.0 / 60.0) / 24.0, accuracy: 1e-9)
    }

    // MARK: Midnight

    func testTheRefreshKeyChangesWhenTheCalendarDayChangesWithNothingElseChanged() throws {
        let f = try makeFixture()
        let a = DayBoard.refreshKey(day: at(17, 23, 59), notesDir: f.notes, workDir: f.work, timeZone: zone, extra: .init(), rememberedVoices: [])
        let a2 = DayBoard.refreshKey(day: at(17, 23, 59), notesDir: f.notes, workDir: f.work, timeZone: zone, extra: .init(), rememberedVoices: [])
        let b = DayBoard.refreshKey(day: at(18, 0, 1), notesDir: f.notes, workDir: f.work, timeZone: zone, extra: .init(), rememberedVoices: [])
        XCTAssertEqual(a, a2)
        XCTAssertNotEqual(a, b)
        let c = DayBoard.refreshKey(day: at(18, 0, 1), notesDir: f.notes, workDir: f.work, timeZone: zone, extra: .init(), rememberedVoices: ["Anna Berg"])
        XCTAssertNotEqual(b, c, "a newly remembered voice rebuilds the board")
    }

    // MARK: The cache never serves a stale answer

    func testTheSameCacheGivesAFreshResultAfterASpeakerIsRenamedAndANoteDeleted() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", "# Call one\n\n- [ ] Task A - owner: Anna Berg\n", names: ["S0": "Anna Berg"])
        try note(f, "Meeting_2026-12-17_11.00.00", "# Call two\n", names: ["S0": "Pere Vila"])
        let cache = NotesLibraryCache()
        let first = build(f, cache: cache)
        XCTAssertEqual(first.people.map(\.name), ["Anna Berg", "Pere Vila"])
        try SpeakerNames(names: ["S0": "Anna Costa"]).encoded().write(to: SpeakerNames.url(workDir: f.work, base: "Meeting_2026-12-17_09.00.00"))
        let second = build(f, cache: cache)
        XCTAssertEqual(second.people.map(\.name), ["Anna Costa", "Pere Vila"])
        try FileManager.default.removeItem(at: f.notes.appendingPathComponent("Meeting_2026-12-17_11.00.00.md"))
        let third = build(f, cache: cache)
        XCTAssertEqual(third.sessions.map(\.title), ["Call one"])
        XCTAssertEqual(third.people.map(\.name), ["Anna Costa"])
        XCTAssertEqual(third.people.map(\.name), build(f).people.map(\.name), "the same as a build with no cache")
    }

    // MARK: The gist of an untitled note

    func testTheGistIsTheFirstHighlightWithItsTimeAndStarRemoved() {
        let note = """
        ---
        title:
        duration_minutes: 12
        ---
        # Meeting notes

        ## Highlights

        - ⭐ **03:12** Pricing for the pilot - Anna agreed to a three month pilot with weekly reviews and a fixed fee
        - **10:00** Second thing

        ## Executive summary

        Long text that is not the gist.
        """
        let gist = DayBoard.gist(ofNote: note)
        XCTAssertNotNil(gist)
        XCTAssertTrue(gist!.hasPrefix("Pricing for the pilot - Anna agreed"), gist!)
        XCTAssertLessThanOrEqual(gist!.count, 90)
        XCTAssertTrue(gist!.hasSuffix("…"))
    }

    func testTheGistOfAFactsFirstNoteSkipsSpeakersAndTheLedger() {
        let note = """
        # Meeting notes

        ## Speakers

        - SPEAKER_00: Dana Owner (me)
        - SPEAKER_01: Pere Vila

        ## Facts ledger

        | Fact | Quote |
        |---|---|
        | Launch | "we move it to March" |

        ## Executive summary

        The team agreed to move the launch to March. Pere will confirm the pipes.
        """
        XCTAssertEqual(DayBoard.gist(ofNote: note), "The team agreed to move the launch to March.")
    }

    func testTheGistOfASummaryBulletAndOfCatalanAndSpanishHeadings() {
        XCTAssertEqual(DayBoard.gist(ofNote: "# Meeting notes\n\n## Summary\n\n- First **bullet** with [a link](http://x.test)\n- Second\n"),
                       "First bullet with a link")
        XCTAssertEqual(DayBoard.gist(ofNote: "# Meeting notes\n\n## Destacats\n\n- Acord sobre el preu\n"), "Acord sobre el preu")
        XCTAssertEqual(DayBoard.gist(ofNote: "# Meeting notes\n\n## Resumen\n\nSe acordó mover la fecha. Luego se habló del precio.\n"),
                       "Se acordó mover la fecha.")
        XCTAssertEqual(DayBoard.gist(ofNote: "# Meeting notes\n\n## Resum executiu\n\nEs va decidir canviar el proveïdor.\n"),
                       "Es va decidir canviar el proveïdor.")
    }

    func testTheGistSkipsAWarningsBlockFrontmatterTasksAndTables() {
        let note = """
        ---
        type: meeting
        ---
        # Meeting notes

        > [!warning] Check this note
        > - The recording may have stopped before the call ended.

        ## Tasks

        - [ ] Send the quote - owner: Pere Vila

        ## Notes

        The call was about the budget for next year. More text.
        """
        XCTAssertEqual(DayBoard.gist(ofNote: note), "The call was about the budget for next year.")
    }

    func testNoGistWhenThereIsNothingToSay() {
        XCTAssertNil(DayBoard.gist(ofNote: "# Meeting notes\n\n## Tasks\n\n- [ ] Only a task\n\n| a | b |\n|---|---|\n"))
        XCTAssertNil(DayBoard.gist(ofNote: ""))
    }

    func testAGistIsOneCleanLine() {
        let g = DayBoard.gist(ofNote: "# Meeting notes\n\n## Highlights\n\n- a\u{202E}b\u{0007}c   `code`  *wow*\n")
        XCTAssertEqual(g, "abc code wow")
    }

    func testOnlyAnUntitledNoteGetsAGistAndItKeepsItsTitleAsTheLabel() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.10.00", "# Meeting notes\n\n## Highlights\n\n- **00:10** Agree the pilot\n", minutes: 20)
        try note(f, "Meeting_2026-12-17_11.00.00", "# Supplier call\n\n## Highlights\n\n- **00:10** Not used\n", minutes: 20)
        try note(f, "Meeting_2026-12-17_13.00.00", "# Meeting notes\n\n## Tasks\n\n- [ ] x\n", minutes: 20)
        let m = build(f)
        XCTAssertEqual(m.sessions.map(\.title), ["Meeting 2026-12-17 09.10.00", "Supplier call", "Meeting 2026-12-17 13.00.00"])
        XCTAssertEqual(m.sessions.map(\.gist), ["Agree the pilot", nil, nil])
        XCTAssertEqual(m.sessions.map(\.displayText), ["Agree the pilot", "Supplier call", "Meeting 2026-12-17 13.00.00"])
    }

    // MARK: People recognised by a remembered voice

    private func voiceDay() throws -> Fixture {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-12_10.00.00", "# Old call\n\n- [ ] Old thing - owner: Pere Vila\n- [ ] Mine - owner: Dana Owner\n",
                 names: ["S0": "Pere Vila"], byVoice: ["Pere Vila"])
        try note(f, "Meeting_2026-12-17_09.00.00", "# Supplier call\n\n- [ ] Send the quote - owner: Pere Vila\n",
                 names: ["S0": "Pere Vila", "S1": "Dana Owner"], byVoice: ["Pere Vila", "Dana Owner"])
        try note(f, "Meeting_2026-12-17_11.00.00", "# Garden\n\n- [ ] Confirm dates - owner: Anna Berg\n", names: ["S0": "Anna Berg"])
        return f
    }

    func testAPersonRecognisedByARememberedVoiceIsListedAfterTheHandConfirmedOnesWithTheirTasks() throws {
        let m = build(try voiceDay(), remembered: ["Pere Vila", "Dana Owner"])
        XCTAssertEqual(m.people.map(\.name), ["Anna Berg", "Pere Vila"], "hand-confirmed first, never the owner")
        XCTAssertEqual(m.people.map(\.byVoice), [false, true])
        let pere = try XCTUnwrap(m.people.last)
        XCTAssertEqual(pere.todayBases, ["Meeting_2026-12-17_09.00.00"])
        XCTAssertEqual(pere.meetingsTotal, 2)
        XCTAssertEqual(Set(pere.theyOwe.map(\.item.title)), ["Send the quote", "Old thing"])
        XCTAssertEqual(pere.youOwe.map(\.item.title), ["Mine"])
        XCTAssertEqual(pere.lastEarlier?.title, "Old call")
    }

    func testAVoiceThatIsNotARememberedProfileStaysOut() throws {
        XCTAssertEqual(build(try voiceDay(), remembered: []).people.map(\.name), ["Anna Berg"])
        XCTAssertEqual(build(try voiceDay(), remembered: ["Someone Else"]).people.map(\.name), ["Anna Berg"])
    }

    func testANameThatIsNotAPersonNameStaysOutEvenWhenRemembered() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", "# Call\n", names: ["S0": "The CFO", "S1": "speaker 3"], byVoice: ["The CFO", "speaker 3"])
        XCTAssertTrue(build(f, remembered: ["The CFO", "speaker 3"]).people.isEmpty)
    }

    func testAPersonConfirmedByHandTodayIsNotListedTwiceOrMarkedByVoice() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.00.00", "# One\n", names: ["S0": "Pere Vila"])
        try note(f, "Meeting_2026-12-17_11.00.00", "# Two\n", names: ["S0": "Pere Vila"], byVoice: ["Pere Vila"])
        let m = build(f, remembered: ["Pere Vila"])
        XCTAssertEqual(m.people.map(\.name), ["Pere Vila"])
        XCTAssertEqual(m.people.map(\.byVoice), [false])
    }

    func testAPersonConfirmedElsewhereButRecognisedByVoiceTodayIsListedByVoice() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-10_10.00.00", "# Old\n", names: ["S0": "Pere Vila"])
        try note(f, "Meeting_2026-12-17_09.00.00", "# Today\n", names: ["S0": "Pere Vila"], byVoice: ["Pere Vila"])
        let m = build(f, remembered: ["pere vila"])
        XCTAssertEqual(m.people.map(\.name), ["Pere Vila"])
        XCTAssertEqual(m.people.map(\.byVoice), [true])
        XCTAssertEqual(m.people.first?.meetingsTotal, 2)
    }

    // MARK: Open tasks grouped by session

    func testOpenTasksAreGroupedBySessionNewestFirstWithTheSessionsText() throws {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-17_09.10.00", "# Meeting notes\n\n## Highlights\n\n- **00:10** Agree the pilot\n\n- [ ] First - owner: Pere Vila\n- [ ] Second\n")
        try note(f, "Meeting_2026-12-17_11.00.00", "# Supplier call\n\n- [ ] Third\n")
        try note(f, "Meeting_2026-12-17_13.00.00", "# Quiet\n")
        let groups = build(f).openTaskGroups
        XCTAssertEqual(groups.map(\.session.base), ["Meeting_2026-12-17_11.00.00", "Meeting_2026-12-17_09.10.00"])
        XCTAssertEqual(groups.map { $0.tasks.map(\.item.title) }, [["Third"], ["First", "Second"]])
        XCTAssertEqual(groups.map(\.session.displayText), ["Supplier call", "Agree the pilot"])
        XCTAssertEqual(groups.flatMap(\.tasks).count, build(f).openTasks.count)
    }
}
