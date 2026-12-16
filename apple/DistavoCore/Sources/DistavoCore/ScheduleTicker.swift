// ScheduleTicker.swift — the app's light schedule tick as one pure state machine (Vikunja #4005/#4006, app half).
//
// The app target ("WatcherController+Schedule") calls `tick` about every 30 s while `schedule.enabled` and renders
// the effects: a digest notification, a "<title> starts now. Record?" reminder, or an automatic start. Nothing
// here reads a calendar, a clock, the microphone or a notification centre; the decisions are `MeetingDigest` and
// `MeetingReminderPolicy` and this only keeps what they need between ticks:
//  - `lastDigestDay`: the digest shows at most once a day (also across a relaunch: the app stores this struct).
//  - `handled`: occurrences already reminded or started, so a decision is never repeated. An occurrence is NOT
//    handled while the policy answered "nothing" (call not yet joined): it may still act later.
//  - `recordingSeen`: a recording (or the recorder being busy) seen inside a meeting's time. Review of 5 Dec 2026:
//    without it, stopping one's own recording of a meeting early made the schedule start a second one. A meeting
//    that was being recorded for `settledAfter` (5 min) of its time is settled, silently. A shorter overlap is
//    the previous meeting running over: when it ends the owner gets ONE reminder, never an automatic start.
//  - `remindInstead`: an automatic start that did not happen (`startFailed`: the previous question still open,
//    microphone refused) becomes a reminder at the next tick; it is never retried as a start and never lost.
//  - `planChanged`: a choice made in the window after the meeting was handled counts again.
//  - `offered` / `menuItem`: a meeting that was reminded (or whose reminder or automatic start could not be shown:
//    notifications not allowed) and is on now stays reachable as the menu line "Now: <safe title> - Record".
//  - Notifications not allowed (`Input.notificationsAllowed`): never `.start` (an invisible recording is not
//    acceptable), the digest is not marked shown, a reminder becomes the menu line. Nothing is lost.
//  - One banner per call (`ScheduleOfferDedupe`, never a missing prompt): `remindedAt` (only POSTED reminders) lets
//    Meeting detection skip its banner (`holdsBackDetectionBanner`; its menu item stays), and a reminder is dropped only
//    while detection's offer is pending right now (`Input.detectionOfferPending`); the menu line stays either way.
// Disabled = no effect and no state change (the "inert until switched on" rule). One effect per meeting per tick
// (`MeetingReminderPolicy.next`), so two meetings at the same time act on successive ticks.
// Also here: the window's choices as pure config edits (`MeetingSchedule.applying`) and the decoder of the
// DEBUG-only test event file (`ScheduleTestEvents`, `DISTAVO_TEST_SCHEDULE`).
import Foundation

public struct ScheduleTicker: Codable, Equatable, Sendable {
    public var lastDigestDay: String?
    public var handled: Set<String>
    /// Occurrence key -> when a recording was first seen inside the meeting's time.
    public var recordingSeen: [String: Date]
    /// Occurrences whose automatic start failed: remind instead.
    public var remindInstead: Set<String>
    /// Occurrences shown to the owner as a reminder (or that only the menu line could show): "Now: ..." until the
    /// meeting ends, is recorded or skipped.
    public var offered: Set<String>
    /// Occurrence key -> when the schedule posted its reminder (for `ScheduleOfferDedupe`).
    public var remindedAt: [String: Date]

    /// A meeting recorded for this long of its own time needs nothing more from the schedule.
    public static let settledAfter: TimeInterval = 300

    public init(lastDigestDay: String? = nil, handled: Set<String> = [], recordingSeen: [String: Date] = [:],
                remindInstead: Set<String> = [], offered: Set<String> = [], remindedAt: [String: Date] = [:]) {
        self.lastDigestDay = lastDigestDay
        self.handled = handled
        self.recordingSeen = recordingSeen
        self.remindInstead = remindInstead
        self.offered = offered
        self.remindedAt = remindedAt
    }

    enum CodingKeys: String, CodingKey { case lastDigestDay, handled, recordingSeen, remindInstead, offered, remindedAt }

    /// Wrong-typed or missing values give the empty state: the worst case is one more digest or reminder.
    public init(from decoder: Decoder) throws {
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { self.init(); return }
        let day = (try? c.decodeIfPresent(String.self, forKey: .lastDigestDay)).flatMap { $0 }
        let handled = (try? c.decodeIfPresent([String].self, forKey: .handled)).flatMap { $0 } ?? []
        let seen = (try? c.decodeIfPresent([String: Date].self, forKey: .recordingSeen)).flatMap { $0 } ?? [:]
        let instead = (try? c.decodeIfPresent([String].self, forKey: .remindInstead)).flatMap { $0 } ?? []
        let offered = (try? c.decodeIfPresent([String].self, forKey: .offered)).flatMap { $0 } ?? []
        let reminded = (try? c.decodeIfPresent([String: Date].self, forKey: .remindedAt)).flatMap { $0 } ?? [:]
        self.init(lastDigestDay: day, handled: Set(handled), recordingSeen: seen, remindInstead: Set(instead),
                  offered: Set(offered), remindedAt: reminded)
    }

    /// The automatic start of `key` did not happen: the next tick reminds instead.
    public mutating func startFailed(_ key: String) {
        handled.remove(key)
        remindInstead.insert(key)
    }

    /// The owner chose a plan for `key` in the window: whatever was done for it before no longer settles it.
    public mutating func planChanged(_ key: String) {
        handled.remove(key)
        remindInstead.remove(key)
        recordingSeen[key] = nil
        offered.remove(key)
        remindedAt[key] = nil   // a withdrawn reminder must not hold back a detection banner
    }

    public struct Input: Sendable {
        public var now: Date
        public var timeZone: TimeZone
        public var enabled: Bool
        public var digestAtMinute: Int
        /// Today's candidates (`MeetingSchedule.candidates`), already carrying each occurrence's plan.
        public var candidates: [RecordCandidate]
        /// Recording, starting, a day of day mode running, or the end-of-recording question still open.
        public var isRecording: Bool
        public var isPaused: Bool
        public var detectionOn: Bool
        public var callActive: Bool
        /// Can Distavo post a notification? False: no digest, no reminder, never an automatic start (a menu line).
        public var notificationsAllowed: Bool
        /// Meeting detection has an offer pending right now (its banner or menu item is up and unanswered).
        public var detectionOfferPending: Bool

        public init(now: Date, timeZone: TimeZone, enabled: Bool, digestAtMinute: Int = 8 * 60,
                    candidates: [RecordCandidate], isRecording: Bool = false, isPaused: Bool = false,
                    detectionOn: Bool = false, callActive: Bool = false,
                    notificationsAllowed: Bool = true, detectionOfferPending: Bool = false) {
            self.now = now; self.timeZone = timeZone; self.enabled = enabled; self.digestAtMinute = digestAtMinute
            self.candidates = candidates; self.isRecording = isRecording; self.isPaused = isPaused
            self.detectionOn = detectionOn; self.callActive = callActive
            self.notificationsAllowed = notificationsAllowed; self.detectionOfferPending = detectionOfferPending
        }
    }

    public enum Effect: Equatable, Sendable {
        /// Post this text (no title in it) with a way to open the Today's Meetings window.
        case digest(String)
        /// "<safe title> starts now. Record?" with a Record button.
        case remind(RecordCandidate)
        /// Start recording now, then say so ("Recording started: <safe title>") with how to stop.
        case start(RecordCandidate)
    }

    public mutating func tick(_ i: Input) -> [Effect] {
        guard i.enabled else { return [] }
        let today = MeetingDigest.dayKey(i.now, timeZone: i.timeZone)
        func current(_ key: String) -> Bool {
            guard let at = key.lastIndex(of: "@") else { return false }
            return String(key[key.index(after: at)...]) >= today
        }
        handled = handled.filter(current)
        remindInstead = remindInstead.filter(current)
        recordingSeen = recordingSeen.filter { current($0.key) }
        offered = offered.filter(current)
        remindedAt = remindedAt.filter { current($0.key) }
        var out: [Effect] = []
        // Without notifications the digest is neither shown nor marked shown: it shows when they come back.
        if i.notificationsAllowed,
           MeetingDigest.shouldShow(enabled: true, now: i.now, timeZone: i.timeZone, showAtMinute: i.digestAtMinute,
                                    lastShownDay: lastDigestDay, candidates: i.candidates),
           let text = MeetingDigest.text(candidates: i.candidates, now: i.now) {
            lastDigestDay = today
            out.append(.digest(text))
        }
        /// A reminder: a notification, or (not allowed) only the menu line. Either way the occurrence is handled.
        func remind(_ c: RecordCandidate) {
            handled.insert(c.occurrenceKey)
            offered.insert(c.occurrenceKey)
            guard i.notificationsAllowed else { return }
            remindedAt[c.occurrenceKey] = i.now
            out.append(.remind(c))
        }
        // The owner is recording inside a meeting that was already offered: acted on, the line is not needed.
        if i.isRecording {
            for c in i.candidates where offered.contains(c.occurrenceKey) && i.now >= c.start && i.now < c.scheduledEnd {
                offered.remove(c.occurrenceKey)
            }
        }
        // A recording inside a meeting's own time (see the header).
        let ordered = i.candidates.sorted { ($0.start, $0.occurrenceKey) < ($1.start, $1.occurrenceKey) }
        for c in ordered where c.plan != .skip && !handled.contains(c.occurrenceKey)
            && i.now >= c.start && i.now < c.scheduledEnd {
            let key = c.occurrenceKey
            if i.isRecording {
                let since = recordingSeen[key] ?? i.now
                recordingSeen[key] = since
                if i.now.timeIntervalSince(since) >= Self.settledAfter { handled.insert(key); recordingSeen[key] = nil }
            } else if recordingSeen[key] != nil {
                recordingSeen[key] = nil
                remind(c)
                return out
            }
        }
        let ctx = MeetingReminderPolicy.Context(now: i.now, isRecording: i.isRecording, isPaused: i.isPaused,
                                                detectionOn: i.detectionOn, callActive: i.callActive, handled: handled)
        if let (candidate, action) = MeetingReminderPolicy.next(i.candidates, ctx) {
            let key = candidate.occurrenceKey
            switch action {
            case .none: break
            case .remind:
                if ScheduleOfferDedupe.suppressScheduleReminder(candidate, detectionOfferPending: i.detectionOfferPending) {
                    // Detection's offer for this call is up right now: no second banner, but the menu line stays.
                    handled.insert(key)
                    offered.insert(key)
                } else {
                    remind(candidate)
                }
            case .startRecording:
                if remindInstead.remove(key) != nil || !i.notificationsAllowed {
                    remind(candidate)   // never an unseen recording: ask (or, without notifications, the menu line)
                } else {
                    handled.insert(key)
                    out.append(.start(candidate))
                }
            }
        }
        return out
    }

    /// The meeting for the menu line "Now: <safe title> - Record": reminded (or not shown at all, notifications
    /// not allowed), reminder still valid (from the lead before the start until the scheduled end), not skipped.
    /// The app hides it while a recording runs.
    public func menuItem(candidates: [RecordCandidate], now: Date) -> RecordCandidate? {
        candidates.sorted { ($0.start, $0.occurrenceKey) < ($1.start, $1.occurrenceKey) }.first {
            offered.contains($0.occurrenceKey) && $0.plan != .skip
                && now >= $0.start.addingTimeInterval(-MeetingReminderPolicy.remindLead) && now < $0.scheduledEnd
        }
    }

    /// Meeting detection asks before it posts its BANNER: true = skip the banner (its menu item stays), because the
    /// schedule posted a reminder for this call less than 5 minutes ago (`ScheduleOfferDedupe`).
    public func holdsBackDetectionBanner(candidates: [RecordCandidate], now: Date) -> Bool {
        ScheduleOfferDedupe.suppressDetectionBanner(candidates: candidates, remindedAt: remindedAt, now: now)
    }
}

extension MeetingSchedule {
    /// The window's choice as a config edit. `always` on a recurring meeting sets the series rule and clears the
    /// one-off choice for that occurrence (it would otherwise win over the new rule); on a one-off it falls back to
    /// this occurrence only. A key that is not among `candidates` changes nothing.
    public static func applying(_ plan: RecordPlan, always: Bool, occurrenceKey: String,
                                candidates: [RecordCandidate], to config: ScheduleConfig) -> ScheduleConfig {
        guard let c = candidates.first(where: { $0.occurrenceKey == occurrenceKey }) else { return config }
        if always, let series = c.seriesID {
            let ruled = settingSeriesRule(config, seriesID: series, plan: plan)
            return settingOccurrenceChoice(ruled, key: occurrenceKey, plan: nil)
        }
        return settingOccurrenceChoice(config, key: occurrenceKey, plan: plan)
    }

    /// Whether "always do this for this series" can apply to the row (a recurring meeting).
    public static func hasSeries(occurrenceKey: String, candidates: [RecordCandidate]) -> Bool {
        candidates.first(where: { $0.occurrenceKey == occurrenceKey })?.seriesID != nil
    }
}

/// `DISTAVO_TEST_SCHEDULE=<json file>` (DEBUG build and a test home only): events for a check without a calendar.
/// An array of objects; an entry needs `id`, `title` and times: either ISO-8601 `start` + `end`, or
/// `start_in_minutes` (from now) + `duration_minutes`. Optional: `series_id`, `attendees` (count), `url`,
/// `location`, `notes`, `accepted` (default true), `organiser`. Bad entries are dropped, bad files give none.
public enum ScheduleTestEvents {
    public static func decode(_ data: Data, now: Date) -> [ScheduleEvent] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return [] }
        let iso = ISO8601DateFormatter()
        return list.compactMap { o in
            guard let id = o["id"] as? String, !id.isEmpty else { return nil }
            let start: Date, end: Date
            if let s = (o["start"] as? String).flatMap(iso.date(from:)), let e = (o["end"] as? String).flatMap(iso.date(from:)) {
                start = s; end = e
            } else if let m = (o["start_in_minutes"] as? NSNumber)?.doubleValue,
                      let d = (o["duration_minutes"] as? NSNumber)?.doubleValue {
                start = now.addingTimeInterval(m * 60); end = start.addingTimeInterval(d * 60)
            } else { return nil }
            let accepted = (o["accepted"] as? Bool) ?? true
            return ScheduleEvent(
                id: id, seriesID: o["series_id"] as? String, title: (o["title"] as? String) ?? "",
                start: start, end: end, selfStatus: accepted ? .accepted : .pending,
                isOrganiser: (o["organiser"] as? Bool) ?? false,
                attendeeCount: (o["attendees"] as? NSNumber)?.intValue ?? 0,
                url: (o["url"] as? String) ?? "", location: (o["location"] as? String) ?? "",
                notes: (o["notes"] as? String) ?? "")
        }
    }
}
