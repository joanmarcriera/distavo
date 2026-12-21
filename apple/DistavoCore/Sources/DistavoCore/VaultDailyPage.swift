import Foundation

// VaultDailyPage.swift — one page per day in the Obsidian vault (`notes.vault_daily_page`; docs/obsidian-daily-page.md).
//
// After a note has been copied into the vault (`VaultExport`), the page `<vault>/<subfolder>/Distavo <YYYY-MM-DD>.md` of
// the MEETING's day gets one marked block, `<!-- distavo:day:start -->` ... `<!-- distavo:day:end -->`, rebuilt from that
// day's copies:
//   * `## Meetings`: one line per meeting, oldest first: `- HH:mm [[<vault file name without .md>]]`, then the note's title
//     (left out when the link already says it) and the first line under its Highlights / Summary heading, about 160
//     characters at most.
//   * `## Open tasks` (only when there are some): the open `- [ ]` lines of those copies as PLAIN `- ` lines ending with the
//     link to their copy. They are never checkboxes, so Obsidian task queries and Distavo's Action Items see each task once
//     (in the note). `ActionItems.parse` reads the copies.
//
// Rules, each pinned by a test:
//  - Off means off: the key must be on AND a vault set (`NotesConfig.wantsVaultDailyPage`). With it off `update` returns
//    `.disabled` before it lists, reads or writes anything, and `VaultExport.export` never looks at the key, so the per-note
//    copy is byte-identical to before.
//  - Which meetings: the `<workDir>/<base>.vault.json` records (`VaultExport.Record`) whose file still exists in the CURRENT
//    export folder. The day is the MEETING's (the calendar match's recording start, else the date in the base name, else the
//    copy's modification date: `NotesLibrary`'s rule; a record whose calendar match or base-name date is over 30 hours from the
//    day is decided without opening its copy, a record with no date at all is read in full), never the date prefix of the vault file name, which comes from the
//    frontmatter date or the processing day. A `@variant` base is not listed. The copy is read, not the note, because that is
//    what the link opens: a box ticked in Obsidian drops off the page (a copy the owner edited is no longer refreshed by
//    `VaultExport`, so the page shows what the owner's file says). A note that moves to another day (a calendar match
//    arrives later) leaves its old line on the old page until that page is next rebuilt: the old page is not touched.
//  - Only the marked block is ever rewritten; every other byte of the page is the owner's and is kept (BOM, CRLF, no final
//    newline). No markers: the block is appended. Exactly one start and one end, in that order, is the only shape that is
//    replaced; anything else (a lone marker, two blocks) is refused with a reason and nothing is written, because guessing
//    would eat the owner's text. A marker is a line holding only the marker (up to three spaces before it, blanks after it)
//    outside a fenced code block: the same text in a prose line or in a ``` / ~~~ fence is the owner's. A page that ends
//    inside a fence that is never closed is refused (a block appended there would be hidden from the next read and added
//    again every time). A new page is the block alone (its heading is inside the markers).
//  - Same input, same bytes: when the result equals the file nothing is written (modification date untouched).
//  - A page changed between the read and the write is not overwritten: the file is read again just before the atomic
//    replace and must be byte for byte what the new text was computed on (`DayPlan`'s rule); otherwise the whole step is
//    redone on the new bytes (so the owner's keystrokes are merged, not lost), at most three times, then it gives up.
//    The whole `update` (listing, reading the copies, computing the block, writing) runs under one static lock, so two exports
//    that finish together are applied in turn and the second sees the first's record. A symlinked page is written through the link only while its resolved target is inside the resolved export folder
//    (a link elsewhere, a broken link, a folder and a link to the vault copy of any recorded meeting, whatever its day, are
//    refused before anything is read or written). A page that is not
//    UTF-8 text, not a regular file or over `ActionItems.maxNoteBytes` is never touched; a byte order mark is read as part
//    of the text (`utf8Text`), so it is written back.
//  - Titles, highlights and task texts are untrusted: `sanitise` removes control/format characters and turns `[ ] < > |` into
//    safe look-alikes, drops `# ^`, collapses `%%` and `$$` (Obsidian comment and math blocks span lines) and shortens by
//    character, so a text can neither close the block (`<!-- ... -->`), nor make a link, an embed, a tag, a heading, a
//    checkbox or an extra line; every backtick becomes an apostrophe (no Dataview inline query `= expr` / `$= js` can be made). Link targets are the real file names from the record, which must equal `safeName(file)`
//    (a name `VaultExport` would not have written is skipped).
//  - The page name `Distavo <date>.md` is not an export name (`<date> <title>.md` starts with the date), but a copy whose
//    recorded name IS the page name makes `update` refuse (the page is never written over a note) and the page never lists
//    itself. Nothing scans the vault folder: `VaultExport.conflict` keeps it outside every folder Distavo scans (search
//    index, Action Items, Notes window), and `VaultExport.plan` only probes candidate names.
//  - Never throws, never fails a recording: the caller logs the `Outcome` and notifies only a `.skipped`.

public enum VaultDailyPage {

    public static let startMarker = "<!-- distavo:day:start -->"
    public static let endMarker = "<!-- distavo:day:end -->"
    /// A task or meeting text is shortened to this many characters (the highlight to `highlightCharacters`).
    public static let taskCharacters = 200
    public static let titleCharacters = 120
    public static let highlightCharacters = 160
    /// Open-task lines kept in the block; the rest is one "and N more" line.
    public static let maxTaskLines = 100
    /// A step is redone at most this many times when the page keeps changing under it.
    static let attempts = 3

    /// Serialises every page write in this process (a rename and an export of the same day can overlap).
    static let lock = NSLock()
    /// Test seam: runs after the new text is computed and before the final re-read and replace.
    nonisolated(unsafe) static var beforeReplace: (() -> Void)?
    /// Test seam: runs once the block is computed, still before the write (inside `update`).
    nonisolated(unsafe) static var afterCollect: (() -> Void)?
    /// Test seam: called with the file name each time a vault copy is opened to be read.
    nonisolated(unsafe) static var didReadCopy: ((String) -> Void)?

    /// Remembers which skipped reasons were already shown (the app notifies each once per launch).
    public struct NotifyOnce: Sendable {
        public init() {}
        private var seen: Set<String> = []
        /// True the first time `why` (which names the page) is offered, false afterwards.
        public mutating func shouldNotify(_ why: String) -> Bool { seen.insert(why).inserted }
    }

    public struct TaskLine: Equatable, Sendable {
        public var title: String
        public var owner: String?
        public var due: String?
        public init(title: String, owner: String?, due: String?) { self.title = title; self.owner = owner; self.due = due }
    }

    /// One meeting of the day.
    public struct Entry: Equatable, Sendable {
        public var start: Date
        public var base: String
        /// File name of the vault copy, with `.md`.
        public var file: String
        public var title: String
        public var highlight: String?
        public var tasks: [TaskLine]
        public init(start: Date, base: String, file: String, title: String, highlight: String?, tasks: [TaskLine]) {
            self.start = start; self.base = base; self.file = file; self.title = title
            self.highlight = highlight; self.tasks = tasks
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// The key is off or no vault is set: nothing was read or written.
        case disabled
        case written(URL)
        case unchanged(URL)
        /// Nothing written; the string says why.
        case skipped(String)

        /// One line for the activity log (numbers and file names only, no note text).
        public var message: String {
            switch self {
            case .disabled: return "off"
            case .written(let u): return "updated \(u.path)"
            case .unchanged(let u): return "already up to date at \(u.path)"
            case .skipped(let why): return "not updated: \(why)"
            }
        }
    }

    public enum Splice: Equatable, Sendable {
        case write(String)
        case unchanged
        case refused(String)
    }

    // MARK: Names

    public static func pageName(day: String) -> String { "Distavo \(day).md" }

    // MARK: Untrusted text

    /// `s` as one safe line of at most `limit` characters ("…" added when cut); see the header for what is removed.
    public static func sanitise(_ s: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.properties.isWhitespace { out.append(" "); continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: break
            }
            switch u {
            case "[": out.append("(")
            case "]": out.append(")")
            case "|": out.append("/")
            case "<": out.append("\u{2039}")
            case ">": out.append("\u{203A}")
            case "`": out.append("\u{2019}")   // no code spans from untrusted text (Dataview `= expr` / `$= js` inline queries)
            case "#", "^", "\\": continue
            default: out.append(u)
            }
        }
        var line = String(out).split(separator: " ").joined(separator: " ")
        for pair in ["%%", "$$"] { while line.contains(pair) { line = line.replacingOccurrences(of: pair, with: String(pair.first!)) } }
        guard line.count > limit else { return line }
        return String(line.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static let highlightHeadings: Set<String> = [
        "highlights", "summary", "overview", "key points", "resum", "resumen", "destacats", "destacados", "points clés"]

    /// The first line under the note's Highlights (or Summary) heading, list marker removed, shortened; nil when none.
    public static func highlight(in note: String) -> String? {
        var inside = false
        for raw in NoteFrontmatter.strip(note).components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("#") {
                if inside { return nil }
                let name = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: ":")).lowercased()
                inside = highlightHeadings.contains(name)
                continue
            }
            guard inside, !line.isEmpty, !line.hasPrefix(">") else { continue }
            var text = line
            if let r = text.range(of: #"^(?:[-*+]|\d{1,9}[.)])\s+"#, options: .regularExpression) { text.removeSubrange(r) }
            if let r = text.range(of: #"^\[[ xX]\]\s*"#, options: .regularExpression) { text.removeSubrange(r) }
            let clean = sanitise(text, limit: highlightCharacters)
            if !clean.isEmpty { return clean }
        }
        return nil
    }

    // MARK: The block (pure)

    /// The link target: the vault file name without `.md`, with anything that would end a link taken out.
    static func linkName(_ file: String) -> String {
        var name = file.hasSuffix(".md") ? String(file.dropLast(3)) : file
        name.removeAll(where: { "[]|#^\n\r".contains($0) })
        return name
    }

    static func clock(_ d: Date, timeZone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let c = cal.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// The marked block (markers included, "\n" line ends, no final newline) for `entries`, which may be in any order.
    public static func block(day: String, timeZone: TimeZone, entries: [Entry]) -> String {
        let sorted = entries.sorted { $0.start != $1.start ? $0.start < $1.start : $0.base < $1.base }
        var lines = [startMarker, "# Distavo \(sanitise(day, limit: 10))", "", "## Meetings"]
        var tasks: [String] = []
        for e in sorted {
            let link = linkName(e.file)
            var row = "- \(clock(e.start, timeZone: timeZone)) [[\(link)]]"
            let title = sanitise(e.title, limit: titleCharacters)
            if !title.isEmpty, !link.lowercased().contains(title.lowercased()) { row += " - \(title)" }
            if let h = e.highlight.map({ sanitise($0, limit: highlightCharacters) }), !h.isEmpty { row += " - \(h)" }
            lines.append(row)
            for t in e.tasks {
                let text = sanitise(t.title, limit: taskCharacters)
                guard !text.isEmpty else { continue }
                var extra: [String] = []
                if let o = t.owner.map({ sanitise($0, limit: 60) }), !o.isEmpty { extra.append(o) }
                if let d = t.due.map({ sanitise($0, limit: 10) }), !d.isEmpty { extra.append("due \(d)") }
                tasks.append("- \(text)" + (extra.isEmpty ? "" : " (\(extra.joined(separator: ", ")))") + " [[\(link)]]")
            }
        }
        if !tasks.isEmpty {
            lines.append(""); lines.append("## Open tasks")
            lines.append(contentsOf: tasks.prefix(maxTaskLines))
            if tasks.count > maxTaskLines { lines.append("- and \(tasks.count - maxTaskLines) more open tasks in the notes") }
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    // MARK: The page (pure)

    /// What the page becomes: `block` (markers included, "\n" ends) put in place of the existing block, appended when
    /// the page has none, or alone for a new page. Everything outside the markers is kept byte for byte.
    public static func splice(existing: String?, block: String) -> Splice {
        guard let existing else { return .write(block + "\n") }
        let bytes = Array(existing.utf8)
        let scan = markerLines(in: bytes)
        let s = scan.starts, e = scan.ends
        let crlf = existing.contains("\r\n")
        let eol = crlf ? "\r\n" : "\n"
        let mine = crlf ? block.replacingOccurrences(of: "\n", with: "\r\n") : block
        switch (s.count, e.count) {
        case (0, 0):
            if existing.isEmpty { return .write(mine + eol) }
            if scan.endsInsideFence {
                return .refused("the day page ends inside a code block that is never closed, so Distavo will not add to it; close the block and it will be rebuilt")
            }
            let lead = bytes.last == 0x0A ? "" : eol
            return .write(existing + lead + eol + mine + eol)
        case (1, 1) where s[0] < e[0]:
            let tail = e[0] + endMarker.utf8.count
            let out = String(decoding: bytes[..<s[0]], as: UTF8.self) + mine + String(decoding: bytes[tail...], as: UTF8.self)
            return out == existing ? .unchanged : .write(out)
        default:
            return .refused("the day page has damaged Distavo markers (\(s.count) start, \(e.count) end); fix or remove them and it will be rebuilt")
        }
    }

    /// Where the markers are: a marker counts only when it is the whole content of its line (up to three spaces before
    /// it, spaces, tabs or a CR after it) and the line is outside a fenced code block (``` or ~~~, CommonMark rules:
    /// up to three spaces, 3 or more of one character, closed by at least as many of the same). A marker inside a
    /// fence or in the middle of a prose line is the owner's text. `endsInsideFence`: the page ends in an unclosed fence.
    static func markerLines(in bytes: [UInt8]) -> (starts: [Int], ends: [Int], endsInsideFence: Bool) {
        var starts: [Int] = [], ends: [Int] = []
        var fence: (char: UInt8, count: Int)?
        var lineStart = 0
        let sm = Array(startMarker.utf8), em = Array(endMarker.utf8)
        func isBlank(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 || b == 0x0D }
        while lineStart <= bytes.count {
            var lineEnd = lineStart
            while lineEnd < bytes.count, bytes[lineEnd] != 0x0A { lineEnd += 1 }
            let line = bytes[lineStart..<lineEnd]
            var i = line.startIndex
            while i < line.endIndex, bytes[i] == 0x20, i - line.startIndex < 3 { i += 1 }
            let indent = i - line.startIndex
            // A fence line: 3+ of ` or ~ after at most three spaces.
            var isFenceLine = false
            if i < line.endIndex, bytes[i] == 0x60 || bytes[i] == 0x7E {
                let ch = bytes[i]
                var j = i
                while j < line.endIndex, bytes[j] == ch { j += 1 }
                let run = j - i
                let rest = bytes[j..<line.endIndex]
                if run >= 3 {
                    if let f = fence {
                        if ch == f.char, run >= f.count, rest.allSatisfy(isBlank) { fence = nil; isFenceLine = true }
                    } else if ch != 0x60 || !rest.contains(0x60) {
                        fence = (ch, run); isFenceLine = true
                    }
                }
            }
            if !isFenceLine, fence == nil, indent <= 3 {
                for (marker, isStart) in [(sm, true), (em, false)] where line.count - indent >= marker.count
                    && bytes[i..<(i + marker.count)].elementsEqual(marker)
                    && bytes[(i + marker.count)..<line.endIndex].allSatisfy(isBlank) {
                    if isStart { starts.append(i) } else { ends.append(i) }
                }
            }
            lineStart = lineEnd + 1
        }
        return (starts, ends, fence != nil)
    }

    /// True when `url` lies strictly inside `folder`, compared by path components (never by string prefix: "/v/Meetings-evil"
    /// is not inside "/v/Meetings"). Both must already be resolved.
    static func isInside(_ url: URL, folder: URL) -> Bool {
        let u = url.standardizedFileURL.pathComponents, f = folder.standardizedFileURL.pathComponents
        return u.count > f.count && Array(u.prefix(f.count)) == f
    }

    // MARK: File system

    /// The export folder (`<vault>/<subfolder>`) the way `VaultExport.export` builds it.
    static func exportFolder(_ notes: NotesConfig) -> URL {
        var folder = Config.resolvePath(notes.vaultDir.trimmingCharacters(in: .whitespaces))
        for part in VaultExport.subfolderComponents(notes.vaultSubfolder) { folder.appendPathComponent(part, isDirectory: true) }
        return folder
    }

    /// The meeting's start: the calendar match's recording start, else the date in the base name, else `fallback`.
    static func meetingStart(base: String, workDir: URL, timeZone: TimeZone, fallback: Date?) -> Date? {
        CalendarMatchStore.load(workDir: workDir, base: base)?.recordingStart
            ?? NotesLibrary.dateInName(base, timeZone: timeZone) ?? fallback
    }

    /// The record of `base`'s vault copy, or nil.
    private static func loadRecord(base: String, workDir: URL) -> VaultExport.Record? {
        guard let data = try? Data(contentsOf: VaultExport.recordURL(workDir: workDir, base: base)) else { return nil }
        return try? JSONDecoder().decode(VaultExport.Record.self, from: data)
    }

    /// The meeting of `base` as the page lists it, or nil with the reason.
    private static func entry(base: String, record: VaultExport.Record, workDir: URL, folder: URL, timeZone: TimeZone,
                              fm: FileManager) -> (entry: Entry, recordFile: String)? {
        guard !base.contains("@"), record.file == VaultExport.safeName(record.file), record.file.hasSuffix(".md") else { return nil }
        let url = folder.appendingPathComponent(record.file)
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular,
              ((attrs[.size] as? NSNumber)?.intValue ?? Int.max) <= ActionItems.maxNoteBytes else { return nil }
        didReadCopy?(record.file)
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let start = meetingStart(base: base, workDir: workDir, timeZone: timeZone,
                                       fallback: attrs[.modificationDate] as? Date) else { return nil }
        let calendar = CalendarMatchStore.load(workDir: workDir, base: base)
        let title = NotesLibrary.title(note: text, body: NoteFrontmatter.strip(text),
                                       calendarTitle: calendar.flatMap { CalendarTitle.displayTitle($0.title) }, base: base)
        let tasks = ActionItems.parse(text).filter { !$0.isDone }
            .map { TaskLine(title: $0.title, owner: $0.owner, due: $0.due) }
        return (Entry(start: start, base: base, file: record.file, title: title, highlight: highlight(in: text), tasks: tasks),
                record.file)
    }

    /// A record whose meeting day (calendar match or date in its base name, no file read) is further than this from the
    /// target day cannot be on it, even over a 25-hour day: its copy is not opened.
    static let farApart: TimeInterval = 30 * 3600

    /// Rebuild the page of `base`'s meeting day from the vault copies and write it. Never throws.
    /// `notes.vaultDir` must be the folder to use (the App Store edition passes the bookmark-resolved path).
    /// The whole step (listing, reading, computing, writing) runs under `lock`: two exports that finish together are
    /// applied one after the other, each seeing the other's record.
    public static func update(base: String, notes: NotesConfig, workDir: URL, timeZone: TimeZone = .current) -> Outcome {
        guard notes.wantsVaultDailyPage else { return .disabled }
        guard !base.contains("@") else { return .skipped("a variant run is not listed") }
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        let folder = exportFolder(notes)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return .skipped("the vault folder \(folder.path) was not found (is the drive mounted?)")
        }
        guard let myRecord = loadRecord(base: base, workDir: workDir),
              let mine = entry(base: base, record: myRecord, workDir: workDir, folder: folder, timeZone: timeZone, fm: fm) else {
            return .skipped("\(base) has no readable copy in \(folder.path)")
        }
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let day = NoteFrontmatter.dateString(mine.entry.start, timeZone: timeZone)
        let pageFile = pageName(day: day)

        // Every other copy of that day. A copy recorded under the page's own name blocks the write.
        var entries: [Entry] = []
        var recorded: Set<String> = []
        let records = ((try? fm.contentsOfDirectory(atPath: workDir.path)) ?? []).filter { $0.hasSuffix(".vault.json") }.sorted()
        for name in records {
            let other = String(name.dropLast(".vault.json".count))
            guard let record = loadRecord(base: other, workDir: workDir) else { continue }
            recorded.insert(record.file)
            // Far-dated meetings are decided from the base name or calendar sidecar alone; the copy of a record
            // with no date at all is read in full, and a copy named like the page is always looked at.
            if record.file != pageFile, !other.contains("@"),
               let when = meetingStart(base: other, workDir: workDir, timeZone: timeZone, fallback: nil),
               abs(when.timeIntervalSince(mine.entry.start)) > farApart { continue }
            guard let found = entry(base: other, record: record, workDir: workDir, folder: folder, timeZone: timeZone, fm: fm) else { continue }
            if found.recordFile == pageFile {
                return .skipped("a note was copied to the vault as \"\(pageFile)\", the name of the day page; rename or move it and the page will be built")
            }
            if cal.isDate(found.entry.start, inSameDayAs: mine.entry.start) { entries.append(found.entry) }
        }
        let text = block(day: day, timeZone: timeZone, entries: entries)
        afterCollect?()
        return writeLocked(block: text, to: folder.appendingPathComponent(pageFile), folder: folder, recordedCopies: recorded)
    }

    /// `data` as text with a leading byte order mark KEPT (`String(data:encoding:)` drops it, and the page would lose it on
    /// the next write); nil when it is not valid UTF-8.
    static func utf8Text(_ data: Data) -> String? {
        let s = String(decoding: data, as: UTF8.self)
        return Data(s.utf8) == data ? s : nil
    }

    /// Read, compute, re-read and compare, replace atomically; redone on the new bytes when the page moved meanwhile.
    private static func writeLocked(block: String, to link: URL, folder: URL, recordedCopies: Set<String>) -> Outcome {
        let fm = FileManager.default
        let resolvedFolder = folder.resolvingSymlinksInPath()
        for _ in 0..<attempts {
            // A page that is a symbolic link is followed only while its real target is inside the export folder; a link
            // to anywhere else (or a broken one) is refused before anything is read or written. A folder is refused.
            var target = link
            if (try? fm.attributesOfItem(atPath: link.path))?[.type] as? FileAttributeType == .typeSymbolicLink {
                guard fm.fileExists(atPath: link.path) else {
                    return .skipped("the day page \(link.lastPathComponent) is a broken link, so Distavo will not write it")
                }
                target = link.resolvingSymlinksInPath()
                guard isInside(target, folder: resolvedFolder) else {
                    return .skipped("the day page \(link.lastPathComponent) is a link to a place outside the vault folder, so Distavo will not write it")
                }
                // Never a meeting's copy: the block would be appended to the note the owner reads.
                if target.deletingLastPathComponent().standardizedFileURL.path == resolvedFolder.standardizedFileURL.path,
                   recordedCopies.contains(target.lastPathComponent) {
                    return .skipped("the day page \(link.lastPathComponent) is a link to the vault copy of a meeting (a copy), so Distavo will not write it")
                }
            }
            if (try? fm.attributesOfItem(atPath: target.path))?[.type] as? FileAttributeType == .typeDirectory {
                return .skipped("the day page \(link.lastPathComponent) is a folder, so Distavo will not write it")
            }
            var original: Data?
            var existing: String?
            if fm.fileExists(atPath: target.path) {
                guard let a = try? fm.attributesOfItem(atPath: target.path),
                      (a[.type] as? FileAttributeType) == .typeRegular,
                      ((a[.size] as? NSNumber)?.intValue ?? Int.max) <= ActionItems.maxNoteBytes,
                      let data = try? Data(contentsOf: target), let s = utf8Text(data) else {
                    return .skipped("the day page \(link.lastPathComponent) is not UTF-8 text of a sensible size, so Distavo will not edit it")
                }
                original = data; existing = s
            }
            switch splice(existing: existing, block: block) {
            case .refused(let why): return .skipped(why)
            case .unchanged: return .unchanged(link)
            case .write(let out):
                beforeReplace?()
                if let original {
                    guard let now = try? Data(contentsOf: target), now == original else { continue }
                } else if fm.fileExists(atPath: target.path) { continue }
                do { try Data(out.utf8).write(to: target, options: .atomic) }
                catch { return .skipped("could not write \(target.path): \(error.localizedDescription)") }
                return .written(link)
            }
        }
        return .skipped("the day page \(link.lastPathComponent) kept changing while it was being updated; it is left as it is")
    }
}
