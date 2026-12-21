import XCTest
@testable import DistavoCore

/// Cockpit piece 2, the pure core: `SpokenDone` (a tick the owner said was done), `SpokenPlan` (a plan the owner
/// spoke), `SpokenOwner`, `CockpitStore` and `SpokenProposals`. Invented text and names only; formatters and
/// calendars are built per call with an injected zone, never the process zone.
final class SpokenDoneTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private let owner = "Dana Owner"

    private func at(_ d: Int, _ h: Int, _ m: Int = 0, _ s: Int = 0) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = d; c.hour = h; c.minute = m; c.second = s
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }

    private func seg(_ start: Double, _ text: String, _ speaker: String? = "Dana Owner") -> TranscriptSegments.Segment {
        .init(start: start, end: start + 4, text: text, speaker: speaker)
    }

    private func items(_ md: String, objective: Bool = false, path: String = "/n/Meeting_2026-12-18_09.00.00.md",
                        noteStart: Date? = nil) -> [SpokenDone.OpenItem] {
        ActionItems.parse(md, notePath: path).filter { !$0.isDone }.map { .init(item: $0, isObjective: objective, noteStart: noteStart) }
    }

    private func propose(_ segments: [TranscriptSegments.Segment], _ open: [SpokenDone.OpenItem], base: String = "Meeting_2026-12-18_11.30.00",
                         labels: Set<String> = ["Dana Owner"], start: Date? = nil) -> [SpokenDone.Proposal] {
        SpokenDone.proposals(base: base, segments: TranscriptSegments(segments: segments), ownerLabels: labels, ownerName: owner,
                             openItems: open, sessionStart: start ?? at(18, 11, 30))
    }

    // MARK: Positive, three languages

    func testEnglishDoneSentenceProposesTheMatchingTaskOnly() {
        let open = items("- [ ] Finish the quarterly report\n- [ ] Book the room\n")
        let p = propose([seg(30, "Right, I finished the quarterly report this morning.")], open)
        XCTAssertEqual(p.map(\.item.title), ["Finish the quarterly report"])
        XCTAssertFalse(p[0].isObjective)
    }

    func testEnglishSentWithANounThatMatches() {
        let p = propose([seg(5, "I sent the proposal to Anna.")], items("- [ ] Send the proposal to Anna\n"))
        XCTAssertEqual(p.map(\.item.title), ["Send the proposal to Anna"], "proposal and Anna are heard: 2 of 3 content words")
    }

    func testCatalanDoneSentenceProposesTheMatchingTask() {
        let p = propose([seg(5, "Ja he enviat la proposta al client.")], items("- [ ] Enviar la proposta al client\n"))
        XCTAssertEqual(p.map(\.item.title), ["Enviar la proposta al client"])
    }

    func testSpanishDoneSentenceProposesTheMatchingTask() {
        let p = propose([seg(5, "Ya he enviado la propuesta al cliente.")], items("- [ ] Enviar la propuesta al cliente\n"))
        XCTAssertEqual(p.map(\.item.title), ["Enviar la propuesta al cliente"])
    }

    func testAnObjectiveOfTheDayFileIsProposedAndMarkedAsOne() {
        let open = items("- [ ] Book the room\n", objective: true, path: "/n/days/2026-12-18.md")
        let p = propose([seg(5, "The room is booked, done.")], open)
        XCTAssertEqual(p.count, 1)
        XCTAssertTrue(p[0].isObjective)
    }

    // MARK: Not yet, in every language

    func testNotYetSentencesProposeNothingInEnglishCatalanAndSpanish() {
        let cases: [(String, [String])] = [
            ("- [ ] Send the proposal to Anna\n- [ ] Finish the quarterly report\n", [
                "I still need to send the proposal to Anna, it is not done.",
                "The proposal to Anna is not done yet.",
                "I will have the proposal to Anna sent tomorrow.",
                "I'm going to get the quarterly report finished.",
                "I haven't finished the quarterly report.",
                "The quarterly report is on my to do list and not finished.",
            ]),
            ("- [ ] Enviar la proposta al client\n", [
                "Encara no he enviat la proposta al client.",
                "He d'enviar la proposta al client, encara no està feta.",
                "Hauré d'enviar la proposta al client quan estigui feta.",
                "Falta enviar la proposta al client, ho tinc fet a mitges.",
            ]),
            ("- [ ] Enviar la propuesta al cliente\n", [
                "Todavía no he enviado la propuesta al cliente.",
                "Tengo que enviar la propuesta al cliente cuando esté hecha.",
                "Aún no está terminada la propuesta al cliente.",
                "Falta enviar la propuesta al cliente, ya casi está hecha.",
            ]),
        ]
        for (md, sentences) in cases {
            for s in sentences {
                XCTAssertEqual(propose([seg(5, s)], items(md)), [], "must not propose for: \(s)")
            }
        }
    }

    func testAQuestionProposesNothingButTheStatementBeforeItDoes() {
        let open = items("- [ ] Finish the quarterly report\n- [ ] Review the budget\n")
        XCTAssertEqual(propose([seg(5, "Have you finished the quarterly report?")], open), [])
        XCTAssertEqual(propose([seg(5, "¿Has terminado la propuesta al cliente?")], items("- [ ] Enviar la propuesta al cliente\n")), [])
        let both = propose([seg(5, "I finished the quarterly report. Did you finish the budget review?")], open)
        XCTAssertEqual(both.map(\.item.title), ["Finish the quarterly report"])
    }

    func testASentenceWithoutACompletionWordProposesNothing() {
        XCTAssertEqual(propose([seg(5, "I looked at the quarterly report this morning.")], items("- [ ] Finish the quarterly report\n")), [])
    }

    // MARK: Whose sentence

    func testAnotherSpeakerSayingDoneProposesNothing() {
        let open = items("- [ ] Finish the quarterly report\n")
        XCTAssertEqual(propose([seg(5, "I finished the quarterly report.", "Anna Berg")], open), [])
        XCTAssertEqual(propose([seg(5, "I finished the quarterly report.", nil)], open), [], "no label is nobody's")
        XCTAssertEqual(propose([seg(5, "I finished the quarterly report.", "Dana Owner")], open, labels: []).count, 0, "no owner label, no proposal")
    }

    func testATaskOwnedBySomeoneElseIsNeverProposedFromTheOwnersSentence() {
        let segs = [seg(5, "I finished the quarterly report.")]
        XCTAssertEqual(propose(segs, items("- [ ] Finish the quarterly report - owner: Pere Vila\n")), [])
        XCTAssertEqual(propose(segs, items("- [ ] Finish the quarterly report - owner: Dana Owner\n")).count, 1)
        XCTAssertEqual(propose(segs, items("- [ ] Finish the quarterly report - owner: Dana\n")).count, 1)
        XCTAssertEqual(propose(segs, items("- [ ] Finish the quarterly report - owner: Me\n")).count, 1)
        XCTAssertEqual(propose(segs, items("- [ ] Finish the quarterly report\n")).count, 1)
    }

    // MARK: The match

    func testCrossLanguageIsExpectedToGiveNoProposal() {
        // The match is a keyword match inside one language (PointsToCover): "proposta" is not "proposal", "enviat" is
        // not "send". Only "client" is shared, 1 of 3 content words. This is the documented limit, not a bug.
        let english = items("- [ ] Send the proposal to the client\n")
        XCTAssertEqual(propose([seg(5, "Ja he enviat la proposta al client.")], english), [])
        // The same sentence does match an item written in its own language.
        XCTAssertEqual(propose([seg(5, "Ja he enviat la proposta al client.")], items("- [ ] Enviar la proposta al client\n")).count, 1)
    }

    func testTheBestOfSeveralItemsWinsByContentWordsHeard() {
        let open = items("- [ ] Finish the budget report\n- [ ] Finish the budget\n")
        let p = propose([seg(5, "I finished the budget report today.")], open)
        XCTAssertEqual(p.map(\.item.title), ["Finish the budget report"], "3 of 3 beats 2 of 2")
    }

    func testATieProposesNothing() {
        let open = items("- [ ] Finish the budget report\n- [ ] Finish the budget review\n")
        XCTAssertEqual(propose([seg(5, "I finished the budget.")], open), [])
    }

    func testAnItemThatIsAlreadyTickedIsNeverProposed() {
        let all = ActionItems.parse("- [x] Finish the quarterly report\n", notePath: "/n/a.md").map { SpokenDone.OpenItem(item: $0, isObjective: false) }
        XCTAssertEqual(propose([seg(5, "I finished the quarterly report.")], all), [])
    }

    func testAnItemWithNothingToCheckIsNeverProposed() {
        XCTAssertEqual(propose([seg(5, "I finished the call, done.")], items("- [ ] Call them\n")), [])
    }

    func testOneProposalPerItemPerSessionTheEarliestSentence() {
        let open = items("- [ ] Finish the quarterly report\n")
        let p = propose([seg(400, "Yes, finished the quarterly report."), seg(10, "I finished the quarterly report."),
                         seg(900, "The quarterly report is finished.")], open)
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].seconds, 10)
    }

    // MARK: Review round 1 (2026-12-18)

    func testASentenceMayOnlyTickATaskOfANoteThatStartedBeforeIt() {
        // The 14:00 note's task "Send the proposal to Anna" cannot be done by what was said at 08:05.
        let later = items("- [ ] Send the proposal to Anna\n", noteStart: at(18, 14))
        XCTAssertEqual(propose([seg(30, "I sent the proposal to Anna, done.")], later, base: "Meeting_2026-12-18_08.05.00", start: at(18, 8, 5)), [])
        let earlier = items("- [ ] Send the proposal to Anna\n", noteStart: at(18, 8))
        XCTAssertEqual(propose([seg(30, "I sent the proposal to Anna, done.")], earlier, base: "Meeting_2026-12-18_08.05.00", start: at(18, 8, 5)).count, 1)
        let sameSession = items("- [ ] Send the proposal to Anna\n", noteStart: at(18, 8, 5))
        XCTAssertEqual(propose([seg(0, "I sent the proposal to Anna, done.")], sameSession, base: "Meeting_2026-12-18_08.05.00", start: at(18, 8, 5)).count, 1,
                       "at the sentence time counts")
        let objective = items("- [ ] Send the proposal to Anna\n", objective: true, noteStart: at(18, 14))
        XCTAssertEqual(propose([seg(30, "I sent the proposal to Anna, done.")], objective, base: "Meeting_2026-12-18_08.05.00", start: at(18, 8, 5)).count, 1,
                       "an objective of the day file has no later note")
    }

    func testAnItemWithFewerThanTwoContentWordsIsNeverProposedAndOneHeardWordIsNotEnough() {
        XCTAssertEqual(propose([seg(5, "I called Anna, done.")], items("- [ ] Call Anna\n")), [], "only `anna` is a content word")
        XCTAssertEqual(propose([seg(5, "Anna, done.")], items("- [ ] Anna\n")), [])
        XCTAssertEqual(propose([seg(5, "I booked it, done.")], items("- [ ] Book the room\n")), [], "one of two heard")
        XCTAssertEqual(propose([seg(5, "The room is booked, done.")], items("- [ ] Book the room\n")).count, 1)
    }

    func testConditionalsModalsAndInterruptionsSilenceASentence() {
        let open = items("- [ ] Send the proposal to Anna\n")
        for s in ["Once I have sent the proposal to Anna I can relax.", "If the proposal to Anna is signed we are good.",
                  "I could have sent the proposal to Anna.", "I almost finished the proposal to Anna.",
                  "Is the proposal to Anna sent", "Did you finish the proposal to Anna",
                  "I sent the proposal to Anna... no wait, that was the quote.",
                  "I sent the proposal to Anna. Sorry, that was the quote.", "Finished the proposal to Anna. Actually it is not sent.",
                  "They've finished the proposal to Anna.", "He sent the proposal to Anna.", "She has sent the proposal to Anna.",
                  "Pere sent me the proposal to Anna.", "The proposal Pere has sent to Anna.", "Once signed, done with the proposal to Anna.",
                  "I would have sent the proposal to Anna.", "I might have sent the proposal to Anna.", "It is nearly finished, the proposal to Anna.",
                  "I sent the proposal to Anna when we met.", "Until it is signed the proposal to Anna is not closed."] {
            XCTAssertEqual(propose([seg(5, s)], open), [], "must not propose for: \(s)")
        }
        // The Catalan and Spanish sides of the same.
        let ca = items("- [ ] Enviar la proposta al client\n"), es = items("- [ ] Enviar la propuesta al cliente\n")
        for s in ["Si he enviat la proposta al client ja està.", "Quan he enviat la proposta al client descanso.", "Podria haver enviat la proposta al client.",
                  "Gairebé he enviat la proposta al client.", "Ells han enviat la proposta al client.", "Has enviat la proposta al client",
                  "He enviat la proposta al client. Espera, no, era el pressupost.", "Pere ha enviat la proposta al client."] {
            XCTAssertEqual(propose([seg(5, s)], ca), [], "must not propose for: \(s)")
        }
        for s in ["Si he enviado la propuesta al cliente, perfecto.", "Cuando haya enviado la propuesta al cliente descanso.", "Podría haber enviado la propuesta al cliente.",
                  "Casi he enviado la propuesta al cliente.", "Ellos han enviado la propuesta al cliente.", "Has enviado la propuesta al cliente",
                  "He enviado la propuesta al cliente. Perdón, era el presupuesto.", "Pedro ha enviado la propuesta al cliente.",
                  "Aún he enviado la propuesta al cliente, creo.", "Nunca he enviado la propuesta al cliente."] {
            XCTAssertEqual(propose([seg(5, s)], es), [], "must not propose for: \(s)")
        }
    }

    func testThisMorningInSpanishIsNotAFutureButTomorrowStillIs() {
        let es = items("- [ ] Terminar el informe de ventas\n")
        XCTAssertEqual(propose([seg(5, "Esta mañana he terminado el informe de ventas.")], es).count, 1)
        XCTAssertEqual(propose([seg(5, "Mañana he terminado el informe de ventas.")], es), [])
        XCTAssertEqual(propose([seg(5, "Demà he acabat l'informe de vendes.")], items("- [ ] Acabar l'informe de vendes\n")), [])
        XCTAssertEqual(propose([seg(5, "I will have it finished tomorrow, the quarterly report.")], items("- [ ] Finish the quarterly report\n")), [])
    }

    func testPassivesAndPlainOpenersAreNotTakenForSomebodyElsesSentence() {
        let open = items("- [ ] Send the proposal to Anna\n")
        XCTAssertEqual(propose([seg(5, "The proposal to Anna is sent.")], open).count, 1, "Anna is the object of a passive, not the subject")
        XCTAssertEqual(propose([seg(5, "Yes, sent the proposal to Anna.")], open).count, 1)
        XCTAssertEqual(propose([seg(5, "OK sent the proposal to Anna.")], open).count, 1)
        XCTAssertEqual(propose([seg(5, "Proposal sent to Anna.")], open).count, 1, "a capitalised word of the item itself is no other speaker")
        XCTAssertEqual(propose([seg(5, "We sent the proposal to Anna.")], open).count, 1)
        XCTAssertEqual(propose([seg(5, "Ja he enviat la proposta al client.")], items("- [ ] Enviar la proposta al client\n")).count, 1, "Catalan \"he\" is not English \"he\"")
    }

    // MARK: Ids, time, text

    func testIdsAreStableAndSayNothingOfTheText() {
        let open = items("- [ ] Finish the quarterly report\n")
        let segs = [seg(12, "I finished the quarterly report.")]
        let a = propose(segs, open), b = propose(segs, open)
        XCTAssertEqual(a.map(\.id), b.map(\.id))
        XCTAssertEqual(a[0].id, "\(a[0].itemKey):\(a[0].id.split(separator: ":").last!)")
        XCTAssertEqual(CockpitStore.itemKey(ofID: a[0].id), a[0].itemKey)
        XCTAssertFalse(a[0].id.contains("Meeting"))
        XCTAssertFalse(a[0].id.lowercased().contains("report"))
        let otherBase = propose(segs, open, base: "Meeting_2026-12-18_15.00.00")
        XCTAssertNotEqual(a[0].id, otherBase[0].id)
        XCTAssertEqual(a[0].itemKey, otherBase[0].itemKey, "the item part follows the item, not the session")
        let otherSegment = propose([seg(13, "I finished the quarterly report.")], open)
        XCTAssertNotEqual(a[0].id, otherSegment[0].id)
        let otherItem = propose(segs, items("- [ ] Finish the quarterly report\n", path: "/n/other.md"))
        XCTAssertNotEqual(a[0].itemKey, otherItem[0].itemKey)
    }

    func testTheTimeIsTheSessionStartPlusTheSegmentStart() {
        let p = propose([seg(720, "I finished the quarterly report.")], items("- [ ] Finish the quarterly report\n"), start: at(18, 11, 30))
        XCTAssertEqual(p[0].heardAt, at(18, 11, 42))
    }

    func testTheHeardSentenceIsCleanedAndCapped() {
        let open = items("- [ ] Finish the quarterly report\n")
        let dirty = propose([seg(1, "I finished\u{202E} the\u{0007} quarterly report.")], open)
        XCTAssertEqual(dirty[0].heard, "I finished the quarterly report.")
        let long = propose([seg(1, "I finished the quarterly report " + String(repeating: "and so on ", count: 60) + ".")], open)
        XCTAssertLessThanOrEqual(long[0].heard.count, SpokenDone.maxHeardCharacters)
        XCTAssertTrue(long[0].heard.hasSuffix("…"))
        XCTAssertEqual(dirty[0].itemText, "Finish the quarterly report")
    }

    // MARK: Who is the owner

    private func segs(_ labels: [String]) -> TranscriptSegments {
        TranscriptSegments(segments: labels.enumerated().map { seg(Double($0.offset) * 10, "words here", $0.element) })
    }

    func testTheOwnerIsTheSpeakerNamedLikeTheNoteOwner() {
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana Owner", "Anna Berg"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil), ["Dana Owner"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana", "Anna Berg"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil), ["Dana"])
    }

    func testTheDefaultOwnerMeNamesNobodyUnlessASpeakerIsCalledMe() {
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: nil, noteOwner: "Me", channelOwner: nil), [])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Me", "Anna Berg"]), names: nil, noteOwner: "Me", channelOwner: nil), ["Me"])
    }

    func testTheMicrophoneChannelLabelOfTheRecordingIsTheOwnerWhateverTheConfig() {
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: nil, noteOwner: "Me", channelOwner: "SPEAKER_00"), ["SPEAKER_00"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: nil, noteOwner: "Dana Owner", channelOwner: "unknown"), [])
    }

    func testTheOnlySpeakerOfASoloSessionIsTheOwnerWhenNobodyElseIsNamed() {
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_00"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil), ["SPEAKER_00"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana Owner"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil), ["Dana Owner"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Anna Berg"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil), [], "a solo session of somebody else's name")
        let named = SpeakerNames(names: ["SPEAKER_00": "Anna Berg"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00"]), names: named, noteOwner: "Dana Owner", channelOwner: nil), [])
    }

    func testTheSoloGuessIsOffWhenTheRecordingGivesAReasonNotToMakeIt() {
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil, soloGuessAllowed: false), [])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana Owner"]), names: nil, noteOwner: "Dana Owner", channelOwner: nil, soloGuessAllowed: false), ["Dana Owner"],
                       "a named owner needs no guess")
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: nil, noteOwner: "Me", channelOwner: "SPEAKER_00", soloGuessAllowed: false), ["SPEAKER_00"])
    }

    func testALabelTheSpeakerNamesFileGivesTheOwnerCounts() {
        let names = SpeakerNames(names: ["SPEAKER_00": "Dana Owner", "SPEAKER_01": "Anna Berg"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: names, noteOwner: "Dana Owner", channelOwner: nil), ["SPEAKER_00"])
    }

    func testAVoiceGuessOfTheOwnerIsNotEnoughUntilTheOwnerConfirmsIt() {
        let guessed = SpeakerNames(names: ["SPEAKER_00": "Dana Owner"], byVoice: ["Dana Owner"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana Owner", "Anna Berg"]), names: guessed, noteOwner: "Dana Owner", channelOwner: nil), [])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["SPEAKER_00", "SPEAKER_01"]), names: guessed, noteOwner: "Dana Owner", channelOwner: nil), [])
        let confirmed = SpeakerNames(names: ["SPEAKER_00": "Dana Owner"])
        XCTAssertEqual(SpokenOwner.labels(segments: segs(["Dana Owner", "Anna Berg"]), names: confirmed, noteOwner: "Dana Owner", channelOwner: nil), ["Dana Owner"])
    }

    // MARK: Plan

    private let planNote = """
    # Morning memo

    ## Tasks
    - [ ] Send the quote
    - [ ] Book the van
    - [x] Done thing
    - [ ] None stated
    """

    private func plan(_ segments: [TranscriptSegments.Segment], note: String? = nil, labels: Set<String> = ["SPEAKER_00"],
                      start: Date? = nil, soloAllowed: Bool = true) -> SpokenPlan.Offer? {
        SpokenPlan.offer(base: "Meeting_2026-12-18_08.05.00", segments: TranscriptSegments(segments: segments), ownerLabels: labels, ownerName: owner,
                         noteText: note ?? planNote, sessionStart: start ?? at(18, 8, 5), timeZone: zone, soloAllowed: soloAllowed)
    }

    func testASoloSessionWithAPlanCueOffersItsOwnOpenTasks() {
        let o = plan([seg(0, "Okay, plan for today. First the quote, then the van.", "SPEAKER_00")])
        XCTAssertEqual(o?.taskCount, 2, "open task lines of its own note, not the ticked one, not the placeholder")
        XCTAssertEqual(o?.heardAt, at(18, 8, 5))
        XCTAssertTrue(o?.id.hasPrefix("plan:") == true)
    }

    func testPlanCuesInCatalanSpanishAndEnglishForms() {
        for text in ["El pla per avui és enviar el pressupost.", "Avui he de enviar el pressupost i la furgoneta.",
                     "El plan para hoy es enviar el presupuesto.", "Hoy tengo que enviar el presupuesto.",
                     "Today's plan is the quote and the van.", "Today I need to send the quote.", "Today I want to send the quote.",
                     "Objectives for today: the quote.", "Avui vull enviar el pressupost.", "El pla d'avui és el pressupost.", "Els objectius d'avui són dos.",
                     "Hoy quiero enviar el presupuesto.", "El plan de hoy es el presupuesto.", "Los objetivos de hoy son dos."] {
            XCTAssertNotNil(plan([seg(0, text, "SPEAKER_00")]), "cue in: \(text)")
        }
    }

    func testGenericPlanWordsWithoutTodayAreNoCue() {
        XCTAssertNil(plan([seg(0, "My plan is simple, the quote first.", "SPEAKER_00")]))
        XCTAssertNil(plan([seg(0, "The plan is to wait for the supplier.", "SPEAKER_00")]))
    }

    func testThePlanGuardMatchesTheSoloGuess() {
        XCTAssertNil(plan([seg(0, "Plan for today.", "SPEAKER_00")], soloAllowed: false))
    }

    func testThePlanCountsOnlyTasksTheOwnerCanTick() {
        let note = "- [ ] Send the quote - owner: Pere Vila\n- [ ] Book the van - owner: Dana Owner\n- [ ] Pay the invoice\n"
        XCTAssertEqual(plan([seg(0, "Plan for today.", "SPEAKER_00")], note: note)?.taskCount, 2)
        XCTAssertNil(plan([seg(0, "Plan for today.", "SPEAKER_00")], note: "- [ ] Send the quote - owner: Pere Vila\n"))
    }

    func testNoCueNoOffer() {
        XCTAssertNil(plan([seg(0, "Just thinking about the garden for a while, nothing else.", "SPEAKER_00")]))
    }

    func testACueAfterTheFirstSixtyWordsIsTooLate() {
        let filler = Array(repeating: "well", count: 70).joined(separator: " ")
        XCTAssertNil(plan([seg(0, filler + " plan for today", "SPEAKER_00")]))
        let early = Array(repeating: "well", count: 50).joined(separator: " ")
        XCTAssertNotNil(plan([seg(0, early + " plan for today", "SPEAKER_00")]))
    }

    func testASessionWithTwoSpeakersIsNotSolo() {
        XCTAssertNil(plan([seg(0, "Plan for today, the quote.", "SPEAKER_00"), seg(10, "Fine by me.", "SPEAKER_01")]))
    }

    func testASoloSessionOfSomebodyElseOrOfNoOwnerLabelOffersNothing() {
        XCTAssertNil(plan([seg(0, "Plan for today, the quote.", "Anna Berg")], labels: ["SPEAKER_00"]))
        XCTAssertNil(plan([seg(0, "Plan for today, the quote.", "SPEAKER_00")], labels: []))
    }

    func testANoteWithNoTaskLineOffersNothing() {
        XCTAssertNil(plan([seg(0, "Plan for today.", "SPEAKER_00")], note: "# Memo\n\nNothing to do.\n- [x] done\n- [ ] None stated\n"))
    }

    func testTheObjectiveLineIsOnePlainSentenceNamingTheNoteAndNotACopyOfTheBoxes() throws {
        let o = try XCTUnwrap(plan([seg(0, "Plan for today.", "SPEAKER_00")]))
        XCTAssertEqual(o.objectiveLine, #"Plan from the 08:05 recording: 2 tasks (note "Meeting_2026-12-18_08.05.00")"#)
        XCTAssertFalse(o.objectiveLine.contains("Send the quote"))
        XCTAssertFalse(o.objectiveLine.contains("[ ]"))
        let one = try XCTUnwrap(plan([seg(0, "Plan for today.", "SPEAKER_00")], note: "- [ ] Send the quote\n"))
        XCTAssertTrue(one.objectiveLine.contains("1 task ("), one.objectiveLine)
        XCTAssertEqual(DayPlan.sanitise(o.objectiveLine), o.objectiveLine, "the day file takes it as it is")
    }
}

// MARK: - The store

final class CockpitStoreTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private func day(_ d: Int) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = d; c.hour = 12
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private func work() throws -> URL {
        let u = TestTemp.root.appendingPathComponent("distavo-cockpit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    private func files(_ w: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: w.path)) ?? []).sorted() }

    func testTheFileIsOnePerDayInTheWorkFolder() throws {
        let w = try work()
        XCTAssertEqual(CockpitStore.url(workDir: w, day: day(18), timeZone: zone).lastPathComponent, "cockpit-2026-12-18.json")
    }

    func testLoadingNeverCreatesAFileAndAMissingFileIsEmpty() throws {
        let w = try work()
        let d = CockpitStore.load(workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(d.entries, [])
        XCTAssertTrue(d.readable)
        XCTAssertEqual(files(w), [])
    }

    func testRoundTripKeepsIdsAndOutcomesAndNothingElse() throws {
        let w = try work()
        try CockpitStore.record(id: "ab12:cd34", outcome: .accepted, workDir: w, day: day(18), timeZone: zone)
        try CockpitStore.record(id: "ef56:0099", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone)
        let d = CockpitStore.load(workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(d.entries, [.init(id: "ab12:cd34", outcome: .accepted), .init(id: "ef56:0099", outcome: .dismissed)])
        let text = try String(contentsOf: CockpitStore.url(workDir: w, day: day(18), timeZone: zone), encoding: .utf8)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "outcomes"])
        XCTAssertEqual(files(w), ["cockpit-2026-12-18.json"])
        XCTAssertEqual(CockpitStore.load(workDir: w, day: day(19), timeZone: zone).entries, [], "another day is another file")
    }

    func testTheFirstOutcomeOfAnIdWinsAndALaterDifferentOneIsIgnoredAndNotCounted() throws {
        let w = try work()
        try CockpitStore.record(id: "ab12:cd34", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone)
        let again = try CockpitStore.record(id: "ab12:cd34", outcome: .accepted, workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(again, CockpitStore.Counts(accepted: 0, dismissed: 1))
        XCTAssertEqual(CockpitStore.load(workDir: w, day: day(18), timeZone: zone).entries, [.init(id: "ab12:cd34", outcome: .dismissed)])
        let same = try CockpitStore.record(id: "ab12:cd34", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(same, CockpitStore.Counts(accepted: 0, dismissed: 1), "the same answer twice is one answer")
    }

    func testAnIOErrorOnAnExistingFileMakesRecordFailAndLeavesEverythingAsItIs() throws {
        let w = try work()
        let url = CockpitStore.url(workDir: w, day: day(18), timeZone: zone)
        try CockpitStore.record(id: "aa:bb", outcome: .accepted, workDir: w, day: day(18), timeZone: zone)
        let before = try Data(contentsOf: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let d = CockpitStore.load(workDir: w, day: day(18), timeZone: zone)
        XCTAssertTrue(d.ioError)
        XCTAssertFalse(d.readable)
        XCTAssertThrowsError(try CockpitStore.record(id: "cc:dd", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(try Data(contentsOf: url), before, "not moved, not overwritten")
        XCTAssertEqual(files(w), ["cockpit-2026-12-18.json"])
    }

    func testAFailedMoveAsideIsNeverFollowedByAnOverwrite() throws {
        let w = try work()
        let url = CockpitStore.url(workDir: w, day: day(18), timeZone: zone)
        try Data("{ not json".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: w.path)   // no new entry can be made
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: w.path) }
        XCTAssertThrowsError(try CockpitStore.record(id: "cc:dd", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: w.path)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ not json")
        XCTAssertEqual(files(w), ["cockpit-2026-12-18.json"])
    }

    func testCountsAndTheNumbersOnlyLogLine() throws {
        let w = try work()
        for i in 0..<3 { try CockpitStore.record(id: "a\(i):b", outcome: .accepted, workDir: w, day: day(18), timeZone: zone) }
        let last = try CockpitStore.record(id: "z:z", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(last, CockpitStore.Counts(accepted: 3, dismissed: 1))
        XCTAssertEqual(CockpitStore.counts(CockpitStore.load(workDir: w, day: day(18), timeZone: zone)), last)
        XCTAssertEqual(CockpitStore.logLine(last), "Day board: spoken proposals today: 3 accepted, 1 dismissed")
        XCTAssertEqual(CockpitStore.counts(workDir: w, day: day(18), timeZone: zone), last)
        XCTAssertTrue(last.dismissedExceedAccepted == false)
        XCTAssertTrue(CockpitStore.Counts(accepted: 1, dismissed: 2).dismissedExceedAccepted, "the stop rule, readable later")
    }

    func testAnUnreadableFileIsEmptyAndIsNotTouchedUntilANewOutcomeIsWritten() throws {
        let w = try work()
        let url = CockpitStore.url(workDir: w, day: day(18), timeZone: zone)
        try Data("{ not json".utf8).write(to: url)
        let d = CockpitStore.load(workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(d.entries, [])
        XCTAssertFalse(d.readable)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{ not json", "loading repairs nothing")
        try CockpitStore.record(id: "ab12:cd34", outcome: .dismissed, workDir: w, day: day(18), timeZone: zone)
        XCTAssertEqual(CockpitStore.load(workDir: w, day: day(18), timeZone: zone).entries, [.init(id: "ab12:cd34", outcome: .dismissed)])
        XCTAssertTrue(files(w).contains { $0.hasPrefix("cockpit-2026-12-18.json.corrupt-") }, "the unreadable file is set aside, not lost: \(files(w))")
    }

    func testAFileFromANewerVersionIsTreatedAsUnreadable() throws {
        let w = try work()
        try Data(#"{"version":99,"outcomes":[{"id":"a:b","outcome":"accepted"}]}"#.utf8).write(to: CockpitStore.url(workDir: w, day: day(18), timeZone: zone))
        let d = CockpitStore.load(workDir: w, day: day(18), timeZone: zone)
        XCTAssertFalse(d.readable)
        XCTAssertEqual(d.entries, [])
    }

    func testOnlyAcceptedItemsAreRememberedForTheWholeDayAndPlansAreNotItems() {
        let d = CockpitStore.Day(entries: [.init(id: "aa:11", outcome: .accepted), .init(id: "bb:22", outcome: .dismissed),
                                           .init(id: "plan:cc", outcome: .accepted)], readable: true)
        XCTAssertEqual(CockpitStore.acceptedItemKeys(d), ["aa"])
        XCTAssertEqual(CockpitStore.decided(d), ["aa:11", "bb:22", "plan:cc"])
    }
}

// MARK: - The section of the board

final class SpokenProposalsTests: XCTestCase {
    private let zone = TimeZone(identifier: "Europe/London")!
    private let owner = "Dana Owner"

    private func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date {
        var c = DateComponents(); c.year = 2026; c.month = 12; c.day = d; c.hour = h; c.minute = m
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        return cal.date(from: c)!
    }
    private var today: Date { at(18, 12) }

    private struct Fixture { var root: URL, notes: URL, work: URL }

    private func makeFixture() throws -> Fixture {
        let root = TestTemp.root.appendingPathComponent("distavo-spoken-\(UUID().uuidString)")
        let f = Fixture(root: root, notes: root.appendingPathComponent("notes"), work: root.appendingPathComponent("work"))
        for d in [f.notes, f.work] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        return f
    }

    private func note(_ f: Fixture, _ base: String, _ body: String, minutes: Int = 30) throws {
        try "---\nduration_minutes: \(minutes)\n---\n\(body)".write(to: f.notes.appendingPathComponent("\(base).md"), atomically: true, encoding: .utf8)
    }

    private func segments(_ f: Fixture, _ base: String, _ rows: [(Double, String, String?)]) throws {
        try TranscriptSegments(segments: rows.map { .init(start: $0.0, end: $0.0 + 5, text: $0.1, speaker: $0.2) }).save(workDir: f.work, base: base)
    }

    private func board(_ f: Fixture) -> DayBoardModel {
        DayBoard.build(day: today, notesDir: f.notes, workDir: f.work, ownerName: owner, timeZone: zone, now: at(18, 17))
    }

    private func compute(_ f: Fixture) -> SpokenProposalsModel {
        SpokenProposals.compute(model: board(f), workDir: f.work, ownerName: owner, timeZone: zone)
    }

    /// 09:00 call with two open tasks, a day file with one objective, a 11:30 review where the owner says the report
    /// is done (and Anna says the proposal is), a 13:00 talk where the owner says the room is booked, and a solo
    /// 08:05 memo that states a plan.
    private func standardDay() throws -> Fixture {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-18_09.00.00", "# Supplier call\n\n- [ ] Finish the quarterly report - owner: Dana Owner\n- [ ] Send the proposal to Anna\n")
        try note(f, "Meeting_2026-12-18_11.30.00", "# Review\n\nNothing to do.\n")
        try segments(f, "Meeting_2026-12-18_11.30.00", [(720, "I finished the quarterly report.", "Dana Owner"),
                                                         (740, "Sent the proposal to Anna, done.", "Anna Berg")])
        try note(f, "Meeting_2026-12-18_13.00.00", "# Lunch\n\nNothing to do.\n")
        try segments(f, "Meeting_2026-12-18_13.00.00", [(60, "The room is booked, done.", "Dana Owner"), (90, "Great.", "Anna Berg")])
        try note(f, "Meeting 2026-12-18 08.05.00", "# Morning memo\n\n- [ ] Send the quote\n- [ ] Book the van\n")
        try segments(f, "Meeting 2026-12-18 08.05.00", [(0, "Okay, plan for today. The quote first, then the van.", "SPEAKER_00")])
        try DayPlan.append(objective: "Book the room", day: today, notesDir: f.notes, timeZone: zone, expecting: nil)
        return f
    }

    func testTheBoardProposesWhatTheOwnerSaidAndOnlyThat() throws {
        let m = compute(try standardDay())
        XCTAssertEqual(m.done.map(\.item.title).sorted(), ["Book the room", "Finish the quarterly report"])
        XCTAssertEqual(m.done.first { $0.item.title == "Finish the quarterly report" }?.heardAt, at(18, 11, 42))
        XCTAssertTrue(m.done.first { $0.item.title == "Book the room" }?.isObjective == true)
        XCTAssertEqual(m.plans.map(\.taskCount), [2])
        XCTAssertEqual(m.plans.map(\.base), ["Meeting 2026-12-18 08.05.00"])
    }

    func testProposalsComeInTimeOrder() throws {
        let m = compute(try standardDay())
        XCTAssertEqual(m.done.map(\.heardAt), m.done.map(\.heardAt).sorted())
    }

    func testAnOutcomeHidesTheProposalForGood() throws {
        let f = try standardDay()
        let first = compute(f)
        let report = try XCTUnwrap(first.done.first { $0.item.title == "Finish the quarterly report" })
        try CockpitStore.record(id: report.id, outcome: .dismissed, workDir: f.work, day: today, timeZone: zone)
        try CockpitStore.record(id: try XCTUnwrap(first.plans.first).id, outcome: .accepted, workDir: f.work, day: today, timeZone: zone)
        let again = compute(f)
        XCTAssertEqual(again.done.map(\.item.title), ["Book the room"])
        XCTAssertEqual(again.plans, [])
        XCTAssertEqual(compute(f), again, "a rebuild gives the same rows")
    }

    func testAnAcceptedItemIsNotProposedAgainThatDayEvenWhenItIsOpenAgain() throws {
        let f = try standardDay()
        let report = try XCTUnwrap(compute(f).done.first { $0.item.title == "Finish the quarterly report" })
        try CockpitStore.record(id: report.id, outcome: .accepted, workDir: f.work, day: today, timeZone: zone)
        // The task is still open (ticked then unticked, say) and the owner says it again later that day.
        try note(f, "Meeting_2026-12-18_15.00.00", "# Later\n\nNothing to do.\n")
        try segments(f, "Meeting_2026-12-18_15.00.00", [(30, "The quarterly report is finished.", "Dana Owner")])
        XCTAssertFalse(compute(f).done.contains { $0.item.title == "Finish the quarterly report" })
    }

    func testADismissedProposalDoesNotHideAnotherSentenceLaterThatDay() throws {
        let f = try standardDay()
        let room = try XCTUnwrap(compute(f).done.first { $0.item.title == "Book the room" })
        try CockpitStore.record(id: room.id, outcome: .dismissed, workDir: f.work, day: today, timeZone: zone)
        XCTAssertFalse(compute(f).done.contains { $0.item.title == "Book the room" })
        try note(f, "Meeting_2026-12-18_15.00.00", "# Later\n\nNothing to do.\n")
        try segments(f, "Meeting_2026-12-18_15.00.00", [(30, "The room is booked now.", "Dana Owner")])
        XCTAssertTrue(compute(f).done.contains { $0.item.title == "Book the room" })
    }

    func testASessionWithoutASegmentsFileOrWithoutANoteCostsNothingAndBreaksNothing() throws {
        let f = try standardDay()
        try FileManager.default.removeItem(at: TranscriptSegments.url(workDir: f.work, base: "Meeting_2026-12-18_11.30.00"))
        try Data("not json".utf8).write(to: TranscriptSegments.url(workDir: f.work, base: "Meeting_2026-12-18_13.00.00"))
        try note(f, "Meeting_2026-12-18_16.00.00@bigger", "# Variant\n")
        let kept = DayBoard.Extra(pending: [.init(base: "Meeting 2026-12-18 14.00.00", title: nil, start: at(18, 14), durationSeconds: 90,
                                                  state: .keptWithoutNote, reason: "too short")])
        let model = DayBoard.build(day: today, notesDir: f.notes, workDir: f.work, ownerName: owner, timeZone: zone, extra: kept, now: at(18, 17))
        let m = SpokenProposals.compute(model: model, workDir: f.work, ownerName: owner, timeZone: zone)
        XCTAssertEqual(m.done, [])
        XCTAssertEqual(m.plans.count, 1, "the memo is unaffected")
    }

    func testAnotherDaysSessionsAreNeverLookedAt() throws {
        let f = try standardDay()
        try note(f, "Meeting_2026-12-17_11.30.00", "# Yesterday\n\n- [ ] Order the parts\n")
        try segments(f, "Meeting_2026-12-17_11.30.00", [(10, "I ordered the parts, done.", "Dana Owner")])
        XCTAssertFalse(compute(f).done.contains { $0.item.title == "Order the parts" })
    }


    // MARK: Review round 1

    /// A 10:00 recorder-named memo with ONE unnamed speaker who says the proposal is sent; an open task for it in the 09:00 note.
    private func soloMemoDay(base: String = "Meeting 2026-12-18 10.00.00") throws -> Fixture {
        let f = try makeFixture()
        try note(f, "Meeting_2026-12-18_09.00.00", "# Supplier call\n\n- [ ] Send the proposal to Anna\n")
        try note(f, base, "# Memo\n\n- [ ] Book the van\n")
        try segments(f, base, [(5, "Plan for today. I sent the proposal to Anna, done.", "SPEAKER_00")])
        return f
    }

    private func counts(_ m: SpokenProposalsModel) -> (done: Int, plans: Int) { (m.done.count, m.plans.count) }

    func testTheSoloGuessWorksForARecorderTakeWithNoSignOfOtherPeople() throws {
        let f = try soloMemoDay()
        let c = counts(compute(f))
        XCTAssertEqual(c.done, 1); XCTAssertEqual(c.plans, 1)
        try JSONEncoder().encode(SpeakerHints(count: 1)).write(to: SpeakerHints.url(workDir: f.work, base: "Meeting 2026-12-18 10.00.00"))
        XCTAssertEqual(counts(compute(f)).done, 1, "a count of one is still solo")
    }

    func testTheSoloGuessIsOffWhenTheOwnerSaidMoreThanOnePersonSpoke() throws {
        let f = try soloMemoDay()
        try JSONEncoder().encode(SpeakerHints(count: 2)).write(to: SpeakerHints.url(workDir: f.work, base: "Meeting 2026-12-18 10.00.00"))
        let c = counts(compute(f))
        XCTAssertEqual(c.done, 0); XCTAssertEqual(c.plans, 0)
    }

    func testTheSoloGuessIsOffWhenTheCalendarEventHadTwoOrMoreAttendees() throws {
        let f = try soloMemoDay()
        try CalendarMatchStore.save(CalendarMatch(title: "Call", start: at(18, 10), end: at(18, 11), attendees: ["Anna Berg", "Pere Vila"]),
                                    workDir: f.work, base: "Meeting 2026-12-18 10.00.00")
        let c = counts(compute(f))
        XCTAssertEqual(c.done, 0); XCTAssertEqual(c.plans, 0)
        try CalendarMatchStore.save(CalendarMatch(title: "Focus", start: at(18, 10), end: at(18, 11), attendees: ["Dana Owner"]),
                                    workDir: f.work, base: "Meeting 2026-12-18 10.00.00")
        XCTAssertEqual(counts(compute(f)).done, 1, "one attendee is the owner alone")
    }

    func testTheSoloGuessIsOffForAFileThatIsNotARecorderTake() throws {
        let f = try soloMemoDay(base: "Imported memo 2026-12-18 10.00.00")
        let c = counts(compute(f))
        XCTAssertEqual(c.done, 0); XCTAssertEqual(c.plans, 0)
    }

    func testTheTimeShownIsTheSessionsOwnStartNotTheDateInItsName() throws {
        let f = try standardDay()
        var m = board(f)
        let i = try XCTUnwrap(m.sessions.firstIndex { $0.base == "Meeting_2026-12-18_11.30.00" })
        m.sessions[i].start = at(18, 10, 10)    // a calendar match gave the meeting another start than its file name says
        let p = SpokenProposals.compute(model: m, workDir: f.work, ownerName: owner, timeZone: zone)
        XCTAssertEqual(p.done.first { $0.item.title == "Finish the quarterly report" }?.heardAt, at(18, 10, 22))
        var memo = board(f)
        let j = try XCTUnwrap(memo.sessions.firstIndex { $0.base == "Meeting 2026-12-18 08.05.00" })
        memo.sessions[j].start = at(18, 8, 40)
        let plan = SpokenProposals.compute(model: memo, workDir: f.work, ownerName: owner, timeZone: zone).plans.first
        XCTAssertEqual(plan?.heardAt, at(18, 8, 40))
        XCTAssertTrue(plan?.objectiveLine.hasPrefix("Plan from the 08:40 recording") == true, plan?.objectiveLine ?? "")
    }

    func testOnlyTheNewestSessionsAreRead() throws {
        let f = try standardDay()
        let all = SpokenProposals.compute(model: board(f), workDir: f.work, ownerName: owner, timeZone: zone)
        XCTAssertEqual(all.done.count, 2)
        // Sessions run 08:05, 09:00, 11:30, 13:00: the newest two are 11:30 and 13:00.
        let two = SpokenProposals.compute(model: board(f), workDir: f.work, ownerName: owner, timeZone: zone, maxSessions: 2)
        XCTAssertEqual(two.done.count, 2)
        XCTAssertEqual(two.plans, [], "the 08:05 memo is among the oldest")
        let one = SpokenProposals.compute(model: board(f), workDir: f.work, ownerName: owner, timeZone: zone, maxSessions: 1)
        XCTAssertEqual(one.done.map(\.item.title), ["Book the room"], "only the 13:00 session")
    }

    func testAnObjectiveLineThatIsAlreadyInTheDayFileIsKnown() throws {
        let f = try standardDay()
        XCTAssertFalse(DayPlan.contains(line: "Plan from the 08:05 recording: 2 tasks", day: today, notesDir: f.notes, timeZone: zone))
        try DayPlan.append(objective: "Plan from the 08:05 recording: 2 tasks", day: today, notesDir: f.notes, timeZone: zone,
                           expecting: DayPlan.load(day: today, notesDir: f.notes, timeZone: zone).stamp)
        XCTAssertTrue(DayPlan.contains(line: "Plan from the 08:05 recording: 2 tasks", day: today, notesDir: f.notes, timeZone: zone))
        XCTAssertTrue(DayPlan.contains(line: "  plan from the 08:05   recording: 2 tasks ", day: today, notesDir: f.notes, timeZone: zone))
    }

    // MARK: Off means nothing

    func testBuildingTheBoardAndComputingProposalsWriteNoFile() throws {
        let f = try standardDay()
        let before = try FileManager.default.contentsOfDirectory(atPath: f.work.path).sorted()
        _ = board(f); _ = compute(f)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.work.path).sorted(), before)
        XCTAssertFalse(before.contains { $0.hasPrefix("cockpit-") })
    }

    func testWithTheOptionOffTheAppsGatesGiveNothingAndTheKeyIsPieceOnes() throws {
        let f = try standardDay()
        let m = board(f)
        let off = CockpitConfig(dayBoard: true, spokenProposals: false)
        let boardOff = CockpitConfig(dayBoard: false, spokenProposals: true)
        for cfg in [off, boardOff, CockpitConfig()] {
            XCTAssertEqual(SpokenProposals.refreshKeyPart(config: cfg, day: today, workDir: f.work, timeZone: zone, sessions: m.sessions, ownerName: owner), "")
            XCTAssertNil(SpokenProposals.computeIfActive(config: cfg, model: m, workDir: f.work, ownerName: owner, timeZone: zone))
        }
        let on = CockpitConfig(dayBoard: true, spokenProposals: true)
        XCTAssertTrue(SpokenProposals.refreshKeyPart(config: on, day: today, workDir: f.work, timeZone: zone, sessions: m.sessions, ownerName: owner).hasPrefix("|spoken:"))
        XCTAssertEqual(SpokenProposals.computeIfActive(config: on, model: m, workDir: f.work, ownerName: owner, timeZone: zone),
                       SpokenProposals.compute(model: m, workDir: f.work, ownerName: owner, timeZone: zone))
        XCTAssertEqual(board(f), m)
    }

    func testNoDirectOnlyWordingIsInTheSharedSettingsSearchWords() {
        for q in ["heard today", "spoken proposals"] {
            XCTAssertTrue(SettingsPane.allCases.allSatisfy { !$0.matches(q) }, "\(q) would put Direct-only wording in every edition")
        }
    }

    func testTheSpokenKeyPartFollowsTheTranscriptTheStoreAndTheOwnerNameForTheBoardsOwnSessions() throws {
        let f = try standardDay()
        let sessions = board(f).sessions
        func part(_ ownerName: String = "Dana Owner", _ s: [DayBoard.Session]? = nil) -> String {
            SpokenProposals.refreshKeyPart(config: CockpitConfig(dayBoard: true, spokenProposals: true), day: today, workDir: f.work,
                                           timeZone: zone, sessions: s ?? sessions, ownerName: ownerName)
        }
        let a = part()
        XCTAssertEqual(a, part())
        XCTAssertNotEqual(a, part("Anna Berg"), "the note owner is part of the key")
        try segments(f, "Meeting_2026-12-18_13.00.00", [(60, "The room is booked, done, and the van too.", "Dana Owner")])
        let b = part()
        XCTAssertNotEqual(a, b)
        try CockpitStore.record(id: "aa:bb", outcome: .dismissed, workDir: f.work, day: today, timeZone: zone)
        XCTAssertNotEqual(b, part())
    }

    func testTheKeyFollowsASessionWhoseNameHasNoDateInIt() throws {
        let f = try makeFixture()
        try note(f, "Standup with the team", "# Standup\n\n- [ ] Finish the quarterly report\n")
        try segments(f, "Standup with the team", [(5, "I finished the quarterly report.", "Dana Owner")])
        // The board dates this note from its file date (today); build the session by hand with that base.
        let session = DayBoard.Session(base: "Standup with the team", title: "Standup", start: at(18, 9), durationSeconds: nil, state: .noteReady,
                                       notePath: f.notes.appendingPathComponent("Standup with the team.md"), reason: nil, gist: nil)
        func part() -> String {
            SpokenProposals.refreshKeyPart(config: CockpitConfig(dayBoard: true, spokenProposals: true), day: today, workDir: f.work,
                                           timeZone: zone, sessions: [session], ownerName: owner)
        }
        let a = part()
        try segments(f, "Standup with the team", [(5, "I finished the quarterly report, done.", "Dana Owner")])
        XCTAssertNotEqual(a, part())
    }
}
