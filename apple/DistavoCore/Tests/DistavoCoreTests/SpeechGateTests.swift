import XCTest
@testable import DistavoCore

/// The rule of `SpeechGate.swift`: "nobody spoke" only when the total of speech AND the longest run are both under
/// their limits; anything it cannot read in full is unknown.
final class SpeechGateTests: XCTestCase {
    /// Easy numbers: chunks of 0.5 s, on 0.6, off 0.4, runs of 1 s or more count, noSpeech under 10 s in all
    /// and 3 s in one run.
    private let limits = SpeechGate.Limits(onThreshold: 0.6, offThreshold: 0.4, minRunSeconds: 1,
                                           maxSpeechSeconds: 10, maxRunSeconds: 3)

    /// (probability, seconds) pieces as half-second chunks.
    private func activity(_ pieces: [(Double, Double)]) -> SpeechActivity {
        SpeechActivity(probabilities: pieces.flatMap { Array(repeating: $0.0, count: Int($0.1 * 2)) },
                       chunkSeconds: 0.5)
    }

    private func assess(_ pieces: [(Double, Double)], seconds: Double? = nil) -> SpeechGate.Verdict {
        let a = activity(pieces)
        return SpeechGate.assess(a, takeSeconds: seconds ?? Double(a.probabilities.count) * 0.5, limits: limits)
    }

    func testSilenceIsNoSpeech() {
        XCTAssertEqual(assess([(0.05, 600)]), .noSpeech(.init(speechSeconds: 0, longestRunSeconds: 0)))
    }

    func testARunStartsAtTheOnThresholdAndLastsUntilItFallsUnderTheOffThreshold() {
        // 0.5 alone never starts a run; after 0.7 it carries the run on; 0.39 ends it.
        XCTAssertEqual(assess([(0.5, 20), (0.1, 10)]), .noSpeech(.init(speechSeconds: 0, longestRunSeconds: 0)))
        XCTAssertEqual(assess([(0.7, 0.5), (0.5, 2), (0.39, 1), (0.5, 5), (0.1, 20)]),
                       .noSpeech(.init(speechSeconds: 2.5, longestRunSeconds: 2.5)))
    }

    func testRunsShorterThanTheMinimumDoNotCount() {
        let blips = (0..<40).flatMap { _ in [(0.9, 0.5), (0.1, 1.0)] }
        XCTAssertEqual(assess(blips), .noSpeech(.init(speechSeconds: 0, longestRunSeconds: 0)))
    }

    func testARunStillOpenAtTheEndCounts() {
        XCTAssertEqual(assess([(0.1, 10), (0.9, 2)]), .noSpeech(.init(speechSeconds: 2, longestRunSeconds: 2)))
    }

    /// Both limits: much short talk is speech even without a long run, and one long run is speech even when the
    /// total is small.
    func testEitherLimitReachedIsSpeech() {
        let chatter = (0..<8).flatMap { _ in [(0.9, 1.5), (0.1, 5.0)] }
        XCTAssertEqual(assess(chatter), .speech(.init(speechSeconds: 12, longestRunSeconds: 1.5)))
        XCTAssertEqual(assess([(0.9, 4), (0.1, 500)]), .speech(.init(speechSeconds: 4, longestRunSeconds: 4)))
    }

    func testExactlyAtALimitIsSpeech() {
        XCTAssertEqual(assess([(0.9, 3), (0.1, 30)]), .speech(.init(speechSeconds: 3, longestRunSeconds: 3)))
    }

    func testNoDetectorOrNoAnswerIsUnknown() {
        XCTAssertEqual(SpeechGate.assess(nil, takeSeconds: 600, limits: limits), .unknown)
        XCTAssertEqual(SpeechGate.assess(SpeechActivity(probabilities: [], chunkSeconds: 0.5), takeSeconds: 600,
                                         limits: limits), .unknown)
    }

    func testAnUnknownTakeLengthIsUnknown() {
        let silent = activity([(0, 60)])
        for seconds: Double? in [nil, 0, -5, .nan, .infinity] {
            XCTAssertEqual(SpeechGate.assess(silent, takeSeconds: seconds, limits: limits), .unknown, "\(String(describing: seconds))")
        }
    }

    func testAValueThatIsNotAProbabilityIsUnknown() {
        for bad in [Double.nan, .infinity, -0.1, 1.5] {
            var probabilities = [Double](repeating: 0, count: 120)
            probabilities[60] = bad
            XCTAssertEqual(SpeechGate.assess(SpeechActivity(probabilities: probabilities, chunkSeconds: 0.5),
                                             takeSeconds: 60, limits: limits), .unknown, "\(bad)")
        }
        for chunk in [0.0, -1, .nan, .infinity] {
            XCTAssertEqual(SpeechGate.assess(SpeechActivity(probabilities: [0, 0], chunkSeconds: chunk),
                                             takeSeconds: 1, limits: limits), .unknown, "\(chunk)")
        }
    }

    /// The detector must have covered the whole take: what it did not hear could be the meeting.
    func testShortCoverageIsUnknown() {
        XCTAssertEqual(assess([(0, 500)], seconds: 600), .unknown)
        XCTAssertEqual(assess([(0, 598)], seconds: 600), .unknown)
        XCTAssertEqual(assess([(0, 599.5)], seconds: 600), .noSpeech(.init(speechSeconds: 0, longestRunSeconds: 0)))
    }

    /// The measured limits (docs/day-mode.md, "Empty rooms": 125 real day takes, 2026-12-24). The quietest take with a
    /// real note had 27 s of speech and the quietest short real session 17 s, longest run 3.2 s or more in both; the
    /// median empty room had 0.8 s. Changing a number means measuring again.
    func testTheStandardLimitsKeepTheMeasuredMargin() {
        XCTAssertEqual(SpeechGate.Limits.standard,
                       SpeechGate.Limits(onThreshold: 0.8, offThreshold: 0.65, minRunSeconds: 0.25,
                                         maxSpeechSeconds: 5, maxRunSeconds: 2))
        func take(_ runs: [Double]) -> SpeechGate.Verdict {
            var p: [Double] = []
            for run in runs { p += Array(repeating: 0.99, count: Int(run * 100)); p += Array(repeating: 0.01, count: 500) }
            p += Array(repeating: 0.01, count: max(0, 60_000 - p.count))
            return SpeechGate.assess(SpeechActivity(probabilities: p, chunkSeconds: 0.01), takeSeconds: 600)
        }
        guard case .speech = take([3.2] + Array(repeating: 1.0, count: 14)) else { return XCTFail("a short real session") }
        guard case .speech = take([2.0]) else { return XCTFail("one run of 2 s is speech on its own") }
        guard case .speech = take(Array(repeating: 0.5, count: 10)) else { return XCTFail("5 s of short talk is speech") }
        guard case .noSpeech = take([0.66, 0.2, 0.2]) else { return XCTFail("an empty room's noises") }
    }

    func testTheLogLineCarriesNumbersOnly() {
        XCTAssertEqual(SpeechGate.logLine(.init(speechSeconds: 3.26, longestRunSeconds: 0.75), takeSeconds: 600.4),
                       "Day mode speech check: no speech (3.3 s of speech in 600 s, longest run 0.8 s); "
                       + "kept, not transcribed")
    }
}
