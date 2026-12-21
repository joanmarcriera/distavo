// CockpitStore.swift — what the owner answered to the day board's spoken proposals (cockpit piece 2; spec
// docs/superpowers/specs/2026-12-18-spoken-proposals-design.md), and the section's own model, `SpokenProposals`.
//
// THE STORE is `cockpit-YYYY-MM-DD.json` in the work folder: ONE FILE PER DAY, not per recording. It holds proposal
// ids and the outcome of each ("accepted" / "dismissed") and nothing else: no sentence, no item text, no name, no
// path (an id is two hashes, see `SpokenDone`). Rules:
//  - a proposal with an outcome is not shown again; an item with an ACCEPTED outcome is not proposed again that
//    day at all (it may have been unticked since: the owner did say yes once);
//  - the FIRST outcome of an id stands: a later, different answer for it is ignored and not counted;
//  - reading never writes and never repairs. A missing file is empty. A file that cannot be DECODED (not JSON, wrong
//    shape, written by a newer version) is EMPTY for reading (`readable` false) and stays byte for byte as it is
//    until a new outcome is written; that write sets it aside as `cockpit-YYYY-MM-DD.json.corrupt-<time>` first (the
//    way `reminders-exported.json` does) and starts a new file; if the move fails nothing is written. A file that
//    EXISTS but cannot be read at all (an I/O or permission error: `ioError`) is not "corrupt": `record` throws and
//    moves and overwrites nothing, so no outcome is lost to a transient error;
//  - a write is read-modify-write under one lock and atomic, and creates the work folder when it is missing;
//  - old days' files are never deleted by Distavo (they are a few hundred bytes each).
//
// THE NUMBERS. `counts` and `logLine` give the gate figures: the activity log gets one numbers-only line after each
// outcome ("Day board: spoken proposals today: 3 accepted, 1 dismissed"). `Counts.dismissedExceedAccepted` is the
// stop rule (more "Not this" than "Tick"/"Use") for whoever reads the log after a week of real use.
//
// THE SECTION. `SpokenProposals.compute` reads the board's own model plus the finished sessions' sidecars and
// returns the rows. It writes nothing. Sessions of the board's day only, in the board's state `noteReady` (a running
// recording has no note, a kept-without-note session has none either), `@variant` and `.prev-` notes are not
// sessions of the board; only the NEWEST `maxSessions` are read. A session whose note has no open task while no open item exists is not even opened;
// otherwise its `.segments.json` is read once per compute, and the app computes only when `refreshKey` and
// `fingerprint` say something changed.

import Foundation

public enum CockpitStore {
    public static let currentVersion = 1

    public enum Outcome: String, Codable, Sendable { case accepted, dismissed }

    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        public var outcome: Outcome
        public init(id: String, outcome: Outcome) { self.id = id; self.outcome = outcome }
    }

    public struct Counts: Equatable, Sendable {
        public var accepted: Int
        public var dismissed: Int
        public init(accepted: Int, dismissed: Int) { self.accepted = accepted; self.dismissed = dismissed }
        /// The stop rule: more "Not this" than ticks and plans taken.
        public var dismissedExceedAccepted: Bool { dismissed > accepted }
    }

    public struct Day: Equatable, Sendable {
        public var entries: [Entry]
        /// False when a file exists and could not be read: `entries` is then empty.
        public var readable: Bool
        /// True when the file exists but could not be read (not a decode failure): `readable` is false too.
        public var ioError: Bool
        public init(entries: [Entry], readable: Bool, ioError: Bool = false) {
            self.entries = entries; self.readable = readable; self.ioError = ioError
        }
    }

    public enum StoreError: Error, Equatable, LocalizedError {
        /// The day's file exists and could not be read; nothing was changed.
        case unreadable
        public var errorDescription: String? { "The day's answers could not be read just now, so nothing was saved." }
    }

    private struct File: Codable {
        var version: Int
        var outcomes: [Entry]
    }

    static let lock = NSLock()

    public static func url(workDir: URL, day: Date, timeZone: TimeZone) -> URL {
        workDir.appendingPathComponent("cockpit-\(NoteFrontmatter.dateString(day, timeZone: timeZone)).json")
    }

    public static func load(workDir: URL, day: Date, timeZone: TimeZone) -> Day {
        read(url(workDir: workDir, day: day, timeZone: timeZone))
    }

    private static func read(_ url: URL) -> Day {
        guard FileManager.default.fileExists(atPath: url.path) else { return Day(entries: [], readable: true) }
        guard let data = try? Data(contentsOf: url) else { return Day(entries: [], readable: false, ioError: true) }
        guard let file = try? JSONDecoder().decode(File.self, from: data),
              file.version <= currentVersion else { return Day(entries: [], readable: false) }
        return Day(entries: file.outcomes, readable: true)
    }

    public static func counts(_ day: Day) -> Counts {
        Counts(accepted: day.entries.filter { $0.outcome == .accepted }.count,
               dismissed: day.entries.filter { $0.outcome == .dismissed }.count)
    }

    public static func counts(workDir: URL, day: Date, timeZone: TimeZone) -> Counts {
        counts(load(workDir: workDir, day: day, timeZone: timeZone))
    }

    /// The activity-log line: numbers only.
    public static func logLine(_ c: Counts) -> String {
        "Day board: spoken proposals today: \(c.accepted) accepted, \(c.dismissed) dismissed"
    }

    /// The item part of a proposal id; nil for a plan (`plan:...`) or anything that is not `<item>:<occurrence>`.
    public static func itemKey(ofID id: String) -> String? {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[0] != "plan" else { return nil }
        return String(parts[0])
    }

    /// Items the owner said yes to: not proposed again that day.
    public static func acceptedItemKeys(_ day: Day) -> Set<String> {
        Set(day.entries.filter { $0.outcome == .accepted }.compactMap { itemKey(ofID: $0.id) })
    }

    /// Every id with an outcome: not shown again.
    public static func decided(_ day: Day) -> Set<String> { Set(day.entries.map(\.id)) }

    /// Records one outcome and returns the day's counts. The first outcome of an id stands: an id already there is
    /// left as it is (nothing is written) and the counts come back unchanged. Throws when the file cannot be read
    /// or written; nothing is half written (atomic replace) and nothing is replaced after a failure.
    @discardableResult
    public static func record(id: String, outcome: Outcome, workDir: URL, day: Date, timeZone: TimeZone) throws -> Counts {
        lock.lock(); defer { lock.unlock() }
        let target = url(workDir: workDir, day: day, timeZone: timeZone)
        let fm = FileManager.default
        var current = read(target)
        if current.ioError { throw StoreError.unreadable }
        if !current.readable {
            let stamp = DateFormatter()
            stamp.locale = Locale(identifier: "en_US_POSIX"); stamp.timeZone = timeZone; stamp.dateFormat = "yyyyMMdd-HHmmss"
            let aside = target.deletingLastPathComponent()
                .appendingPathComponent(target.lastPathComponent + ".corrupt-" + stamp.string(from: Date()))
            try fm.moveItem(at: target, to: aside)    // a failed move is a failed record: never an overwrite
            current = Day(entries: [], readable: true)
        }
        var entries = current.entries
        if entries.contains(where: { $0.id == id }) { return counts(current) }
        entries.append(Entry(id: id, outcome: outcome))
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(File(version: currentVersion, outcomes: entries)).write(to: target, options: .atomic)
        return counts(Day(entries: entries, readable: true))
    }
}

// MARK: - The section

public struct SpokenProposalsModel: Equatable, Sendable {
    public var done: [SpokenDone.Proposal] = []
    public var plans: [SpokenPlan.Offer] = []
    public var isEmpty: Bool { done.isEmpty && plans.isEmpty }
    public init(done: [SpokenDone.Proposal] = [], plans: [SpokenPlan.Offer] = []) { self.done = done; self.plans = plans }
}

public enum SpokenProposals {
    /// At most this many "heard" rows at once (the rest come when these are answered).
    public static let maxRows = 12
    /// At most this many sessions of the day are read for proposals.
    public static let maxSessions = 40

    /// May the lone engine label of this recording be taken for the owner? Only for a recorder take (`DroppedFileSheet.
    /// isRecorderTake`) whose who-was-there answer does not say two or more people and whose matched calendar event
    /// (if any) has fewer than two attendees.
    public static func soloGuessAllowed(workDir: URL, base: String) -> Bool {
        if let count = SpeakerHints.load(workDir: workDir, base: base)?.count, count > 1 { return false }
        if let match = CalendarMatchStore.load(workDir: workDir, base: base), match.attendees.count >= 2 { return false }
        return DroppedFileSheet.isRecorderTake(url: URL(fileURLWithPath: base + ".wav"), workDir: workDir, base: base)
    }

    /// Rows for the board's day. Reads; never writes. The NEWEST `maxSessions` finished sessions are read.
    public static func compute(model: DayBoardModel, workDir: URL, ownerName: String, timeZone: TimeZone,
                               maxSessions: Int = SpokenProposals.maxSessions) -> SpokenProposalsModel {
        let store = CockpitStore.load(workDir: workDir, day: model.day, timeZone: timeZone)
        let decided = CockpitStore.decided(store)
        let acceptedItems = CockpitStore.acceptedItemKeys(store)
        var open: [SpokenDone.OpenItem] = []
        var seen = Set<String>()
        let objectives = model.objectives.filter { !$0.isDone && !DayBoard.isPlaceholder($0.title) }.map { SpokenDone.OpenItem(item: $0, isObjective: true) }
        let tasks = model.openTasks.map { SpokenDone.OpenItem(item: $0.item, isObjective: false, noteStart: $0.noteDate) }
        for o in objectives + tasks where seen.insert(o.item.id).inserted {
            if !acceptedItems.contains(ActionItems.stableHash(o.item.id)) { open.append(o) }
        }
        var done: [SpokenDone.Proposal] = [], plans: [SpokenPlan.Offer] = []
        let finished = model.sessions.filter { $0.state == .noteReady && $0.notePath != nil }
        for s in finished.sorted(by: { $0.start < $1.start }).suffix(maxSessions) {
            guard let path = s.notePath else { continue }
            let noteText = noteText(at: path)
            let hasTasks = ActionItems.parse(noteText).contains { !$0.isDone && !DayBoard.isPlaceholder($0.title) }
            guard !open.isEmpty || hasTasks, let segments = TranscriptSegments.load(workDir: workDir, base: s.base) else { continue }
            let solo = soloGuessAllowed(workDir: workDir, base: s.base)
            let owners = SpokenOwner.labels(segments: segments, names: SpeakerNames.load(workDir: workDir, base: s.base), noteOwner: ownerName,
                                            channelOwner: TranscriptMeta.load(workDir: workDir, base: s.base)?.ownerSpeaker,
                                            soloGuessAllowed: solo)
            guard !owners.isEmpty else { continue }
            let start = s.start
            done += SpokenDone.proposals(base: s.base, segments: segments, ownerLabels: owners, ownerName: ownerName,
                                         openItems: open, sessionStart: start).filter { !decided.contains($0.id) }
            if let offer = SpokenPlan.offer(base: s.base, segments: segments, ownerLabels: owners, ownerName: ownerName, noteText: noteText,
                                            sessionStart: start, timeZone: timeZone, soloAllowed: solo), !decided.contains(offer.id) {
                plans.append(offer)
            }
        }
        done.sort { $0.heardAt != $1.heardAt ? $0.heardAt < $1.heardAt : $0.id < $1.id }
        plans.sort { $0.heardAt != $1.heardAt ? $0.heardAt < $1.heardAt : $0.id < $1.id }
        return SpokenProposalsModel(done: Array(done.prefix(maxRows)), plans: plans)
    }

    /// The decision the app's gate makes: rows only while `cockpit.day_board` AND `cockpit.spoken_proposals` are on.
    /// nil = off: the board's model and key are exactly piece 1's.
    public static func computeIfActive(config: CockpitConfig, model: DayBoardModel, workDir: URL, ownerName: String,
                                       timeZone: TimeZone) -> SpokenProposalsModel? {
        guard config.spokenProposalsActive else { return nil }
        return compute(model: model, workDir: workDir, ownerName: ownerName, timeZone: timeZone)
    }

    /// What the app appends to `DayBoard.refreshKey`: "" while the option is off (the key is piece 1's), else
    /// "|spoken:<hash>" (see `fingerprint`).
    public static func refreshKeyPart(config: CockpitConfig, day: Date, workDir: URL, timeZone: TimeZone,
                                      sessions: [DayBoard.Session], ownerName: String) -> String {
        guard config.spokenProposalsActive else { return "" }
        return "|" + fingerprint(day: day, workDir: workDir, timeZone: timeZone, sessions: sessions, ownerName: ownerName)
    }

    private static func noteText(at url: URL) -> String {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue <= ActionItems.maxNoteBytes, let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return text
    }

    /// A stat-only key of what the proposals depend on beyond the board's own key: for each finished session of the
    /// model (its own note path and base, not a listing by the date in a file name) the note, the timed transcript,
    /// speaker names, meta, who-was-there answer and calendar sidecar; the day's store; and the note owner's name.
    public static func fingerprint(day: Date, workDir: URL, timeZone: TimeZone, sessions: [DayBoard.Session], ownerName: String) -> String {
        let fm = FileManager.default
        func stamp(_ url: URL) -> String {
            let a = try? fm.attributesOfItem(atPath: url.path)
            return "\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0):\((a?[.size] as? NSNumber)?.intValue ?? -1)"
        }
        var parts = ["o:\(ownerName)", "x:\(stamp(CockpitStore.url(workDir: workDir, day: day, timeZone: timeZone)))"]
        for s in sessions where s.state == .noteReady {
            guard let path = s.notePath else { continue }
            parts.append("n:\(s.base):\(stamp(path))")
            parts.append("g:\(s.base):\(stamp(TranscriptSegments.url(workDir: workDir, base: s.base)))")
            parts.append("r:\(s.base):\(stamp(SpeakerNames.url(workDir: workDir, base: s.base)))")
            parts.append("m:\(s.base):\(stamp(TranscriptMeta.url(workDir: workDir, base: s.base)))")
            parts.append("h:\(s.base):\(stamp(SpeakerHints.url(workDir: workDir, base: s.base)))")
            parts.append("c:\(s.base):\(stamp(CalendarMatchStore.url(workDir: workDir, base: s.base)))")
        }
        return "spoken:" + ActionItems.stableHash(parts.joined(separator: "\n"))
    }
}
