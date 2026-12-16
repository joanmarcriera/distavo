import XCTest
@testable import DistavoCore

/// Shared fixtures for the conversation-statistics and questions-asked tests.
enum ConvFixtures {
    typealias Seg = TranscriptSegments.Segment

    static func seg(_ start: Double, _ end: Double, _ speaker: String?, _ text: String) -> Seg {
        Seg(start: start, end: end, text: text, speaker: speaker)
    }

    /// Five turns, 75 s, two speakers. Numbers worked out by hand in `ConversationStatsTests`.
    static var interview: TranscriptSegments {
        TranscriptSegments(segments: [
            seg(0, 10, "Anna", "How are you doing today my friend?"),
            seg(12, 30, "Ben", "I am doing well thanks for asking, um, you know, it has been a busy week."),
            seg(31, 41, "Anna", "Good to hear that. What did you work on this week?"),
            seg(43, 63, "Ben", "Mostly the migration of the billing service to the new platform and a lot of testing work."),
            seg(65, 75, "Anna", "Thanks, that is all from me."),
        ])
    }
}

/// `ConversationStats`: per-speaker numbers from the timed transcript, no model, no judgement words.
final class ConversationStatsTests: XCTestCase {

    private func row(_ r: ConversationStats.Result, _ label: String) throws -> ConversationStats.Row {
        try XCTUnwrap(r.rows.first { $0.label == label }, "no row for \(label)")
    }

    // MARK: Numbers

    func testPerSpeakerNumbers() throws {
        let r = try XCTUnwrap(ConversationStats.compute(ConvFixtures.interview, languageCode: "en"))
        XCTAssertEqual(r.rows.map(\.label), ["Ben", "Anna"], "sorted by talk time, longest first")
        let anna = try row(r, "Anna"), ben = try row(r, "Ben")
        XCTAssertEqual(anna.talkSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(ben.talkSeconds, 38, accuracy: 0.001)
        XCTAssertEqual(anna.share, 30.0 / 68.0, accuracy: 0.0001)
        XCTAssertEqual(ben.share, 38.0 / 68.0, accuracy: 0.0001)
        XCTAssertEqual(anna.turns, 3)
        XCTAssertEqual(ben.turns, 2)
        XCTAssertEqual(anna.longestTurnSeconds, 10, accuracy: 0.001)
        XCTAssertEqual(ben.longestTurnSeconds, 20, accuracy: 0.001)
        XCTAssertEqual(anna.questions, 2)
        XCTAssertEqual(ben.questions, 0)
        // Ben answers both of Anna's question turns after 2 s; nobody answers a question of Ben's.
        XCTAssertEqual(try XCTUnwrap(ben.medianReplySeconds), 2.0, accuracy: 0.001)
        XCTAssertNil(anna.medianReplySeconds)
        XCTAssertEqual(try XCTUnwrap(anna.wordsPerMinute), 48, accuracy: 0.01)         // 24 words in 30 s of talk
        XCTAssertEqual(try XCTUnwrap(ben.wordsPerMinute), 33.0 / (38.0 / 60.0), accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(anna.fillersPer100), 0, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(ben.fillersPer100), 2.0 / 33.0 * 100, accuracy: 0.001)   // "um" and "you know"
        XCTAssertEqual(r.callSeconds, 75, accuracy: 0.001)
        XCTAssertEqual(r.speakerChanges, 4)
    }

    func testSectionIsAnExactSmallTable() throws {
        let text = ConversationStats.section(segments: ConvFixtures.interview, languageCode: "en")
        let expected = """

        ## Conversation statistics

        | Speaker | Talk time | Share | Turns | Longest turn | Questions | Median reply | Words/min | Fillers/100 words |
        |---|---:|---:|---:|---:|---:|---:|---:|---:|
        | Ben | 00:38 | 56% | 2 | 00:20 | 0 | 2.0 s | 52 | 6.1 |
        | Anna | 00:30 | 44% | 3 | 00:10 | 2 | – | 48 | 0.0 |

        Whole call: 01:15 long, 4 speaker changes.

        """
        XCTAssertEqual(text, expected)
    }

    func testNoJudgementWordsInTheSection() {
        let text = ConversationStats.section(segments: ConvFixtures.interview, languageCode: "en").lowercased()
        for word in ["dominant", "too fast", "too slow", "talks too", "should", "monopol", "good", "bad"] {
            XCTAssertFalse(text.contains(word), word)
        }
    }

    func testSameInputGivesTheSameBytes() {
        let a = ConversationStats.section(segments: ConvFixtures.interview, languageCode: nil)
        let b = ConversationStats.section(segments: ConvFixtures.interview, languageCode: nil)
        XCTAssertEqual(a, b)
    }

    // MARK: Degenerate input

    func testEmptyTranscriptHasNoSection() {
        XCTAssertNil(ConversationStats.compute(TranscriptSegments(segments: []), languageCode: "en"))
        XCTAssertEqual(ConversationStats.section(segments: TranscriptSegments(segments: []), languageCode: "en"), "")
    }

    func testNoSpeakerLabelsMeansNoSection() {
        let s = TranscriptSegments(segments: [ConvFixtures.seg(0, 30, nil, "a long stretch of undiarised talk that goes on and on")])
        XCTAssertNil(ConversationStats.compute(s, languageCode: "en"))
    }

    func testOneSpeakerOnlyHasOneRowAndNoChanges() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 20, "Anna", "I will walk through the plan for the quarter and what we need."),
            ConvFixtures.seg(25, 45, "Anna", "Then we can talk about hiring and about the budget for it."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(r.rows.count, 1)
        XCTAssertEqual(r.rows[0].turns, 1, "consecutive segments of one speaker are one turn")
        XCTAssertEqual(r.rows[0].share, 1, accuracy: 0.0001)
        XCTAssertEqual(r.speakerChanges, 0)
        XCTAssertNil(r.rows[0].medianReplySeconds)
        XCTAssertEqual(r.rows[0].talkSeconds, 40, accuracy: 0.001)
        XCTAssertEqual(r.rows[0].longestTurnSeconds, 40, accuracy: 0.001, "silence inside a turn is not talk")
        XCTAssertTrue(ConversationStats.section(segments: s, languageCode: "en").contains("0 speaker changes"))
    }

    func testOverlappingSegmentsOfOneSpeakerCountTheirTalkOnce() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 20, "Anna", "first part of what she says right here"),
            ConvFixtures.seg(10, 30, "Anna", "second part that overlaps the first one in time"),
            ConvFixtures.seg(40, 60, "Ben", "and then Ben says his own piece for a while"),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(try row(r, "Anna").talkSeconds, 30, accuracy: 0.001)
        XCTAssertEqual(try row(r, "Anna").turns, 1)
        XCTAssertEqual(try row(r, "Ben").talkSeconds, 20, accuracy: 0.001)
    }

    func testOverlapBetweenSpeakersCountsForEachAndIsNeverAReplyDelay() throws {
        // Ben starts before Anna's question ends: a negative gap is not a reply delay.
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 20, "Anna", "Can you tell me what happened with the release last week?"),
            ConvFixtures.seg(18, 40, "Ben", "Yes of course, the build failed on the second night."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertNil(try row(r, "Ben").medianReplySeconds)
        XCTAssertEqual(try row(r, "Anna").talkSeconds + (try row(r, "Ben").talkSeconds), 42, accuracy: 0.001)
    }

    func testZeroLengthSegmentsDoNotCrashAndAddNoTalkTime() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(5, 5, "Anna", "hmm"),
            ConvFixtures.seg(10, 40, "Ben", "a thirty second answer with plenty of words in it for the test"),
            ConvFixtures.seg(40, 40, "Ben", "right"),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        // Anna has no talk time (under 10 s): folded into "Others".
        XCTAssertEqual(r.rows.map(\.label), ["Ben", "Others"])
        XCTAssertEqual(try row(r, "Others").talkSeconds, 0, accuracy: 0.001)
        XCTAssertNil(try row(r, "Others").wordsPerMinute, "no talk time, no pace")
        XCTAssertEqual(try row(r, "Ben").talkSeconds, 30, accuracy: 0.001)
    }

    func testNonFiniteAndNegativeTimesAreDropped() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(.nan, 10, "Anna", "this one has no start time"),
            ConvFixtures.seg(0, .infinity, "Anna", "this one never ends"),
            ConvFixtures.seg(-5, 3, "Anna", "this one starts before zero"),
            ConvFixtures.seg(0, 20, "Ben", "the only good segment in the whole file is this one here"),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(r.rows.map(\.label), ["Ben"])
        XCTAssertTrue(r.callSeconds.isFinite)
        XCTAssertFalse(ConversationStats.section(segments: s, languageCode: "en").lowercased().contains("nan"))
    }

    func testUnsortedSegmentsAreOrderedByTime() throws {
        let shuffled = TranscriptSegments(segments: ConvFixtures.interview.segments.reversed())
        let a = ConversationStats.section(segments: shuffled, languageCode: "en")
        XCTAssertEqual(a, ConversationStats.section(segments: ConvFixtures.interview, languageCode: "en"))
    }

    // MARK: Folding and reply delays

    func testSpeakersUnderTenSecondsAreFoldedIntoOthers() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 60, "Anna", "a long stretch of talk by the main speaker of the call today"),
            ConvFixtures.seg(61, 65, "Ben", "short remark here"),
            ConvFixtures.seg(66, 71, "Cleo", "another short remark"),
            ConvFixtures.seg(72, 130, "Anna", "and the main speaker carries on for a good while more"),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(r.rows.map(\.label), ["Anna", "Others"])
        let others = try row(r, "Others")
        XCTAssertEqual(others.talkSeconds, 9, accuracy: 0.001)
        XCTAssertEqual(others.turns, 2)
        XCTAssertEqual(others.share + (try row(r, "Anna").share), 1, accuracy: 0.0001)
        XCTAssertEqual(r.speakerChanges, 3, "changes are counted on the real turns, not on the folded rows")
    }

    func testReplyDelayOnlyCountsAfterAQuestionAndWithinThirtySeconds() throws {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 10, "Anna", "What is the plan for the next release of the product?"),
            ConvFixtures.seg(40, 60, "Ben", "We decided to ship in March with the smaller scope than planned."),   // 30 s: counts
            ConvFixtures.seg(61, 70, "Anna", "And what about the budget for the whole of this work?"),
            ConvFixtures.seg(101.5, 120, "Ben", "It is covered for this year and we will look again later in autumn."),   // 31.5 s: does not
            ConvFixtures.seg(121, 130, "Anna", "Fine, that is clear and thank you for the update."),
            ConvFixtures.seg(133, 150, "Ben", "You are welcome and I will send the notes round this afternoon."),   // after a statement: no
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(try XCTUnwrap(try row(r, "Ben").medianReplySeconds), 30, accuracy: 0.001)
    }

    func testMedianReplyIsTheMedian() throws {
        // Three replies after 1, 3 and 10 seconds: the median is 3.
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 10, "Anna", "Where were you born and where did you grow up then?"),
            ConvFixtures.seg(11, 25, "Ben", "I was born in the north and grew up near the coast."),
            ConvFixtures.seg(26, 36, "Anna", "And when did you first start working with computers?"),
            ConvFixtures.seg(39, 55, "Ben", "That was when I was about twelve years old at school."),
            ConvFixtures.seg(56, 66, "Anna", "What did you study afterwards at the university then?"),
            ConvFixtures.seg(76, 95, "Ben", "I studied physics first and then moved over to computing."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(s, languageCode: "en"))
        XCTAssertEqual(try XCTUnwrap(try row(r, "Ben").medianReplySeconds), 3, accuracy: 0.001)
    }

    // MARK: Fillers

    private func filler(_ text: String, language: String?) throws -> Double? {
        let s = TranscriptSegments(segments: [ConvFixtures.seg(0, 60, "Anna", text)])
        return try XCTUnwrap(ConversationStats.compute(s, languageCode: language)).rows[0].fillersPer100
    }

    func testEnglishFillers() throws {
        // 11 words, "um", "uh" and "you know" = 3 fillers; "like" is never a filler.
        let v = try filler("Um so we like, uh, wanted to, you know, ship it.", language: "en")
        XCTAssertEqual(try XCTUnwrap(v), 3.0 / 11.0 * 100, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(try filler("I really like this like that like it", language: "en")), 0)
    }

    func testCatalanFillers() throws {
        let v = try filler("Eh, o sigui, vull dir que ho podem fer demà a la tarda.", language: "ca")
        XCTAssertEqual(try XCTUnwrap(v), 3.0 / 13.0 * 100, accuracy: 0.001)
    }

    func testSpanishFillers() throws {
        let v = try filler("Bueno, o sea, en plan, lo podemos hacer mañana por la tarde.", language: "es")
        XCTAssertEqual(try XCTUnwrap(v), 3.0 / 12.0 * 100, accuracy: 0.001)
    }

    func testKnownLanguageUsesOnlyItsOwnList() throws {
        // "o sea" is Spanish: with the transcript known to be English it is not a filler.
        XCTAssertEqual(try XCTUnwrap(try filler("o sea we could ship it on the tuesday", language: "en")), 0)
        XCTAssertEqual(try XCTUnwrap(try filler("o sea we could ship it on the tuesday", language: "en-GB")), 0)
    }

    func testUnknownLanguageUsesEveryList() throws {
        XCTAssertNotEqual(try XCTUnwrap(try filler("o sea we could, um, ship it on the tuesday", language: nil)), 0)
        let both = try XCTUnwrap(try filler("o sea we could, um, ship it on the tuesday", language: nil))
        XCTAssertEqual(both, 2.0 / 10.0 * 100, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(try filler("o sea we could, um, ship it on the tuesday", language: "auto")), both, accuracy: 0.001)
    }

    func testLanguageWithoutAListShowsNoFillerFigure() throws {
        XCTAssertNil(try filler("euh, voila, nous pouvons le faire demain", language: "fr"))
        let s = TranscriptSegments(segments: [ConvFixtures.seg(0, 60, "Anna", "euh, voila, nous pouvons le faire demain matin")])
        XCTAssertTrue(ConversationStats.section(segments: s, languageCode: "fr").contains("| – |\n"))
    }

    func testFillersMatchWholeWordsOnly() throws {
        XCTAssertEqual(try XCTUnwrap(try filler("the umbrella and the uhlan and the herm", language: "en")), 0)
    }

    // MARK: Catalan and Spanish text in the table

    func testCatalanAndSpanishNamesAndAccentsPassThrough() {
        let s = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 30, "Núria", "Què en penses d'aquesta proposta de calendari per a la tardor?"),
            ConvFixtures.seg(31, 60, "José", "¿Podemos verlo mañana por la tarde con calma?"),
        ])
        let text = ConversationStats.section(segments: s, languageCode: "ca")
        XCTAssertTrue(text.contains("| Núria |"))
        XCTAssertTrue(text.contains("| José |"))
    }

    func testPipeInASpeakerNameDoesNotBreakTheTable() {
        let s = TranscriptSegments(segments: [ConvFixtures.seg(0, 30, "A|B", "text with enough words in it to count here")])
        let line = ConversationStats.section(segments: s, languageCode: "en")
            .components(separatedBy: "\n").first { $0.hasPrefix("| A") }
        XCTAssertEqual(line?.contains("A\\|B"), true)
    }

    // MARK: review finding E

    func testALabelWithABackslashAndPipeCannotSplitTheCell() {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 20, "A\\|B", "Some words from this speaker here."),
        ])
        let text = ConversationStats.section(segments: t, languageCode: "en")
        let row = text.split(separator: "\n").first { $0.contains("A") && $0.hasPrefix("| A") }.map(String.init) ?? ""
        // Unescaped separators: pipes not preceded by an odd run of backslashes.
        var separators = 0, backslashes = 0
        for ch in row {
            if ch == "\\" { backslashes += 1; continue }
            if ch == "|", backslashes % 2 == 0 { separators += 1 }
            backslashes = 0
        }
        XCTAssertEqual(separators, 10, "9 cells = 10 separators: \(row)")
        XCTAssertTrue(row.hasPrefix("| A\\\\\\|B |"), row)
    }

    func testALabelWithANewlineStaysOnOneLine() {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 20, "Anna\n## Injected\nheading", "Some words from this speaker here."),
        ])
        let text = ConversationStats.section(segments: t, languageCode: "en")
        XCTAssertFalse(text.contains("\n## Injected"), text)
        XCTAssertTrue(text.contains("| Anna ## Injected heading |"), text)
    }

    func testWhenEverySpeakerIsUnderTheThresholdNobodyIsFolded() throws {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 6, "Anna", "Hello there how are you doing?"),
            ConvFixtures.seg(6, 12, "Ben", "I am fine thanks for asking today."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(t, languageCode: "en"))
        XCTAssertEqual(Set(r.rows.map(\.label)), ["Anna", "Ben"])
        XCTAssertFalse(r.rows.contains { $0.isOthers })
        XCTAssertEqual(r.rows.map(\.share).reduce(0, +), 1, accuracy: 1e-9)
    }

    func testAQuestionSplitAcrossTwoSegmentsOfOneTurnIsCounted() throws {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 5, "Anna", "Could you walk me"),
            ConvFixtures.seg(5, 12, "Anna", "through it?"),
            ConvFixtures.seg(13, 30, "Ben", "Yes of course, let me start from the very beginning of it all."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(t, languageCode: "en"))
        XCTAssertEqual(try row(r, "Anna").questions, 1)
        XCTAssertEqual(try XCTUnwrap(try row(r, "Ben").medianReplySeconds), 1, accuracy: 1e-9)
    }

    // MARK: Real-data patterns (2026-12-04)

    func testPaceIsDashWhenTalkTimeIsUnderTenSeconds() throws {
        // Zero-length segments with words in them gave 10 909 words/min on a folded "Others" row.
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 60, "Anna", "We have been through the whole plan twice already and nothing changed in it at all today."),
            ConvFixtures.seg(61, 61, "Cleo", "okay thanks everyone for that one more time then we are all good to go now"),
            ConvFixtures.seg(62, 120, "Ben", "I would like to add a few more things about the rollout before we close this meeting."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(t, languageCode: "en"))
        let others = try XCTUnwrap(r.rows.first { $0.isOthers })
        XCTAssertNil(others.wordsPerMinute, "no pace from under 10 s of talk")
        XCTAssertNotNil(try XCTUnwrap(r.rows.first { $0.label == "Anna" }).wordsPerMinute)
        XCTAssertTrue(ConversationStats.section(r).contains("| Others |"))
    }

    func testPaceIsDashForEveryoneWhenNobodyHasTenSeconds() throws {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 4, "Anna", "Hello there and welcome to this short call."),
            ConvFixtures.seg(5, 9, "Ben", "Thanks for having me here today."),
            ConvFixtures.seg(10, 14, "Cleo", "Glad to be part of it."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(t, languageCode: "en"))
        XCTAssertEqual(r.rows.count, 3, "nobody is folded")
        XCTAssertTrue(r.rows.allSatisfy { $0.wordsPerMinute == nil })
    }

    func testTagStatementsDoNotCountAsQuestionsOrReplyDelays() throws {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 12, "Anna", "The price list is in the contract, right?"),
            ConvFixtures.seg(13, 30, "Ben", "Yes it is in the second annex of the contract that we sent over on Friday."),
            ConvFixtures.seg(31, 40, "Anna", "Good. What did you change in the second annex since the last version?"),
            ConvFixtures.seg(42, 60, "Ben", "Mostly the payment terms and a clause about the notice period for both sides."),
        ])
        let r = try XCTUnwrap(ConversationStats.compute(t, languageCode: "en"))
        XCTAssertEqual(try row(r, "Anna").questions, 1)
        XCTAssertEqual(try XCTUnwrap(try row(r, "Ben").medianReplySeconds), 2, accuracy: 1e-9,
                       "only the real question has a reply delay")
    }
}
