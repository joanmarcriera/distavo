import XCTest
@testable import DistavoCore

/// `VaultDailyPage` (header = the rule): the marked block of `Distavo <date>.md` in the vault.
final class VaultDailyPageTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/London")!
    private let start = VaultDailyPage.startMarker
    private let end = VaultDailyPage.endMarker

    // MARK: helpers

    private struct Env { var root: URL; var work: URL; var vault: URL; var folder: URL }

    private func env(subfolder: String = "Meetings") throws -> Env {
        let root = TestTemp.root.appendingPathComponent("distavo-daily-\(UUID().uuidString)")
        let fm = FileManager.default
        let work = root.appendingPathComponent("work"), vault = root.appendingPathComponent("vault")
        let folder = subfolder.isEmpty ? vault : vault.appendingPathComponent(subfolder)
        for d in [work, folder] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        return Env(root: root, work: work, vault: vault, folder: folder)
    }

    private func config(_ e: Env, on: Bool = true, subfolder: String = "Meetings") -> NotesConfig {
        NotesConfig(vaultDir: e.vault.path, vaultSubfolder: subfolder, vaultDailyPage: on)
    }

    /// An exported note: the vault copy plus its `.vault.json`.
    @discardableResult
    private func export(_ e: Env, base: String, file: String, text: String) throws -> URL {
        let url = e.folder.appendingPathComponent(file)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(VaultExport.Record(file: file, hash: VaultExport.hash(text)))
            .write(to: VaultExport.recordURL(workDir: e.work, base: base))
        return url
    }

    private func note(title: String, highlight: String? = nil, tasks: [String] = []) -> String {
        var t = "---\ndate: 2026-12-18\ntitle: \(NoteFrontmatter.scalar(title))\n---\n# \(title)\n\n"
        if let highlight { t += "## Highlights\n- \(highlight)\n\n" }
        if !tasks.isEmpty { t += "## Tasks\n" + tasks.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n" }
        return t
    }

    private func page(_ e: Env, _ day: String = "2026-12-18") -> URL { e.folder.appendingPathComponent("Distavo \(day).md") }
    private func text(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    private func count(_ needle: String, in s: String) -> Int { s.components(separatedBy: needle).count - 1 }

    private func entry(_ hour: Int, _ minute: Int, file: String, title: String = "T", highlight: String? = nil,
                       tasks: [VaultDailyPage.TaskLine] = []) -> VaultDailyPage.Entry {
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let d = c.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: hour, minute: minute))!
        return .init(start: d, base: file, file: file, title: title, highlight: highlight, tasks: tasks)
    }

    // MARK: block (pure)

    func testOneLinePerMeetingOldestFirstWithLinkTitleAndHighlight() {
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz, entries: [
            entry(14, 5, file: "2026-12-18 Budget.md", title: "Budget review", highlight: "Agreed the cap."),
            entry(9, 30, file: "2026-12-18 Standup.md", title: "Standup")])
        let lines = block.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, start); XCTAssertEqual(lines.last, end)
        let meetings = lines.filter { $0.hasPrefix("- ") }
        XCTAssertEqual(meetings.count, 2)
        XCTAssertTrue(meetings[0].hasPrefix("- 09:30 [[2026-12-18 Standup]]"), meetings[0])
        XCTAssertTrue(meetings[1].hasPrefix("- 14:05 [[2026-12-18 Budget]]"), meetings[1])
        XCTAssertTrue(meetings[1].contains("Budget review"), "the title is shown when the link does not carry it")
        XCTAssertTrue(meetings[1].contains("Agreed the cap."))
    }

    func testTheTitleIsNotRepeatedWhenTheLinkAlreadySaysIt() {
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz,
                                         entries: [entry(9, 0, file: "2026-12-18 Standup.md", title: "Standup")])
        let line = block.components(separatedBy: "\n").first { $0.hasPrefix("- 09:00") }!
        XCTAssertEqual(line, "- 09:00 [[2026-12-18 Standup]]")
    }

    func testOpenTasksArePlainLinesEndingWithTheNoteLinkAndNeverCheckboxes() {
        let tasks = [VaultDailyPage.TaskLine(title: "Send the deck", owner: "Ana", due: "2026-12-20"),
                     VaultDailyPage.TaskLine(title: "Book a room", owner: nil, due: nil)]
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz,
                                         entries: [entry(9, 0, file: "2026-12-18 Standup.md", tasks: tasks)])
        XCTAssertTrue(block.contains("- Send the deck (Ana, due 2026-12-20) [[2026-12-18 Standup]]"), block)
        XCTAssertTrue(block.contains("- Book a room [[2026-12-18 Standup]]"), block)
        XCTAssertEqual(ActionItems.parse(block).count, 0, "Action Items and Obsidian queries must not see these as tasks")
    }

    func testNoTasksNoOpenTasksSection() {
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz, entries: [entry(9, 0, file: "a.md")])
        XCTAssertFalse(block.contains("Open tasks"))
    }

    func testHostileTextCannotBreakTheBlockTheLinksOrBecomeATask() {
        let evil = "A]] [[Other|alias]] #tag ^id <!-- distavo:day:end --> %% $$ \n- [ ] injected\r\n## Heading ![[embed]]"
        let tasks = [VaultDailyPage.TaskLine(title: "[ ] " + evil, owner: "[x] Bob|", due: nil),
                     VaultDailyPage.TaskLine(title: "- [ ] second", owner: nil, due: nil)]
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz, entries: [
            entry(9, 0, file: "2026-12-18 One.md", title: evil, highlight: evil, tasks: tasks),
            entry(10, 0, file: "2026-12-18 Two.md", title: evil, highlight: evil)])
        XCTAssertEqual(count(start, in: block), 1)
        XCTAssertEqual(count(end, in: block), 1)
        XCTAssertEqual(ActionItems.parse(block).count, 0)
        // Every "[[" is one of OUR links: two meetings + two task lines.
        XCTAssertEqual(count("[[", in: block), 4, block)
        XCTAssertEqual(count("]]", in: block), 4)
        XCTAssertFalse(block.contains("|"), block)
        for line in block.components(separatedBy: "\n") where line.hasPrefix("- ") {
            XCTAssertFalse(line.contains("\r"))
        }
        // No injected heading or line start of its own: every non-marker line is ours.
        let lines = block.components(separatedBy: "\n")
        XCTAssertTrue(lines.allSatisfy { $0 == start || $0 == end || $0.isEmpty || $0.hasPrefix("- ") || $0.hasPrefix("# ") || $0.hasPrefix("## ") }, block)
        XCTAssertEqual(lines.filter { $0.hasPrefix("## ") }.count, 2, "only Meetings and Open tasks")
        XCTAssertFalse(block.contains("%%")); XCTAssertFalse(block.contains("$$"))
    }

    func testSanitiseShortensByCharacterWithoutSplittingAnEmoji() {
        let s = VaultDailyPage.sanitise(String(repeating: "👩🏽‍💻", count: 300), limit: 160)
        XCTAssertEqual(s.count, 161)
        XCTAssertTrue(s.hasSuffix("…"))
        XCTAssertEqual(VaultDailyPage.sanitise("  a \t b\n\nc  ", limit: 160), "a b c")
        XCTAssertEqual(VaultDailyPage.sanitise("\u{0}\u{202E}x\u{200B}", limit: 160), "x")
    }

    func testHighlightIsTheFirstLineUnderHighlightsOrSummary() {
        XCTAssertEqual(VaultDailyPage.highlight(in: note(title: "T", highlight: "The **first** point.")), "The **first** point.")
        XCTAssertEqual(VaultDailyPage.highlight(in: "# T\n\n## Resum\n\n1. Es va decidir X.\n- altre\n"), "Es va decidir X.")
        XCTAssertEqual(VaultDailyPage.highlight(in: "# T\n\n## Summary\n> [!warning] Check this note\n\nThe plan holds.\n"), "The plan holds.")
        XCTAssertNil(VaultDailyPage.highlight(in: "# T\n\n## Tasks\n- [ ] x\n"))
        XCTAssertNil(VaultDailyPage.highlight(in: "# T\n\n## Highlights\n\n## Tasks\n- [ ] x\n"), "the next heading ends the section")
        let long = VaultDailyPage.highlight(in: "## Highlights\n- " + String(repeating: "word ", count: 80))!
        XCTAssertLessThanOrEqual(long.count, 161)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    // MARK: splice (pure)

    func testANewPageHoldsOnlyTheBlock() {
        let b = "\(start)\nx\n\(end)"
        XCTAssertEqual(VaultDailyPage.splice(existing: nil, block: b), .write(b + "\n"))
    }

    func testReplacesOnlyBetweenTheMarkersAndKeepsEverythingElseByteForByte() {
        let before = "\u{FEFF}Mine ☕ é\r\n\r\n- own line\r\n"
        let after = "\r\n\r\n## Notes after\r\n  trailing  \r\nno final newline"
        let old = "\(start)\r\nold\r\n\(end)"
        let new = "\(start)\nnew\n\(end)"
        guard case .write(let out) = VaultDailyPage.splice(existing: before + old + after, block: new) else { return XCTFail() }
        XCTAssertEqual(out, before + "\(start)\r\nnew\r\n\(end)" + after, "CRLF pages stay CRLF")
        XCTAssertEqual(VaultDailyPage.splice(existing: out, block: new), .unchanged)
    }

    func testAPageWithoutMarkersGetsTheBlockAppendedNeverReplaced() {
        let mine = "# My day\nthoughts"
        guard case .write(let out) = VaultDailyPage.splice(existing: mine, block: "\(start)\nx\n\(end)") else { return XCTFail() }
        XCTAssertEqual(out, mine + "\n\n\(start)\nx\n\(end)\n")
        guard case .write(let out2) = VaultDailyPage.splice(existing: "", block: "\(start)\nx\n\(end)") else { return XCTFail() }
        XCTAssertEqual(out2, "\(start)\nx\n\(end)\n")
    }

    func testDamagedMarkersAreRefusedNotGuessed() {
        let b = "\(start)\nx\n\(end)"
        for bad in ["\(start)\nno end", "\(end)\nonly end", "\(end)\n\(start)\n", "\(start)\na\n\(start)\nb\n\(end)",
                    "\(start)\na\n\(end)\n\(start)\nb\n\(end)"] {
            guard case .refused = VaultDailyPage.splice(existing: bad, block: b) else { return XCTFail(bad) }
        }
    }

    // MARK: update (file system)

    func testBuildsTheDayFromThatDaysExportsOldestFirstAndLeavesOtherDaysOut() throws {
        let e = try env()
        try export(e, base: "Meeting 2026-12-18 14.05.00", file: "2026-12-18 Budget.md",
                   text: note(title: "Budget review", highlight: "Cap agreed.", tasks: ["Send figures"]))
        try export(e, base: "Meeting 2026-12-18 09.30.00", file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try export(e, base: "Meeting 2026-12-17 16.00.00", file: "2026-12-17 Other.md", text: note(title: "Other"))
        let out = VaultDailyPage.update(base: "Meeting 2026-12-18 14.05.00", notes: config(e), workDir: e.work, timeZone: tz)
        XCTAssertEqual(out, .written(page(e)))
        let t = try text(page(e))
        XCTAssertLessThan(t.range(of: "[[2026-12-18 Standup]]")!.lowerBound, t.range(of: "[[2026-12-18 Budget]]")!.lowerBound)
        XCTAssertFalse(t.contains("Other"))
        XCTAssertTrue(t.contains("- Send figures [[2026-12-18 Budget]]"))
        XCTAssertEqual(ActionItems.parse(t).count, 0)
        // The other day gets its own page when its own note is exported.
        XCTAssertEqual(VaultDailyPage.update(base: "Meeting 2026-12-17 16.00.00", notes: config(e), workDir: e.work, timeZone: tz),
                       .written(page(e, "2026-12-17")))
        // Same input again: byte-identical and not rewritten at all.
        let old = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: page(e).path)
        let before = try Data(contentsOf: page(e))
        XCTAssertEqual(VaultDailyPage.update(base: "Meeting 2026-12-18 09.30.00", notes: config(e), workDir: e.work, timeZone: tz),
                       .unchanged(page(e)))
        XCTAssertEqual(try Data(contentsOf: page(e)), before)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: page(e).path)[.modificationDate] as? Date, old)
    }

    func testTheMeetingsDayDecidesNotTheVaultFilesDatePrefix() throws {
        let e = try env()
        // A 23:30 meeting processed after midnight: the vault copy is named for the 19th, the meeting was the 18th.
        try export(e, base: "Meeting 2026-12-18 23.30.00", file: "2026-12-19 Late call.md", text: note(title: "Late call"))
        XCTAssertEqual(VaultDailyPage.update(base: "Meeting 2026-12-18 23.30.00", notes: config(e), workDir: e.work, timeZone: tz),
                       .written(page(e, "2026-12-18")))
        XCTAssertTrue(try text(page(e)).contains("- 23:30 [[2026-12-19 Late call]]"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: page(e, "2026-12-19").path))
    }

    func testACalendarMatchMovesTheMeetingToTheEventsStart() throws {
        let e = try env()
        try export(e, base: "dropped call", file: "2026-12-18 Call.md", text: note(title: "Call"))
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let s = c.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 11, minute: 15))!
        try CalendarMatchStore.save(CalendarMatch(title: "Call", start: s, end: s.addingTimeInterval(1800), recordingStart: s),
                                    workDir: e.work, base: "dropped call")
        XCTAssertEqual(VaultDailyPage.update(base: "dropped call", notes: config(e), workDir: e.work, timeZone: tz),
                       .written(page(e, "2026-12-10")))
        XCTAssertTrue(try text(page(e, "2026-12-10")).contains("- 11:15 [[2026-12-18 Call]]"))
    }

    func testARegeneratedCopyOrATickInTheVaultRefreshesItsLine() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        let url = try export(e, base: base, file: "2026-12-18 Standup.md",
                             text: note(title: "Standup", highlight: "First version.", tasks: ["Call Ana", "Book room"]))
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        XCTAssertTrue(try text(page(e)).contains("First version."))
        // The owner ticks one in Obsidian; the copy is re-exported with a new highlight.
        try note(title: "Standup", highlight: "Second version.", tasks: ["Book room"])
            .write(to: url, atomically: true, encoding: .utf8)
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        let t = try text(page(e))
        XCTAssertTrue(t.contains("Second version.")); XCTAssertFalse(t.contains("First version."))
        XCTAssertFalse(t.contains("Call Ana")); XCTAssertTrue(t.contains("Book room"))
        XCTAssertEqual(count(start, in: t), 1)
    }

    func testWhatTheOwnerWroteOutsideTheBlockSurvivesEveryRebuild() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        let mine = "My morning pages ☕\n\n"
        try (mine + text(page(e)) + "\nWrite-up after the block.\r\n").write(to: page(e), atomically: true, encoding: .utf8)
        try export(e, base: "Meeting 2026-12-18 11.00.00", file: "2026-12-18 Second.md", text: note(title: "Second"))
        _ = VaultDailyPage.update(base: "Meeting 2026-12-18 11.00.00", notes: config(e), workDir: e.work, timeZone: tz)
        let t = try text(page(e))
        XCTAssertTrue(t.hasPrefix(mine)); XCTAssertTrue(t.hasSuffix("\nWrite-up after the block.\r\n"))
        XCTAssertTrue(t.contains("[[2026-12-18 Second]]"))
    }

    func testAnExistingPageWithoutMarkersIsAppendedToAndDamagedMarkersAreLeftAlone() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try "# Mine\nkeep this".write(to: page(e), atomically: true, encoding: .utf8)
        XCTAssertEqual(VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz), .written(page(e)))
        XCTAssertTrue(try text(page(e)).hasPrefix("# Mine\nkeep this\n\n\(start)\n"))
        let damaged = "x\n\(start)\nbroken, no end\n"
        try damaged.write(to: page(e), atomically: true, encoding: .utf8)
        guard case .skipped(let why) = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertTrue(why.contains("marker"), why)
        XCTAssertEqual(try text(page(e)), damaged)
    }

    func testAPageThatIsNotTextIsNeverTouched() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        let bytes = Data([0xFF, 0xFE, 0x00, 0x41])
        try bytes.write(to: page(e))
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf: page(e)), bytes)
    }

    func testAPageChangedBetweenReadAndWriteIsNotOverwritten() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try "start of the day\n".write(to: page(e), atomically: true, encoding: .utf8)
        var fired = 0
        VaultDailyPage.beforeReplace = {
            fired += 1
            if fired == 1 { try? "start of the day\nTyped just now\n".write(to: self.page(e), atomically: true, encoding: .utf8) }
        }
        defer { VaultDailyPage.beforeReplace = nil }
        XCTAssertEqual(VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz), .written(page(e)))
        let t = try text(page(e))
        XCTAssertTrue(t.contains("Typed just now"), "the owner's edit is merged, not lost")
        XCTAssertTrue(t.contains("[[2026-12-18 Standup]]"))
        XCTAssertEqual(fired, 2)
    }

    func testAPageThatKeepsChangingIsLeftAsTheOwnerHasIt() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try "v0\n".write(to: page(e), atomically: true, encoding: .utf8)
        var n = 0
        VaultDailyPage.beforeReplace = { n += 1; try? "v\(n)\n".write(to: self.page(e), atomically: true, encoding: .utf8) }
        defer { VaultDailyPage.beforeReplace = nil }
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertEqual(try text(page(e)), "v\(n)\n")
    }

    func testOffWritesReadsAndChangesNothing() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        let copy = try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        let record = try Data(contentsOf: VaultExport.recordURL(workDir: e.work, base: base))
        let workBefore = try FileManager.default.contentsOfDirectory(atPath: e.work.path).sorted()
        for cfg in [config(e, on: false), NotesConfig(vaultDir: "", vaultDailyPage: true)] {
            XCTAssertEqual(VaultDailyPage.update(base: base, notes: cfg, workDir: e.work, timeZone: tz), .disabled)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: e.folder.path), [copy.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: VaultExport.recordURL(workDir: e.work, base: base)), record)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: e.work.path).sorted(), workBefore)
    }

    func testTheExportItselfIsByteIdenticalWithTheKeyOffOrOn() throws {
        // The page is a separate step: VaultExport.export never looks at the key.
        func run(_ on: Bool) throws -> (files: [String], copy: Data, record: VaultExport.Record) {
            let e = try env()
            let noteURL = e.root.appendingPathComponent("demo.md")
            try note(title: "Roadmap", tasks: ["x"]).write(to: noteURL, atomically: true, encoding: .utf8)
            var n = config(e, on: on); n.vaultSubfolder = "Meetings"
            _ = VaultExport.export(note: noteURL, base: "demo", notes: n, workDir: e.work)
            return (try FileManager.default.contentsOfDirectory(atPath: e.folder.path).sorted(),
                    try Data(contentsOf: e.folder.appendingPathComponent("2026-12-18 Roadmap.md")),
                    try JSONDecoder().decode(VaultExport.Record.self,
                                             from: Data(contentsOf: VaultExport.recordURL(workDir: e.work, base: "demo"))))
        }
        let off = try run(false), on = try run(true)
        XCTAssertEqual(off.files, ["2026-12-18 Roadmap.md"])
        XCTAssertEqual(off.files, on.files); XCTAssertEqual(off.copy, on.copy); XCTAssertEqual(off.record, on.record)
    }

    func testVariantsMissingCopiesAndUnsafeRecordsAreSkipped() throws {
        let e = try env()
        XCTAssertEqual(VaultDailyPage.update(base: "Meeting 2026-12-18 09.30.00@big", notes: config(e), workDir: e.work, timeZone: tz),
                       .skipped("a variant run is not listed"))
        // No record at all.
        guard case .skipped = VaultDailyPage.update(base: "Meeting 2026-12-18 09.30.00", notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        // A record whose file is gone, one pointing outside the folder, one with a link-breaking name.
        for (i, file) in ["gone.md", "../escape.md", "a]] b.md"].enumerated() {
            let base = "Meeting 2026-12-18 1\(i).00.00"
            try JSONEncoder().encode(VaultExport.Record(file: file, hash: "x")).write(to: VaultExport.recordURL(workDir: e.work, base: base))
            guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail(file) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: page(e).path))
    }

    func testARecordInAnotherSubfolderIsNotListed() throws {
        let e = try env()
        try export(e, base: "Meeting 2026-12-18 09.30.00", file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try export(e, base: "Meeting 2026-12-18 11.00.00", file: "2026-12-18 Second.md", text: note(title: "Second"))
        try FileManager.default.removeItem(at: e.folder.appendingPathComponent("2026-12-18 Standup.md"))   // moved away in Obsidian
        _ = VaultDailyPage.update(base: "Meeting 2026-12-18 11.00.00", notes: config(e), workDir: e.work, timeZone: tz)
        let t = try text(page(e))
        XCTAssertFalse(t.contains("Standup")); XCTAssertTrue(t.contains("Second"))
    }

    func testTheDailyPageNeverListsItselfAndNeverTakesANotesFileName() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        // A note whose export name IS the page name (empty frontmatter date, title "Distavo 2026-12-18").
        let collide = "Meeting 2026-12-18 12.00.00"
        try export(e, base: collide, file: "Distavo 2026-12-18.md", text: "# not a page\n")
        let pageBytes = try Data(contentsOf: page(e))
        guard case .skipped(let why) = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertTrue(why.contains("Distavo 2026-12-18"), why)
        XCTAssertEqual(try Data(contentsOf: page(e)), pageBytes)
    }

    func testThePageNamePatternIsNeverAMeetingNoteName() {
        XCTAssertEqual(VaultDailyPage.pageName(day: "2026-12-18"), "Distavo 2026-12-18.md")
        // Exports are "<date> <title>.md": they start with a digit unless the frontmatter date is empty.
        XCTAssertEqual(VaultExport.fileName(date: "2026-12-18", title: "Distavo 2026-12-18", base: "x"), "2026-12-18 Distavo 2026-12-18.md")
    }

    func testAPageInTheVaultRootWorksWithoutASubfolder() throws {
        let e = try env(subfolder: "")
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        XCTAssertEqual(VaultDailyPage.update(base: base, notes: config(e, subfolder: ""), workDir: e.work, timeZone: tz),
                       .written(e.vault.appendingPathComponent("Distavo 2026-12-18.md")))
    }

    func testAMissingVaultFolderIsASkipNotAFolder() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        try FileManager.default.removeItem(at: e.vault)
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.vault.path))
    }

    func testAHostileTitleInARealNoteStillGivesOneWellFormedBlock() throws {
        let e = try env()
        let base = "Meeting 2026-12-18 09.30.00"
        let evil = "x <!-- distavo:day:end --> ]] [[y|z]] #t"
        try export(e, base: base, file: "2026-12-18 Safe.md",
                   text: note(title: evil, highlight: evil, tasks: ["- [ ] " + evil]))
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        let t = try text(page(e))
        XCTAssertEqual(count(start, in: t), 1); XCTAssertEqual(count(end, in: t), 1)
        XCTAssertEqual(ActionItems.parse(t).count, 0)
        XCTAssertEqual(count("[[", in: t), 2)
    }

    // MARK: the page path never leads outside the export folder

    private func exported(_ e: Env) throws -> String {
        let base = "Meeting 2026-12-18 09.30.00"
        try export(e, base: base, file: "2026-12-18 Standup.md", text: note(title: "Standup"))
        return base
    }

    func testALinkPointingOutsideTheVaultIsRefusedAndItsTargetUntouched() throws {
        let e = try env()
        let base = try exported(e)
        let outside = e.root.appendingPathComponent("outside.md")
        try "precious\n".write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: outside)
        let before = try Data(contentsOf: outside)
        var fired = 0
        VaultDailyPage.beforeReplace = { fired += 1 }
        defer { VaultDailyPage.beforeReplace = nil }
        guard case .skipped(let why) = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertTrue(why.contains("outside"), why)
        XCTAssertEqual(try Data(contentsOf: outside), before)
        XCTAssertEqual(fired, 0, "nothing was even computed for the write")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: page(e).path), outside.path)
    }

    func testALinkToAFileInAnotherFolderOfTheVaultIsRefusedToo() throws {
        let e = try env()
        let base = try exported(e)
        let sibling = e.vault.appendingPathComponent("Other/day.md")
        try FileManager.default.createDirectory(at: sibling.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: sibling, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: sibling)
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertEqual(try text(sibling), "x")
    }

    func testALinkThatStaysInsideTheExportFolderIsFollowedAndStaysALink() throws {
        let e = try env()
        let base = try exported(e)
        let real = e.folder.appendingPathComponent("Days/real.md")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "mine\n".write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: real)
        XCTAssertEqual(VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz), .written(page(e)))
        XCTAssertTrue(try text(real).hasPrefix("mine\n\n\(start)\n"))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: page(e).path))
    }

    func testTheComparisonIsByPathComponentNotByStringPrefix() throws {
        let e = try env()
        let base = try exported(e)
        // "<folder>-evil" starts with the folder's path as a STRING but is not inside it.
        let evil = e.vault.appendingPathComponent("Meetings-evil/day.md")
        try FileManager.default.createDirectory(at: evil.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: evil, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: evil)
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertEqual(try text(evil), "x")
    }

    func testABrokenLinkAndADirectoryAreRefused() throws {
        let e = try env()
        let base = try exported(e)
        try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: e.folder.appendingPathComponent("nowhere.md"))
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.folder.appendingPathComponent("nowhere.md").path))
        try FileManager.default.removeItem(at: page(e))
        try FileManager.default.createDirectory(at: page(e), withIntermediateDirectories: true)
        guard case .skipped(let why) = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertTrue(why.contains("folder") || why.contains("directory"), why)
    }

    func testDotDotInTheSubfolderSettingCannotLeaveTheVault() throws {
        let e = try env(subfolder: "")
        let base = "Meeting 2026-12-18 09.30.00"
        // The subfolder setting climbs; its components are dropped, so everything stays in the vault.
        let cfg = config(e, subfolder: "../../escape/../Meetings")
        let folder = VaultDailyPage.exportFolder(cfg)
        XCTAssertEqual(folder.standardizedFileURL.path, e.vault.appendingPathComponent("escape/Meetings").standardizedFileURL.path)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("2026-12-18 Standup.md")
        try note(title: "Standup").write(to: url, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(VaultExport.Record(file: "2026-12-18 Standup.md", hash: "x"))
            .write(to: VaultExport.recordURL(workDir: e.work, base: base))
        guard case .written(let written) = VaultDailyPage.update(base: base, notes: cfg, workDir: e.work, timeZone: tz) else { return XCTFail() }
        XCTAssertTrue(written.standardizedFileURL.path.hasPrefix(e.vault.standardizedFileURL.path + "/"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.root.appendingPathComponent("escape").path))
    }

    func testContainmentIsDecidedOnComponents() {
        let f = URL(fileURLWithPath: "/v/Meetings")
        XCTAssertTrue(VaultDailyPage.isInside(URL(fileURLWithPath: "/v/Meetings/a.md"), folder: f))
        XCTAssertTrue(VaultDailyPage.isInside(URL(fileURLWithPath: "/v/Meetings/x/a.md"), folder: f))
        XCTAssertFalse(VaultDailyPage.isInside(URL(fileURLWithPath: "/v/Meetings"), folder: f))
        XCTAssertFalse(VaultDailyPage.isInside(URL(fileURLWithPath: "/v/Meetings-evil/a.md"), folder: f))
        XCTAssertFalse(VaultDailyPage.isInside(URL(fileURLWithPath: "/v/a.md"), folder: f))
    }

    // MARK: fix round (review of lane/next-1.25)

    private func rawPage(_ e: Env, _ bytes: Data) throws { try bytes.write(to: page(e)) }

    func testAByteOrderMarkSurvivesTheRewriteOnDisk() throws {
        let e = try env()
        let base = try exported(e)
        let mine = Data([0xEF, 0xBB, 0xBF]) + Data("# Mine ☕\n\nkeep\n".utf8)
        try rawPage(e, mine)
        XCTAssertEqual(VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz), .written(page(e)))
        let first = try Data(contentsOf: page(e))
        XCTAssertEqual(Data(first.prefix(mine.count)), mine, "the BOM and the owner's text are byte for byte")
        // A rebuild (replacing the block) keeps it too.
        try export(e, base: "Meeting 2026-12-18 11.00.00", file: "2026-12-18 Second.md", text: note(title: "Second"))
        _ = VaultDailyPage.update(base: "Meeting 2026-12-18 11.00.00", notes: config(e), workDir: e.work, timeZone: tz)
        let second = try Data(contentsOf: page(e))
        XCTAssertEqual(Data(second.prefix(mine.count)), mine)
        XCTAssertEqual(second.prefix(3), Data([0xEF, 0xBB, 0xBF]))
    }

    func testACrlfPageStaysCrlfOnDiskAndBytesOutsideTheBlockAreIdentical() throws {
        let e = try env()
        let base = try exported(e)
        let before = "Mine\r\n\r\n- own\r\n"
        try rawPage(e, Data(before.utf8))
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        let a = try Data(contentsOf: page(e))
        XCTAssertEqual(Data(a.prefix(before.utf8.count)), Data(before.utf8))
        XCTAssertFalse(String(decoding: a, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "").contains("\n"), "no bare LF")
        let after = "\r\nWrite-up after.\r\nno final newline"
        try (a + Data(after.utf8)).write(to: page(e))
        try export(e, base: "Meeting 2026-12-18 11.00.00", file: "2026-12-18 Second.md", text: note(title: "Second"))
        _ = VaultDailyPage.update(base: "Meeting 2026-12-18 11.00.00", notes: config(e), workDir: e.work, timeZone: tz)
        let b = try Data(contentsOf: page(e))
        XCTAssertEqual(Data(b.prefix(before.utf8.count)), Data(before.utf8))
        XCTAssertEqual(Data(b.suffix(after.utf8.count)), Data(after.utf8))
        XCTAssertFalse(String(decoding: b, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "").contains("\n"))
        XCTAssertTrue(String(decoding: b, as: UTF8.self).contains("[[2026-12-18 Second]]"))
    }

    func testTwoExportsFinishingTogetherNeverLoseAMeetingLine() throws {
        let e = try env()
        let a = "Meeting 2026-12-18 09.30.00", b = "Meeting 2026-12-18 11.00.00"
        try export(e, base: a, file: "2026-12-18 First.md", text: note(title: "First"))
        let inner = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        VaultDailyPage.afterCollect = {
            VaultDailyPage.afterCollect = nil
            // While the first update holds what it collected, the second export lands and its update starts.
            try? self.export(e, base: b, file: "2026-12-18 Second.md", text: self.note(title: "Second"))
            DispatchQueue.global().async {
                _ = VaultDailyPage.update(base: b, notes: self.config(e), workDir: e.work, timeZone: self.tz)
                inner.signal(); done.signal()
            }
            _ = inner.wait(timeout: .now() + 0.5)   // with the lock held across the whole update this times out
        }
        defer { VaultDailyPage.afterCollect = nil }
        _ = VaultDailyPage.update(base: a, notes: config(e), workDir: e.work, timeZone: tz)
        XCTAssertEqual(done.wait(timeout: .now() + 5), .success)
        let t = try text(page(e))
        XCTAssertTrue(t.contains("[[2026-12-18 First]]") && t.contains("[[2026-12-18 Second]]"), t)
    }

    func testAFarDatedRecordsCopyIsNotReadButAnUndatedOneIs() throws {
        let e = try env()
        let base = try exported(e)
        try export(e, base: "Meeting 2026-10-01 09.00.00", file: "2026-10-01 Old.md", text: note(title: "Old"))
        let dropped = try export(e, base: "dropped call", file: "2026-12-18 Dropped.md", text: note(title: "Dropped"))
        var c = Calendar(identifier: .gregorian); c.timeZone = tz   // no date in the base: the file's own date decides
        try FileManager.default.setAttributes([.modificationDate: c.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12))!],
                                              ofItemAtPath: dropped.path)
        var read: [String] = []
        VaultDailyPage.didReadCopy = { read.append($0) }
        defer { VaultDailyPage.didReadCopy = nil }
        _ = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz)
        XCTAssertFalse(read.contains("2026-10-01 Old.md"), "\(read)")
        XCTAssertTrue(read.contains("2026-12-18 Dropped.md"), "no date in the base: read in full")
        XCTAssertTrue(try text(page(e)).contains("[[2026-12-18 Dropped]]"))
    }

    func testAMeetingJustAfterMidnightIsStillPlacedRight() throws {
        let e = try env()
        // The 17th, 23:58 by its name; the calendar says the call began on the 18th at 00:05.
        let late = "Meeting 2026-12-17 23.58.00"
        try export(e, base: late, file: "2026-12-18 Midnight.md", text: note(title: "Midnight"))
        var c = Calendar(identifier: .gregorian); c.timeZone = tz
        let s = c.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 0, minute: 5))!
        try CalendarMatchStore.save(CalendarMatch(title: "Midnight", start: s, end: s.addingTimeInterval(1800), recordingStart: s),
                                    workDir: e.work, base: late)
        try export(e, base: "Meeting 2026-12-18 00.20.00", file: "2026-12-18 After.md", text: note(title: "After"))
        try export(e, base: "Meeting 2026-12-17 23.40.00", file: "2026-12-17 Before.md", text: note(title: "Before"))
        _ = VaultDailyPage.update(base: "Meeting 2026-12-18 00.20.00", notes: config(e), workDir: e.work, timeZone: tz)
        let t = try text(page(e))
        XCTAssertTrue(t.contains("- 00:05 [[2026-12-18 Midnight]]") && t.contains("- 00:20 [[2026-12-18 After]]"), t)
        XCTAssertFalse(t.contains("Before"))
    }

    func testAFarDatedCopyWithThePagesNameStillBlocksTheWrite() throws {
        let e = try env()
        let base = try exported(e)
        try export(e, base: "Meeting 2026-10-01 09.00.00", file: "Distavo 2026-12-18.md", text: note(title: "Evil"))
        guard case .skipped = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
    }

    // MARK: markers are lines, outside fences

    func testMarkerTextInsideAFencedCodeBlockIsNotAMarker() {
        let b = "\(start)\nx\n\(end)"
        for fence in ["```", "~~~", "````"] {
            let page = "Docs:\n\(fence)\n\(start)\n\(end)\n\(fence)\n"
            guard case .write(let out) = VaultDailyPage.splice(existing: page, block: b) else { return XCTFail(fence) }
            XCTAssertTrue(out.hasPrefix(page), "the fenced example is the owner's, kept"); XCTAssertTrue(out.hasSuffix("\(b)\n"))
        }
        // The real block after the example is the one replaced.
        let both = "```\n\(start)\n```\n\(start)\nold\n\(end)\ntail"
        guard case .write(let out) = VaultDailyPage.splice(existing: both, block: b) else { return XCTFail() }
        XCTAssertEqual(out, "```\n\(start)\n```\n\(b)\ntail")
    }

    func testMarkerTextInsideAProseLineIsNotAMarker() {
        let b = "\(start)\nx\n\(end)"
        let page = "Type \(start) to begin and \(end) to finish.\nand `\(start)` too"
        guard case .write(let out) = VaultDailyPage.splice(existing: page, block: b) else { return XCTFail() }
        XCTAssertEqual(out, page + "\n\n\(b)\n")
    }

    func testAPageEndingInsideAnUnclosedFenceIsRefusedNotAppendedToEveryTime() {
        guard case .refused(let why) = VaultDailyPage.splice(existing: "notes\n```\ncode never closed", block: "\(start)\nx\n\(end)") else { return XCTFail() }
        XCTAssertTrue(why.contains("code block"), why)
    }

    func testMarkersMayHaveTrailingSpacesAndIndentUpToThree() {
        let b = "\(start)\nnew\n\(end)"
        let page = "a\n   \(start)  \nold\n\(end)\t\nz"
        guard case .write(let out) = VaultDailyPage.splice(existing: page, block: b) else { return XCTFail() }
        XCTAssertTrue(out.hasSuffix("\nz")); XCTAssertTrue(out.contains("new"))
        XCTAssertFalse(out.contains("old"))
    }

    // MARK: notify once, links to copies, Dataview

    func testANotifierSaysEachReasonOnlyOnceButEveryDistinctPageOnce() {
        var n = VaultDailyPage.NotifyOnce()
        XCTAssertTrue(n.shouldNotify("the day page Distavo 2026-12-18.md is a folder"))
        XCTAssertFalse(n.shouldNotify("the day page Distavo 2026-12-18.md is a folder"))
        XCTAssertTrue(n.shouldNotify("the day page Distavo 2026-12-19.md is a folder"))
        XCTAssertFalse(n.shouldNotify("the day page Distavo 2026-12-19.md is a folder"))
    }

    func testAPageLinkedToARecordedMeetingCopyIsRefusedAndTheCopyUntouched() throws {
        let e = try env()
        let base = try exported(e)
        let copy = e.folder.appendingPathComponent("2026-12-18 Standup.md")
        let other = e.folder.appendingPathComponent("2026-12-18 Other.md")
        try note(title: "Other").write(to: other, atomically: true, encoding: .utf8)
        try JSONEncoder().encode(VaultExport.Record(file: "2026-12-18 Other.md", hash: "h"))
            .write(to: VaultExport.recordURL(workDir: e.work, base: "Meeting 2026-12-17 08.00.00"))   // a far-dated record: still recorded
        for target in [copy, other] {
            try? FileManager.default.removeItem(at: page(e))
            try FileManager.default.createSymbolicLink(at: page(e), withDestinationURL: target)
            let before = try Data(contentsOf: target)
            guard case .skipped(let why) = VaultDailyPage.update(base: base, notes: config(e), workDir: e.work, timeZone: tz) else { return XCTFail() }
            XCTAssertTrue(why.contains("copy"), why)
            XCTAssertEqual(try Data(contentsOf: target), before)
        }
    }

    func testNoBacktickSurvivesInUntrustedTextSoNoInlineQueryCanRun() {
        for s in ["` = this.file.name`", "`= this.file.name`", "`` `$= dv.x` ``", "`$= dv.span(1)`", "x `` = no`` `=a`",
                  "`$$= x`", "`#= x`", "use `code` here"] {
            let out = VaultDailyPage.sanitise(s, limit: 200)
            XCTAssertFalse(out.contains("`"), "\(s) -> \(out)")
        }
        XCTAssertEqual(VaultDailyPage.sanitise("use `code` here", limit: 50), "use \u{2019}code\u{2019} here")
        // The same through the block: a title, a highlight and a task.
        let block = VaultDailyPage.block(day: "2026-12-18", timeZone: tz, entries: [
            entry(9, 0, file: "2026-12-18 A.md", title: "`= x`", highlight: "`$= y`",
                  tasks: [.init(title: "`` `$= z` ``", owner: "`= o`", due: nil)])])
        XCTAssertFalse(block.contains("`"), block)
    }
}
