// DayLiveAssist.swift — the two rules of live assist in day mode (`live_assist.day_mode`; Direct edition).
// Spec: docs/superpowers/specs/2026-12-22-day-live-assist-design.md. Both are pure: the app feeds them once a second
// from the day loop with a monotonic clock, so they are tested with a made-up one.
//
// `DayLiveActivity` - when the live model runs. ACTIVE while the panel is open or a listed call app holds the
// microphone; released 60 s after both stopped being true. An unreadable call signal (nil) is not a call.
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
