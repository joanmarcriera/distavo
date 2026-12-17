// AskLaterPolicy.swift — "Ask me later" for the end-of-recording question (Vikunja #4020).
//
// Pure policy, no UI and no timers, so it is unit-tested with a fake clock. The app target (the modal NSAlert
// of MeetingCaptureController.askSpeakers) asks `nextStep(now:)` and renders the answer.
//   - Delay choices: 5 / 15 / 60 minutes, or "after my next call" (the next recording's stop).
//   - One reminder when due, a second one if ignored, then it gives up and leaves a
//     "N meetings need names" menu item: never nag forever.
//   - Persistence: `<base>.ask-later.json` in the work dir, so a quit or relaunch keeps the answer pending.
//     `loadAll` takes the base from the FILE NAME: a calendar rename moves `<oldBase>.*` by prefix and leaves the
//     base inside the JSON stale. The app (Core/WatcherController+NamesLater.swift) arms one timer for `nextWake`
//     and none when nothing is timed; the owner being busy (recording, another question open) postpones a reminder
//     without counting it (`dueNow`).
import Foundation

public struct AskLaterEntry: Codable, Equatable, Sendable {
    public var base: String
    /// When the next reminder is due; nil while waiting for the next call to end.
    public var due: Date?
    /// Reminders already shown (0 before the first one).
    public var reminded: Int
    public var afterNextCall: Bool
    /// When the meeting started, for "Who was in your 14:30 meeting?". Additive: absent in older files.
    public var meetingStart: Date?
    /// When the entry was written, so an "after my next call" that never came can become a timed one. Additive.
    public var created: Date?

    public init(base: String, due: Date?, reminded: Int = 0, afterNextCall: Bool = false, meetingStart: Date? = nil,
                created: Date? = nil) {
        self.base = base; self.due = due; self.reminded = reminded; self.afterNextCall = afterNextCall
        self.meetingStart = meetingStart; self.created = created
    }
}

public enum AskLaterChoice: Equatable, Sendable {
    case minutes(Int)       // 5, 15 or 60
    case afterNextCall

    /// The pop-up in the question: the default (15 min) first.
    public static let menu: [AskLaterChoice] = [.minutes(AskLaterPolicy.defaultMinutes), .minutes(5), .minutes(60), .afterNextCall]

    public var title: String {
        switch self {
        case .afterNextCall: return "After my next call"
        case .minutes(let m) where m == 60: return "In 1 hour"
        case .minutes(let m): return "In \(m) minutes"
        }
    }
}

public enum AskLaterStep: Equatable, Sendable {
    case wait
    case remind
    /// Reminders are used up: show "N meetings need names" in the menu instead.
    case leaveInMenu
}

public enum AskLaterPolicy {
    public static let defaultMinutes = 15
    /// First reminder plus one repeat.
    public static let maxReminders = 2
    /// Gap before the repeat reminder.
    public static let repeatInterval: TimeInterval = 30 * 60

    public static func start(base: String, choice: AskLaterChoice, now: Date, meetingStart: Date? = nil) -> AskLaterEntry {
        switch choice {
        case .minutes(let m):
            return AskLaterEntry(base: base, due: now.addingTimeInterval(Double(max(1, m)) * 60), meetingStart: meetingStart,
                                 created: now)
        case .afterNextCall:
            return AskLaterEntry(base: base, due: nil, afterNextCall: true, meetingStart: meetingStart, created: now)
        }
    }

    /// How a recording ended. Only a call somebody ended (a stop from the menu, the shortcut or a link, or the
    /// call app letting go of the microphone) counts as "my next call": after a silence or length-cap stop
    /// nobody was there, and a quit or a day session is not a call.
    public enum StopKind: Equatable, Sendable { case manual, callEnded, silence, durationCap, quitting, daySession }

    public static func countsAsNextCall(_ kind: StopKind) -> Bool { kind == .manual || kind == .callEnded }

    /// An "after my next call" entry that has waited longer than this becomes a timed one.
    public static let nextCallPatience: TimeInterval = 24 * 3600

    /// What the reminders do on one tick. A reminder that cannot be presented (the owner is busy, notifications
    /// are off) is neither counted nor lost: the entry stays as it is. A reminder that is shown is counted; a
    /// spent entry (all reminders shown) is KEPT, and the menu lists it (`spent`), so it is never lost unseen.
    public struct Tick: Equatable, Sendable {
        /// Entries to save (counted ones), in the order of the input.
        public var updated: [AskLaterEntry]
        /// The bases whose notification is to be posted now.
        public var remind: [String]
    }

    public static func tick(_ entries: [AskLaterEntry], now: Date, ownerBusy: Bool, canPresent: Bool) -> Tick {
        guard !ownerBusy, canPresent else { return Tick(updated: [], remind: []) }
        var updated: [AskLaterEntry] = []
        var remind: [String] = []
        // An "after my next call" that never came (a day) is timed first, so it can be reminded on this very wake.
        for (original, e) in zip(entries, convertStale(entries, now: now)) {
            if nextStep(e, now: now) == .remind {
                updated.append(reminded(e, now: now))
                remind.append(e.base)
            } else if e != original {
                updated.append(e)
            }
        }
        return Tick(updated: updated, remind: remind)
    }

    /// Reminders counted in memory because their entry could not be saved (a full disk, no permission): they
    /// win over the older entry on disk for this session, so the same reminder is not posted again at once.
    public static func applying(memory: [String: AskLaterEntry], to entries: [AskLaterEntry]) -> [AskLaterEntry] {
        entries.map { e in
            guard let m = memory[e.base], m.reminded >= e.reminded else { return e }
            return m
        }
    }

    /// The timer never fires again sooner than this after a wake, whatever else is due.
    public static let minimumWakeGap: TimeInterval = 30

    /// An "after my next call" entry that has waited longer than `nextCallPatience` becomes a timed one, due now.
    public static func convertStale(_ entries: [AskLaterEntry], now: Date) -> [AskLaterEntry] {
        entries.map { e in
            guard e.afterNextCall, e.due == nil, let since = e.created ?? e.meetingStart,
                  now.timeIntervalSince(since) > nextCallPatience else { return e }
            var c = e; c.due = now; return c
        }
    }

    /// How long to look again when a reminder is due but cannot be presented.
    public static func retryDelay(ownerBusy: Bool, canPresent: Bool) -> TimeInterval {
        ownerBusy ? 30 : (canPresent ? 0 : 600)
    }

    /// At launch: entries whose recording is gone are dropped; an "after my next call" entry older than a day
    /// becomes a timed one, due now. Returns what to save and what to remove.
    /// `recordingBases` is the set of bases found in the recordings folder, nil when the folder could not be listed.
    /// An entry is removed only when the folder lists OTHER recordings and this one is absent: an empty or unreadable
    /// listing (an unmounted volume, a sync folder not yet materialised) proves nothing.
    public static func launchCleanup(_ entries: [AskLaterEntry], now: Date,
                                     recordingBases: Set<String>?) -> (save: [AskLaterEntry], remove: [String]) {
        var remove: [String] = []
        if let bases = recordingBases, !bases.isEmpty {
            remove = entries.map(\.base).filter { !bases.contains($0) }
        }
        let kept = entries.filter { !remove.contains($0.base) }
        let save = zip(kept, convertStale(kept, now: now)).filter { $0 != $1 }.map(\.1)
        return (save, remove)
    }

    /// Entries whose reminders are used up, oldest meeting first: "N meetings need names…" in the menu.
    public static func spent(_ entries: [AskLaterEntry], now: Date) -> [AskLaterEntry] {
        entries.filter { nextStep($0, now: now) == .leaveInMenu }.sorted {
            ($0.meetingStart ?? $0.created ?? .distantFuture) < ($1.meetingStart ?? $1.created ?? .distantFuture)
        }
    }

    public static func menuTitle(count: Int) -> String { "\(count) meeting\(count == 1 ? "" : "s") need\(count == 1 ? "s" : "") names…" }

    /// A recording ended (a call, a silence stop or the length cap; never a day session or a quit): every entry
    /// that waits for "my next call" becomes due now.
    public static func nextCallEnded(_ entries: [AskLaterEntry], now: Date) -> [AskLaterEntry] {
        entries.map { nextCallEnded($0, now: now) }
    }

    /// When the one timer should fire: the earliest due time of an entry that still has reminders left; a
    /// past due time means now. An entry waiting for "my next call" wakes the timer once, when it has waited too long
    /// (`convertStale`). nil = no timer at all (nothing pending).
    public static func nextWake(_ entries: [AskLaterEntry], now: Date) -> Date? {
        entries.filter { $0.reminded < maxReminders }.compactMap { e -> Date? in
            if let due = e.due { return due }
            guard e.afterNextCall, let since = e.created ?? e.meetingStart else { return nil }
            return since.addingTimeInterval(nextCallPatience + 1)
        }.min().map { max($0, now) }
    }

    /// The bases to remind about right now. While the owner is busy (recording, or another question is open)
    /// nothing is due and nothing is counted, so a reminder never lands in the middle of the next call.
    public static func dueNow(_ entries: [AskLaterEntry], now: Date, ownerBusy: Bool) -> [String] {
        guard !ownerBusy else { return [] }
        return entries.filter { nextStep($0, now: now) == .remind }.map(\.base)
    }

    /// The notification: "Who was in your 14:30 meeting?".
    public static func reminderText(_ e: AskLaterEntry, timeZone: TimeZone = .current) -> (title: String, body: String) {
        var when = "recent"
        if let start = e.meetingStart {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "HH:mm"
            when = f.string(from: start)
        }
        return ("Who was in your \(when) meeting?",
                "The recording is already being written up without names. Click to add them; the note is updated.")
    }

    /// The next recording ended: an "after my next call" entry becomes due now.
    public static func nextCallEnded(_ e: AskLaterEntry, now: Date) -> AskLaterEntry {
        guard e.afterNextCall, e.due == nil else { return e }
        var c = e; c.due = now; return c
    }

    public static func nextStep(_ e: AskLaterEntry, now: Date) -> AskLaterStep {
        if e.reminded >= maxReminders { return .leaveInMenu }
        guard let due = e.due else { return .wait }
        return now >= due ? .remind : .wait
    }

    /// A reminder was shown: count it and schedule the repeat.
    public static func reminded(_ e: AskLaterEntry, now: Date) -> AskLaterEntry {
        var c = e
        c.reminded += 1
        c.due = now.addingTimeInterval(repeatInterval)
        return c
    }

    /// Entries that still need names: the count for the menu item.
    public static func needingNames(_ entries: [AskLaterEntry]) -> Int { entries.count }

    // MARK: persistence

    public static func fileURL(workDir: URL, base: String) -> URL {
        workDir.appendingPathComponent("\(base).ask-later.json")
    }

    public static func save(_ e: AskLaterEntry, workDir: URL) throws {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try enc.encode(e).write(to: fileURL(workDir: workDir, base: e.base), options: .atomic)
    }

    public static func load(workDir: URL, base: String) -> AskLaterEntry? {
        guard let d = try? Data(contentsOf: fileURL(workDir: workDir, base: base)) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(AskLaterEntry.self, from: d)
    }

    /// Every pending entry in the work dir, sorted by file name. The base is the one in the FILE NAME (see the header).
    /// An unreadable file is skipped.
    public static func loadAll(workDir: URL) -> [AskLaterEntry] {
        let suffix = ".ask-later.json"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        return names.filter { $0.hasSuffix(suffix) }.sorted().compactMap { name in
            let base = String(name.dropLast(suffix.count))
            guard var e = load(workDir: workDir, base: base) else { return nil }
            e.base = base
            return e
        }
    }

    public static func remove(workDir: URL, base: String) {
        try? FileManager.default.removeItem(at: fileURL(workDir: workDir, base: base))
    }
}
