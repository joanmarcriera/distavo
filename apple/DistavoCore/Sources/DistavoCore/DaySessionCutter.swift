// DaySessionCutter.swift — cuts a day of recording into sessions (day mode, docs/day-mode.md section 1).
//
// Pure, like `SilenceMonitor` and `TwoMeetingsDetector`: the recorder controller feeds the same once-a-second
// microphone + system-audio RMS with a monotonic clock reading and acts on the event. No timers, audio or UI.
//
// The rule, and why:
//  1. A session ends after `sessionSilence` (4 min) without sound on both channels: `.endSession`. The take
//     is saved and the controller starts the next one (`takeStarted`).
//  2. A take needs `minSound` (5 s) of sound to be a session. A take without it is thrown away and replaced
//     every `silentTakeRoll` (10 min), and only while it has been quiet for a minute: `.discardTake`. So a
//     session never opens with more than 10 minutes of silence, a silent night leaves no files, and speech
//     that has just begun is never thrown away.
//  3. "Quiet" is per channel and bounded. A level over `ceiling` (0.008 RMS, about -42 dBFS) is always sound,
//     one under the fixed gate (0.003) is always quiet. In between the threshold follows the day so far, as
//     in `TwoMeetingsSplit` rule 4 (a real room sits on the gate): half-way on a dB scale between the 10th
//     and 90th percentile second when the channel has shown speech (90th >= 4 x 10th), else twice its 90th
//     (a steady hum). The bounds are what make a wrong estimate harmless: speech over the ceiling can never
//     be called quiet, so talk is never cut or thrown away because the statistics were off.
//  4. A noise of at most `maxBlip` (2 s) does not end a quiet stretch, as long as at least 80% of the stretch
//     is quiet (a door, a keyboard); and such a blip is not "sound" for rule 2.
//  5. Unknown ends a quiet stretch: a level that is not a number, or time nobody measured (the tick did not
//     run for more than 5 s), never cuts and never discards at that moment. It is not counted as sound for
//     rule 2 either: a stalled tick must not turn a silent take into a session.
//  6. The day ends when `dayLength` of recording time OR of wall-clock time has passed (a Mac asleep for the
//     night must not wake up and record what is left of yesterday's hours): `.dayOver`, which says whether
//     the running take is a session worth keeping.
//  7. After an event the cutter is silent until `takeStarted`: an event is acted on once.
//
// `levelSummary` is for the activity log (first real day, 4 Dec 2026: faint noise held sessions open and the
// log had no levels to say which limit was wrong). Numbers only.

import Foundation

public struct DaySessionCutter: Sendable {

    public struct Policy: Equatable, Sendable {
        public var sessionSilence: TimeInterval
        public var silentTakeRoll: TimeInterval = 600
        /// Quiet needed right now before a silent take may be thrown away (rule 2).
        public var quietBeforeDiscard: TimeInterval = 60
        public var minSound: TimeInterval = 5
        public var maxBlip: TimeInterval = 2
        public var minQuietShare = 0.8
        public var gate: Float = StereoBalancer.noiseGate
        public var ceiling: Float = 0.008
        public var minRange: Float = 4
        public var maxSampleGap: TimeInterval = 5
        /// nil = until Stop.
        public var dayLength: TimeInterval?
        /// Samples kept for the percentiles (a day of seconds).
        public var historyLimit = 86_400

        public init(sessionSilence: TimeInterval = TimeInterval(DayModeConfig.defaultSilenceMinutes) * 60,
                    dayLength: TimeInterval? = nil) {
            self.sessionSilence = sessionSilence
            self.dayLength = dayLength
        }

        public init(config: DayModeConfig, length: DayModeLength) {
            self.init(sessionSilence: TimeInterval(DayModeConfig.clampSilence(config.sessionSilenceMinutes)) * 60,
                      dayLength: length.seconds)
        }
    }

    public enum Event: Equatable, Sendable {
        case none
        /// Save the take: a session ended `silentFor` seconds ago.
        case endSession(silentFor: TimeInterval)
        /// Throw the take away: nothing was heard in it.
        case discardTake
        /// The day is over. `keepTake`: the running take holds a session.
        case dayOver(keepTake: Bool)
    }

    public var policy: Policy
    /// Sessions ended by `.endSession` or kept by `.dayOver` so far.
    public private(set) var sessionsKept = 0
    /// Recording time of the day so far (monotonic).
    public private(set) var dayElapsed: TimeInterval = 0
    /// Sound heard in the running take (rule 2).
    public private(set) var soundSeconds: TimeInterval = 0
    public private(set) var takeElapsed: TimeInterval = 0
    /// The running quiet stretch, blips included.
    public private(set) var quietFor: TimeInterval = 0
    /// Seconds of the running take that were not quiet, split by what made them so: a level over `ceiling`
    /// (sound whatever the day was like) or one only over the day's own quiet limit. Blips included.
    public private(set) var takeLoudSeconds: TimeInterval = 0
    public private(set) var takeFaintSeconds: TimeInterval = 0

    private var last: TimeInterval
    private var loudInQuiet: TimeInterval = 0
    private var loudRun: TimeInterval = 0
    private var loudRunCounted = false
    private var waitingForTake = false
    private var over = false
    private var mics: [Float] = [], systems: [Float] = []
    private var micThreshold: Float, systemThreshold: Float
    private var sinceThresholds = 0

    public init(policy: Policy = .init(), now: TimeInterval) {
        self.policy = policy
        self.last = now
        self.micThreshold = policy.gate
        self.systemThreshold = policy.gate
    }

    /// Whether the running take holds a session (for a manual Stop: keep or throw away).
    public var takeIsSession: Bool { soundSeconds >= policy.minSound }

    /// The thresholds in use (for tests and the log).
    public var thresholds: (mic: Float, system: Float) { (micThreshold, systemThreshold) }

    /// The controller started the next take (after `.endSession` / `.discardTake`).
    public mutating func takeStarted(at now: TimeInterval) {
        if now.isFinite { last = now }
        soundSeconds = 0; takeElapsed = 0; quietFor = 0; loudInQuiet = 0; loudRun = 0; loudRunCounted = false
        takeLoudSeconds = 0; takeFaintSeconds = 0
        waitingForTake = false
    }

    /// A manual Stop that kept the take: counted like a session.
    public mutating func countManualSession() { sessionsKept += 1 }

    /// One sample. `wallElapsed`: seconds of wall-clock time since the day started (rule 6); nil = not checked.
    public mutating func ingest(mic: Float, system: Float, at now: TimeInterval,
                                wallElapsed: TimeInterval? = nil) -> Event {
        guard !over, now.isFinite, now > last else { return .none }
        let seconds = now - last
        last = now
        guard !waitingForTake else { return .none }
        dayElapsed += seconds
        takeElapsed += seconds
        let measured = seconds <= policy.maxSampleGap && mic.isFinite && system.isFinite

        if measured {
            mics.append(mic); systems.append(system)
            if mics.count > policy.historyLimit {
                mics.removeFirst(mics.count - policy.historyLimit)
                systems.removeFirst(systems.count - policy.historyLimit)
            }
            sinceThresholds += 1
            if sinceThresholds >= 30 || mics.count <= 30 { refreshThresholds() }
        }
        let quiet = measured && mic < micThreshold && system < systemThreshold
        if quiet {
            loudRun = 0; loudRunCounted = false
            quietFor += seconds
        } else if !measured {
            // Rule 5: unknown. The quiet stretch starts again; nothing is counted as sound.
            loudRun = 0; loudRunCounted = false
            quietFor = 0; loudInQuiet = 0
        } else {
            if mic >= policy.ceiling || system >= policy.ceiling { takeLoudSeconds += seconds } else { takeFaintSeconds += seconds }
            loudRun += seconds
            if loudRun > policy.maxBlip {
                soundSeconds += loudRunCounted ? seconds : loudRun
                loudRunCounted = true
                quietFor = 0; loudInQuiet = 0
            } else if quietFor > 0 {
                quietFor += seconds; loudInQuiet += seconds
            }
        }

        if let length = policy.dayLength, dayElapsed >= length || (wallElapsed ?? 0) >= length {
            over = true
            if takeIsSession { sessionsKept += 1 }
            return .dayOver(keepTake: takeIsSession)
        }
        let quietEnough = quietFor > 0 && loudInQuiet <= (1 - policy.minQuietShare) * quietFor
        if takeIsSession {
            guard quietEnough, quietFor >= policy.sessionSilence else { return .none }
            waitingForTake = true
            sessionsKept += 1
            return .endSession(silentFor: quietFor)
        }
        if takeElapsed >= policy.silentTakeRoll, quietEnough, quietFor >= policy.quietBeforeDiscard {
            waitingForTake = true
            return .discardTake
        }
        return .none
    }

    private mutating func refreshThresholds() {
        sinceThresholds = 0
        micThreshold = Self.threshold(mics, policy: policy)
        systemThreshold = Self.threshold(systems, policy: policy)
    }

    /// Rule 3. Always within `gate...ceiling`.
    static func threshold(_ levels: [Float], policy: Policy) -> Float {
        guard !levels.isEmpty else { return policy.gate }
        let sorted = levels.sorted()
        let low = sorted[Int(Double(sorted.count - 1) * 0.1)], high = sorted[Int(Double(sorted.count - 1) * 0.9)]
        let adaptive = high >= policy.gate && high >= policy.minRange * low ? (low * high).squareRoot() : 2 * high
        return min(max(adaptive, policy.gate), policy.ceiling)
    }

    /// The 10th and 90th percentile second of the day so far (what rule 3 works from).
    static func percentiles(_ levels: [Float]) -> (low: Float, high: Float) {
        guard !levels.isEmpty else { return (0, 0) }
        let sorted = levels.sorted()
        return (sorted[Int(Double(sorted.count - 1) * 0.1)], sorted[Int(Double(sorted.count - 1) * 0.9)])
    }

    /// One line for the activity log when a take ends: how much of the take was sound and why, the quiet
    /// limits in use and the levels of the day they come from. Numbers only.
    public var levelSummary: String {
        func n(_ v: Float) -> String { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), v) }
        let m = Self.percentiles(mics), s = Self.percentiles(systems)
        return "take \(Int(takeElapsed)) s, \(Int(soundSeconds)) s counted as sound "
            + "(\(Int(takeLoudSeconds)) s over \(n(policy.ceiling)), \(Int(takeFaintSeconds)) s only over the quiet limit); "
            + "quiet limit mic \(n(micThreshold)), system \(n(systemThreshold)); "
            + "day so far mic \(n(m.low))-\(n(m.high)), system \(n(s.low))-\(n(s.high)) (10th-90th percentile of \(mics.count) s)"
    }

    /// Notification text when the day ends.
    public static func finishedText(sessions: Int) -> (title: String, body: String) {
        let what = sessions == 0 ? "Nothing was heard, so nothing was kept."
            : sessions == 1 ? "1 session was recorded. Its note follows."
            : "\(sessions) sessions were recorded. Their notes follow."
        return ("Day recording finished", what)
    }
}

extension SplitPlan {
    /// A day take is not cut into parts with nothing in them: a call in a quiet room marks its start and its end,
    /// and both ends would be recordings of silence (the first taking the calendar name and the typed people).
    /// A part holds something when it has as much sound as a day session needs (`DaySessionCutter.takeIsSession`,
    /// judged by the same rule over the whole take). A silent first part loses the cut after it, any other the cut
    /// before it; the cuts given up are counted in `droppedSilent`. Without levels the plan is left as it is.
    public func withoutSilentParts(samples: [TwoMeetingsSplit.Sample]) -> SplitPlan {
        guard !cuts.isEmpty, !samples.isEmpty else { return self }
        var policy = DaySessionCutter.Policy()
        policy.sessionSilence = .infinity   // count the sound, never end the take
        policy.silentTakeRoll = .infinity
        var cutter = DaySessionCutter(policy: policy, now: 0)
        // Seconds of sound heard up to each moment.
        var heard: [(at: Double, sound: Double)] = []
        var clock = 0.0
        for s in samples {
            clock += s.seconds
            _ = cutter.ingest(mic: s.measured ? s.mic : .nan, system: s.system, at: clock)
            heard.append((clock, cutter.soundSeconds))
        }
        func sound(upTo t: Double) -> Double { heard.last { $0.at <= t }?.sound ?? 0 }
        var kept = cuts
        var given = 0
        while !kept.isEmpty {
            let edges = [0] + kept + [max(duration, clock)]
            guard let silent = (0..<edges.count - 1).first(where: {
                sound(upTo: edges[$0 + 1]) - sound(upTo: edges[$0]) < policy.minSound
            }) else { break }
            kept.remove(at: max(0, silent - 1))
            given += 1
        }
        var plan = SplitPlan(cuts: kept, duration: duration, dropped: dropped)
        plan.droppedSilent = droppedSilent + given
        return plan
    }
}
