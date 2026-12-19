// DayPlan.swift — today's typed objectives, in `notes/days/YYYY-MM-DD.md` (day board, piece 1; docs/day-board.md).
//
// The day file is the owner's: `- [ ]` lines they type in the board (or by hand in any editor), tickable in the
// board, and listed by Action Items like any note because `ActionItems.scan` recurses. It lives in `notes/days/`,
// never in the notes root (`NotesLibrary.scan` and `SearchIndex` list the root, so a file there would be a
// meeting) and never in `day-logs/` (`ActionItems` skips that folder). Nothing else writes it: the pipeline
// never touches `notes/days/`, so a tick here never waits for the scan lock.
//
// Writes, all under `DayPlan.lock` and all atomic or one byte:
//  - `append`: read the file, check its modification date and size are what the caller loaded (`Stamp`), insert
//    the line at the end of the `## Objectives` section (a missing heading is added at the end), replace the file
//    atomically. A file changed outside since the load throws `.changedOutside` and nothing is written (the board
//    reloads). The same objective typed twice is added once. Line endings of an existing file are kept.
//    Just before the replace the file is read AGAIN and must be byte-for-byte what the new text was computed on
//    (`.changedOutside` otherwise; a file that appeared meanwhile is never replaced). A symlinked day file (into a
//    vault, say) is followed: its stamp and its write are the target's, and the link stays. A directory, a file over
//    `ActionItems.maxNoteBytes` or one that is not UTF-8 is "unreadable": shown so, never written. A byte-order mark,
//    CRLF line endings and everything else are kept; a `## Objectives` inside a code fence is not the heading. The
//    notes folder itself is never created (only `days/` below it). The same typed line is added once: the WHOLE line
//    is compared, so "Call Ana due: Fri" after "Call Ana" is a new objective.
//  - `toggle`: `ActionItems.toggle` (one byte, the line is found again by content, `.noteChanged` if it was edited).
//    `ActionItems.toggle` itself takes `DayPlan.lock` for a file in a `days` folder, so a tick from the Action Items
//    window cannot land between the board's read and its replace. The one window left: a tick made by ANOTHER
//    process or an editor, which the re-read above narrows to microseconds but cannot close.
//  - `addToToday`: "Add to today" for an open objective of an earlier day file. The line is appended to today's
//    file, then the box of the earlier line is changed to `>` (one byte). `ActionItems` does not read `[>]` as a
//    task, so the task is listed once (today's), and the carry-over offers it no more. Nothing is copied by itself:
//    `carryOver` only reads. The moved line stays in the earlier file, readable by its owner.
// A typed line is one line of at most 200 characters without control, format or bidi characters, list markers
// or a leading box; a line that is empty after that is never written. Pure apart from `append`/`toggle`/`addToToday`.

import Foundation

public enum DayPlanError: Error, Equatable, LocalizedError {
    case emptyLine
    /// The day file is not what the caller loaded: reload and try again. Nothing was written.
    case changedOutside
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .emptyLine: return "There is nothing to add."
        case .changedOutside: return "The day file changed outside the board: reloaded, try again."
        case .unreadable(let m): return m
        }
    }
}

public enum DayPlan {
    public static let folderName = "days"
    public static let maxObjectiveCharacters = 200
    /// How many days back `carryOver` looks for the earlier day file (a Monday finds Friday's).
    public static let carryOverDays = 7

    /// Serialises every write to a day file in this process.
    /// Recursive: `toggle` holds it and `ActionItems.toggle` takes it again for a day file.
    static let lock = NSRecursiveLock()

    /// Test seam: runs after the new text is computed and before the final re-read and replace.
    nonisolated(unsafe) static var beforeReplace: (() -> Void)?

    /// What the caller saw when it loaded the file: another stamp at write time means an outside change.
    public struct Stamp: Equatable, Sendable {
        public var modified: Date
        public var size: Int
    }

    public struct Loaded: Equatable, Sendable {
        public var url: URL
        public var exists: Bool
        /// False when the file is not UTF-8 text: shown as empty, never written.
        public var readable: Bool
        public var stamp: Stamp?
        /// Every checkbox line, open and done, in file order.
        public var objectives: [ActionItem]
        /// The text after the box of each of `objectives`, same order: what whole-line comparisons use.
        public var texts: [String] = []
    }

    /// The open objectives of the most recent earlier day file, as offered by "Add to today".
    public struct CarryOver: Equatable, Sendable {
        public var day: Date
        public var url: URL
        public var items: [ActionItem]
    }

    public struct Added: Equatable, Sendable {
        public var loaded: Loaded
        /// The earlier line's box was changed to `>`; false only when that last step failed (listed twice until fixed by hand).
        public var movedOnSource: Bool
    }

    // MARK: Location and reading

    public static func url(day: Date, notesDir: URL, timeZone: TimeZone) -> URL {
        notesDir.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent("\(NoteFrontmatter.dateString(day, timeZone: timeZone)).md")
    }

    /// The file a day-file URL really is: symbolic links followed (at most 16 hops), the last one even when broken.
    static func resolved(_ url: URL) -> URL {
        var current = url
        for _ in 0..<16 {
            guard let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: current.path) else { return current }
            current = URL(fileURLWithPath: dest, relativeTo: current.deletingLastPathComponent()).absoluteURL.standardizedFileURL
        }
        return current
    }

    static func stamp(of url: URL) -> Stamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: resolved(url).path),
              let m = a[.modificationDate] as? Date else { return nil }
        return Stamp(modified: m, size: (a[.size] as? NSNumber)?.intValue ?? -1)
    }

    public static func load(day: Date, notesDir: URL, timeZone: TimeZone) -> Loaded {
        load(url: url(day: day, notesDir: notesDir, timeZone: timeZone))
    }

    /// The bytes of a day file when it is a regular, UTF-8, not too big file; nil otherwise (see the header).
    static func readableBytes(_ target: URL) -> Data? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: target.path),
              (a[.type] as? FileAttributeType) == .typeRegular,
              ((a[.size] as? NSNumber)?.intValue ?? Int.max) <= ActionItems.maxNoteBytes,
              let data = try? Data(contentsOf: target), String(data: data, encoding: .utf8) != nil else { return nil }
        return data
    }

    static func load(url: URL) -> Loaded {
        guard let stamp = stamp(of: url) else { return Loaded(url: url, exists: false, readable: true, stamp: nil, objectives: []) }
        guard let data = readableBytes(resolved(url)) else {
            return Loaded(url: url, exists: true, readable: false, stamp: stamp, objectives: [])
        }
        let rows = objectiveTexts([UInt8](data), notePath: url.path)
        return Loaded(url: url, exists: true, readable: true, stamp: stamp, objectives: rows.map(\.item), texts: rows.map(\.text))
    }

    /// Every checkbox line with the text after its box (what a person typed, owner and date included).
    static func objectiveTexts(_ bytes: [UInt8], notePath: String) -> [(item: ActionItem, text: String)] {
        ActionItems.parse(bytes: bytes, notePath: notePath).map { hit in
            var i = hit.boxOffset + 2   // after the closing bracket
            var end = i
            while end < bytes.count, bytes[end] != 0x0A, bytes[end] != 0x0D { end += 1 }
            while i < end, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
            return (hit.item, String(decoding: bytes[i..<end], as: UTF8.self))
        }
    }

    // MARK: A typed line

    /// One clean line, or nil when nothing is left.
    public static func sanitise(_ typed: String) -> String? {
        var out = String.UnicodeScalarView()
        for u in typed.unicodeScalars {
            if u.properties.isWhitespace { out.append(" "); continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: out.append(u)
            }
        }
        var line = String(out).split(separator: " ").joined(separator: " ")
        // A leading bullet, number or box is what the list adds itself: "- [ ] Call" typed is "Call".
        let lead = try! NSRegularExpression(pattern: #"^(?:[-*+]|\d{1,9}[.)]|\[[ xX]\])(?:\s+|$)"#)
        while true {
            let range = NSRange(line.startIndex..., in: line)
            guard let m = lead.firstMatch(in: line, range: range), let r = Range(m.range, in: line) else { break }
            line = String(line[r.upperBound...])
        }
        if line.count > maxObjectiveCharacters { line = String(line.prefix(maxObjectiveCharacters)) }
        line = line.trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : line
    }

    /// What two objectives are compared by: the whole line (owner and date included), case and spacing ignored.
    static func lineKey(_ line: String) -> String {
        line.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// True when the day file already holds `objective` as one of its checkbox lines (compared like the board's own
    /// dedupe: whole line, case and spacing ignored). Lets a second "Use" after a changed-outside answer say yes.
    public static func contains(line typed: String, day: Date, notesDir: URL, timeZone: TimeZone) -> Bool {
        guard let line = sanitise(typed) else { return false }
        let key = lineKey(line)
        return load(day: day, notesDir: notesDir, timeZone: timeZone).texts.contains { lineKey($0) == key }
    }

    // MARK: Writing

    /// Adds `objective` to the day's file. `expecting` is the stamp of the load the caller is looking at (nil = the
    /// file did not exist). Returns the file as it is afterwards.
    @discardableResult
    public static func append(objective typed: String, day: Date, notesDir: URL, timeZone: TimeZone,
                              expecting: Stamp?) throws -> Loaded {
        guard let line = sanitise(typed) else { throw DayPlanError.emptyLine }
        lock.lock(); defer { lock.unlock() }
        return try appendLocked(line: line, url: url(day: day, notesDir: notesDir, timeZone: timeZone), day: day,
                                timeZone: timeZone, expecting: expecting)
    }

    private static func appendLocked(line: String, url link: URL, day: Date, timeZone: TimeZone, expecting: Stamp?) throws -> Loaded {
        let fm = FileManager.default
        let days = link.deletingLastPathComponent()
        let notesDir = days.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: notesDir.path, isDirectory: &isDir), isDir.boolValue else {
            throw DayPlanError.unreadable("The notes folder does not exist, so the board will not create it.")
        }
        guard stamp(of: link) == expecting else { throw DayPlanError.changedOutside }
        let target = resolved(link)
        guard expecting != nil else {
            if !fm.fileExists(atPath: days.path) {
                do { try fm.createDirectory(at: days, withIntermediateDirectories: false) } catch {
                    throw DayPlanError.unreadable("Could not create the days folder: \(error.localizedDescription)")
                }
            }
            let head = "---\ntype: day-plan\ndate: \(NoteFrontmatter.dateString(day, timeZone: timeZone))\n---\n## Objectives\n- [ ] \(line)\n"
            try replace(Data(head.utf8), at: target, expecting: nil)
            return load(url: link)
        }
        guard let data = readableBytes(target) else {
            throw DayPlanError.unreadable("The day file is not UTF-8 text of a sensible size, so Distavo will not edit it.")
        }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let hasBOM = data.starts(with: bom)
        let key = lineKey(line)
        if objectiveTexts([UInt8](data), notePath: link.path).contains(where: { !$0.item.isDone && lineKey($0.text) == key }) {
            return load(url: link)
        }
        let text = String(decoding: hasBOM ? data.dropFirst(3) : data[...], as: UTF8.self)
        var out = Data(hasBOM ? bom : [])
        out.append(Data(inserting(line, into: text).utf8))
        try replace(out, at: target, expecting: data)
        return load(url: link)
    }

    /// The one place a day file is replaced: the file must still be exactly what `expecting` says (nil = absent).
    private static func replace(_ data: Data, at target: URL, expecting: Data?) throws {
        beforeReplace?()
        let fm = FileManager.default
        if let expecting {
            guard let now = try? Data(contentsOf: target), now == expecting else { throw DayPlanError.changedOutside }
        } else if fm.fileExists(atPath: target.path) {
            throw DayPlanError.changedOutside
        }
        do { try data.write(to: target, options: .atomic) } catch {
            throw DayPlanError.unreadable("Could not write the day file: \(error.localizedDescription)")
        }
    }

    /// `line` at the end of the `## Objectives` section (before the blank lines that precede the next heading),
    /// else a new section at the end. Everything else, line endings included, is kept. Headings inside a code
    /// fence are not headings.
    static func inserting(_ line: String, into text: String) -> String {
        let crlf = text.contains("\r\n")
        let eol = crlf ? "\r\n" : "\n"
        let item = "- [ ] \(line)"
        var lines = text.components(separatedBy: "\n")
        // "\r\n" is ONE Character in Swift: ask the bytes whether the text ends with a newline.
        let endsWithNewline = text.utf8.last == 0x0A
        if endsWithNewline { lines.removeLast() }
        func bare(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\r"))) }
        // The headings that are outside code fences: (index, bare text).
        var headings: [(Int, String)] = []
        var fence: (char: Character, length: Int)?
        for (i, raw) in lines.enumerated() {
            let t = bare(raw)
            if let f = fence {
                if let c = t.first, c == f.char, t.prefix(while: { $0 == c }).count >= f.length, t.drop(while: { $0 == c }).isEmpty { fence = nil }
                continue
            }
            if let c = t.first, c == "`" || c == "~", t.prefix(while: { $0 == c }).count >= 3 { fence = (c, t.prefix(while: { $0 == c }).count); continue }
            if t.hasPrefix("# ") || t.hasPrefix("## ") { headings.append((i, t)) }
        }
        if let h = headings.first(where: { $0.1.lowercased() == "## objectives" })?.0 {
            let end = headings.first(where: { $0.0 > h })?.0 ?? lines.count
            var at = end
            while at > h + 1, bare(lines[at - 1]).isEmpty { at -= 1 }
            lines.insert(item + (crlf ? "\r" : ""), at: at)
            return lines.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        }
        var out = text
        if !out.isEmpty {
            if out.utf8.last != 0x0A { out += eol }
            out += eol
        }
        return out + "## Objectives" + eol + item + eol
    }

    /// Ticks or unticks one objective: one byte, under the lock.
    public static func toggle(item: ActionItem, to done: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        try ActionItems.toggle(item: item, to: done)
    }

    // MARK: Yesterday

    /// The open objectives of the most recent day file before `day` within `carryOverDays`, minus what `day`'s file
    /// already has (open or done). nil when there is no such file or nothing is left. Reads only.
    public static func carryOver(to day: Date, notesDir: URL, timeZone: TimeZone) -> CarryOver? {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let start = cal.startOfDay(for: day)
        let have = Set(load(day: day, notesDir: notesDir, timeZone: timeZone).texts.map(lineKey))
        for back in 1...carryOverDays {
            guard let earlier = cal.date(byAdding: .day, value: -back, to: start) else { continue }
            let u = url(day: earlier, notesDir: notesDir, timeZone: timeZone)
            guard stamp(of: u) != nil else { continue }
            let earlierFile = load(url: u)
            let items = zip(earlierFile.objectives, earlierFile.texts).filter { !$0.0.isDone && !have.contains(lineKey($0.1)) }.map(\.0)
            return items.isEmpty ? nil : CarryOver(day: earlier, url: u, items: items)
        }
        return nil
    }

    /// "Add to today": see the header. Throws `ActionItemsError.noteChanged` when the earlier line is gone, edited,
    /// ticked or already moved (so a second click adds nothing), `DayPlanError.changedOutside` when today's file is
    /// not what the caller loaded (the earlier line is then left open).
    @discardableResult
    public static func addToToday(_ item: ActionItem, day: Date, notesDir: URL, timeZone: TimeZone,
                                  expecting: Stamp?) throws -> Added {
        lock.lock(); defer { lock.unlock() }
        let source = URL(fileURLWithPath: item.notePath).resolvingSymlinksInPath()
        guard let hit = try locate(item, in: source), !hit.item.isDone else { throw ActionItemsError.noteChanged }
        guard let line = sanitise(hit.text) else { throw DayPlanError.emptyLine }
        let loaded = try appendLocked(line: line, url: url(day: day, notesDir: notesDir, timeZone: timeZone), day: day,
                                      timeZone: timeZone, expecting: expecting)
        // The earlier line is found again by content now: it may have been edited since the first read.
        var moved = false
        if let again = try? locate(item, in: source), !again.item.isDone,
           let h = try? FileHandle(forUpdating: source) {
            defer { try? h.close() }
            if (try? h.seek(toOffset: UInt64(again.boxOffset))) != nil, (try? h.write(contentsOf: Data([0x3E]))) != nil { moved = true }
        }
        return Added(loaded: loaded, movedOnSource: moved)
    }

    /// The line of `item` in the file as it is now, with its box offset and the text after the box.
    private static func locate(_ item: ActionItem, in url: URL) throws -> (item: ActionItem, boxOffset: Int, text: String)? {
        guard let data = try? Data(contentsOf: url), String(data: data, encoding: .utf8) != nil else {
            throw DayPlanError.unreadable("The earlier day file could not be read as text.")
        }
        let bytes = [UInt8](data)
        guard let hit = ActionItems.parse(bytes: bytes, notePath: item.notePath)
            .first(where: { $0.item.contentKey == item.contentKey && $0.item.ordinal == item.ordinal }) else { return nil }
        var i = hit.boxOffset + 2   // after the closing bracket
        var end = i
        while end < bytes.count, bytes[end] != 0x0A, bytes[end] != 0x0D { end += 1 }
        while i < end, bytes[i] == 0x20 || bytes[i] == 0x09 { i += 1 }
        return (hit.item, hit.boxOffset, String(decoding: bytes[i..<end], as: UTF8.self))
    }
}
