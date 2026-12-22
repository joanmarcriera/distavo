import XCTest
@testable import DistavoCore

/// "One room": the system-audio side has not carried speech, so every voice is on the microphone (LiveRoomMode.swift).
final class LiveRoomModeTests: XCTestCase {
    private func line(_ start: Double, _ text: String, _ side: LiveSide, length: Double = 2) -> LiveTranscriptLine {
        LiveTranscriptLine(start: start, end: start + length, text: text, side: side)
    }
    private func update(_ side: LiveAudioSide, _ start: Double, _ text: String, final: Bool = true) -> LiveTextUpdate {
        LiveTextUpdate(side: side, replaceFrom: start,
                       lines: [LiveTextLine(start: start, end: start + 2, text: text, side: side, isFinal: final)])
    }
    /// What the panel shows: "?" = no name on the line, "-" = a mode divider.
    private func shown(_ feed: LiveAssistFeed) -> [String] {
        feed.room.items(feed.log.lines, day: nil).map {
            switch $0 {
            case .line(let l, let named): return "\(named ? l.side.rawValue : "?") \(Int(l.start))"
            case .mode(let c): return "- \(c.label)"
            case .meeting(let d): return "= \(d.label)"
            }
        }
    }
    private let sides = "- " + LiveRoomMode.sidesLabel
    private let room = "- " + LiveRoomMode.roomLabel

    // MARK: The rule

    func testASessionStartsInRoomMode() {
        XCTAssertTrue(LiveAssistFeed().room.isRoom)
    }

    func testMicrophoneOnlyStaysARoomForTheWholeCall() {
        var feed = LiveAssistFeed()
        for t in stride(from: 0.0, to: 3600, by: 60) { feed.apply(update(.microphone, t, "we can ship it on Friday")) }
        XCTAssertTrue(feed.room.isRoom)
        XCTAssertFalse(shown(feed).contains { !$0.hasPrefix("?") })
    }

    func testTheSystemSideMustCarryAFinalLineOfThreeWords() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 1, "new message"))              // a notification read aloud
        XCTAssertTrue(feed.room.isRoom)
        feed.apply(update(.system, 10, "the whole sentence here", final: false))   // tentative text is revised
        XCTAssertTrue(feed.room.isRoom)
        feed.apply(update(.system, 10, "good morning everyone"))
        XCTAssertFalse(feed.room.isRoom)
    }

    func testFiveMinutesWithoutCallSpeechIsARoomAgain() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))   // ends at 12
        XCTAssertFalse(feed.refreshRoom(now: 311))
        XCTAssertFalse(feed.room.isRoom)
        XCTAssertTrue(feed.refreshRoom(now: 312))
        XCTAssertTrue(feed.room.isRoom)
        XCTAssertFalse(feed.refreshRoom(now: 400))                  // nothing new to say
    }

    func testShortWordsFromTheCallDoNotKeepTheSidesAlive() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.apply(update(.system, 200, "yes okay"))
        feed.refreshRoom(now: 320)
        XCTAssertTrue(feed.room.isRoom)
    }

    func testANonFiniteClockChangesNothing() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        XCTAssertFalse(feed.refreshRoom(now: .infinity))
        XCTAssertFalse(feed.refreshRoom(now: .nan))
        XCTAssertFalse(feed.room.isRoom)
    }

    // MARK: What is shown

    func testLinesAlreadyShownAreNeverRelabelledAndOneDividerSaysSo() {
        var feed = LiveAssistFeed()
        feed.apply(update(.microphone, 1, "can you hear me"))
        feed.apply(update(.system, 5, "yes we can hear you", final: false))
        XCTAssertEqual(shown(feed), ["? 1", "? 5"])
        feed.apply(update(.system, 5, "yes we can hear you"))
        XCTAssertEqual(shown(feed), ["? 1", "? 5", sides])          // the divider shows at the bottom at once
        feed.apply(update(.microphone, 9, "great let us start"))
        XCTAssertEqual(shown(feed), ["? 1", "? 5", sides, "me 9"])
    }

    private func revision(_ side: LiveAudioSide, from: Double, _ lines: [(Double, Double, String)],
                          final: Bool = false) -> LiveTextUpdate {
        LiveTextUpdate(side: side, replaceFrom: from,
                       lines: lines.map { LiveTextLine(start: $0.0, end: $0.1, text: $0.2, side: side, isFinal: final) })
    }

    func testARevisedOrSplitTentativeLineNeverGainsAName() {
        for pieces in [[(20.1, 24.0, "can you hear me now")], [(20, 22, "can you hear"), (22, 24, "me now")]] {
            var feed = LiveAssistFeed()
            feed.apply(revision(.microphone, from: 20, [(20, 24, "can you hear me")]))
            feed.apply(update(.system, 15, "yes we hear you"))
            feed.apply(revision(.microphone, from: 20, pieces))
            XCTAssertFalse(shown(feed).contains { $0.hasPrefix("me") }, "\(shown(feed))")
            XCTAssertEqual(shown(feed).last, sides)
        }
    }

    func testARevisedTentativeLineNeverLosesItsNameOnTheWayBack() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.apply(revision(.microphone, from: 310, [(310, 320, "so I was saying that")]))
        // The line runs past the five-minute mark, so the switch comes with it.
        XCTAssertEqual(shown(feed), ["them 10", "me 310", room])
        feed.apply(revision(.microphone, from: 310, [(310, 314, "so I was"), (314, 320, "saying that we")]))
        XCTAssertEqual(shown(feed), ["them 10", "me 310", "me 314", room])
    }

    func testNoDividerWhenTheCallSpeaksFirst() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 2, "good morning everyone"))
        feed.apply(update(.microphone, 6, "morning to you too"))
        XCTAssertEqual(shown(feed), ["them 2", "me 6"])
    }

    func testTheWayBackHasItsDividerAndTheLateLineIsUnnamed() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.apply(update(.microphone, 20, "morning to you too"))
        feed.apply(update(.microphone, 400, "so who is taking notes"))
        XCTAssertEqual(shown(feed), ["them 10", "me 20", room, "? 400"])
    }

    func testTheWayBackByTheClockNamesNothingThatComesLaterFromThatStretch() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.refreshRoom(now: 320)
        XCTAssertEqual(shown(feed), ["them 10", room])
        feed.apply(update(.microphone, 315, "back in the room now"), now: 330)
        XCTAssertEqual(shown(feed), ["them 10", room, "? 315"])
    }

    func testTwoChangesWithNothingBetweenThemLeaveNoDivider() {
        var feed = LiveAssistFeed()
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.refreshRoom(now: 320)
        feed.apply(update(.system, 330, "sorry we lost you there"))
        XCTAssertFalse(feed.room.isRoom)
        XCTAssertEqual(shown(feed), ["them 10", "them 330"])
    }

    func testMeetingDividersStayAndComeBeforeTheModeDivider() {
        var feed = LiveAssistFeed()
        var day = LiveDayTimeline(startedAt: Date(timeIntervalSince1970: 0), calendar: Calendar(identifier: .gregorian))
        feed.apply(update(.system, 10, "good morning everyone"))
        feed.apply(update(.microphone, 500, "so who is taking notes"))
        day.meetingChanged(at: 450, source: .mark)
        let kinds: [String] = feed.room.items(feed.log.lines, day: day).map {
            switch $0 {
            case .line: return "line"
            case .meeting: return "meeting"
            case .mode: return "mode"
            }
        }
        XCTAssertEqual(kinds, ["line", "meeting", "mode", "line"])
    }

    // MARK: Echo and points (no change of their own)

    func testInARoomNothingIsHiddenAsAnEcho() {
        var feed = LiveAssistFeed()
        feed.apply(update(.microphone, 1, "the price is ninety euros a month"))
        feed.apply(update(.microphone, 4, "the price is ninety euros a month"))
        XCTAssertEqual(feed.log.lines.count, 2)
    }

    func testPointsToCoverMatchEveryLineOfARoom() {
        var feed = LiveAssistFeed()
        var points = PointsTracker(points: ["delivery schedule"])
        for l in feed.apply(update(.microphone, 1, "let us agree the delivery schedule")) { points.add(l) }
        XCTAssertEqual(points.heardCount, 1)
    }

    // MARK: Open question

    private func question(_ lines: [LiveTranscriptLine], now: Double, roomSince: Double? = 0) -> String? {
        LiveOpenQuestion.current(lines: lines, now: now, roomSince: roomSince)?.label
    }

    func testARoomPinsAnyQuestionWithoutSayingWhoAsked() {
        let l = [line(10, "When can you deliver the servers?", .me)]
        XCTAssertEqual(question(l, now: 20), "[00:10] Asked: When can you deliver the servers?")
        XCTAssertNil(question(l, now: 20, roomSince: nil))          // with sides my own question is not pinned
    }

    func testARoomQuestionClearsOnALaterStatementOfEightWords() {
        let q = line(10, "When can you deliver the servers?", .me)
        let short = line(14, "I will check that today.", .me)
        let long = line(18, "We can deliver all of them by next Friday.", .me)
        XCTAssertNotNil(question([q, short, short], now: 30))       // two short lines do not add up
        XCTAssertNil(question([q, short, long], now: 30))
    }

    func testARoomQuestionIsReplacedByANewerOneAndExpires() {
        let a = line(10, "When can you deliver the servers?", .me)
        let b = line(20, "Who is paying for the racks?", .me)
        XCTAssertEqual(question([a, b], now: 30), "[00:20] Asked: Who is paying for the racks?")
        XCTAssertNil(question([a], now: 131))
    }

    func testARoomIgnoresQuestionsFromBeforeItBegan() {
        let mine = line(300, "Shall I send you the slides?", .me)
        XCTAssertNil(question([mine], now: 320, roomSince: 312))
    }

    // MARK: Cue cards

    private func matcher() -> CueCardMatcher {
        CueCardMatcher(cards: [CueCard(id: "p", title: "Price", triggers: ["price"], body: "90", bodyWasCut: false)])
    }

    func testARoomLetsMyMicrophoneLineRaiseACard() {
        var m = matcher()
        _ = m.feed(line(1, "what is the price", .me))
        XCTAssertTrue(m.shown.isEmpty)
        _ = m.feed(line(3, "what is the price", .me), everySide: true)
        XCTAssertEqual(m.shown.map(\.id), ["p"])
    }

    // MARK: Talk balance

    func testTheBalanceCountsNoMicrophoneTalkFromARoomStretch() {
        var feed = LiveAssistFeed()
        for t in stride(from: 0.0, to: 200, by: 10) {      // 200 s of the whole room on the microphone
            feed.apply(update(.microphone, t, "we are all talking here"))
        }
        feed.apply(update(.system, 205, "good morning from the call"))
        feed.apply(update(.microphone, 210, "morning to you all"))
        let counted = feed.room.balanceLines(feed.log.lines)
        XCTAssertEqual(counted.map(\.side), [.them, .me])   // the call's line counts: it restarts the monologue
        XCTAssertEqual(counted.map(\.start), [205, 210])
    }
}
