import XCTest
@testable import DistavoCore

/// `DayMapSecondLook`: the check after transcription of a part the day map cut. Invented transcripts only.
final class DayMapSecondLookTests: XCTestCase {
    typealias Seg = TranscriptSegments.Segment
    typealias Look = DayMapSecondLook

    private let statement = "I am going to carry on with the next part of the plan now"
    private let question = "Could you tell me what you think about this plan"

    private func seg(_ start: Double, _ end: Double, _ speaker: String?, _ text: String? = nil) -> Seg {
        Seg(start: start, end: end, text: text ?? statement + ".", speaker: speaker)
    }

    /// One person talking to an assistant: a 20 s statement every 25 s over `seconds`.
    private func dictation(from: Double, to: Double, speaker: String = "SPEAKER_00") -> [Seg] {
        var out: [Seg] = []
        var t = from
        while t + 20 <= to { out.append(seg(t, t + 20, speaker)); t += 25 }
        return out
    }

    /// People taking turns of `turn` seconds from `from` to `to`; the turns listed in `questions` (by index)
    /// are questions. Returns the segments; the last one ends exactly at `to` when the span divides by `turn`.
    private func exchange(from: Double, to: Double, speakers: [String], turn: Double = 15,
                          questions: Set<Int> = []) -> [Seg] {
        var out: [Seg] = []
        var t = from, i = 0
        while t + turn <= to + 0.0001 {
            let text = questions.contains(i) ? question + "?" : statement + "."
            out.append(seg(t, t + turn, speakers[i % speakers.count], text))
            t += turn; i += 1
        }
        return out
    }

    private func transcript(_ parts: [Seg]...) -> [Seg] { parts.flatMap { $0 } }

    // MARK: A conversation part

    func testOneVoiceAndFewQuestionsLooksLikeSolo() {
        // 10 minutes of one voice, one question: 1 per 10 minutes.
        let segs = exchange(from: 0, to: 600, speakers: ["SPEAKER_00"], turn: 20, questions: [3])
        XCTAssertEqual(Look.judge(kind: .conversation, segments: segs, dayLog: nil), [.looksLikeSolo])
    }

    func testTwoVoicesWithoutAnyQuestionIsStillAConversation() {
        // A group conversation can have few questions (one real one had 3.6 per 10 min): the solo verdict
        // needs BOTH conditions.
        let segs = exchange(from: 0, to: 600, speakers: ["SPEAKER_00", "SPEAKER_01"], turn: 20)
        XCTAssertEqual(Look.judge(kind: .conversation, segments: segs, dayLog: nil), [])
    }

    func testOneVoiceWithManyQuestionsIsNotCalledSolo() {
        // 5 questions in 10 minutes.
        let segs = exchange(from: 0, to: 600, speakers: ["SPEAKER_00"], turn: 20, questions: [1, 7, 12, 20, 25])
        XCTAssertEqual(Look.judge(kind: .conversation, segments: segs, dayLog: nil), [])
    }

    func testTheQuestionRateIsPer10MinutesAndStrictlyUnderTwo() {
        // 20 minutes: 3 questions = 1.5 per 10 min (solo), 4 = 2.0 per 10 min (not under 2).
        let three = exchange(from: 0, to: 1200, speakers: ["SPEAKER_00"], turn: 20, questions: [1, 20, 40])
        let four = exchange(from: 0, to: 1200, speakers: ["SPEAKER_00"], turn: 20, questions: [1, 20, 40, 55])
        XCTAssertEqual(Look.judge(kind: .conversation, segments: three, dayLog: nil), [.looksLikeSolo])
        XCTAssertEqual(Look.judge(kind: .conversation, segments: four, dayLog: nil), [])
    }

    func testASecondVoiceNeedsThirtySecondsOfTalk() {
        // Ben talks 25 s in all: one voice with real talk.
        let anna = exchange(from: 0, to: 600, speakers: ["Anna"], turn: 20)
        let ben = [seg(100, 110, "Ben"), seg(300, 315, "Ben")]
        XCTAssertEqual(Look.judge(kind: .conversation, segments: anna + ben, dayLog: nil), [.looksLikeSolo])
        let moreBen = ben + [seg(400, 405, "Ben")]
        XCTAssertEqual(Look.judge(kind: .conversation, segments: anna + moreBen, dayLog: nil), [],
                       "30 s exactly is enough")
    }

    func testOneLongSegmentCountsForAtMostThirtySeconds() {
        // Engine segments sometimes span silence: Ben's single 200 s segment is 30 s of talk, not 200.
        let anna = exchange(from: 0, to: 600, speakers: ["Anna"], turn: 20)
        let ben = [seg(100, 300, "Ben")]
        var policy = Look.Policy()
        XCTAssertEqual(Look.judge(kind: .conversation, segments: anna + ben, dayLog: nil, policy: policy), [])
        policy.minVoiceSeconds = 31
        XCTAssertEqual(Look.judge(kind: .conversation, segments: anna + ben, dayLog: nil, policy: policy),
                       [.looksLikeSolo], "capped at 30 s, so a 31 s bar is out of reach")
    }

    func testSegmentsWithoutASpeakerAreNotAVoice() {
        let anna = exchange(from: 0, to: 600, speakers: ["Anna"], turn: 20)
        let nobody = (0..<10).map { seg(Double($0) * 50, Double($0) * 50 + 20, nil, "Something said by nobody we know.") }
        XCTAssertEqual(Look.judge(kind: .conversation, segments: anna + nobody, dayLog: nil), [.looksLikeSolo])
    }

    func testNoSpeakerLabelsAtAllMeansNoJudgement() {
        let segs = (0..<20).map { seg(Double($0) * 30, Double($0) * 30 + 20, nil) }
        XCTAssertEqual(Look.judge(kind: .conversation, segments: segs, dayLog: nil), [],
                       "diarisation was off: one voice cannot be told from two")
        XCTAssertEqual(Look.judge(kind: .solo, segments: segs, dayLog: nil), [])
        XCTAssertEqual(Look.judge(kind: .conversation, segments: [], dayLog: nil), [])
    }

    func testSilenceHasNoSecondLook() {
        let segs = exchange(from: 0, to: 600, speakers: ["SPEAKER_00"], turn: 20)
        XCTAssertEqual(Look.judge(kind: .silence, segments: segs, dayLog: nil), [])
    }

    func testBadTimesAreIgnored() {
        var segs = exchange(from: 0, to: 600, speakers: ["Anna", "Ben"], turn: 20)
        segs.append(seg(.nan, 10, "Cy"))
        segs.append(seg(50, 40, "Cy"))
        XCTAssertEqual(Look.judge(kind: .conversation, segments: segs, dayLog: nil), [])
    }

    // MARK: A day log

    /// A day log of two half-hour stretches: 09:00 at offset 0 and 11:30 at offset 1800.
    private let twoStretches = [Look.Stretch(offset: 0, length: 1800, clockLabel: "09:00"),
                                Look.Stretch(offset: 1800, length: 1800, clockLabel: "11:30")]

    func testALivelyStretchInsideDictationIsFound() {
        // 7 minutes at 2100-2520, three voices, 5 questions (the 8 Dec shape: 3 voices, 6.6 per 10 min).
        let talk = transcript(
            dictation(from: 0, to: 1800),
            dictation(from: 1800, to: 2095),
            exchange(from: 2100, to: 2520, speakers: ["SPEAKER_00", "SPEAKER_01", "SPEAKER_02"],
                     questions: [0, 3, 9, 14, 20]),
            dictation(from: 2530, to: 3600))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: twoStretches)
        XCTAssertEqual(found.count, 1)
        guard case let .looksLikeConversation(from, to, label)? = found.first else { return XCTFail("\(found)") }
        XCTAssertEqual(from, 2100, accuracy: 15)
        XCTAssertEqual(to, 2520, accuracy: 40, "ends where the last window with two questions ends")
        XCTAssertEqual(label, "11:35-11:42", "stretch clock 11:30 + (2100 - 1800) s = 11:35")
        XCTAssertEqual(found.first?.noteLine, "Day map: 11:35-11:42 looks like a conversation")
    }

    func testDictationAloneFindsNothing() {
        XCTAssertEqual(Look.judge(kind: .solo, segments: dictation(from: 0, to: 3600), dayLog: twoStretches), [])
    }

    func testTwoVoicesWithoutQuestionsInADayLogFindNothing() {
        let segs = exchange(from: 100, to: 700, speakers: ["SPEAKER_00", "SPEAKER_01"])
        XCTAssertEqual(Look.judge(kind: .solo, segments: segs, dayLog: twoStretches), [])
    }

    func testOneQuestionIsTooFewForTheRate() {
        // 1 question in a 3 minute window = 3.3 per 10 min: under 4.
        let segs = exchange(from: 100, to: 400, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [2])
        XCTAssertEqual(Look.judge(kind: .solo, segments: segs, dayLog: twoStretches), [])
        let two = exchange(from: 100, to: 400, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [2, 7])
        XCTAssertEqual(Look.judge(kind: .solo, segments: two, dayLog: twoStretches).count, 1)
    }

    func testAnExchangeWhereNobodyTalksThirtySecondsIsNotFound() {
        // 8 turns of 6 s: each voice 24 s.
        let segs = exchange(from: 100, to: 148, speakers: ["SPEAKER_00", "SPEAKER_01"], turn: 6,
                            questions: [0, 2, 4, 6])
        XCTAssertEqual(Look.judge(kind: .solo, segments: segs, dayLog: twoStretches), [])
    }

    func testWindowsNeverReachAcrossTheSeamOfTwoStretches() {
        // 40 s of lively talk just before the seam (offset 1000) and 40 s just after it: with the seam each
        // side has 20 s per voice; read as one stretch it is 40 s per voice and is found.
        let near = transcript(
            exchange(from: 960, to: 1000, speakers: ["SPEAKER_00", "SPEAKER_01"], turn: 10, questions: [0, 1, 2, 3]),
            exchange(from: 1000, to: 1040, speakers: ["SPEAKER_00", "SPEAKER_01"], turn: 10, questions: [0, 1, 2, 3]))
        let seamed = [Look.Stretch(offset: 0, length: 1000, clockLabel: "09:00"),
                      Look.Stretch(offset: 1000, length: 1000, clockLabel: "10:00")]
        XCTAssertEqual(Look.judge(kind: .solo, segments: near, dayLog: seamed), [])
        XCTAssertEqual(Look.judge(kind: .solo, segments: near, dayLog: nil).count, 1)
    }

    func testTwoSeparateConversationsAreTwoFindingsInOrder() {
        let talk = transcript(
            dictation(from: 0, to: 300),
            exchange(from: 300, to: 600, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9]),
            dictation(from: 610, to: 1500),
            exchange(from: 1500, to: 1800, speakers: ["SPEAKER_00", "SPEAKER_02"], questions: [1, 4, 8, 11]))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: twoStretches)
        XCTAssertEqual(found.count, 2)
        var starts: [Double] = []
        for f in found { if case let .looksLikeConversation(from, _, _) = f { starts.append(from) } }
        XCTAssertEqual(starts.count, 2)
        XCTAssertLessThan(starts[0], 600)
        XCTAssertGreaterThan(starts[1], 1400)
    }

    func testOneLongConversationIsOneFindingNotOnePerWindow() {
        let talk = transcript(
            dictation(from: 0, to: 200),
            exchange(from: 200, to: 1100, speakers: ["SPEAKER_00", "SPEAKER_01"],
                     questions: Set(stride(from: 1, to: 60, by: 4))),
            dictation(from: 1110, to: 1800))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: twoStretches)
        XCTAssertEqual(found.count, 1)
        guard case let .looksLikeConversation(from, to, _)? = found.first else { return XCTFail() }
        XCTAssertEqual(from, 200, accuracy: 30)
        XCTAssertEqual(to, 1100, accuracy: 30)
    }

    func testQuestionsMoreThanThreeMinutesApartAreStillOneConversation() {
        // The 8 Dec shape: 7 minutes, three voices, questions unevenly spaced: 0, 90, 285 and 405 s in. No
        // 180 s window holds 90 and 285 together, so the windows form two runs 45 s apart: one conversation.
        let talk = transcript(
            dictation(from: 1800, to: 2095),
            exchange(from: 2100, to: 2520, speakers: ["SPEAKER_00", "SPEAKER_01", "SPEAKER_02"],
                     questions: [0, 6, 19, 27]),
            dictation(from: 2530, to: 3600))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: twoStretches)
        XCTAssertEqual(found.count, 1, "\(found)")
        guard case let .looksLikeConversation(from, to, _)? = found.first else { return XCTFail("\(found)") }
        XCTAssertEqual(from, 2100, accuracy: 20)
        XCTAssertEqual(to, 2520, accuracy: 20)
    }

    func testConversationsFourMinutesApartStayTwoFindings() {
        let talk = transcript(
            exchange(from: 2000, to: 2300, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9, 14, 19]),
            dictation(from: 2310, to: 2540),
            exchange(from: 2540, to: 2840, speakers: ["SPEAKER_00", "SPEAKER_02"], questions: [0, 2, 5, 9, 14, 19]))
        XCTAssertEqual(Look.judge(kind: .solo, segments: talk, dayLog: twoStretches).count, 2)
    }

    func testWithoutADayLogTheWholeFileIsOneStretchAndLabelsAreFileTimes() {
        let talk = transcript(
            dictation(from: 0, to: 3000),
            exchange(from: 3000, to: 3300, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9, 14, 19]))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: nil)
        XCTAssertEqual(found.count, 1)
        guard case let .looksLikeConversation(from, _, label)? = found.first else { return XCTFail() }
        XCTAssertEqual(from, 3000, accuracy: 30)
        XCTAssertEqual(label, "50:00-55:00", "no clock known: minutes and seconds into the file")
    }

    func testAClockPastMidnightWraps() {
        let log = [Look.Stretch(offset: 0, length: 2000, clockLabel: "23:55:00")]
        let talk = exchange(from: 300, to: 600, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9, 14, 19])
        let found = Look.judge(kind: .solo, segments: talk, dayLog: log)
        guard case let .looksLikeConversation(_, _, label)? = found.first else { return XCTFail("\(found)") }
        XCTAssertEqual(label, "00:00-00:05")
    }

    func testAnUnreadableClockLabelFallsBackToFileTimes() {
        let log = [Look.Stretch(offset: 0, length: 2000, clockLabel: "after lunch")]
        let talk = exchange(from: 300, to: 600, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9, 14, 19])
        let found = Look.judge(kind: .solo, segments: talk, dayLog: log)
        guard case let .looksLikeConversation(_, _, label)? = found.first else { return XCTFail("\(found)") }
        XCTAssertEqual(label, "5:00-10:00")
    }

    func testStretchesGivenOutOfOrderAreRead() {
        let talk = transcript(
            dictation(from: 0, to: 1800),
            exchange(from: 2100, to: 2400, speakers: ["SPEAKER_00", "SPEAKER_01"], questions: [0, 2, 5, 9]))
        let found = Look.judge(kind: .solo, segments: talk, dayLog: twoStretches.reversed())
        XCTAssertEqual(found.count, 1)
    }

    func testAFullDayIsQuick() {
        // 8 hours of dictation in 20 stretches with two conversations: must not take noticeable time.
        var talk: [Seg] = []
        var log: [Look.Stretch] = []
        for i in 0..<20 {
            let base = Double(i) * 1440
            log.append(Look.Stretch(offset: base, length: 1440, clockLabel: String(format: "%02d:%02d", 8 + i / 3, (i % 3) * 20)))
            talk += dictation(from: base, to: base + 1440)
        }
        // Room for the two conversations: no dictation under them.
        talk.removeAll { ($0.end > 5000 && $0.start < 5300) || ($0.end > 19_000 && $0.start < 19_300) }
        talk += exchange(from: 5000, to: 5300, speakers: ["SPEAKER_00", "SPEAKER_03"], questions: [0, 2, 5, 9])
        talk += exchange(from: 19_000, to: 19_300, speakers: ["SPEAKER_00", "SPEAKER_03"], questions: [0, 2, 5, 9])
        let start = Date()
        let found = Look.judge(kind: .solo, segments: talk, dayLog: log)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertEqual(found.count, 2)
    }

    // MARK: Wording

    func testNoteLinesAreExact() {
        XCTAssertEqual(Look.Finding.looksLikeSolo.noteLine, "Day map: this looks like solo talk, not a conversation")
        XCTAssertEqual(Look.Finding.looksLikeConversation(from: 1, to: 2, clockLabel: "17:10-17:17").noteLine,
                       "Day map: 17:10-17:17 looks like a conversation")
    }

    func testThePolicyDefaultsAreTheDesignNumbers() {
        let p = Look.Policy()
        XCTAssertEqual(p.minVoiceSeconds, 30)
        XCTAssertEqual(p.soloQuestionsPer10Min, 2)
        XCTAssertEqual(p.minConversationSeconds, 180)
        XCTAssertEqual(p.conversationQuestionsPer10Min, 4)
        XCTAssertEqual(p.maxSegmentSeconds, 30)
    }
}
