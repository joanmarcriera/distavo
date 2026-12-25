// DayBoard.swift — the model behind the day board (cockpit piece 1; spec docs/day-board.md). No model call, no
// live text, no voice matching: it is a pure function of the notes and work folders, the day file and what the app
// says about the queue, so a window only renders it.
//
// Sources, all read-only (`build` writes nothing, not even the `days` folder):
//  - sessions: `NotesLibrary.scan` entries of the day, non-variant, in time order (the same filter and sort as
//    `DayLog.render`), plus the app's `Extra.pending` (being processed, waiting, kept without a note) whose start is
//    that day and which have no note yet;
//  - open tasks: `ActionItems.parse` of each of those notes, exactly as `DayLog.render` does (not the capped
//    `ActionItems.scan`), so the counts are the day log's; unnamed voices and warnings use the day log's own readers;
//  - people: `PeoplePages.collect` (owner-confirmed names, never the owner) with a meeting today that was NOT
//    recognised by voice alone come first. After them (marked `byVoice`, "recognised by voice" in the window) come
//    people named today by a REMEMBERED voice: the `by_voice` names of `.speaker-names.json` that are also profile
//    names in the voice store (`rememberedVoices`, given by the app: a voice is remembered only because the owner
//    named it) and pass `PeoplePages.isPersonName`, never the owner. A voice guess that is not a remembered profile
//    stays out, and so do its tasks. Their open tasks come from `MeetingBrief.entries`, then split three ways: they
//    owe (the owner of the task is that person), you owe (the owner is the note owner), also open (everything else
//    of their meetings, unassigned included). A first name alone that the person shares with the NOTE OWNER ("owner:
//    Dana", guest Dana Smith, owner Dana Owner) is never theirs unless the person's page lists it as their alias;
//    it goes to you owe;
//  - a session whose note has no title of its own (its title is only the recording's base name) carries a `gist`:
//    the first highlight, else the first summary line or sentence (`DayBoard.gist`, no model);
//  - objectives and yesterday's offers: `DayPlan`.
// Limits it inherits: `ActionItems.scan` looks at the newest `maxNotesExamined` (500) notes, so a task of a meeting
// older than that is not in a person's lists.
//
// `ribbon` places the sessions on a day line (08:00-19:00 widened to fit the day and the clock); `fingerprint` is a
// cheap stat-only key of the files the board depends on, so a periodic refresh can skip a rebuild when nothing
// changed. Times are in the injected `TimeZone` (tests never touch the process zone).

import Foundation

public struct DayBoardModel: Equatable, Sendable {
    public var day: Date
    public var sessions: [DayBoard.Session]
    public var people: [DayBoard.Person]
    /// Open `- [ ]` lines of today's notes, in session order.
    public var openTasks: [DayBoard.TaskRow]
    /// Every checkbox line of today's day file, open and done, in file order.
    public var objectives: [ActionItem]
    public var objectivesStamp: DayPlan.Stamp?
    /// False when today's day file is not UTF-8 text: nothing can be added to it.
    public var objectivesReadable: Bool
    public var carryOver: DayPlan.CarryOver?
    /// One row per note of today with SPEAKER_nn labels still in it.
    public var unnamedVoices: [DayBoard.UnnamedVoices]
    /// One row per note of today with "Check this note" bullets.
    public var warnings: [DayBoard.WarningRow]
    public var recordingSince: Date?

    /// Today's open tasks by note, the newest session first (a session without open tasks is not listed).
    public var openTaskGroups: [DayBoard.TaskGroup] {
        sessions.reversed().compactMap { s in
            guard let path = s.notePath else { return nil }
            let rows = openTasks.filter { $0.notePath == path }
            return rows.isEmpty ? nil : DayBoard.TaskGroup(session: s, tasks: rows)
        }
    }

    public var unnamedLabelCount: Int { unnamedVoices.reduce(0) { $0 + $1.labels.count } }
    public var warningBulletCount: Int { warnings.reduce(0) { $0 + $1.bullets.count } }
}

public enum DayBoard {
    public struct Session: Equatable, Sendable, Identifiable {
        public enum State: Equatable, Sendable { case noteReady, processing, waiting, keptWithoutNote }
        public var base: String
        public var title: String
        public var start: Date
        public var durationSeconds: Double?
        public var state: State
        public var notePath: URL?
        /// Why a recording is kept without a note ("too short", "failed").
        public var reason: String?
        /// A line taken from the note itself when its title is only the recording's name; nil otherwise.
        public var gist: String?
        public var id: String { base }
        /// What the window shows as the session's text; `title` is then its tooltip.
        public var displayText: String { gist ?? title }
        /// Whole minutes as the day log rounds them (at least 1); nil when the length is unknown.
        public var minutes: Int? { durationSeconds.flatMap { $0 > 0 ? max(1, Int(($0 / 60).rounded())) : nil } }
    }

    public struct TaskRow: Equatable, Sendable, Identifiable {
        public var item: ActionItem
        public var noteTitle: String
        public var notePath: URL
        public var noteDate: Date
        public var id: String { item.id }
    }

    public struct TaskGroup: Equatable, Sendable, Identifiable {
        public var session: Session
        public var tasks: [TaskRow]
        public var id: String { session.id }
    }

    public struct EarlierMeeting: Equatable, Sendable {
        public var date: Date
        public var title: String
        public var notePath: URL
    }

    public struct Person: Equatable, Sendable, Identifiable {
        public var name: String
        public var role: String
        public var organisation: String
        /// Bases of today's notes this person is confirmed in.
        public var todayBases: [String]
        public var meetingsTotal: Int
        public var lastEarlier: EarlierMeeting?
        public var theyOwe: [TaskRow]
        public var youOwe: [TaskRow]
        public var alsoOpen: [TaskRow]
        /// Named today only by a remembered voice, not by the owner ("recognised by voice").
        public var byVoice = false
        public var id: String { name }
        public var openCount: Int { theyOwe.count + youOwe.count + alsoOpen.count }
    }

    public struct UnnamedVoices: Equatable, Sendable, Identifiable {
        public var base: String
        public var title: String
        public var notePath: URL
        public var labels: [String]
        public var id: String { base }
    }

    public struct WarningRow: Equatable, Sendable, Identifiable {
        public var base: String
        public var title: String
        public var notePath: URL
        public var bullets: [String]
        public var id: String { base }
    }

    /// What only the app knows.
    public struct Extra: Equatable, Sendable {
        public struct Pending: Equatable, Sendable {
            public var base: String
            public var title: String?
            /// When the recording started; nil = not known, so not placed on any day.
            public var start: Date?
            public var durationSeconds: Double?
            public var state: Session.State
            public var reason: String?
            public init(base: String, title: String?, start: Date?, durationSeconds: Double?, state: Session.State, reason: String?) {
                self.base = base; self.title = title; self.start = start
                self.durationSeconds = durationSeconds; self.state = state; self.reason = reason
            }
        }
        public var recordingSince: Date?
        public var pending: [Pending]
        public init(recordingSince: Date? = nil, pending: [Pending] = []) {
            self.recordingSince = recordingSince; self.pending = pending
        }
        /// What a periodic refresh compares: a change here means the board must be rebuilt.
        public var key: String {
            "\(recordingSince?.timeIntervalSince1970 ?? 0)|" + pending.map { "\($0.base):\($0.state):\($0.reason ?? "")" }.joined(separator: ",")
        }
    }

    // MARK: Build

    public static func build(day: Date, notesDir: URL, workDir: URL, ownerName: String,
                             glossary: NameGlossary = NameGlossary(), timeZone: TimeZone = .current,
                             extra: Extra = Extra(), cache: NotesLibraryCache? = nil,
                             now: Date = Date(), rememberedVoices: Set<String> = []) -> DayBoardModel {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let all = NotesLibrary.scan(notesDir: notesDir, workDir: workDir, cache: cache, timeZone: timeZone)
        let todays = all.filter { !$0.isVariant && cal.isDate($0.date, inSameDayAs: day) }
            .sorted { $0.date != $1.date ? $0.date < $1.date : $0.base < $1.base }

        var sessions: [Session] = [], tasks: [TaskRow] = [], unnamed: [UnnamedVoices] = [], warnings: [WarningRow] = []
        for e in todays {
            let text = (try? String(contentsOf: e.notePath, encoding: .utf8)) ?? ""
            sessions.append(Session(base: e.base, title: e.title, start: e.date, durationSeconds: e.durationSeconds,
                                    state: .noteReady, notePath: e.notePath, reason: nil,
                                    gist: isBaseNameTitle(e.title, base: e.base) ? gist(ofNote: text) : nil))
            for item in ActionItems.parse(text, notePath: e.notePath.path) where !item.isDone && !isPlaceholder(item.title) {
                tasks.append(TaskRow(item: item, noteTitle: e.title, notePath: e.notePath, noteDate: e.date))
            }
            let labels = DayLog.unnamedSpeakers(in: text)
            if !labels.isEmpty { unnamed.append(UnnamedVoices(base: e.base, title: e.title, notePath: e.notePath, labels: labels)) }
            let bullets = DayLog.warningBullets(in: text)
            if !bullets.isEmpty { warnings.append(WarningRow(base: e.base, title: e.title, notePath: e.notePath, bullets: bullets)) }
        }
        // A recording the queue knows that has no note yet. A note, a variant of it or a row of another day wins/leaves.
        let haveNote = Set(all.map(\.base))
        var seenPending = Set<String>()
        for p in extra.pending {
            guard let start = p.start, cal.isDate(start, inSameDayAs: day), !haveNote.contains(p.base),
                  seenPending.insert(p.base).inserted else { continue }
            sessions.append(Session(base: p.base, title: p.title ?? p.base, start: start, durationSeconds: p.durationSeconds,
                                    state: p.state, notePath: nil, reason: p.reason))
        }
        sessions.sort { $0.start != $1.start ? $0.start < $1.start : $0.base < $1.base }

        let plan = DayPlan.load(day: day, notesDir: notesDir, timeZone: timeZone)
        return DayBoardModel(
            day: day, sessions: sessions,
            people: people(todays: todays, all: all, notesDir: notesDir, workDir: workDir, ownerName: ownerName,
                           glossary: glossary, timeZone: timeZone, cache: cache, cal: cal,
                           remembered: Set(rememberedVoices.map { $0.lowercased() })),
            openTasks: tasks, objectives: plan.objectives, objectivesStamp: plan.stamp, objectivesReadable: plan.readable,
            carryOver: DayPlan.carryOver(to: day, notesDir: notesDir, timeZone: timeZone),
            unnamedVoices: unnamed, warnings: warnings, recordingSince: extra.recordingSince)
    }

    private static func people(todays: [NoteEntry], all: [NoteEntry], notesDir: URL, workDir: URL, ownerName: String,
                               glossary: NameGlossary, timeZone: TimeZone, cache: NotesLibraryCache?, cal: Calendar,
                               remembered: Set<String>) -> [Person] {
        guard !todays.isEmpty else { return [] }
        let todayBases = Set(todays.map(\.base))
        let pages = PeoplePages.known(notesDir: notesDir)
        var spellings: [String: String] = [:]
        for p in pages { for s in [p.name] + p.aliases where spellings[s.lowercased()] == nil { spellings[s.lowercased()] = p.name } }
        let collected = PeoplePages.collect(notesDir: notesDir, workDir: workDir, ownerName: ownerName, glossary: glossary,
                                            known: spellings, timeZone: timeZone, cache: cache)
        // Confirmed today: a meeting of today that the owner named (a recognised-by-voice appearance does not count).
        let here = collected.filter { p in p.meetings.contains { todayBases.contains($0.base) && !$0.byVoice } }
        func firstToday(_ p: PeoplePages.Person, voice: Bool) -> Date {
            p.meetings.filter { todayBases.contains($0.base) && $0.byVoice == voice }.map(\.date).min() ?? .distantFuture
        }
        func inOrder(_ people: [PeoplePages.Person], voice: Bool) -> [PeoplePages.Person] {
            people.sorted { firstToday($0, voice: voice) != firstToday($1, voice: voice)
                ? firstToday($0, voice: voice) < firstToday($1, voice: voice) : $0.name.lowercased() < $1.name.lowercased() }
        }
        let ordered = inOrder(here, voice: false)
        let (voiceOnly, brief) = voicePeople(all: all, workDir: workDir, collected: collected, spellings: spellings,
                                             confirmed: Set(ordered.map { $0.name.lowercased() }), todayBases: todayBases,
                                             ownerName: ownerName, remembered: remembered)
        let voiceOrdered = inOrder(voiceOnly, voice: true)
        let everyone = ordered + voiceOrdered
        guard !everyone.isEmpty else { return [] }
        let voiceNames = Set(voiceOrdered.map(\.name))
        let open = ActionItems.scan(notesDir: notesDir, maxNotes: ActionItems.maxNotesExamined, maxItems: 2_000).flatMap(\.items)
        let entries = MeetingBrief.entries(for: everyone.map(\.name), pages: pages, people: brief, open: open)
        let startOfToday = todays.first.map { cal.startOfDay(for: $0.date) } ?? .distantPast
        let ownerFirst = plainName(ownerName).split(separator: " ").first.map(String.init) ?? ""
        var out: [Person] = []
        for e in entries {
            guard let person = e.person, everyone.contains(where: { $0.name == person.name }) else { continue }
            let byPath = Dictionary(person.meetings.map { ($0.notePath.standardizedFileURL.path, $0) }, uniquingKeysWith: { a, _ in a })
            func row(_ item: ActionItem) -> TaskRow? {
                let url = URL(fileURLWithPath: item.notePath)
                guard let m = byPath[url.standardizedFileURL.path] else { return nil }
                return TaskRow(item: item, noteTitle: m.title, notePath: m.notePath, noteDate: m.date)
            }
            // A bare first name that the person shares with the note owner is not proof it is the person's.
            var theirs = e.theirs, others = e.others
            if !ownerFirst.isEmpty, plainName(person.name).split(separator: " ").first.map(String.init) == ownerFirst {
                let called = Set(([person.name] + person.aliases + (pages.first { $0.name == person.name }?.aliases ?? [])).map(plainName))
                let ambiguous = theirs.filter { plainName($0.owner ?? "") == ownerFirst && !called.contains(ownerFirst) }
                let ids = Set(ambiguous.map(\.id))
                theirs = theirs.filter { !ids.contains($0.id) }
                others = ambiguous + others
            }
            let mine = others.filter { isNoteOwner($0.owner, ownerName: ownerName) }
            let mineIDs = Set(mine.map(\.id))
            let earlier = person.meetings.first { $0.date < startOfToday }
            var built = Person(
                name: person.name, role: e.role, organisation: e.organisation,
                todayBases: person.meetings.filter { todayBases.contains($0.base) }.sorted { $0.date < $1.date }.map(\.base),
                meetingsTotal: person.meetings.count,
                lastEarlier: earlier.map { EarlierMeeting(date: $0.date, title: $0.title, notePath: $0.notePath) },
                theyOwe: theirs.compactMap(row), youOwe: mine.compactMap(row),
                alsoOpen: others.filter { !mineIDs.contains($0.id) }.compactMap(row))
            built.byVoice = voiceNames.contains(person.name)
            out.append(built)
        }
        return out
    }

    static func plainName(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".,;"))).lowercased()
    }

    /// People named today by a remembered voice and not confirmed by hand today, and `collected` with their
    /// meetings added (so their tasks, earlier meetings and counts come from the same sources as everyone's).
    private static func voicePeople(all: [NoteEntry], workDir: URL, collected: [PeoplePages.Person], spellings: [String: String],
                                    confirmed: Set<String>, todayBases: Set<String>, ownerName: String,
                                    remembered: Set<String>) -> (only: [PeoplePages.Person], brief: [PeoplePages.Person]) {
        guard !remembered.isEmpty else { return ([], collected) }
        let owner = plainName(ownerName)
        var byName: [String: PeoplePages.Person] = Dictionary(collected.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        var voiceKeys = Set<String>()
        for e in all where !e.isVariant {
            guard let names = SpeakerNames.load(workDir: workDir, base: e.base), let guessed = names.byVoice, !guessed.isEmpty else { continue }
            let guessedKeys = Set(guessed.map { $0.lowercased() })
            for spelled in Set(names.names.values) where guessedKeys.contains(spelled.lowercased()) {
                let name = spellings[spelled.lowercased()] ?? spelled
                guard remembered.contains(spelled.lowercased()) || remembered.contains(name.lowercased()),
                      PeoplePages.isPersonName(name), plainName(name) != owner, plainName(spelled) != owner else { continue }
                let key = name.lowercased()
                var p = byName[key] ?? PeoplePages.Person(name: name)
                if !p.meetings.contains(where: { $0.base == e.base }) {
                    p.meetings.append(PeoplePages.Meeting(base: e.base, date: e.date, title: e.title, notePath: e.notePath,
                                                          spoke: true, byVoice: true))
                    p.meetings.sort { $0.date != $1.date ? $0.date > $1.date : $0.base < $1.base }
                }
                byName[key] = p
                voiceKeys.insert(key)
            }
        }
        let only = voiceKeys.filter { !confirmed.contains($0) }.compactMap { byName[$0] }
            .filter { p in p.meetings.contains { todayBases.contains($0.base) && $0.byVoice } }
        return (only, Array(byName.values))
    }

    /// The task's owner is the note owner: their full name, first name, or "me".
    static func isNoteOwner(_ owner: String?, ownerName: String) -> Bool {
        func plain(_ s: String) -> String {
            s.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".,;"))).lowercased()
        }
        guard let owner, !plain(owner).isEmpty else { return false }
        var names: Set<String> = ["me", "myself"]
        let mine = plain(ownerName)
        if !mine.isEmpty { names.insert(mine); if let first = mine.split(separator: " ").first { names.insert(String(first)) } }
        return names.contains(plain(owner))
    }

    /// When a recording started, read from its base name ("Meeting 2026-12-17 13.00.00"); nil when it has no date.
    public static func startDate(ofBase base: String, timeZone: TimeZone) -> Date? {
        NotesLibrary.dateInName(base, timeZone: timeZone)
    }

    // MARK: Ribbon

    public struct Ribbon: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// A session with a note: a solid block.
            case note
            /// A session without one yet (processing, waiting, kept): a thin line.
            case noNote
            /// The recording running now: an outlined block ending at the clock.
            case recording
        }
        public struct Block: Equatable, Sendable, Identifiable {
            public var id: String
            public var kind: Kind
            /// 0...1 across the window.
            public var start: Double
            public var end: Double
        }
        public var startHour: Int
        public var endHour: Int
        public var hours: [Int]
        public var blocks: [Block]
        /// The clock as a fraction, only when `now` is on the board's day and inside the window.
        public var now: Double?
    }

    public static let defaultStartHour = 8
    public static let defaultEndHour = 19

    public static func ribbon(_ model: DayBoardModel, now: Date, timeZone: TimeZone) -> Ribbon {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let dayStart = cal.startOfDay(for: model.day)
        // Wall-clock hours (calendar components), not elapsed time: on the two clock-change days a block must line
        // up with the hour label under it. Days after the board's day count 24 each (a session past midnight).
        func hours(_ d: Date) -> Double {
            let c = cal.dateComponents([.hour, .minute, .second], from: d)
            let days = cal.dateComponents([.day], from: dayStart, to: cal.startOfDay(for: d)).day ?? 0
            return Double(days * 24 + (c.hour ?? 0)) + Double(c.minute ?? 0) / 60 + Double(c.second ?? 0) / 3600
        }
        let onDay = cal.isDate(now, inSameDayAs: model.day)
        struct Span { var id: String; var kind: Ribbon.Kind; var from: Double; var to: Double }
        var spans: [Span] = model.sessions.map { s in
            let from = hours(s.start)
            // The end on the wall clock too; a repeated hour (clocks back) never makes a block end before it starts.
            return Span(id: s.id, kind: s.state == .noteReady ? .note : .noNote, from: from,
                        to: max(hours(s.start.addingTimeInterval(s.durationSeconds ?? 60)), from + 1.0 / 3600))
        }
        if let since = model.recordingSince, onDay {
            spans.append(Span(id: "recording", kind: .recording, from: hours(since), to: max(hours(now), hours(since))))
        }
        var lo = Double(defaultStartHour), hi = Double(defaultEndHour)
        for s in spans { lo = min(lo, s.from); hi = max(hi, s.to) }
        if onDay { lo = min(lo, hours(now)); hi = max(hi, hours(now)) }
        let startHour = max(0, Int(lo.rounded(.down))), endHour = min(24, max(startHour + 1, Int(hi.rounded(.up))))
        let width = Double(endHour - startHour)
        func f(_ h: Double) -> Double { min(1, max(0, (h - Double(startHour)) / width)) }
        let clock = hours(now)
        return Ribbon(startHour: startHour, endHour: endHour, hours: Array(startHour...endHour),
                      blocks: spans.map { Ribbon.Block(id: $0.id, kind: $0.kind, start: f($0.from), end: f($0.to)) },
                      now: onDay && clock >= Double(startHour) && clock <= Double(endHour) ? f(clock) : nil)
    }

    // MARK: Refresh key

    /// The whole key a periodic refresh compares: the fingerprint, the board's day (so the first refresh after
    /// midnight rebuilds even when no file changed), the app's `Extra` and the remembered voice names.
    public static func refreshKey(day: Date, notesDir: URL, workDir: URL, timeZone: TimeZone, extra: Extra,
                                  rememberedVoices: Set<String>) -> String {
        fingerprint(day: day, notesDir: notesDir, workDir: workDir, timeZone: timeZone)
            + "|\(NoteFrontmatter.dateString(day, timeZone: timeZone))|\(extra.key)|"
            + rememberedVoices.map { $0.lowercased() }.sorted().joined(separator: ",")
    }

    /// A key of everything the board is built from, by listing and `stat` only (no file is opened): the notes folder,
    /// the day files, the people pages, the work folder's markers and the speaker sidecars of the day's notes. A
    /// periodic refresh rebuilds only when it changes (and when the app's `Extra` does).
    public static func fingerprint(day: Date, notesDir: URL, workDir: URL, timeZone: TimeZone) -> String {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        func stamp(_ url: URL) -> String {
            let v = try? url.resourceValues(forKeys: Set(keys))
            return "\(v?.contentModificationDate?.timeIntervalSince1970 ?? 0):\(v?.fileSize ?? -1)"
        }
        func listing(_ dir: URL, only ext: String? = nil) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? [])
                .filter { ext == nil || $0.pathExtension.lowercased() == ext }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
        let iso = NoteFrontmatter.dateString(day, timeZone: timeZone)
        var parts: [String] = []
        let notes = listing(notesDir, only: "md")
        for u in notes { parts.append("n:\(u.lastPathComponent):\(stamp(u))") }
        for u in listing(notesDir.appendingPathComponent(DayPlan.folderName, isDirectory: true)) { parts.append("d:\(u.lastPathComponent):\(stamp(u))") }
        for u in listing(PeoplePages.folder(notesDir: notesDir)) { parts.append("p:\(u.lastPathComponent):\(stamp(u))") }
        parts.append("w:\(stamp(workDir))")
        for u in listing(workDir.appendingPathComponent(".state", isDirectory: true)) { parts.append("s:\(u.lastPathComponent):\(stamp(u))") }
        // Sidecars that can change without the work folder or a note changing: only for the day's own notes.
        for u in notes where u.lastPathComponent.contains(iso) {
            let base = u.deletingPathExtension().lastPathComponent
            parts.append("r:\(base):\(stamp(SpeakerNames.url(workDir: workDir, base: base)))")
            parts.append("h:\(base):\(stamp(SpeakerHints.url(workDir: workDir, base: base)))")
        }
        return ActionItems.stableHash(parts.joined(separator: "\n"))
    }

    // MARK: The gist of an untitled note

    /// The most a gist shows.
    public static let gistLimit = 90

    /// True when a note's title is only what the file is called ("Meeting 2026-12-17 09.10.00"): no title of its own.
    static func isBaseNameTitle(_ title: String, base: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespaces)
        if t == base.replacingOccurrences(of: "_", with: " ") { return true }
        return t.range(of: #"^(?:[A-Za-z]+\s+)?\d{4}-\d{2}-\d{2}(?:[ T_]\d{2}[.:]\d{2}(?:[.:]\d{2})?)?$"#, options: .regularExpression) != nil
    }

    /// One line of what the note says, for a note with no title of its own, or nil: the first highlight, else the
    /// first line or sentence of a summary section, else the first line or sentence of any other section that is not
    /// working material (speakers, ledger, tasks, corrections, statistics). Deterministic, no model. Frontmatter,
    /// the warnings block (any `>` line), code, tables and checkbox lines are skipped; Markdown marks, a leading star
    /// and "mm:ss" are removed; control and bidi characters are dropped; at most `gistLimit` characters.
    /// `skippingHeadings` (lower-cased prefixes) and `accepting` narrow what may be chosen (`NotesLibrary`'s note
    /// names); the board itself passes neither.
    public static func gist(ofNote note: String, skippingHeadings: [String] = [],
                            accepting accept: (String) -> Bool = { _ in true }) -> String? {
        var lines = note.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let close = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            lines.removeSubrange(0...close)
        }
        struct Section { var heading: String?; var lines: [String] = [] }
        var sections = [Section(heading: nil)]
        var fence = false
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence.toggle(); continue }
            if fence || t.hasPrefix(">") { continue }
            if t.hasPrefix("#") {
                let marks = t.prefix { $0 == "#" }.count
                let text = t.dropFirst(marks).trimmingCharacters(in: .whitespaces)
                sections.append(Section(heading: marks >= 2 ? headingKey(text) : nil))
                continue
            }
            if t.hasPrefix("**"), t.hasSuffix("**") || t.hasSuffix("**:"), t.count > 4,
               t.split(separator: " ").count <= 4, !t.dropFirst(2).dropLast(2).contains("*") {
                sections.append(Section(heading: headingKey(t))); continue
            }
            sections[sections.count - 1].lines.append(raw)
        }
        let highlights = sections.filter { $0.heading.map { $0.contains("highlight") || $0.hasPrefix("destacat") || $0.hasPrefix("destacad") } ?? false }
        let summaries = sections.filter { s in
            guard let h = s.heading else { return false }
            return h.contains("summary") || h.hasPrefix("resum") || h.contains("key points") || h.contains("punts clau")
                || h.contains("puntos clave") || h.contains("overview")
        }
        let working = ["speakers", "facts ledger", "tasks", "action items", "possible transcription corrections", "key moments",
                       "tracked terms", "questions asked", "points to cover", "conversation statistics", "open questions"]
        let others = sections.filter { s in
            guard let h = s.heading else { return true }
            return !(working + skippingHeadings).contains { h.hasPrefix($0) }
        }
        for group in [highlights, summaries, others] {
            for s in group { if let g = firstText(in: s.lines, accepting: accept) { return g } }
        }
        return nil
    }

    private static func headingKey(_ text: String) -> String {
        text.replacingOccurrences(of: "*", with: "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ":"))).lowercased()
    }

    private static func firstText(in lines: [String], accepting accept: (String) -> Bool) -> String? {
        for raw in lines {
            let t = raw.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("|") || t.hasPrefix("---") || t.hasPrefix("===") { continue }
            if ActionItems.parseLine(raw) != nil { continue }
            var text = t
            if let m = text.range(of: #"^(?:[-*+•]|\d{1,9}[.)])\s+"#, options: .regularExpression) {
                text = String(text[m.upperBound...])
            } else if let end = text.range(of: #"[.!?](?=\s|$)"#, options: .regularExpression) {
                text = String(text[..<end.upperBound])   // prose: its first sentence
            }
            if let g = cleanGist(text), !isPlaceholder(g), accept(g) { return g }
        }
        return nil
    }

    /// A line with which a note says there is nothing ("None stated.", "- [ ] none stated", "N/A"): never a
    /// session's gist and never a task on the board. The day log still counts such a box, so the two can
    /// differ by it. Compared without Markdown marks, case and closing punctuation.
    static func isPlaceholder(_ text: String) -> Bool {
        let junk = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "*_`.:;-–—!()[]"))
        let t = text.trimmingCharacters(in: junk).lowercased()
        return t.isEmpty || placeholders.contains(t)
    }

    private static let placeholders: Set<String> = [
        "none stated", "none", "n/a", "na", "not stated", "nothing stated", "none mentioned", "none identified",
        "none recorded", "no tasks", "no tasks stated", "no action items", "no action items stated",
    ]

    private static func cleanGist(_ raw: String) -> String? {
        var s = raw
        s = s.replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        for mark in ["**", "__", "*", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.properties.isWhitespace { out.append(" "); continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: out.append(u)
            }
        }
        s = String(out).split(separator: " ").joined(separator: " ")
        if s.hasPrefix("⭐") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if let m = s.range(of: #"^\d{1,2}:\d{2}(?::\d{2})?\s*"#, options: .regularExpression) { s = String(s[m.upperBound...]) }
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if s.count > gistLimit {
            let head = String(s.prefix(gistLimit - 1))
            if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > gistLimit / 2 {
                s = String(head[..<space]) + "…"
            } else { s = head + "…" }
        }
        return s
    }
}
