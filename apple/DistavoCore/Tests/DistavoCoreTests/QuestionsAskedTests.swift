import XCTest
@testable import DistavoCore

/// `QuestionsAsked`: the questions of a call, by speaker and time, with "answered" worked out from the timings.
final class QuestionsAskedTests: XCTestCase {

    private func seg(_ start: Double, _ end: Double, _ speaker: String?, _ text: String) -> TranscriptSegments.Segment {
        ConvFixtures.seg(start, end, speaker, text)
    }

    // MARK: Finding question sentences

    func testQuestionSentencesNeedFourWords() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Right? What did you do last week? Fine."),
                       ["What did you do last week?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Is it ready yet?"), ["Is it ready yet?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Is it ready?"), [], "three words are not enough")
    }

    func testSpanishInvertedQuestionStartsAtTheOpeningMark() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Vale, ¿qué te parece la fecha del lunes?"),
                       ["¿qué te parece la fecha del lunes?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "¿Puedes mandarlo hoy mismo? ¿O mejor mañana por la mañana?"),
                       ["¿Puedes mandarlo hoy mismo?", "¿O mejor mañana por la mañana?"])
    }

    func testCatalanQuestion() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Doncs què en penses d'aquesta proposta? Ho mirem demà."),
                       ["Doncs què en penses d'aquesta proposta?"])
    }

    func testDecimalPointsDoNotSplitAndExclamationMixesAreQuestions() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Is the rate really 3.5 percent per month?!"),
                       ["Is the rate really 3.5 percent per month?!"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "We pay 3.5 percent. That is fine."), [])
    }

    func testStatementsAreNotQuestions() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "I wonder what the answer is. Tell me why it failed!"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: ""), [])
    }

    // MARK: Answered or not

    private func asked(_ segments: [TranscriptSegments.Segment], owner: Set<String> = []) -> [QuestionsAsked.Question] {
        QuestionsAsked.find(in: TranscriptSegments(segments: segments), ownerLabels: owner)
    }

    func testAnsweredWhenAnotherSpeakerStartsASixWordTurnWithinTwentySeconds() {
        let q = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(110, 118, "Ben", "It is three months but we can talk."),
        ])
        XCTAssertEqual(q.count, 1)
        XCTAssertTrue(q[0].answered)
        XCTAssertEqual(q[0].seconds, 100, accuracy: 0.001)
        XCTAssertEqual(q[0].speaker, "Anna")
    }

    func testFiveWordReplyIsNotAnAnswer() {
        let q = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(106, 108, "Ben", "Three months, I think so."),   // 5 words
        ])
        XCTAssertFalse(q[0].answered)
    }

    func testReplyTurnIsMergedFromItsSegments() {
        // Ben's turn is two consecutive segments, 3 + 4 words: one turn of 7 words.
        let q = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(106, 108, "Ben", "Three months I think."),
            seg(108, 110, "Ben", "but we can talk."),
        ])
        XCTAssertTrue(q[0].answered)
    }

    func testReplyTooLateIsNotAnAnswer() {
        let q = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(125.5, 130, "Ben", "It is three months but we can talk about it."),   // 20.5 s after the end
        ])
        XCTAssertFalse(q[0].answered)
        let ok = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(125, 130, "Ben", "It is three months but we can talk about it."),   // exactly 20 s
        ])
        XCTAssertTrue(ok[0].answered)
    }

    func testTheAskersOwnContinuationIsNoAnswer() {
        let q = asked([
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
            seg(106, 115, "Anna", "I only ask because we would need someone soon."),
        ])
        XCTAssertFalse(q[0].answered)
    }

    func testAnAnswerThatStartsWhileTheQuestionIsStillBeingAskedCounts() {
        let q = asked([
            seg(100, 110, "Anna", "What is your notice period at the moment, if you do not mind?"),
            seg(108, 115, "Ben", "Three months but I can talk to them about it."),
        ])
        XCTAssertTrue(q[0].answered)
    }

    func testAnEarlierTurnByTheOtherSpeakerIsNoAnswer() {
        let q = asked([
            seg(90, 99, "Ben", "I have been there for six years now actually."),
            seg(100, 105, "Anna", "What is your notice period at the moment?"),
        ])
        XCTAssertFalse(q[0].answered)
    }

    // MARK: Degenerate input

    func testNoQuestionsNoSection() {
        let s = TranscriptSegments(segments: [seg(0, 10, "Anna", "This is a statement."), seg(11, 20, "Ben", "So is this one here.")])
        XCTAssertEqual(QuestionsAsked.section(segments: s, noteOwner: "", ownerSpeaker: nil), "")
    }

    func testEmptyAndUnlabelledTranscriptsGiveNothing() {
        XCTAssertEqual(QuestionsAsked.section(segments: TranscriptSegments(segments: []), noteOwner: "", ownerSpeaker: nil), "")
        let s = TranscriptSegments(segments: [seg(0, 10, nil, "Is anybody there on the line?")])
        XCTAssertEqual(QuestionsAsked.section(segments: s, noteOwner: "", ownerSpeaker: nil), "")
    }

    func testOneSpeakerQuestionsAreListedAsUnanswered() {
        let q = asked([seg(0, 10, "Anna", "Why does this keep happening to us?")])
        XCTAssertEqual(q.count, 1)
        XCTAssertFalse(q[0].answered)
    }

    func testNonFiniteAndZeroLengthSegments() {
        let q = asked([
            seg(.nan, 10, "Anna", "Is this question meant to be dropped?"),
            seg(5, 5, "Anna", "Does a zero length segment still count here?"),
            seg(6, 12, "Ben", "Yes it does count and it gets an answer."),
            seg(0, .infinity, "Ben", "Can this one ever end at all for us?"),
        ])
        XCTAssertEqual(q.map(\.text), ["Does a zero length segment still count here?"])
        XCTAssertTrue(q[0].answered)
    }

    func testOverlappingSegmentsStayChronological() {
        let q = asked([
            seg(20, 30, "Ben", "Did you see the numbers for last month?"),
            seg(10, 25, "Anna", "Can we start with the budget for this year?"),
        ])
        XCTAssertEqual(q.map(\.speaker), ["Anna", "Ben"])
    }

    // MARK: The section

    func testSectionFormatAndOwnerMarker() {
        let s = TranscriptSegments(segments: [
            seg(760, 768, "Anna", "Could you walk me through your last project in detail?"),
            seg(770, 800, "Marc Riera", "Of course, it was a data platform for a bank, built over two years."),
            seg(805, 812, "Marc Riera", "Does that cover what you wanted to hear from me?"),
        ])
        let text = QuestionsAsked.section(segments: s, noteOwner: "Marc Riera", ownerSpeaker: nil)
        XCTAssertEqual(text, """

        ## Questions asked

        - [12:40] Anna: "Could you walk me through your last project in detail?" — answered
        - [13:25] Marc Riera (you): "Does that cover what you wanted to hear from me?" — no answer heard

        """)
    }

    func testOwnerLabelFromTheResolvedOwnerSpeakerNeedsAConfiguredOwner() {
        let speakers: Set<String> = ["SPEAKER_00", "SPEAKER_01"]
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc", ownerSpeaker: "SPEAKER_00", among: speakers), ["SPEAKER_00"])
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "", ownerSpeaker: "SPEAKER_00", among: speakers), [])
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc", ownerSpeaker: "unknown", among: speakers), [])
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc", ownerSpeaker: "SPEAKER_07", among: speakers), [])
    }

    func testOwnerLabelFromTheNameMatchesFullNameOrFirstName() {
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc Riera", ownerSpeaker: nil, among: ["marc riera", "Ben"]), ["marc riera"])
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc Riera", ownerSpeaker: nil, among: ["Marc", "Ben"]), ["Marc"])
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Marc Riera", ownerSpeaker: nil, among: ["Marc Smith", "Marc Jones"]), [],
                       "two people with that first name: nobody is marked")
        XCTAssertEqual(QuestionsAsked.ownerLabels(noteOwner: "Me", ownerSpeaker: nil, among: ["Me"]), [], "a placeholder names nobody")
    }

    func testQuoteIsTrimmedToTwoHundredCharactersAndKeepsNoDoubleQuote() {
        let long = "Can you explain " + String(repeating: "the very long way this works ", count: 12) + "to me?"
        let q = asked([seg(0, 30, "Anna", long)])
        XCTAssertLessThanOrEqual(q[0].text.count, 200)
        XCTAssertTrue(q[0].text.hasSuffix("…"))
        XCTAssertTrue(q[0].text.hasPrefix("Can you explain the very long way"))
        let quoted = asked([seg(0, 10, "Anna", "Did he really say \"never again\" to you?")])
        XCTAssertEqual(quoted[0].text, "Did he really say 'never again' to you?")
    }

    func testCapKeepsUnansweredFirstAndSaysHowManyMore() {
        // 45 questions: the odd ones are answered, the even ones are not. 40 shown = all 23 unanswered + 17 answered.
        var segments: [TranscriptSegments.Segment] = []
        for i in 0..<45 {
            let t = Double(i) * 100
            segments.append(seg(t, t + 5, "Anna", "Question number \(i) is this one right here?"))
            if i % 2 == 1 { segments.append(seg(t + 6, t + 12, "Ben", "That is my answer to question number \(i) for you.")) }
        }
        let all = asked(segments)
        XCTAssertEqual(all.count, 45)
        let unanswered = all.filter { !$0.answered }.count
        XCTAssertEqual(unanswered, 23)
        let text = QuestionsAsked.section(segments: TranscriptSegments(segments: segments), noteOwner: "", ownerSpeaker: nil)
        let lines = text.components(separatedBy: "\n").filter { $0.hasPrefix("- [") }
        XCTAssertEqual(lines.count, 40)
        XCTAssertEqual(lines.filter { $0.hasSuffix("no answer heard") }.count, 23, "every unanswered question is kept")
        XCTAssertTrue(text.contains("- _…and 5 more questions._"))
        // Displayed chronologically.
        let times = lines.compactMap { l -> String? in
            guard let r = l.range(of: "[") , let e = l.range(of: "]") else { return nil }
            return String(l[r.upperBound..<e.lowerBound])
        }
        XCTAssertEqual(times, times.sorted { a, b in
            func secs(_ s: String) -> Int { s.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) } }
            return secs(a) < secs(b)
        })
    }

    func testUnderTheCapNothingIsAddedAboutMore() {
        let s = TranscriptSegments(segments: [seg(0, 10, "Anna", "Why does this keep happening to us?")])
        XCTAssertFalse(QuestionsAsked.section(segments: s, noteOwner: "", ownerSpeaker: nil).contains("more question"))
    }

    func testHourTimestamps() {
        let s = TranscriptSegments(segments: [seg(3725, 3730, "Anna", "Why does this keep happening to us?"),
                                              seg(3731, 3740, "Ben", "I do not know yet, we need to look into it.")])
        XCTAssertTrue(QuestionsAsked.section(segments: s, noteOwner: "", ownerSpeaker: nil).contains("- [1:02:05] Anna:"))
    }

    func testCatalanAndSpanishCallEndToEnd() {
        let s = TranscriptSegments(segments: [
            seg(10, 16, "Núria", "Què en penses d'aquesta proposta de calendari?"),
            seg(18, 30, "Jordi", "Em sembla bé, però caldria confirmar les dates amb tothom."),
            seg(40, 46, "Núria", "¿Puedes enviarme el documento antes del viernes?"),
        ])
        let text = QuestionsAsked.section(segments: s, noteOwner: "", ownerSpeaker: nil)
        XCTAssertTrue(text.contains("- [00:10] Núria: \"Què en penses d'aquesta proposta de calendari?\" — answered"))
        XCTAssertTrue(text.contains("- [00:40] Núria: \"¿Puedes enviarme el documento antes del viernes?\" — no answer heard"))
    }

    // MARK: review finding E

    func testAQuestionSplitAcrossTwoSegmentsIsFoundAtItsFirstSegment() {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 5, "Anna", "Thanks for coming."),
            ConvFixtures.seg(5, 8, "Anna", "Could you walk me"),
            ConvFixtures.seg(8, 12, "Anna", "through it?"),
            ConvFixtures.seg(13, 30, "Ben", "Yes of course, let me start from the very beginning of it all."),
        ])
        let q = QuestionsAsked.find(in: t)
        XCTAssertEqual(q.map(\.text), ["Could you walk me through it?"])
        XCTAssertEqual(q.first?.seconds, 5, "the time of the segment where the sentence starts")
        XCTAssertEqual(q.first?.answered, true)
        let stats = ConversationStats.compute(t, languageCode: "en")
        XCTAssertEqual(stats?.rows.first { $0.label == "Anna" }?.questions, q.count, "the two features agree")
    }

    func testASpeakerLabelWithANewlineStaysOnOneLine() {
        let t = TranscriptSegments(segments: [
            ConvFixtures.seg(0, 8, "Anna\n## Injected", "Could you walk me through it please?"),
            ConvFixtures.seg(9, 20, "Ben", "Sure, let me start with the first part of the plan."),
        ])
        let text = QuestionsAsked.section(segments: t, noteOwner: "", ownerSpeaker: nil)
        XCTAssertFalse(text.contains("\n## Injected"), text)
        XCTAssertTrue(text.contains("] Anna ## Injected:"), text)
    }

    // MARK: Real-data patterns (2026-12-04 run over the owner's own transcripts; synthetic text only)

    func testStatementWithABareTagIsNotAQuestion() {
        // "..., right?" is a confirmation tag on a statement, not a question put to anybody: 1 in 5 listed
        // "questions" of the real calls were of this kind.
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "They will be in the contract, right?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "It is quite simple really, no?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "We ship on Monday, okay?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Això ho tenim clar, oi?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Això ja ho tenim tancat, veritat?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Esto ya lo tenemos claro, vale?"), [])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "He said it was fine, you know?"), [])
    }

    func testTagAfterARealQuestionOpenerStaysAQuestion() {
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Do you have the budget approved, right?"),
                       ["Do you have the budget approved, right?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Can you send me the contract today, okay?"),
                       ["Can you send me the contract today, okay?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Puedes mandarlo hoy mismo, vale?"),
                       ["Puedes mandarlo hoy mismo, vale?"])
    }

    func testOnlyAFinalBareTagMakesAStatement() {
        // A tag word inside the sentence, or a longer last clause, is still a question.
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "Right, so what is the timeline for the rollout?"),
                       ["Right, so what is the timeline for the rollout?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "We ship on Monday, is that right?"),
                       ["We ship on Monday, is that right?"])
        XCTAssertEqual(QuestionsAsked.questionSentences(in: "So what happens if the vendor says no?"),
                       ["So what happens if the vendor says no?"])
    }

    func testTagStatementIsNeitherListedNorAnswered() {
        let t = TranscriptSegments(segments: [
            seg(0, 6, "Anna", "The price list is in the contract, right?"),
            seg(7, 14, "Ben", "Yes it is in the second annex of the contract that we sent over on Friday."),
        ])
        XCTAssertEqual(QuestionsAsked.find(in: t), [])
        XCTAssertEqual(QuestionsAsked.section(segments: t, noteOwner: "", ownerSpeaker: nil), "")
    }

    func testOneSpeakerOnlyListsNoQuestions() {
        // A memo, or a call the diariser gave one label: nobody could answer, so "no answer heard" on every
        // line would be false information (41 of 41 lines on the real single-label calls).
        let t = TranscriptSegments(segments: [
            seg(0, 8, "SPEAKER_00", "What should we do about the migration plan next week?"),
            seg(9, 16, "SPEAKER_00", "And who is going to own the rollout of the new platform?"),
        ])
        XCTAssertEqual(QuestionsAsked.section(segments: t, noteOwner: "", ownerSpeaker: nil), "")
        let two = TranscriptSegments(segments: t.segments + [
            seg(17, 25, "SPEAKER_01", "I think we should wait for the vendor to confirm the dates first.")])
        XCTAssertTrue(QuestionsAsked.section(segments: two, noteOwner: "", ownerSpeaker: nil).contains("migration plan"))
    }
}
