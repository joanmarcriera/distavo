// PointsToCoverTests - the owner's own talking points ("[ ]" lines of Quick Notes), found in what was said:
// parsing, the keyword match (English, Catalan, Spanish), the live tracker and the note section.
import XCTest
@testable import DistavoCore

final class PointsToCoverTests: XCTestCase {

    // MARK: Parsing

    func testALineIsAPointWhenItStartsWithAnEmptyCheckbox() {
        let table: [(String, String?)] = [
            ("[ ] pricing", "pricing"),
            ("- [ ] pricing", "pricing"),
            ("  - [ ]   renewal date  ", "renewal date"),
            ("* [ ] two seats", "two seats"),
            ("[]no space", "no space"),
            ("[ ]\tnext steps", "next steps"),
            ("[x] already done", nil),
            ("- [x] already done", nil),
            ("ask about notice period", nil),
            ("pricing [ ] in the middle", nil),
            ("[ ]", nil), ("- [ ]   ", nil), ("", nil),
        ]
        for (typed, expected) in table {
            XCTAssertEqual(PointsToCover.parse([typed]).first, expected, typed)
        }
    }

    func testAPointIsCutAtOneHundredAndTwentyCharactersAndTheListAtTwelve() {
        let long = "[ ] " + String(repeating: "a", count: 300)
        XCTAssertEqual(PointsToCover.parse([long]).first?.count, 120)
        let many = (1...20).map { "[ ] point number \($0)" }
        let points = PointsToCover.parse(many)
        XCTAssertEqual(points.count, 12)
        XCTAssertEqual(points.first, "point number 1")
        XCTAssertEqual(points.last, "point number 12")
    }

    func testDuplicatesAreDroppedIgnoringCase() {
        XCTAssertEqual(PointsToCover.parse(["[ ] Pricing", "- [ ] pricing", "[ ] PRICING ", "[ ] seats"]), ["Pricing", "seats"])
    }

    func testTheQuickNotesPathKeepsTheMarkerBehindTheMustIncludeBang() {
        // `ScratchpadNotes.Line(typed:)` strips a leading "!", so "![ ] x" arrives as "[ ] x".
        let pad = ScratchpadNotes(lines: [
            .init(typed: "![ ] pricing", offsetSeconds: 10),
            .init(typed: "[ ] renewal date", offsetSeconds: 20),
            .init(typed: "decision: go with B", offsetSeconds: 30),
            .init(typed: "- [ ] {brace} point", offsetSeconds: 40),
        ])
        XCTAssertEqual(PointsToCover.parse(pad), ["pricing", "renewal date", "(brace) point"])
        XCTAssertEqual(PointsToCover.parse(nil as ScratchpadNotes?), [])
        XCTAssertEqual(PointsToCover.parse(ScratchpadNotes()), [])
    }

    func testThePanelAndTheNoteReadThePointsThroughTheSameSanitisedReader() {
        // 30 typed lines: the prompt's caps (20 lines) apply to both, so both see the same points, never more.
        let pad = ScratchpadNotes(lines: (1...30).map { .init(typed: "[ ] point number \($0) here", offsetSeconds: $0) })
        let shared = PointsToCover.parse(pad)
        XCTAssertEqual(shared, PointsToCover.parse(pad.sanitised()))
        XCTAssertLessThanOrEqual(shared.count, 12)
        // One typed line, as Quick Notes asks for it, is the point the shared reader makes of it.
        XCTAssertEqual(PointsToCover.point(fromTyped: "[ ] renewal  {date}"), "renewal (date)")
        XCTAssertNil(PointsToCover.point(fromTyped: "just a note"))
        XCTAssertEqual(PointsToCover.key("Renewal Date"), "renewal date")
    }

    // MARK: Content words

    func testContentWords() {
        let table: [(String, [String])] = [
            ("renewal date", ["renewal", "date"]),
            ("ask about the budget", ["budget"]),                // "ask" is short, "about" a stop word
            ("20 seats for Q3", ["20", "seats", "q3"]),
            ("Pressupost per a la reunió", ["pressupost", "reunio"]),
            ("fecha de renovación", ["fecha", "renovacion"]),
            ("sign the NDA and the SLA", ["sign", "nda", "sla"]),   // ALL-CAPS 2-5 letters
            ("GPU cluster API", ["gpu", "cluster", "api"]),
            ("cap and tax", ["cap", "tax"]),                      // 3-letter words that are not stop words
            ("the and for but", []),
            ("that with this", []),
            ("ask them", []),
            ("pricing pricing PRICING", ["pricing"]),
            ("", []),
        ]
        for (point, words) in table { XCTAssertEqual(PointsToCover.contentWords(point), words, point) }
        XCTAssertFalse(PointsToCover.isCheckable("ask them"))
        XCTAssertTrue(PointsToCover.isCheckable("renewal"))
    }

    func testEmptyEverydayWordsAreStopWordsInThreeLanguages() {
        for word in ["time", "next", "think", "know", "good", "work", "thing", "back", "call",
                     "temps", "pensar", "bona", "feina", "cosa", "trucada",
                     "tiempo", "creo", "bueno", "trabajo", "cosas", "llamada"] {
            XCTAssertEqual(PointsToCover.contentWords(word), [], word)
            XCTAssertFalse(PointsToCover.isCheckable("[ ] \(word)"), word)
        }
        XCTAssertEqual(PointsToCover.contentWords("next steps and timeline"), ["steps", "timeline"])
    }

    // MARK: The match

    func testWordMatchRule() {
        let table: [(String, String, Bool)] = [
            // equal, case and diacritics ignored
            ("renewal", "the Renewal is in March", true),
            ("pressupost", "tinc el Pressupost aquí", true),
            ("renovación", "la renovacion es en marzo", true),
            // suffix-style stems (a common prefix of 4+ letters, the rest of each word a short ending)
            ("price", "what are your prices", true),
            ("price", "the pricing model", true),
            ("pricing", "what are your prices", true),
            ("pricing", "the price is fixed", true),
            ("prices", "it was priced", true),
            ("contract", "the contracts are signed", true),
            ("budget", "budgeting is done in June", true),
            ("seats", "the seat map", true),
            ("preu", "quin és el preus final", true),
            ("enviar", "us envio el document demà", true),
            ("pressupost", "els pressupostos de l'any", true),
            ("renovació", "la renovacio del contracte", true),
            ("presupuesto", "enviamos los presupuestos mañana", true),
            ("reunión", "tenemos dos reuniones esta semana", true),
            ("precio", "cuánto cuestan los precios", true),
            // not a stem of one another
            ("timeline", "it is about time", false),
            ("time", "the timeline is short", false),
            ("overview", "we went over it", false),
            ("financial", "the final version", false),
            ("present", "the press release", false),
            ("database", "the data is clean", false),
            ("data", "the database is up", false),
            ("plan", "the plant is closed", false),
            ("plan", "an explanation of it", false),
            ("contract", "the contractor is late", false),
            ("price", "a prize for the best", false),
            ("seats", "the sea is calm", false),
            ("present", "we presume it is fine", false),
            ("precio", "el presente documento", false),
            // numbers, acronyms and 3-letter words match exactly
            ("20", "we need 20 seats", true),
            ("20", "we need 200 seats", false),
            ("q3", "by the end of Q3", true),
            ("q3", "by Q33", false),
            ("NDA", "did you sign the nda", true),
            ("NDA", "the agenda is long", false),
            ("SLA", "slack is fine", false),
            ("GPU", "four GPUs per node", false),
            ("GPU", "we need the gpu", true),
            ("tax", "the taxes are due", false),
            ("tax", "the tax is due", true),
        ]
        for (word, text, expected) in table {
            XCTAssertEqual(PointsToCover.match(word, text: text), expected, "\(word) / \(text)")
        }
    }

    func testTheStemRuleItself() {
        let table: [(String, String, Bool)] = [
            ("pricing", "prices", true), ("price", "pricing", true), ("price", "prices", true),
            ("timeline", "time", false), ("overview", "over", false), ("financial", "final", false),
            ("present", "press", false), ("database", "data", false), ("plan", "planning", false),
            ("reunion", "reuniones", true), ("enviar", "envio", true),
            ("same", "same", true), ("abc", "abcd", false), ("pric", "prices", true),
        ]
        for (a, b, expected) in table {
            XCTAssertEqual(PointsToCover.stemMatches(a, b), expected, "\(a) / \(b)")
            XCTAssertEqual(PointsToCover.stemMatches(b, a), expected, "\(b) / \(a)")
        }
    }

    func testSixtyPercentOfTheContentWordsMustBeHeard() {
        // n content words need: 1 -> 1, 2 -> 2, 3 -> 2, 4 -> 3, 5 -> 3, 6 -> 4 (matched * 10 >= n * 6).
        let four = "alpha bravo charlie delta"
        XCTAssertTrue(PointsToCover.match(four, text: "alpha bravo charlie"))
        XCTAssertFalse(PointsToCover.match(four, text: "alpha bravo"))
        let five = "alpha bravo charlie delta foxtrot"
        XCTAssertTrue(PointsToCover.match(five, text: "alpha delta foxtrot"), "3 of 5 is exactly 60%")
        XCTAssertFalse(PointsToCover.match(five, text: "alpha delta"))
        let three = "alpha bravo charlie"
        XCTAssertTrue(PointsToCover.match(three, text: "bravo charlie"))
        XCTAssertFalse(PointsToCover.match(three, text: "bravo"))
        XCTAssertTrue(PointsToCover.match("alpha bravo", text: "bravo and alpha"))
        XCTAssertFalse(PointsToCover.match("alpha bravo", text: "alpha"))
        XCTAssertTrue(PointsToCover.match("alpha", text: "ok alpha"))
        XCTAssertFalse(PointsToCover.match("alpha", text: "bravo"))
    }

    func testEnglishCatalanAndSpanishPoints() {
        let table: [(String, String, Bool)] = [
            ("contract length and renewal date", "the contract and the renewal date are in the pack", true),
            ("contract length and renewal date", "we talked about the contract only", false),
            ("send the quote by Friday", "I will send you the quote tomorrow", true),    // send, quote, friday: 2 of 3
            ("next steps", "what are the next steps", true),                              // "next" is a stop word: steps alone
            ("call about pricing", "the pricing is fixed", true),                         // "call" and "about" are stop words
            ("enviar el pressupost", "us envio el pressupost demà", true),
            ("data de renovació", "la renovació és al març", false),                     // data missing: 1 of 2
            ("data de renovació", "la data de renovació és el març", true),
            ("fecha de renovación", "la renovación es en marzo", false),
            ("fecha de renovación", "la fecha de renovación es en marzo", true),
            ("preguntar por el presupuesto", "me dijo el presupuesto es corto", false),   // two content words need both
            ("signar l'NDA", "heu de signar l'NDA", true),                                   // an apostrophe is a boundary
        ]
        for (point, text, expected) in table { XCTAssertEqual(PointsToCover.match(point, text: text), expected, "\(point) / \(text)") }
    }

    func testAPointWithNothingToLookForIsNeverMatched() {
        XCTAssertFalse(PointsToCover.match("ask them", text: "ask them about it"))
        XCTAssertFalse(PointsToCover.match("next time", text: "next time we meet"))
        XCTAssertFalse(PointsToCover.match("", text: "anything"))
        XCTAssertFalse(PointsToCover.match("renewal", text: ""))
    }

    func testTheIndexAgreesWithTheText() {
        var spoken = SpokenWords()
        XCTAssertTrue(spoken.add("Pressupost: l'enviem demà, l·l"))
        XCTAssertFalse(spoken.add("pressupost"), "nothing new")
        XCTAssertTrue(PointsToCover.match("pressupost", spoken: spoken))
        XCTAssertTrue(PointsToCover.match("pressupostos", spoken: spoken))
        XCTAssertGreaterThan(spoken.count, 3)
    }

    // MARK: The live tracker

    func testTheTrackerTicksAsLinesBecomeFinalAndListsUntickedFirst() {
        var t = PointsTracker(points: ["pricing model", "renewal date", "seats"])
        XCTAssertEqual(t.ordered.map(\.text), ["pricing model", "renewal date", "seats"])
        XCTAssertTrue(t.ordered.allSatisfy { !$0.heard })
        t.add(LiveTranscriptLine(start: 5, end: 8, text: "how many seats do you need", side: .them))
        XCTAssertEqual(t.ordered.map(\.text), ["pricing model", "renewal date", "seats"], "the heard one goes last; the others keep their order")
        XCTAssertEqual(t.ordered.map(\.heard), [false, false, true])
        t.add(LiveTranscriptLine(start: 9, end: 12, text: "the pricing is simple", side: .me))
        t.add(LiveTranscriptLine(start: 13, end: 15, text: "and the model scales", side: .me))     // 2 of 2 words, over two lines
        XCTAssertEqual(t.ordered.map(\.text), ["renewal date", "pricing model", "seats"])
        XCTAssertEqual(t.heardCount, 2)
        XCTAssertEqual(t.points.count, 3)
        XCTAssertEqual(t.heardKeys, ["pricing model", "seats"])
    }

    func testAPointTypedMidCallIsMatchedAgainstWhatWasAlreadySaid() {
        var t = PointsTracker(points: [])
        t.add(LiveTranscriptLine(start: 1, end: 3, text: "our renewal date is the first of March", side: .them))
        t.setPoints(["renewal date", "notice period"])
        XCTAssertEqual(t.ordered.map(\.heard), [false, true])                       // notice period unticked first
        XCTAssertEqual(t.ordered.map(\.text), ["notice period", "renewal date"])
        t.setPoints(["renewal date"])
        XCTAssertEqual(t.ordered.map(\.text), ["renewal date"])
        XCTAssertEqual(t.heardCount, 1)
    }

    func testTheTrackerIgnoresEmptyAndUnusableLines() {
        var t = PointsTracker(points: ["renewal"])
        t.add(LiveTranscriptLine(start: .nan, end: 1, text: "renewal", side: .them))
        XCTAssertEqual(t.heardCount, 1, "a non-finite time does not matter to a keyword match")
        var u = PointsTracker(points: ["renewal"])
        u.add(LiveTranscriptLine(start: 0, end: 1, text: "   ", side: .them))
        XCTAssertEqual(u.heardCount, 0)
    }

    func testTheTrackerCapsPointsAndUncheckableOnesStayUnticked() {
        let t = PointsTracker(points: (1...30).map { "point \($0) words" })
        XCTAssertEqual(t.points.count, PointsToCover.maxPoints)
        var u = PointsTracker(points: ["ask them"])
        u.add(LiveTranscriptLine(start: 0, end: 1, text: "ask them about it", side: .them))
        XCTAssertEqual(u.heardCount, 0)
        XCTAssertEqual(u.ordered.map(\.checkable), [false])
        XCTAssertEqual(u.heardKeys, [])
    }

    // MARK: The note section

    private typealias Seg = TranscriptSegments.Segment
    private func seg(_ s: Double, _ e: Double, _ who: String?, _ text: String) -> Seg { Seg(start: s, end: e, text: text, speaker: who) }

    private var call: TranscriptSegments {
        TranscriptSegments(segments: [
            seg(0, 10, "Anna", "Thanks for joining, let's start with the contract."),
            seg(12, 30, "Marc", "Sure. The seats we need are twenty, and the pricing should be per seat."),
            seg(31, 45, "Anna", "The renewal is in March, with a notice period of ninety days."),
        ])
    }

    func testTheSectionListsMatchedAndNotMatchedPointsWithTheFirstMomentTheWordsAndTheSpeaker() {
        let section = PointsToCover.section(points: ["pricing per seat", "contract length", "renewal notice period", "ask them"], segments: call)
        let expected = """

        ## Points to cover

        - Matched: pricing per seat (00:12; pricing, seat) (Marc)
        - Not matched: contract length
        - Matched: renewal notice period (00:31; renewal, notice, period) (Anna)
        - Not checked: ask them (no distinctive word to look for)

        _Matched by keyword; check the transcript before relying on it._

        """
        XCTAssertEqual(section, expected)
    }

    func testTheFirstMomentIsWhereTheKeywordsCompleteAcrossSegments() {
        let s = PointsToCover.section(points: ["contract seats"], segments: call)
        XCTAssertTrue(s.contains("- Matched: contract seats (00:12; contract, seats) (Marc)"), s)
    }

    func testAcronymsAndNumbersAreListedAsTyped() {
        let segs = TranscriptSegments(segments: [seg(5, 9, "A", "we signed the NDA for 20 seats")])
        let s = PointsToCover.section(points: ["NDA signed", "20 seats"], segments: segs)
        XCTAssertTrue(s.contains("- Matched: NDA signed (00:05; NDA, signed) (A)"), s)
        XCTAssertTrue(s.contains("- Matched: 20 seats (00:05; 20, seats) (A)"), s)
    }

    func testNoPointsOrNoSegmentsMeanNoSection() {
        XCTAssertEqual(PointsToCover.section(points: [], segments: call), "")
        XCTAssertEqual(PointsToCover.section(points: ["pricing"], segments: TranscriptSegments(segments: [])), "")
    }

    func testASegmentWithoutALabelHasNoNameInTheLine() {
        let s = PointsToCover.section(points: ["pricing"], segments: TranscriptSegments(segments: [seg(5, 9, nil, "the pricing is fixed")]))
        XCTAssertTrue(s.contains("- Matched: pricing (00:05; pricing)\n"), s)
    }

    func testTimeIsFromOneHourAndBadTimesAreDropped() {
        let segs = TranscriptSegments(segments: [seg(.nan, 1, "A", "pricing"), seg(3_725, 3_730, "A", "the pricing is fixed")])
        XCTAssertTrue(PointsToCover.section(points: ["pricing"], segments: segs).contains("(1:02:05; pricing) (A)"))
    }

    func testPointTextIsOneLineAndTheLinesAreNotTasks() {
        let s = PointsToCover.section(points: ["pricing per seat", "contract length"], segments: call)
        for line in s.components(separatedBy: "\n") {
            XCTAssertNil(ActionItems.parseLine(line), "a point line must never become an action item: \(line)")
            XCTAssertFalse(line.contains("[ ]") || line.contains("[x]"), line)
        }
        XCTAssertEqual(s.components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count, 2)
    }

    func testTheSectionDoesNotTripTheValidatorOrAddActionItemsToANote() throws {
        let note = PipelineTests.validNote + PointsToCover.section(points: ["pricing per seat", "contract length"], segments: call)
        XCTAssertEqual(SummaryValidator.validate(note), [])
        let dir = TestTemp.root.appendingPathComponent("points-actions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try note.write(to: dir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ActionItems.scan(notesDir: dir).flatMap(\.items).count, 0)
    }

    // MARK: Rename Speakers rewrites the name of the section

    func testARenameOfAHumanNameUpdatesTheSection() {
        let note = PipelineTests.validNote
            + PointsToCover.section(points: ["pricing per seat", "renewal notice period"], segments: call)
        let renamed = SpeakerRename.rewriteNote(note, mapping: ["Marc": "Marc Riera"])
        XCTAssertTrue(renamed.contains("- Matched: pricing per seat (00:12; pricing, seat) (Marc Riera)"), renamed)
        XCTAssertTrue(renamed.contains("(Anna)"), "another speaker is left alone")
        XCTAssertEqual(renamed.components(separatedBy: "(Marc Riera)").count, 2)
        // Twice: the name already renamed is not doubled.
        XCTAssertEqual(SpeakerRename.rewriteNote(renamed, mapping: ["Marc": "Marc Riera"]), renamed)
    }

    func testARenameOfADiariserLabelUpdatesTheSection() {
        let segs = TranscriptSegments(segments: [seg(14, 40, "SPEAKER_01", "Of course, the pricing was per seat.")])
        let note = PipelineTests.validNote + PointsToCover.section(points: ["pricing per seat"], segments: segs)
        XCTAssertTrue(note.contains("(SPEAKER_01)"))
        let renamed = SpeakerRename.rewriteNote(note, mapping: ["SPEAKER_01": "Pere Puig"])
        XCTAssertTrue(renamed.contains("- Matched: pricing per seat (00:14; pricing, seat) (Pere Puig)"), renamed)
        XCTAssertFalse(renamed.contains("SPEAKER_01"))
    }

    func testAPointThatNamesAPersonIsNotRenamed() {
        let note = PipelineTests.validNote + PointsToCover.section(points: ["ask Marc about pricing"], segments: call)
        let renamed = SpeakerRename.rewriteNote(note, mapping: ["Marc": "Marc Riera"])
        XCTAssertTrue(renamed.contains("- Not matched: ask Marc about pricing"), renamed)   // "marc" was never said; the prose is not renamed
        XCTAssertFalse(renamed.contains("Marc Riera about"))
    }

    // MARK: Cost

    func testAThreeHourTranscriptWithManyUnmatchedPointsCostsMilliseconds() {
        // 8 000 distinct 5-9 letter words, 3 000 segments, 12 points none of which can be matched.
        func word(_ n: Int) -> String {
            var x = n, s = ""
            repeat { s.append(Character(UnicodeScalar(97 + UInt8(x % 26)))); x /= 26 } while x > 0
            return "qz" + s + "kv"
        }
        let segments = (0..<3_000).map { i -> Seg in
            let text = (0..<30).map { word((i * 30 + $0) % 8_000) }.joined(separator: " ")
            return seg(Double(i) * 3.6, Double(i) * 3.6 + 3, i % 2 == 0 ? "Anna" : "Marc", text)
        }
        let transcript = TranscriptSegments(segments: segments)
        let points = (0..<12).map { "zzzzz\($0) yyyyy\($0) xxxxxx\($0) wwwwww\($0) vvvvv" }.map { $0.replacingOccurrences(of: "0", with: "a") }
            .map { String($0.map { $0.isNumber ? "k" : $0 }) }
        let start = Date()
        let section = PointsToCover.section(points: points, segments: transcript)
        let seconds = Date().timeIntervalSince(start)
        XCTAssertLessThan(seconds, 1, "took \(seconds) s")
        XCTAssertEqual(section.components(separatedBy: "- Not matched:").count - 1, 12)
        var tracker = PointsTracker(points: points)
        let live = Date()
        for s in segments { tracker.add(LiveTranscriptLine(start: s.start, end: s.end, text: s.text, side: .them)) }
        XCTAssertLessThan(Date().timeIntervalSince(live), 1)
        XCTAssertEqual(tracker.heardCount, 0)
    }

    // MARK: Robustness (seeded)

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testRandomInputNeverCrashesAndTheTrackerAgreesWithTheMatch() {
        var rng = SplitMix(state: 0xB01D_7011)
        let vocab = ["pricing", "price", "renewal", "date", "seats", "20", "200", "preu", "preus", "presupuesto", "presupuestos",
                     "the", "and", "què", "això", "el", "contract", "—", "…", "q3", "[ ]", "- [ ]", "l·l", "a", "ok", "NDA", "nda", "time", "timeline"]
        var ticked = 0
        for _ in 0..<400 {
            let typed = (0..<Int.random(in: 0...16, using: &rng)).map { _ -> String in
                let body = (0..<Int.random(in: 0...6, using: &rng)).map { _ in vocab.randomElement(using: &rng)! }.joined(separator: " ")
                let marker = ["[ ] ", "- [ ] ", "", "[x] ", "  * [ ]  "].randomElement(using: &rng)!
                return marker + body + (Int.random(in: 0..<30, using: &rng) == 0 ? String(repeating: "x", count: 5_000) : "")
            }
            let points = PointsToCover.parse(typed)
            XCTAssertLessThanOrEqual(points.count, PointsToCover.maxPoints)
            XCTAssertTrue(points.allSatisfy { $0.count <= PointsToCover.maxPointCharacters && !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespaces) })
            var tracker = PointsTracker(points: points)
            var spoken: [String] = []
            for _ in 0..<Int.random(in: 0...12, using: &rng) {
                let text = (0..<Int.random(in: 0...10, using: &rng)).map { _ in vocab.randomElement(using: &rng)! }.joined(separator: " ")
                spoken.append(text)
                let start = Bool.random(using: &rng) ? Double.random(in: 0...100, using: &rng) : .nan
                tracker.add(LiveTranscriptLine(start: start, end: start, text: text, side: .them))
            }
            let all = spoken.joined(separator: " ")
            for entry in tracker.ordered {
                XCTAssertEqual(entry.heard, PointsToCover.match(entry.text, text: all), entry.text)
                if entry.heard { ticked += 1 }
            }
            let segs = TranscriptSegments(segments: spoken.enumerated().map { seg(Double($0.offset), Double($0.offset) + 1, "A", $0.element) })
            let section = PointsToCover.section(points: points, segments: segs)
            XCTAssertEqual(section.isEmpty, points.isEmpty || spoken.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        }
        XCTAssertGreaterThan(ticked, 30, "the generator must tick points, or the property proves nothing")
    }
}
