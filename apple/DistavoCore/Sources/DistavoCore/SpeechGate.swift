// SpeechGate.swift — "did anybody speak in this take?" asked BEFORE any speech model is loaded (day mode,
// `day_mode.skip_silent_takes`, docs/day-mode.md "Empty rooms").
//
// Input: the speech probability of every fixed chunk of the take, in order (`SpeechActivity`; a yes/no
// detector gives 1 and 0), and the take's length (the pipeline gives the longer of the recording's and the work
// WAV's, so a WAV cut short is not taken for the whole take).
//
// THE RULE
//   * a RUN starts at a chunk at `onThreshold` or more and lasts until a chunk under `offThreshold`;
//   * a run shorter than `minRunSeconds` does not count (a knock, a click);
//   * speech = the counted runs added up; longest = the longest of them;
//   * `noSpeech` ONLY when speech is under `maxSpeechSeconds` AND longest is under `maxRunSeconds`: much short
//     talk is speech without a long run, and one long run is speech in a silent hour;
//   * `unknown` when there is no answer, a value is not a probability, the take's length is unknown, or the
//     chunks cover less of the take than its length (`coverageSlackSeconds` of rounding allowed). Unknown
//     always means "transcribe as usual": what was not heard could be the meeting.
//
// What happens with `noSpeech` is `Pipeline.processOne`'s business: the recording is KEPT and set aside as
// `.tooshort`, never deleted.

import Foundation

/// What a voice-activity detector heard: one speech probability (0...1) per chunk of `chunkSeconds`, from the
/// start of the take.
public struct SpeechActivity: Equatable, Sendable {
    public var probabilities: [Double]
    public var chunkSeconds: Double

    public init(probabilities: [Double], chunkSeconds: Double) {
        self.probabilities = probabilities; self.chunkSeconds = chunkSeconds
    }
}

public enum SpeechGate {
    public struct Limits: Equatable, Sendable {
        /// A run starts at this probability.
        public var onThreshold: Double
        /// And lasts until a chunk falls under this one.
        public var offThreshold: Double
        public var minRunSeconds: Double
        /// `noSpeech` needs the total of speech under this...
        public var maxSpeechSeconds: Double
        /// ...and the longest run under this.
        public var maxRunSeconds: Double

        /// Measured on 125 real day takes (2026-12-24, docs/day-mode.md "Empty rooms"): no take with a real note was
        /// within 5 times of being skipped, no short real session within 3 times.
        public static let standard = Limits(onThreshold: 0.8, offThreshold: 0.65, minRunSeconds: 0.25,
                                            maxSpeechSeconds: 5, maxRunSeconds: 2)

        public init(onThreshold: Double, offThreshold: Double, minRunSeconds: Double,
                    maxSpeechSeconds: Double, maxRunSeconds: Double) {
            self.onThreshold = onThreshold; self.offThreshold = offThreshold
            self.minRunSeconds = minRunSeconds
            self.maxSpeechSeconds = maxSpeechSeconds; self.maxRunSeconds = maxRunSeconds
        }
    }

    public struct Measure: Equatable, Sendable {
        public var speechSeconds: Double
        public var longestRunSeconds: Double

        public init(speechSeconds: Double, longestRunSeconds: Double) {
            self.speechSeconds = speechSeconds; self.longestRunSeconds = longestRunSeconds
        }
    }

    public enum Verdict: Equatable, Sendable {
        case noSpeech(Measure)
        case speech(Measure)
        case unknown
    }

    /// How much of the take's end may be missing from the chunks (a decoder rounds the length).
    public static let coverageSlackSeconds = 1.0

    public static func assess(_ activity: SpeechActivity?, takeSeconds: Double?,
                              limits: Limits = .standard) -> Verdict {
        guard let activity, let takeSeconds, takeSeconds.isFinite, takeSeconds > 0,
              activity.chunkSeconds.isFinite, activity.chunkSeconds > 0, !activity.probabilities.isEmpty,
              Double(activity.probabilities.count) * activity.chunkSeconds >= takeSeconds - coverageSlackSeconds,
              activity.probabilities.allSatisfy({ $0 >= 0 && $0 <= 1 })   // false for NaN too
        else { return .unknown }
        let chunk = activity.chunkSeconds
        var total = 0.0, longest = 0.0, run = 0
        func close() {
            let seconds = Double(run) * chunk
            run = 0
            guard seconds > 0, seconds >= limits.minRunSeconds - 1e-9 else { return }
            total += seconds
            longest = max(longest, seconds)
        }
        for p in activity.probabilities {
            if p >= (run == 0 ? limits.onThreshold : limits.offThreshold) { run += 1 } else { close() }
        }
        close()
        let measure = Measure(speechSeconds: total, longestRunSeconds: longest)
        let silent = total < limits.maxSpeechSeconds && longest < limits.maxRunSeconds
        return silent ? .noSpeech(measure) : .speech(measure)
    }

    /// The activity-log line of a take the gate set aside: numbers and fixed words only.
    public static func logLine(_ measure: Measure, takeSeconds: Double) -> String {
        let posix = Locale(identifier: "en_US_POSIX")
        func one(_ v: Double) -> String { String(format: "%.1f", locale: posix, v) }
        return "Day mode speech check: no speech (\(one(measure.speechSeconds)) s of speech in "
            + "\(Int(takeSeconds.rounded())) s, longest run \(one(measure.longestRunSeconds)) s); kept, not transcribed"
    }
}
