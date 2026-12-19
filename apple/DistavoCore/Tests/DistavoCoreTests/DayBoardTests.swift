import XCTest
@testable import DistavoCore

/// `DayBoard.build`: the day board's model from finished sessions (piece 1). Invented notes and names only.
final class DayBoardTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private let owner = "Dana Owner"

    private func at(_ d: Int, _ h: Int, _ m: Int = 0, month: Int = 12) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = month; c.day = d; c.hour = h; c.minute = m
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private var today: Date { at(17, 12) }

    private struct Fixture {
        var root: URL, notes: URL, work: URL
    }

    /// Writes one note named like the recorder names them, with a speaker-names sidecar when `names` is given.
    private func note(_ f: Fixture, _ base: String, _ body: String, names: [String: String]? = nil, byVoice: [String]? = nil,
                      participants: String? = nil, minutes: Int? = nil) throws {
        let front = minutes.map { "---\nduration_minutes: \($0)\n---\n" } ?? ""
        try (front + body).write(to: f.notes.appendingPathComponent("\(base).md"), atomically: true, encoding: .utf8)
        if let names { try SpeakerNames(names: names, byVoice: byVoice).encoded().write(to: SpeakerNames.url(workDir: f.work, base: base)) }
        if let participants { try JSONEncoder().encode(SpeakerHints(participants: participants)).write(to: SpeakerHints.url(workDir: f.work, base: base)) }
    }

    private func makeFixture() throws -> Fixture {
        let root = TestTemp.root.appendingPathComponent("distavo-board-\(UUID().uuidString)")
        let f = Fixture(root: root, notes: root.appendingPathComponent("notes"), work: root.appendingPathComponent("work"))
        for d in [f.notes, f.work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return f
    }

    /// Three sessions today, one yesterday, one an hour before today's first (earlier meeting with Anna on the 10th).
    private func standardDay() throws -> Fixture {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-10_10.00.00", """
        # Drawings review

        ## Tasks
        - [ ] Send the drawings - owner: Anna Berg
        - [ ] Review the budget - owner: Dana Owner
        - [ ] Book the room - owner: Me
        - [ ] Order the parts - owner: Pere Vila
        - [ ] Unassigned thing
        - [x] Done thing - owner: Anna Berg
        """, names: ["S0": "Anna Berg", "S1": "Dana Owner"])
        try note(f, "Meeting_2026-12-16_15.00.00", "# Yesterday call\n\n- [ ] Not today's task\n", names: ["S0": "Gina Ross"])
        try note(f, "Meeting_2026-12-17_09.00.00", """
        # Supplier call

        ## Tasks
        - [ ] Send the quote - owner: Pere Vila
        - [x] Book the van - owner: Dana Owner

        SPEAKER_02 said the pipes are late.
        """, names: ["S0": "Pere Vila", "S1": "Dana Owner"], minutes: 45)
        try note(f, "Meeting_2026-12-17_11.15.00", """
        # Garden planning

        > [!warning] Check this note
        > - The recording may have stopped before the call ended.
        > - 2 words heard as offensive replaced with [word removed]: check the transcript.

        - [ ] Confirm dates - owner: Anna
        """, names: ["S0": "Anna Berg", "S1": "Dana Owner"], minutes: 30)
        try note(f, "Meeting_2026-12-17_14.30.00", "# Solo thinking\n\nNothing to do.\n", minutes: 8)
        return f
    }

    private func build(_ f: Fixture, extra: DayBoard.Extra = .init(), now: Date? = nil, cache: NotesLibraryCache? = nil) -> DayBoardModel {
        DayBoard.build(day: today, notesDir: f.notes, workDir: f.work, ownerName: owner, timeZone: zone,
                       extra: extra, cache: cache, now: now ?? at(17, 15))
    }

    // MARK: Sessions

    func testSessionsAreTodaysNotesInTimeOrderWithStartLengthAndTitle() throws {
        let m = build(try standardDay())
        XCTAssertEqual(m.sessions.map(\.title), ["Supplier call", "Garden planning", "Solo thinking"])
        XCTAssertEqual(m.sessions.map(\.start), [at(17, 9), at(17, 11, 15), at(17, 14, 30)])
        XCTAssertEqual(m.sessions.map(\.minutes), [45, 30, 8])
        XCTAssertEqual(m.sessions.map(\.state), [.noteReady, .noteReady, .noteReady])
        XCTAssertEqual(m.sessions[0].notePath?.lastPathComponent, "Meeting_2026-12-17_09.00.00.md")
    }

    func testAVariantNoteIsNotASessionOfItsOwn() throws {
        let f = try standardDay()
        try note(f, "Meeting_2026-12-17_09.00.00@bigger", "# Supplier call (bigger model)\n")
        XCTAssertEqual(build(f).sessions.count, 3)
    }

    func testPendingSessionsShowTheirStateAndANoteWinsOverAQueueRow() throws {
        let f = try standardDay()
        let extra = DayBoard.Extra(recordingSince: at(17, 14, 50), pending: [
            .init(base: "Meeting 2026-12-17 13.00.00", title: nil, start: at(17, 13), durationSeconds: 1500, state: .processing, reason: nil),
            .init(base: "Meeting 2026-12-17 13.40.00", title: "Quick call", start: at(17, 13, 40), durationSeconds: nil, state: .waiting, reason: nil),
            .init(base: "Meeting 2026-12-17 08.00.00", title: nil, start: at(17, 8), durationSeconds: 6, state: .keptWithoutNote, reason: "too short"),
            .init(base: "Meeting_2026-12-17_09.00.00", title: nil, start: at(17, 9), durationSeconds: nil, state: .processing, reason: nil),   // has a note
            .init(base: "Meeting 2026-12-16 10.00.00", title: nil, start: at(16, 10), durationSeconds: nil, state: .waiting, reason: nil),   // yesterday
            .init(base: "Imported file", title: nil, start: nil, durationSeconds: nil, state: .waiting, reason: nil),                           // no start
        ])
        let m = build(f, extra: extra)
        XCTAssertEqual(m.sessions.map(\.state), [.keptWithoutNote, .noteReady, .noteReady, .processing, .waiting, .noteReady])
        XCTAssertEqual(m.sessions.map(\.base).count, 6)
        let kept = m.sessions[0]
        XCTAssertEqual(kept.reason, "too short")
        XCTAssertNil(kept.notePath)
        XCTAssertEqual(m.sessions[3].minutes, 25)
        XCTAssertEqual(m.sessions[4].title, "Quick call")
        XCTAssertEqual(m.recordingSince, at(17, 14, 50))
    }

    // MARK: Counts equal DayLog's

    /// The bullet lines of one "## <title>" section of a day log.
    private func bullets(_ log: String, _ title: String) -> [String] {
        guard let r = log.range(of: "\n## \(title)\n") else { return [] }
        let rest = log[r.upperBound...]
        let section = rest.range(of: "\n## ").map { String(rest[..<$0.lowerBound]) } ?? String(rest)
        return section.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }
    }

    func testCountsOfSessionsOpenTasksNotesWithUnnamedVoicesAndWarningBulletsEqualTheDayLogs() throws {
        let f = try standardDay()
        let log = DayLog.render(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone)
        let m = build(f)
        XCTAssertEqual(m.sessions.filter { $0.state == .noteReady }.count, bullets(log, "Timeline").count)
        XCTAssertEqual(m.openTasks.count, bullets(log, "Open action items").count)
        XCTAssertEqual(m.unnamedVoices.count, bullets(log, "Speakers still unnamed").count, "notes with an unnamed voice")
        XCTAssertEqual(m.warningBulletCount, bullets(log, "Warnings").count, "warning bullets, not notes")
        XCTAssertEqual(m.sessions.count, 3); XCTAssertEqual(m.openTasks.count, 2); XCTAssertEqual(m.unnamedVoices.count, 1)
        XCTAssertEqual(m.warningBulletCount, 2); XCTAssertEqual(m.warnings.count, 1)
        XCTAssertEqual(m.unnamedVoices[0].labels, ["SPEAKER_02"])
        XCTAssertEqual(m.unnamedLabelCount, 1)
        // The same tasks, titles and notes.
        XCTAssertEqual(Set(m.openTasks.map(\.item.title)), ["Send the quote", "Confirm dates"])
        XCTAssertEqual(m.openTasks.map(\.noteTitle), ["Supplier call", "Garden planning"])
    }

    func testADayWithNoNotesIsEmptyNotAnError() throws {
        let m = build(try makeFixture())
        XCTAssertTrue(m.sessions.isEmpty); XCTAssertTrue(m.people.isEmpty); XCTAssertTrue(m.openTasks.isEmpty)
        XCTAssertTrue(m.objectives.isEmpty); XCTAssertNil(m.carryOver)
    }

    // MARK: Nothing is written

    private func snapshot(_ root: URL) -> [String: String] {
        var out: [String: String] = [:]
        let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])!
        for case let url as URL in e {
            let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
            out[url.path.replacingOccurrences(of: root.path, with: "")] = "\(v?.isDirectory == true ? "d" : "f")|\(v?.fileSize ?? -1)|\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return out
    }

    func testBuildWritesNothingNotEvenTheDaysFolder() throws {
        let f = try standardDay()
        // With yesterday's day file present as well: it is read for the offers, never touched.
        try FileManager.default.createDirectory(at: f.notes.appendingPathComponent("days"), withIntermediateDirectories: true)
        try "## Objectives\n- [ ] Call the bank\n".write(to: DayPlan.url(day: at(16, 9), notesDir: f.notes, timeZone: zone), atomically: true, encoding: .utf8)
        let before = snapshot(f.root)
        _ = build(f)
        _ = build(f, cache: NotesLibraryCache())
        XCTAssertEqual(snapshot(f.root), before)
        let fresh = try standardDay()
        let freshBefore = snapshot(fresh.root)
        _ = build(fresh)
        XCTAssertEqual(snapshot(fresh.root), freshBefore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.notes.appendingPathComponent("days").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.notes.appendingPathComponent("people").path))
    }

    // MARK: People

    func testPeopleAreTheConfirmedNamesOfTodaysNotesAndNeverTheOwner() throws {
        let m = build(try standardDay())
        XCTAssertEqual(m.people.map(\.name), ["Pere Vila", "Anna Berg"], "in the order they first appear today")
        XCTAssertFalse(m.people.contains { $0.name.contains("Dana") })
        XCTAssertFalse(m.people.contains { $0.name == "Gina Ross" }, "only yesterday")
        let anna = try XCTUnwrap(m.people.first { $0.name == "Anna Berg" })
        XCTAssertEqual(anna.todayBases, ["Meeting_2026-12-17_11.15.00"])
        XCTAssertEqual(anna.meetingsTotal, 2)
        XCTAssertEqual(anna.lastEarlier?.title, "Drawings review")
    }

    func testAnOwnerWhoIsAlsoNamedInTheParticipantsAnswerIsNotAPerson() throws {
        let f = try standardDay()
        try note(f, "Meeting_2026-12-17_16.00.00", "# Late call\n", participants: "Dana Owner (me) - owner; Jo Marsh (Acme) - buyer")
        let m = build(f)
        XCTAssertTrue(m.people.contains { $0.name == "Jo Marsh" })
        XCTAssertFalse(m.people.contains { $0.name == "Dana Owner" })
    }

    func testAPersonSeenTodayOnlyByVoiceGuessIsNotListedAndNeitherAreTheirTasks() throws {
        let f = try standardDay()
        // Pere Vila is confirmed on the 10th (an open task of his there), and today only recognised by voice.
        try note(f, "Meeting_2026-12-12_10.00.00", "# Old call\n\n- [ ] Pere's old task - owner: Pere Vila\n", names: ["S0": "Pere Vila"])
        try FileManager.default.removeItem(at: f.notes.appendingPathComponent("Meeting_2026-12-17_09.00.00.md"))
        try note(f, "Meeting_2026-12-17_09.00.00", "# Supplier call\n", names: ["S0": "Pere Vila"], byVoice: ["Pere Vila"])
        let m = build(f)
        XCTAssertFalse(m.people.contains { $0.name == "Pere Vila" })
        XCTAssertFalse(m.people.flatMap { $0.theyOwe + $0.youOwe + $0.alsoOpen }.contains { $0.item.title == "Pere's old task" })
        XCTAssertTrue(m.people.contains { $0.name == "Anna Berg" })
    }

    func testYouOweTheyOweAndAlsoOpenAreSeparate() throws {
        let m = build(try standardDay())
        let anna = try XCTUnwrap(m.people.first { $0.name == "Anna Berg" })
        XCTAssertEqual(Set(anna.theyOwe.map(\.item.title)), ["Send the drawings", "Confirm dates"])
        XCTAssertEqual(Set(anna.youOwe.map(\.item.title)), ["Review the budget", "Book the room"], "owner is the note owner by full name or as Me")
        XCTAssertEqual(Set(anna.alsoOpen.map(\.item.title)), ["Order the parts", "Unassigned thing"])
        XCTAssertFalse((anna.theyOwe + anna.youOwe + anna.alsoOpen).contains { $0.item.title == "Done thing" }, "done items are not open")
        let all = (anna.theyOwe + anna.youOwe + anna.alsoOpen).map(\.item.id)
        XCTAssertEqual(all.count, Set(all).count, "no task twice")
    }

    func testRoleAndOrganisationComeFromThePageThenFromTheParticipantsAnswer() throws {
        let f = try standardDay()
        let people = PeoplePages.folder(notesDir: f.notes)
        try FileManager.default.createDirectory(at: people, withIntermediateDirectories: true)
        try "---\ntype: person\nname: Anna Berg\nrole: buyer\norganisation: Acme\n---\n".write(to: people.appendingPathComponent("Anna Berg.md"), atomically: true, encoding: .utf8)
        let m = build(f)
        let anna = try XCTUnwrap(m.people.first { $0.name == "Anna Berg" })
        XCTAssertEqual(anna.role, "buyer"); XCTAssertEqual(anna.organisation, "Acme")
        XCTAssertEqual(try XCTUnwrap(m.people.first { $0.name == "Pere Vila" }).role, "")
    }

    func testTheDayFileAndItsObjectivesAreNeverPeopleOrMeetingTasks() throws {
        let f = try standardDay()
        try DayPlan.append(objective: "Ship the board spec", day: today, notesDir: f.notes, timeZone: zone, expecting: nil)
        let m = build(f)
        XCTAssertEqual(m.objectives.map(\.title), ["Ship the board spec"])
        XCTAssertFalse(m.openTasks.contains { $0.item.title == "Ship the board spec" })
        XCTAssertFalse(m.people.flatMap { $0.theyOwe + $0.youOwe + $0.alsoOpen }.contains { $0.item.title == "Ship the board spec" })
        XCTAssertEqual(m.sessions.count, 3)
    }

    // MARK: Objectives and yesterday

    func testYesterdaysOpenObjectivesAreOfferedAndDoneOnesAreNot() throws {
        let f = try standardDay()
        try DayPlan.append(objective: "Call the bank", day: at(16, 9), notesDir: f.notes, timeZone: zone, expecting: nil)
        let y = DayPlan.load(day: at(16, 9), notesDir: f.notes, timeZone: zone)
        try DayPlan.append(objective: "Send the deck", day: at(16, 9), notesDir: f.notes, timeZone: zone, expecting: y.stamp)
        let both = DayPlan.load(day: at(16, 9), notesDir: f.notes, timeZone: zone)
        try DayPlan.toggle(item: both.objectives[1], to: true)
        let m = build(f)
        XCTAssertEqual(m.carryOver?.items.map(\.title), ["Call the bank"])
        XCTAssertTrue(m.objectives.isEmpty, "offered, never copied by itself")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DayPlan.url(day: today, notesDir: f.notes, timeZone: zone).path))
    }

    // MARK: Ribbon

    func testTheRibbonIsEightToSevenWidenedToFitTheDayAndShapesFollowTheNote() throws {
        let f = try standardDay()
        let extra = DayBoard.Extra(recordingSince: nil, pending: [
            .init(base: "Meeting 2026-12-17 13.00.00", title: nil, start: at(17, 13), durationSeconds: 1500, state: .processing, reason: nil)])
        let m = build(f, extra: extra, now: at(17, 15))
        let r = DayBoard.ribbon(m, now: at(17, 15), timeZone: zone)
        XCTAssertEqual(r.startHour, 8); XCTAssertEqual(r.endHour, 19)
        XCTAssertEqual(r.hours, Array(8...19))
        let supplier = try XCTUnwrap(r.blocks.first { $0.id == "Meeting_2026-12-17_09.00.00" })
        XCTAssertEqual(supplier.kind, .note)
        XCTAssertEqual(supplier.start, 1.0 / 11.0, accuracy: 1e-9)
        XCTAssertEqual(supplier.end, (1.0 + 0.75) / 11.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(r.blocks.first { $0.id == "Meeting 2026-12-17 13.00.00" }).kind, .noNote)
        XCTAssertEqual(try XCTUnwrap(r.now), 7.0 / 11.0, accuracy: 1e-9)

        // An early start and a late end widen it; the running recording is a block that ends at now.
        try note(f, "Meeting_2026-12-17_07.20.00", "# Early call\n", minutes: 20)
        let late = DayBoard.Extra(recordingSince: at(17, 20, 10), pending: [])
        let m2 = build(f, extra: late, now: at(17, 20, 40))
        let r2 = DayBoard.ribbon(m2, now: at(17, 20, 40), timeZone: zone)
        XCTAssertEqual(r2.startHour, 7); XCTAssertEqual(r2.endHour, 21)
        let live = try XCTUnwrap(r2.blocks.first { $0.kind == .recording })
        XCTAssertEqual(live.end, r2.now ?? -1, accuracy: 1e-9)
        // Another day than the one shown: no now marker.
        XCTAssertNil(DayBoard.ribbon(m2, now: at(18, 10), timeZone: zone).now)
    }

    func testTheStartOfAQueuedRecordingIsReadFromItsName() {
        XCTAssertEqual(DayBoard.startDate(ofBase: "Meeting 2026-12-17 13.40.05", timeZone: zone), at(17, 13, 40).addingTimeInterval(5))
        XCTAssertNil(DayBoard.startDate(ofBase: "voice memo", timeZone: zone))
    }

    // MARK: Refresh key

    func testTheFingerprintChangesWithANewNoteADayFileOrAPersonPageAndNothingElse() throws {
        let f = try standardDay()
        let a = DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone)
        XCTAssertEqual(DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone), a)
        let before = snapshot(f.root)
        _ = DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone)
        XCTAssertEqual(snapshot(f.root), before, "reading it writes nothing")
        try note(f, "Meeting_2026-12-17_16.00.00", "# Another\n")
        let b = DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone)
        XCTAssertNotEqual(a, b)
        try DayPlan.append(objective: "X", day: today, notesDir: f.notes, timeZone: zone, expecting: nil)
        let c = DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone)
        XCTAssertNotEqual(b, c)
        try SpeakerNames(names: ["S0": "Jo Marsh"]).encoded().write(to: SpeakerNames.url(workDir: f.work, base: "Meeting_2026-12-17_16.00.00"))
        XCTAssertNotEqual(c, DayBoard.fingerprint(day: today, notesDir: f.notes, workDir: f.work, timeZone: zone), "a rename of a speaker")
    }

    // "None stated" is how a note says a section is empty: never a session's line, never a task.
    func testPlaceholderLinesAreNeitherGistNorTask() {
        for t in ["None stated.", "none stated", "**None stated**", "N/A", "None.", " - "] {
            XCTAssertTrue(DayBoard.isPlaceholder(t), t)
        }
        for t in ["None of the vendors replied", "Send the quote", "No tasks for Anna until Monday"] {
            XCTAssertFalse(DayBoard.isPlaceholder(t), t)
        }
        let note = "## Summary\n- None stated.\n\n## Decisions\nNone stated.\n\n## Risks\n- The supplier may slip a week.\n"
        XCTAssertEqual(DayBoard.gist(ofNote: note), "The supplier may slip a week.")
        XCTAssertNil(DayBoard.gist(ofNote: "## Summary\nNone stated.\n"))
    }
}
