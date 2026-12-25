// DayLiveAssist.swift — the three rules of live assist in day mode (`live_assist.day_mode`; Direct edition).
// Spec: docs/superpowers/specs/2026-12-22-day-live-assist-design.md (the first two). All are pure: the app feeds
// them once a second from the day loop with a monotonic clock, so they are tested with a made-up one.
//
// `DayLiveActivity` - when the live model runs. ACTIVE while the panel is open or a listed call app holds the
// microphone; released 60 s after both stopped being true. An unreadable call signal (nil) is not a call.
//
// `DayLiveSleep` - an ACTIVE model that only the open panel keeps running is released while the room is silent
// (2026-12-24: one empty evening with the panel open, the model made 18,000 decodes on silence). The model runs
// when `DayLiveActivity` says so AND this rule is not asleep.
//  - It falls asleep after 300 s of LISTENING without a word (a tentative or final line with a letter or digit).
//    Listening = the model is loaded and fed: loading, a take change, a failure and the owner's "Pause live text"
//    stop the clock, they do not reset it (a paused model never sleeps, or the switch to resume would go with it).
//  - Never while a call app holds the microphone; the 300 s start again when it lets go. Nothing is asked of it
//    while the panel is closed (that minute is `DayLiveActivity`'s), and inactivity forgets everything.
//  - Asleep, sound wakes it: a run of MORE than 2 s (the cutter's longest blip) in which the microphone or the call
//    side is at or over the day cutter's own quiet limit (`DaySessionCutter.thresholds`). Unmeasured seconds and
//    gaps over 5 s end the run. No audio tap of its own: the day loop's once-a-second levels.
//  - A wake by sound is on probation: 60 s of listening without a word and it sleeps again, and the next wake by
//    sound waits 1, 2, 4, 8 and then at most 10 minutes, counted from falling asleep again. (The first one, after
//    the 300 s, needs no wait.) Any word resets the wait.
//  - A call, the panel opened again, "Live Assist…" or Catch me up / Ask wake it at once, with no probation and the
//    wait reset.
//  Limit: the live model can invent a word on hiss, which keeps it awake; no threshold is set for that (the empty
//  takes of those days transcribed to 19-57 words in 600 s by the full model; the live one is unmeasured).
//
// `DayCallMarks` - when a call app sets a new-meeting mark. One state for the whole day, not for a take, so a call
// that goes on over a take change is no mark.
//  - a call app takes the microphone after none held it for 30 s: a mark, then;
//  - the last one released it and stayed released for the grace of `CallEndStop.policy()` (60 s): a mark at the moment of the
//    release (the meeting ended then, not a minute later);
//  - a call already running at the first reading is no mark;
//  - nil (unreadable) holds the state: it is neither a release nor a new call.
// Two limits follow from the rules: calls less than 30 s apart share a meeting, and a short voice clip in a listed
// app does begin one.

import Foundation

public struct DayLiveActivity: Equatable, Sendable {
    public static let idleSeconds: TimeInterval = 60

    public private(set) var isActive = false
    private var idleSince: TimeInterval?

    public init() {}

    /// Returns whether the live model should be running now.
    @discardableResult
    public mutating func observe(now: TimeInterval, panelOpen: Bool, callActive: Bool?) -> Bool {
        if panelOpen || callActive == true {
            isActive = true
            idleSince = nil
        } else if isActive {
            let since = idleSince ?? now
            idleSince = since
            if now - since >= Self.idleSeconds { isActive = false; idleSince = nil }
        }
        return isActive
    }
}

public struct DayLiveSleep: Equatable, Sendable {
    public static let silentSeconds: TimeInterval = 300
    public static let wakeSeconds: TimeInterval = 60
    /// A run of sound longer than this wakes it.
    public static let soundRun = DaySessionCutter.Policy().maxBlip
    /// The wait before the next wake by sound, after one, two, ... wakes that heard no word.
    public static let backOff: [TimeInterval] = [60, 120, 240, 480, 600]
    static let maxSampleGap = DaySessionCutter.Policy().maxSampleGap
    /// The panel's line while it sleeps.
    public static let pausedLine = "Paused: nobody is talking. It resumes when someone speaks."

    public enum Wake: String, Equatable, Sendable { case sound, call, you }

    public enum Event: Equatable, Sendable {
        case none
        /// It fell asleep after `silentFor` seconds of listening; sound may wake it after `nextWakeAfter`.
        case slept(silentFor: TimeInterval, nextWakeAfter: TimeInterval)
        case woke(Wake)
    }

    public private(set) var isAsleep = false
    private var silentFor: TimeInterval = 0
    private var onProbation = false
    private var failedWakes = 0
    private var asleepSince: TimeInterval = 0
    private var soundFor: TimeInterval = 0
    private var last: TimeInterval?
    private var panelWasOpen = false

    public init() {}

    private var wait: TimeInterval {
        failedWakes == 0 ? 0 : Self.backOff[min(failedWakes, Self.backOff.count) - 1]
    }

    /// The live text had a word.
    public mutating func heardWord() {
        silentFor = 0
        onProbation = false
        failedWakes = 0
    }

    /// The owner asked for something that needs text, or a call began.
    @discardableResult
    public mutating func wake(_ why: Wake = .you) -> Event {
        let slept = isAsleep
        isAsleep = false
        soundFor = 0
        heardWord()
        return slept ? .woke(why) : .none
    }

    /// Once a second. `active` is `DayLiveActivity`'s answer; `listening`: the model is loaded and being fed;
    /// `mic`/`system`: this second's levels, against the day cutter's quiet limits.
    public mutating func observe(now: TimeInterval, active: Bool, panelOpen: Bool, callActive: Bool?, listening: Bool,
                                 mic: Float, system: Float, micLimit: Float, systemLimit: Float) -> Event {
        guard active else { self = DayLiveSleep(); return .none }
        var seconds = now - (last ?? now)
        last = now
        let gap = !(seconds >= 0 && seconds <= Self.maxSampleGap)
        if gap { seconds = 0; soundFor = 0 }
        let reopened = panelOpen && !panelWasOpen
        panelWasOpen = panelOpen
        if callActive == true { return wake(.call) }
        if reopened, isAsleep { return wake(.you) }
        guard panelOpen else {
            silentFor = 0
            soundFor = 0
            return .none
        }
        if isAsleep {
            let measured = mic.isFinite && system.isFinite && !gap
            soundFor = measured && (mic >= micLimit || system >= systemLimit) ? soundFor + seconds : 0
            guard soundFor > Self.soundRun, now - asleepSince >= wait else { return .none }
            isAsleep = false
            onProbation = true
            silentFor = 0
            soundFor = 0
            return .woke(.sound)
        }
        guard listening else { return .none }
        silentFor += seconds
        let limit = onProbation ? Self.wakeSeconds : Self.silentSeconds
        guard silentFor >= limit else { return .none }
        if onProbation { failedWakes += 1 }
        onProbation = false
        isAsleep = true
        asleepSince = now
        soundFor = 0
        return .slept(silentFor: limit, nextWakeAfter: wait)
    }
}

extension LiveTextUpdate {
    /// Whether the update carries a word (a letter or a digit), tentative or final: what keeps the model awake.
    public var hasWords: Bool { lines.contains { $0.text.spokenWordCount > 0 } }
}

public struct DayCallMarks: Equatable, Sendable {
    /// A call begins a meeting only after nothing held the microphone for this long.
    public static let quietBeforeStart: TimeInterval = 30
    /// The same grace the call-end stop gives a released microphone.
    public static let releaseGrace = CallEndStop.policy().releaseGrace

    public enum Kind: String, Equatable, Sendable { case callStarted = "start", callEnded = "end" }

    public struct Mark: Equatable, Sendable {
        public var kind: Kind
        /// On the clock `observe` is fed with.
        public var at: TimeInterval

        public init(kind: Kind, at: TimeInterval) { self.kind = kind; self.at = at }

        /// Where the mark falls in a take that began at `takeStartedAt`; nil when it belongs to an earlier take.
        public func elapsed(takeStartedAt: TimeInterval) -> TimeInterval? {
            at >= takeStartedAt ? at - takeStartedAt : nil
        }
    }

    private var held: Bool?
    private var releasedSince: TimeInterval = 0
    private var endPending = false

    public init() {}

    public mutating func observe(now: TimeInterval, callActive: Bool?) -> Mark? {
        guard let callActive else { return nil }
        guard let was = held else {
            held = callActive
            releasedSince = now
            return nil
        }
        held = callActive
        if callActive {
            guard !was else { return nil }
            endPending = false
            return now - releasedSince >= Self.quietBeforeStart ? Mark(kind: .callStarted, at: now) : nil
        }
        if was {
            releasedSince = now
            endPending = true
            return nil
        }
        guard endPending, now - releasedSince >= Self.releaseGrace else { return nil }
        endPending = false
        return Mark(kind: .callEnded, at: releasedSince)
    }
}
