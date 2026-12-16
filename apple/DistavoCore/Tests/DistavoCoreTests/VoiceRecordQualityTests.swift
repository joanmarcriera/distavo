import XCTest
@testable import DistavoCore

/// `VoiceRecordQuality`: is the day's evidence enough to remember one voice? Invented vectors only.
final class VoiceRecordQualityTests: XCTestCase {
    typealias Q = VoiceRecordQuality

    // Unit vectors with known dot products: A.B = 0.8, A.C = 0.8, B.C = 0.856.
    private let a: [Float] = [1, 0, 0]
    private let b: [Float] = [0.8, 0.6, 0]
    private let c: [Float] = [0.8, 0.36, 0.48]

    private func sample(_ base: String, _ seconds: Double, _ v: [Float]) -> Q.Sample {
        Q.Sample(base: base, seconds: seconds, embedding: v)
    }

    /// A unit vector whose cosine with `a` is `similarity`.
    private func vector(similarity s: Float) -> [Float] { [s, (1 - s * s).squareRoot(), 0] }

    // MARK: Good

    func testAVoiceHeardInThreeConversationsThatAgreeIsGood() {
        let v = Q.assess([sample("m1", 42.7, a), sample("m2", 55, b), sample("m3", 61, c)])
        XCTAssertEqual(v.level, .good)
        XCTAssertEqual(v.conversations, 3)
        XCTAssertEqual(v.leastSeconds, 42.7, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(v.lowestPairSimilarity), 0.8, accuracy: 0.0001)
        XCTAssertEqual(v.line, "Heard in 3 conversations, at least 42 s in each, samples agree (lowest 0.80): a good voice record.")
    }

    func testTwoConversationsAreEnoughAndThirtySecondsExactlyIs() {
        let v = Q.assess([sample("m1", 30, a), sample("m2", 30, b)])
        XCTAssertEqual(v.level, .good)
        XCTAssertEqual(v.line, "Heard in 2 conversations, at least 30 s in each, samples agree (lowest 0.80): a good voice record.")
    }

    func testTheOrderOfTheSamplesDoesNotMatter() {
        let one = Q.assess([sample("m1", 40, a), sample("m2", 50, b), sample("m3", 60, c)])
        let two = Q.assess([sample("m3", 60, c), sample("m1", 40, a), sample("m2", 50, b)])
        XCTAssertEqual(one, two)
    }

    // MARK: Thin

    func testOneConversationIsAGuess() {
        let v = Q.assess([sample("m1", 300, a)])
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.conversations, 1)
        XCTAssertNil(v.lowestPairSimilarity)
        XCTAssertEqual(v.line, "Heard in one conversation only: a guess until it is heard again.")
    }

    func testAShortSampleMakesItThin() {
        let v = Q.assess([sample("m1", 90, a), sample("m2", 18.4, b), sample("m3", 61, c)])
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.leastSeconds, 18.4, accuracy: 0.0001)
        XCTAssertEqual(v.line, "Heard in 3 conversations, but only 18 s in the shortest (30 s asked): a thin voice record.")
        XCTAssertEqual(Q.assess([sample("m1", 90, a), sample("m2", 29.9999, b)]).level, .thin)
    }

    func testNothingUsableSaysSo() {
        let v = Q.assess([])
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.conversations, 0)
        XCTAssertEqual(v.leastSeconds, 0)
        XCTAssertEqual(v.line, "No usable voice sample: nothing to remember yet.")
    }

    func testFewerConversationsThanAskedByAStricterPolicy() {
        var p = Q.Policy()
        p.minConversations = 3
        let v = Q.assess([sample("m1", 60, a), sample("m2", 60, b)], policy: p)
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.line, "Heard in 2 conversations, fewer than the 3 asked: a guess until it is heard again.")
    }

    // MARK: Inconsistent

    func testSamplesThatDisagreeMayBeTwoPeople() {
        let v = Q.assess([sample("m1", 60, a), sample("m2", 60, vector(similarity: 0.41))])
        XCTAssertEqual(v.level, .inconsistent)
        XCTAssertEqual(try XCTUnwrap(v.lowestPairSimilarity), 0.41, accuracy: 0.001)
        XCTAssertEqual(v.line, "The samples disagree (lowest 0.41): these may be two people.")
    }

    func testOneOddSampleAmongThreeIsEnough() {
        let odd: [Float] = [0, 0, 1]      // A.odd = 0, B.odd = 0, C.odd = 0.48
        let v = Q.assess([sample("m1", 60, a), sample("m2", 60, b), sample("m3", 60, odd)])
        XCTAssertEqual(v.level, .inconsistent)
        XCTAssertEqual(try XCTUnwrap(v.lowestPairSimilarity), 0, accuracy: 0.0001)
    }

    func testDisagreeingBeatsThin() {
        // Short AND disagreeing: the possible two people is the more important thing to say.
        let v = Q.assess([sample("m1", 10, a), sample("m2", 10, vector(similarity: 0.2))])
        XCTAssertEqual(v.level, .inconsistent)
    }

    func testThePairLimitIsInclusiveAndTheLineNeverRoundsAcrossIt() {
        let atLimit = Q.assess([sample("m1", 60, a), sample("m2", 60, vector(similarity: 0.65))])
        XCTAssertEqual(atLimit.level, .good)
        let under = Q.assess([sample("m1", 60, a), sample("m2", 60, vector(similarity: 0.6495))])
        XCTAssertEqual(under.level, .inconsistent)
        XCTAssertEqual(under.line, "The samples disagree (lowest 0.64): these may be two people.",
                       "0.6495 must not be shown as 0.65, the limit it failed")
    }

    func testAStricterPairLimit() {
        var p = Q.Policy()
        p.minPairSimilarity = 0.9
        XCTAssertEqual(Q.assess([sample("m1", 60, a), sample("m2", 60, b)], policy: p).level, .inconsistent)
    }

    // MARK: What is counted out

    func testEmptyZeroAndNonFiniteVectorsAreCountedOut() {
        let v = Q.assess([
            sample("m1", 60, a),
            sample("m2", 500, []),
            sample("m3", 500, [0, 0, 0]),
            sample("m4", 500, [.nan, 1, 0]),
            sample("m5", 500, [.infinity, 0, 0]),
        ])
        XCTAssertEqual(v.conversations, 1)
        XCTAssertEqual(v.ignored, 4)
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.leastSeconds, 60, accuracy: 0.0001, "an unusable sample does not set the shortest time")
    }

    func testAVectorOfAnotherLengthIsCountedOut() {
        let v = Q.assess([sample("m1", 60, a), sample("m2", 60, b), sample("m3", 60, [1, 0, 0, 0, 0])])
        XCTAssertEqual(v.conversations, 2)
        XCTAssertEqual(v.ignored, 1)
        XCTAssertEqual(v.level, .good)
    }

    func testTwoSamplesOfOneConversationCountOnceTheLongerKept() {
        let v = Q.assess([sample("m1", 20, a), sample("m1", 45, b), sample("m2", 60, c)])
        XCTAssertEqual(v.conversations, 2)
        XCTAssertEqual(v.leastSeconds, 45, accuracy: 0.0001)
        XCTAssertEqual(v.level, .good)
    }

    func testBadSecondsCountAsNone() {
        let v = Q.assess([sample("m1", .nan, a), sample("m2", -5, b), sample("m3", .infinity, c)])
        XCTAssertEqual(v.level, .thin)
        XCTAssertEqual(v.leastSeconds, 0)
    }

    func testNoNamesInTheLine() {
        let v = Q.assess([sample("Meeting with Anna 2026-12-09", 60, a), sample("Call with Ben", 60, b)])
        XCTAssertFalse(v.line.contains("Anna"))
        XCTAssertFalse(v.line.contains("Ben"))
    }

    func testThePolicyDefaultsAreTheDesignNumbers() {
        let p = Q.Policy()
        XCTAssertEqual(p.minConversations, 2)
        XCTAssertEqual(p.minSecondsEach, 30)
        XCTAssertEqual(p.minPairSimilarity, 0.65)
    }
}
