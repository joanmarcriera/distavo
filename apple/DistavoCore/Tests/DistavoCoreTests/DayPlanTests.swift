import XCTest
@testable import DistavoCore

/// `DayPlan`: today's typed objectives in `notes/days/YYYY-MM-DD.md` (day board, piece 1). Invented text only.
final class DayPlanTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 9) -> Date {
        var c = DateComponents(); c.year = y; c.month = m; c.day = d; c.hour = h
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private var today: Date { date(2026, 12, 17) }          // a Thursday
    private func notesDir() throws -> URL {
        let d = TestTemp.root.appendingPathComponent("distavo-dayplan-\(UUID().uuidString)/notes")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private func dayURL(_ notes: URL, _ day: Date) -> URL { DayPlan.url(day: day, notesDir: notes, timeZone: zone) }
    private func put(_ notes: URL, _ day: Date, _ text: String) throws {
        let url = dayURL(notes, day)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }
    private func bytes(_ url: URL) throws -> Data { try Data(contentsOf: url) }

    // MARK: Where it lives, what a typed line becomes

    func testTheFileIsNotesDaysAndTheDayIsReadInTheGivenZone() throws {
        let notes = try notesDir()
        XCTAssertEqual(dayURL(notes, today).path, notes.appendingPathComponent("days/2026-12-17.md").path)
        // 00:30 in London is still the 16th in New York: the day follows the injected zone.
        let late = date(2026, 12, 17, 0).addingTimeInterval(30 * 60)
        XCTAssertEqual(DayPlan.url(day: late, notesDir: notes, timeZone: TimeZone(identifier: "America/New_York")!).lastPathComponent, "2026-12-16.md")
        XCTAssertEqual(DayPlan.url(day: late, notesDir: notes, timeZone: zone).lastPathComponent, "2026-12-17.md")
    }

    func testATypedLineIsOneCleanLineOfAtMost200Characters() {
        XCTAssertEqual(DayPlan.sanitise("  Ship   the\nboard\tspec "), "Ship the board spec")
        XCTAssertEqual(DayPlan.sanitise("a\u{0007}b\u{202E}c\u{200B}d\u{2028}e"), "abcd e")
        XCTAssertEqual(DayPlan.sanitise("- [ ] Call the bank"), "Call the bank")
        XCTAssertEqual(DayPlan.sanitise("* [x] Call the bank"), "Call the bank")
        XCTAssertEqual(DayPlan.sanitise("[ ] - Call the bank"), "Call the bank")
        XCTAssertEqual(DayPlan.sanitise("1. Call the bank"), "Call the bank")
        XCTAssertEqual(DayPlan.sanitise("3) Call the bank"), "Call the bank")
        XCTAssertEqual(DayPlan.sanitise("2026 plan"), "2026 plan", "a number alone is part of the text")
        let long = String(repeating: "word ", count: 80)
        let cut = DayPlan.sanitise(long)
        XCTAssertNotNil(cut)
        XCTAssertLessThanOrEqual(cut!.count, 200)
        XCTAssertFalse(cut!.contains("…"))
        XCTAssertNil(DayPlan.sanitise("   \n\t "))
        XCTAssertNil(DayPlan.sanitise("- [ ]"))
        XCTAssertNil(DayPlan.sanitise("\u{202E}\u{0001}"))
    }

    // MARK: Writing

    func testTheFirstObjectiveCreatesTheFileWithFrontmatterAndIsListedOnce() throws {
        let notes = try notesDir()
        let before = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertFalse(before.exists)
        XCTAssertTrue(before.objectives.isEmpty)
        let after = try DayPlan.append(objective: "Ship the board spec", day: today, notesDir: notes, timeZone: zone, expecting: before.stamp)
        XCTAssertTrue(after.exists)
        XCTAssertEqual(after.objectives.map(\.title), ["Ship the board spec"])
        XCTAssertFalse(after.objectives[0].isDone)
        let text = try String(contentsOf: dayURL(notes, today), encoding: .utf8)
        XCTAssertEqual(text, "---\ntype: day-plan\ndate: 2026-12-17\n---\n## Objectives\n- [ ] Ship the board spec\n")
        XCTAssertEqual(after.stamp, DayPlan.load(day: today, notesDir: notes, timeZone: zone).stamp)
    }

    func testAnObjectiveGoesAtTheEndOfTheObjectivesSectionAndTheRestIsKeptByteForByte() throws {
        let notes = try notesDir()
        let original = "---\ntype: day-plan\ndate: 2026-12-17\n---\n## Objectives\n- [ ] First\n- [x] Second\n\n## Notes\nMy own words, kept.\n- [ ] A hand-written task\n"
        try put(notes, today, original)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertEqual(loaded.objectives.map(\.title), ["First", "Second", "A hand-written task"])
        _ = try DayPlan.append(objective: "Third", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        let text = try String(contentsOf: dayURL(notes, today), encoding: .utf8)
        XCTAssertEqual(text, "---\ntype: day-plan\ndate: 2026-12-17\n---\n## Objectives\n- [ ] First\n- [x] Second\n- [ ] Third\n\n## Notes\nMy own words, kept.\n- [ ] A hand-written task\n")
    }

    func testAFileWithoutAnObjectivesHeadingGetsOneAtTheEnd() throws {
        let notes = try notesDir()
        try put(notes, today, "# My day\nSome words\n")
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        _ = try DayPlan.append(objective: "Call Anna", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        XCTAssertEqual(try String(contentsOf: dayURL(notes, today), encoding: .utf8), "# My day\nSome words\n\n## Objectives\n- [ ] Call Anna\n")
    }

    func testAFileWithWindowsLineEndingsKeepsThem() throws {
        let notes = try notesDir()
        try put(notes, today, "## Objectives\r\n- [ ] First\r\n")
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        _ = try DayPlan.append(objective: "Second", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        XCTAssertEqual(try String(contentsOf: dayURL(notes, today), encoding: .utf8), "## Objectives\r\n- [ ] First\r\n- [ ] Second\r\n")
    }

    func testTheSameObjectiveTypedTwiceIsAddedOnce() throws {
        let notes = try notesDir()
        var loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        loaded = try DayPlan.append(objective: "Call Anna", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        loaded = try DayPlan.append(objective: "- [ ] call  anna", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        XCTAssertEqual(loaded.objectives.count, 1)
    }

    func testAnEmptyLineWritesNothing() throws {
        let notes = try notesDir()
        XCTAssertThrowsError(try DayPlan.append(objective: " - [ ] ", day: today, notesDir: notes, timeZone: zone, expecting: nil)) {
            XCTAssertEqual($0 as? DayPlanError, .emptyLine)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dayURL(notes, today).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.appendingPathComponent("days").path), "not even the folder")
    }

    // MARK: Outside changes

    func testAFileChangedOutsideBetweenLoadAndWriteIsNotOverwritten() throws {
        let notes = try notesDir()
        let url = dayURL(notes, today)
        try put(notes, today, "## Objectives\n- [ ] First\n")
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: fixed], ofItemAtPath: url.path)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        // Edited outside to a text of the SAME size, with another modification date.
        try "## Objectives\n- [ ] Fixed\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: fixed.addingTimeInterval(60)], ofItemAtPath: url.path)
        let outside = try bytes(url)
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)) {
            XCTAssertEqual($0 as? DayPlanError, .changedOutside)
        }
        XCTAssertEqual(try bytes(url), outside, "nothing was written")
        // After a reload the same write goes through.
        let fresh = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        _ = try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: fresh.stamp)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("- [ ] Mine"))
    }

    func testAFileCreatedOutsideAfterTheLoadFoundNoneIsNotOverwritten() throws {
        let notes = try notesDir()
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertNil(loaded.stamp)
        try put(notes, today, "## Objectives\n- [ ] Written by hand\n")
        let outside = try bytes(dayURL(notes, today))
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: nil)) {
            XCTAssertEqual($0 as? DayPlanError, .changedOutside)
        }
        XCTAssertEqual(try bytes(dayURL(notes, today)), outside)
    }

    func testAFileThatIsNotUTF8IsLeftAlone() throws {
        let notes = try notesDir()
        let url = dayURL(notes, today)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x41, 0x00]).write(to: url)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertFalse(loaded.readable)
        let before = try bytes(url)
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp))
        XCTAssertEqual(try bytes(url), before)
    }

    // MARK: Ticks

    func testATickChangesOneByteAndAnUntickRestoresTheFile() throws {
        let notes = try notesDir()
        let original = "---\ntype: day-plan\ndate: 2026-12-17\n---\n## Objectives\n- [ ] First\n- [ ] Second\n"
        try put(notes, today, original)
        let url = dayURL(notes, today)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        try DayPlan.toggle(item: loaded.objectives[1], to: true)
        let ticked = try bytes(url)
        let was = Array(original.utf8)
        XCTAssertEqual(ticked.count, was.count)
        XCTAssertEqual(zip(ticked, was).filter { $0 != $1 }.count, 1, "exactly one byte differs")
        XCTAssertTrue(String(decoding: ticked, as: UTF8.self).contains("- [ ] First\n- [x] Second"))
        let again = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertTrue(again.objectives[1].isDone)
        XCTAssertEqual(again.objectives[1].id, loaded.objectives[1].id, "the id survives a tick")
        try DayPlan.toggle(item: again.objectives[1], to: false)
        XCTAssertEqual(try bytes(url), Data(original.utf8))
    }

    func testATickOnALineEditedOutsideRefusesAndWritesNothing() throws {
        let notes = try notesDir()
        try put(notes, today, "## Objectives\n- [ ] First\n")
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        try "## Objectives\n- [ ] First, reworded\n".write(to: dayURL(notes, today), atomically: true, encoding: .utf8)
        let outside = try bytes(dayURL(notes, today))
        XCTAssertThrowsError(try DayPlan.toggle(item: loaded.objectives[0], to: true)) {
            XCTAssertEqual($0 as? ActionItemsError, .noteChanged)
        }
        XCTAssertEqual(try bytes(dayURL(notes, today)), outside)
    }

    // MARK: Action Items sees each objective once

    func testActionItemsListsEachOpenObjectiveExactlyOnceNextToAMeetingNote() throws {
        let notes = try notesDir()
        try "# Supplier call\n\n- [ ] Send the quote - owner: Pere\n".write(to: notes.appendingPathComponent("Meeting_2026-12-17_10.00.00.md"), atomically: true, encoding: .utf8)
        var loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        loaded = try DayPlan.append(objective: "Ship the board spec", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        loaded = try DayPlan.append(objective: "Call the bank", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)
        try DayPlan.toggle(item: loaded.objectives[1], to: true)
        let titles = ActionItems.scan(notesDir: notes).flatMap(\.items).map(\.title)
        XCTAssertEqual(titles.sorted(), ["Send the quote", "Ship the board spec"])
        XCTAssertEqual(titles.filter { $0 == "Ship the board spec" }.count, 1)
    }

    // MARK: Yesterday

    func testYesterdaysOpenObjectivesAreOfferedAndDoneOnesAreNot() throws {
        let notes = try notesDir()
        try put(notes, date(2026, 12, 16), "## Objectives\n- [ ] Call the bank\n- [x] Send the deck\n- [ ] Book the room - due: 2026-12-18\n")
        let carry = try XCTUnwrap(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone))
        XCTAssertEqual(carry.items.map(\.title), ["Call the bank", "Book the room"])
        XCTAssertEqual(carry.day, date(2026, 12, 16).startOfDay(zone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dayURL(notes, today).path), "offering writes nothing")
    }

    func testWhatTodayAlreadyHasIsNotOfferedAgain() throws {
        let notes = try notesDir()
        try put(notes, date(2026, 12, 16), "## Objectives\n- [ ] Call the bank\n- [ ] Book the room\n")
        try put(notes, today, "## Objectives\n- [x] call the bank\n")
        XCTAssertEqual(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone)?.items.map(\.title), ["Book the room"])
    }

    func testAMondayLooksBackToTheLastDayWithAFileButNotBeyondAWeek() throws {
        let notes = try notesDir()
        let monday = date(2026, 12, 14)
        try put(notes, date(2026, 12, 11), "## Objectives\n- [ ] Friday's thing\n")      // the Friday before
        XCTAssertEqual(DayPlan.carryOver(to: monday, notesDir: notes, timeZone: zone)?.items.map(\.title), ["Friday's thing"])
        let later = date(2026, 12, 19)                                                    // 8 days after the 11th
        XCTAssertNil(DayPlan.carryOver(to: later, notesDir: notes, timeZone: zone))
        XCTAssertNil(DayPlan.carryOver(to: today, notesDir: try notesDir(), timeZone: zone), "no folder at all")
    }

    func testAddToTodayCopiesTheWholeLineAndMovesYesterdaysSoItIsListedOnce() throws {
        let notes = try notesDir()
        let yesterday = date(2026, 12, 16)
        try put(notes, yesterday, "## Objectives\n- [ ] Book the room - due: 2026-12-18\n- [ ] Call the bank\n")
        let carry = try XCTUnwrap(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone))
        let r = try DayPlan.addToToday(carry.items[0], day: today, notesDir: notes, timeZone: zone, expecting: nil)
        XCTAssertTrue(r.movedOnSource)
        XCTAssertEqual(try String(contentsOf: dayURL(notes, today), encoding: .utf8),
                       "---\ntype: day-plan\ndate: 2026-12-17\n---\n## Objectives\n- [ ] Book the room - due: 2026-12-18\n")
        XCTAssertEqual(try String(contentsOf: dayURL(notes, yesterday), encoding: .utf8),
                       "## Objectives\n- [>] Book the room - due: 2026-12-18\n- [ ] Call the bank\n", "one byte: the box")
        // Action Items lists it once (today's), and the other one is still yesterday's.
        XCTAssertEqual(ActionItems.scan(notesDir: notes).flatMap(\.items).map(\.title).sorted(), ["Book the room", "Call the bank"])
        XCTAssertEqual(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone)?.items.map(\.title), ["Call the bank"])
    }

    func testAddToTodayTwiceAddsItOnce() throws {
        let notes = try notesDir()
        try put(notes, date(2026, 12, 16), "## Objectives\n- [ ] Call the bank\n")
        let item = try XCTUnwrap(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone)?.items.first)
        let first = try DayPlan.addToToday(item, day: today, notesDir: notes, timeZone: zone, expecting: nil)
        XCTAssertThrowsError(try DayPlan.addToToday(item, day: today, notesDir: notes, timeZone: zone, expecting: first.loaded.stamp)) {
            XCTAssertEqual($0 as? ActionItemsError, .noteChanged)
        }
        XCTAssertEqual(DayPlan.load(day: today, notesDir: notes, timeZone: zone).objectives.count, 1)
    }

    func testAddToTodayRefusesWhenYesterdaysLineWasEditedAndWritesNothing() throws {
        let notes = try notesDir()
        let yesterday = date(2026, 12, 16)
        try put(notes, yesterday, "## Objectives\n- [ ] Call the bank\n")
        let item = try XCTUnwrap(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone)?.items.first)
        try put(notes, yesterday, "## Objectives\n- [ ] Call the other bank\n")
        XCTAssertThrowsError(try DayPlan.addToToday(item, day: today, notesDir: notes, timeZone: zone, expecting: nil))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dayURL(notes, today).path))
    }

    func testAddToTodayKeepsTheOffersWhenTodayWasEditedOutside() throws {
        let notes = try notesDir()
        let yesterday = date(2026, 12, 16)
        try put(notes, yesterday, "## Objectives\n- [ ] Call the bank\n")
        let item = try XCTUnwrap(DayPlan.carryOver(to: today, notesDir: notes, timeZone: zone)?.items.first)
        try put(notes, today, "## Objectives\n- [ ] Written meanwhile\n")
        XCTAssertThrowsError(try DayPlan.addToToday(item, day: today, notesDir: notes, timeZone: zone, expecting: nil)) {
            XCTAssertEqual($0 as? DayPlanError, .changedOutside)
        }
        XCTAssertTrue(try String(contentsOf: dayURL(notes, yesterday), encoding: .utf8).contains("- [ ] Call the bank"), "still open yesterday")
    }
}

private extension Date {
    func startOfDay(_ zone: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.startOfDay(for: self)
    }
}
