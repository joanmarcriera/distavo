import XCTest
@testable import DistavoCore

/// Second round on `DayPlan` (review findings of 2026-12-17): symlinked day files, BOM, CRLF, code fences, size cap,
/// the last-moment re-read before the replace, a missing notes folder, and whole-line deduplication. Invented text only.
final class DayPlanReviewTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private var today: Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = 17; c.hour = 9
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private func notesDir() throws -> URL {
        let d = TestTemp.root.appendingPathComponent("distavo-dayplan2-\(UUID().uuidString)/notes")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private func dayURL(_ notes: URL) -> URL { DayPlan.url(day: today, notesDir: notes, timeZone: zone) }
    private func put(_ notes: URL, _ data: Data) throws {
        let url = dayURL(notes)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }
    private func put(_ notes: URL, _ text: String) throws { try put(notes, Data(text.utf8)) }
    @discardableResult
    private func add(_ line: String, _ notes: URL) throws -> DayPlan.Loaded {
        let l = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        return try DayPlan.append(objective: line, day: today, notesDir: notes, timeZone: zone, expecting: l.stamp)
    }
    private func isLink(_ url: URL) -> Bool { (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil }

    // MARK: 1. A symlinked day file stays a link and its target is updated

    func testASymlinkedDayFileIsUpdatedThroughTheLinkAndStaysALink() throws {
        let notes = try notesDir()
        let vault = notes.deletingLastPathComponent().appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let target = vault.appendingPathComponent("plan.md")
        try "## Objectives\n- [ ] First\n".write(to: target, atomically: true, encoding: .utf8)
        let link = dayURL(notes)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertEqual(loaded.objectives.map(\.title), ["First"])
        XCTAssertNotNil(loaded.stamp)
        try add("Second", notes)
        XCTAssertTrue(isLink(link), "the link must survive the write")
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "## Objectives\n- [ ] First\n- [ ] Second\n")
    }

    func testARelativeSymlinkIsFollowedToo() throws {
        let notes = try notesDir()
        let target = notes.deletingLastPathComponent().appendingPathComponent("elsewhere.md")
        try "## Objectives\n".write(to: target, atomically: true, encoding: .utf8)
        let link = dayURL(notes)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../elsewhere.md")
        try add("One", notes)
        XCTAssertTrue(isLink(link))
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("- [ ] One"))
    }

    func testABrokenLinkWritesItsTargetAndStaysALink() throws {
        let notes = try notesDir()
        let vault = notes.deletingLastPathComponent().appendingPathComponent("vault")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        let target = vault.appendingPathComponent("not-yet.md")
        let link = dayURL(notes)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        try add("Fresh", notes)
        XCTAssertTrue(isLink(link))
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("- [ ] Fresh"))
    }

    func testALinkToADirectoryIsRefusedAndNothingChanges() throws {
        let notes = try notesDir()
        let dir = notes.deletingLastPathComponent().appendingPathComponent("somedir")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let link = dayURL(notes)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertFalse(loaded.readable)
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)) {
            guard case .unreadable(let message)? = $0 as? DayPlanError else { return XCTFail("\($0)") }
            XCTAssertFalse(message.isEmpty)
        }
        XCTAssertTrue(isLink(link))
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: dir.path)).isEmpty, "nothing written into the directory")
    }

    // MARK: 3. BOM, CRLF, fences, size

    func testAByteOrderMarkIsKeptOnceAndTheLineGoesInTheSection() throws {
        let notes = try notesDir()
        try put(notes, Data([0xEF, 0xBB, 0xBF]) + Data("## Objectives\n- [ ] First\n".utf8))
        try add("Second", notes)
        let bytes = try Data(contentsOf: dayURL(notes))
        XCTAssertEqual(Array(bytes.prefix(3)), [0xEF, 0xBB, 0xBF])
        XCTAssertNotEqual(Array(bytes.dropFirst(3).prefix(3)), [0xEF, 0xBB, 0xBF], "one mark, not two")
        XCTAssertEqual(String(decoding: bytes.dropFirst(3), as: UTF8.self), "## Objectives\n- [ ] First\n- [ ] Second\n")
    }

    func testAByteOrderMarkFileWithoutAHeadingGetsOneAfterItsText() throws {
        let notes = try notesDir()
        try put(notes, Data([0xEF, 0xBB, 0xBF]) + Data("# My day\n".utf8))
        try add("One", notes)
        let bytes = try Data(contentsOf: dayURL(notes))
        XCTAssertEqual(Array(bytes.prefix(3)), [0xEF, 0xBB, 0xBF])
        XCTAssertEqual(String(decoding: bytes.dropFirst(3), as: UTF8.self), "# My day\n\n## Objectives\n- [ ] One\n")
    }

    func testACRLFFileWithoutAHeadingGainsExactlyOneBlankLine() throws {
        let notes = try notesDir()
        try put(notes, "# Notes\r\n\r\nText\r\n")
        try add("Ship", notes)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), "# Notes\r\n\r\nText\r\n\r\n## Objectives\r\n- [ ] Ship\r\n")
    }

    func testACRLFFileWithNoFinalNewlineStaysCRLF() throws {
        let notes = try notesDir()
        try put(notes, "# Notes\r\nText")
        try add("Ship", notes)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), "# Notes\r\nText\r\n\r\n## Objectives\r\n- [ ] Ship\r\n")
    }

    func testAHeadingInsideACodeFenceIsNotTheObjectivesSection() throws {
        let notes = try notesDir()
        let original = "# Notes\n```\n## Objectives\n- [ ] only an example\n```\n"
        try put(notes, original)
        try add("Real one", notes)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), original + "\n## Objectives\n- [ ] Real one\n")
    }

    func testAHeadingInsideAFenceDoesNotEndTheRealSection() throws {
        let notes = try notesDir()
        try put(notes, "## Objectives\n- [ ] A\n```\n## not a heading\n```\n- [ ] B\n\n## Later\n")
        try add("C", notes)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8),
                       "## Objectives\n- [ ] A\n```\n## not a heading\n```\n- [ ] B\n- [ ] C\n\n## Later\n")
    }

    func testAFileOverTheNoteSizeCapIsShownAsUnreadableAndNeverWritten() throws {
        let notes = try notesDir()
        let big = Data(repeating: 0x61, count: ActionItems.maxNoteBytes + 1)
        try put(notes, big)
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertTrue(loaded.exists)
        XCTAssertFalse(loaded.readable)
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp))
        XCTAssertEqual(try Data(contentsOf: dayURL(notes)), big)
    }

    // MARK: 4. The last-moment re-read

    func testAChangeBetweenTheReadAndTheReplaceIsRefusedAndKept() throws {
        let notes = try notesDir()
        try put(notes, "## Objectives\n- [ ] First\n")
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        let url = dayURL(notes)
        // The hook runs after the new text is computed and before the replace; the edit keeps size and date.
        DayPlan.beforeReplace = {
            let h = try? FileHandle(forUpdating: url)
            try? h?.seek(toOffset: 20); try? h?.write(contentsOf: Data("Z".utf8)); try? h?.close()
        }
        defer { DayPlan.beforeReplace = nil }
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)) {
            XCTAssertEqual($0 as? DayPlanError, .changedOutside)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "## Objectives\n- [ ] Zirst\n", "the outside edit survives")
    }

    func testAFileCreatedBetweenTheCheckAndTheCreationIsKept() throws {
        let notes = try notesDir()
        let url = dayURL(notes)
        DayPlan.beforeReplace = { try? "## Objectives\n- [ ] By hand\n".write(to: url, atomically: true, encoding: .utf8) }
        defer { DayPlan.beforeReplace = nil }
        let loaded = DayPlan.load(day: today, notesDir: notes, timeZone: zone)
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: loaded.stamp)) {
            XCTAssertEqual($0 as? DayPlanError, .changedOutside)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "## Objectives\n- [ ] By hand\n")
    }

    func testATickInTheActionItemsWindowWaitsForTheBoardsLock() throws {
        let notes = try notesDir()
        try put(notes, "## Objectives\n- [ ] First\n")
        let item = try XCTUnwrap(DayPlan.load(day: today, notesDir: notes, timeZone: zone).objectives.first)
        let done = expectation(description: "the tick returned")
        DayPlan.lock.lock()
        DispatchQueue.global().async { try? ActionItems.toggle(item: item, to: true); done.fulfill() }
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), "## Objectives\n- [ ] First\n", "still waiting for the lock")
        DayPlan.lock.unlock()
        wait(for: [done], timeout: 5)
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), "## Objectives\n- [x] First\n")
    }

    func testTheBoardsOwnTickStillWorksUnderItsLock() throws {
        let notes = try notesDir()
        try put(notes, "## Objectives\n- [ ] First\n")
        let item = try XCTUnwrap(DayPlan.load(day: today, notesDir: notes, timeZone: zone).objectives.first)
        try DayPlan.toggle(item: item, to: true)   // takes the lock, then ActionItems.toggle takes it again
        XCTAssertEqual(try String(contentsOf: dayURL(notes), encoding: .utf8), "## Objectives\n- [x] First\n")
    }

    // MARK: 6. A missing notes folder is not recreated

    func testAMissingNotesFolderIsRefusedAndNothingIsCreated() throws {
        let root = TestTemp.root.appendingPathComponent("distavo-dayplan2-gone-\(UUID().uuidString)")
        let notes = root.appendingPathComponent("notes")
        XCTAssertThrowsError(try DayPlan.append(objective: "Mine", day: today, notesDir: notes, timeZone: zone, expecting: nil)) {
            guard case .unreadable? = $0 as? DayPlanError else { return XCTFail("\($0)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: notes.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }

    func testOnlyTheDaysFolderIsCreatedUnderAnExistingNotesFolder() throws {
        let notes = try notesDir()
        try add("Mine", notes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: notes.path), ["days"])
    }

    // MARK: 7. Deduplication compares the whole typed line

    func testALineWithAnotherDueDateIsNotTheSameObjective() throws {
        let notes = try notesDir()
        try add("Call Ana", notes)
        let after = try add("Call Ana due: Fri", notes)
        XCTAssertEqual(after.objectives.count, 2)
        let again = try add("call  ana DUE: fri", notes)
        XCTAssertEqual(again.objectives.count, 2, "the same whole line, in other case and spacing, is still added once")
    }

    func testALineWithAnOwnerIsNotTheSameAsTheLineWithout() throws {
        let notes = try notesDir()
        try put(notes, "## Objectives\n- [ ] Call Ana - owner: Pere\n")
        XCTAssertEqual(try add("Call Ana", notes).objectives.count, 2)
        XCTAssertEqual(try add("Call Ana - owner: Pere", notes).objectives.count, 2)
    }
}
