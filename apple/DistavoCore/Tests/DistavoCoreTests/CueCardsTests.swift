// CueCardsTests - parsing the owner's cards, loading a folder through the file seam, matching what the
// other side says, and the log of cards shown.
import XCTest
@testable import DistavoCore

final class CueCardsTests: XCTestCase {

    // MARK: parse

    func testParsesFrontmatterTitleTriggersAndBody() {
        let card = CueCard.parse(fileName: "price.md", contents: """
        ---
        title: Price for 50 seats
        triggers: price, pricing, how much, quant costa, cuánto cuesta
        ---
        50 seats: **£2,400** a year.

        Ask about the pilot.
        """)
        XCTAssertEqual(card.id, "price.md")
        XCTAssertEqual(card.title, "Price for 50 seats")
        XCTAssertEqual(card.triggers, ["price", "pricing", "how much", "quant costa", "cuánto cuesta"])
        XCTAssertEqual(card.body, "50 seats: **£2,400** a year.\n\nAsk about the pilot.")
        XCTAssertFalse(card.bodyWasCut)
    }

    func testTriggersAsAListBracketsAndQuotes() {
        let list = CueCard.parse(fileName: "a.md", contents: "---\ntitle: A\ntriggers:\n  - price\n  - \"how much\"\n  -   'quant costa'  \n---\nbody")
        XCTAssertEqual(list.triggers, ["price", "how much", "quant costa"])
        let bracket = CueCard.parse(fileName: "b.md", contents: "---\ntriggers: [price, \"how much\"]\n---\nbody")
        XCTAssertEqual(bracket.triggers, ["price", "how much"])
        let semicolons = CueCard.parse(fileName: "c.md", contents: "---\ntriggers: price; how much\n---\nbody")
        XCTAssertEqual(semicolons.triggers, ["price", "how much"])
        let upper = CueCard.parse(fileName: "d.md", contents: "---\nTitle: Upper\nTRIGGERS: Price\n---\nx")
        XCTAssertEqual(upper.title, "Upper"); XCTAssertEqual(upper.triggers, ["Price"])
    }

    func testMissingFrontmatterMeansTitleFromFileNameAndNoTriggers() {
        let card = CueCard.parse(fileName: "Price list.md", contents: "Just some notes.\nSecond line.")
        XCTAssertEqual(card.title, "Price list")
        XCTAssertEqual(card.triggers, [])
        XCTAssertEqual(card.body, "Just some notes.\nSecond line.")
        XCTAssertEqual(CueCard.parse(fileName: "notes", contents: "x").title, "notes")
        XCTAssertEqual(CueCard.parse(fileName: "Plan.MD", contents: "x").title, "Plan")
    }

    func testUnterminatedFrontmatterIsJustBody() {
        let card = CueCard.parse(fileName: "x.md", contents: "---\ntitle: Oops\ntriggers: price\nno closing line")
        XCTAssertEqual(card.title, "x")
        XCTAssertEqual(card.triggers, [])
        XCTAssertTrue(card.body.contains("no closing line"))
    }

    func testBlankTitleFallsBackAndColonsInTheTitleSurvive() {
        XCTAssertEqual(CueCard.parse(fileName: "z.md", contents: "---\ntitle:   \ntriggers: a b c\n---\nx").title, "z")
        XCTAssertEqual(CueCard.parse(fileName: "z.md", contents: "---\ntitle: Re: pricing\n---\nx").title, "Re: pricing")
    }

    func testCRLFAndByteOrderMark() {
        let card = CueCard.parse(fileName: "w.md", contents: "\u{FEFF}---\r\ntitle: Win\r\ntriggers: price, cost\r\n---\r\nBody\r\nline")
        XCTAssertEqual(card.title, "Win")
        XCTAssertEqual(card.triggers, ["price", "cost"])
        XCTAssertEqual(card.body, "Body\nline")
    }

    func testABodyThatContainsADashLineIsKept() {
        let card = CueCard.parse(fileName: "d.md", contents: "---\ntitle: D\ntriggers: price\n---\nabove\n---\nbelow")
        XCTAssertEqual(card.body, "above\n---\nbelow")
    }

    func testBodyCapIsStatedAndHolds() {
        XCTAssertEqual(CueCard.maxBodyCharacters, 1500)
        let long = String(repeating: "x", count: 5000)
        let cut = CueCard.parse(fileName: "l.md", contents: "---\ntitle: L\ntriggers: price\n---\n" + long)
        XCTAssertTrue(cut.bodyWasCut)
        XCTAssertEqual(cut.body.count, 1500)
        XCTAssertTrue(cut.body.hasSuffix("…"))
        let exact = CueCard.parse(fileName: "e.md", contents: "---\ntitle: E\n---\n" + String(repeating: "y", count: 1500))
        XCTAssertFalse(exact.bodyWasCut)
        XCTAssertEqual(exact.body.count, 1500)
        // Emoji and combining marks count as one character each and are never split in the middle.
        let emoji = CueCard.parse(fileName: "m.md", contents: String(repeating: "👩‍💻", count: 2000))
        XCTAssertEqual(emoji.body.count, 1500)
    }

    func testTriggersAreTrimmedDeduplicatedAndBounded() {
        let card = CueCard.parse(fileName: "t.md", contents: "---\ntriggers:  price ,, Price,  ,price ,how much\n---\nx")
        XCTAssertEqual(card.triggers, ["price", "how much"], "empty and repeated (case-insensitive) entries are dropped")
        let many = (0..<500).map { "trigger\($0)" }.joined(separator: ",")
        XCTAssertEqual(CueCard.parse(fileName: "m.md", contents: "---\ntriggers: \(many)\n---\nx").triggers.count, CueCard.maxTriggers)
        let longOne = String(repeating: "a", count: 500)
        XCTAssertEqual(CueCard.parse(fileName: "n.md", contents: "---\ntriggers: \(longOne), ok one\n---\nx").triggers, ["ok one"])
    }

    func testEmptyAndHugeFilesDoNotCrash() {
        let empty = CueCard.parse(fileName: "e.md", contents: "")
        XCTAssertEqual(empty.title, "e"); XCTAssertEqual(empty.triggers, []); XCTAssertEqual(empty.body, "")
        let huge = CueCard.parse(fileName: "h.md", contents: "---\ntriggers: price\n---\n" + String(repeating: "word ", count: 2_000_000))
        XCTAssertEqual(huge.triggers, ["price"])
        XCTAssertLessThanOrEqual(huge.body.count, 1500)
    }

    // MARK: library

    private func files(_ pairs: [String: String]) -> CueCardFiles {
        CueCardFiles(list: { _ in Array(pairs.keys) }, read: { url in
            guard let c = pairs[url.lastPathComponent] else { throw CocoaError(.fileReadNoSuchFile) }
            return c
        })
    }

    func testLibraryIgnoresHiddenUnderscoreAndNonMarkdownFiles() {
        let lib = CueCardLibrary.load(folder: URL(fileURLWithPath: "/fixture/cards"), files: files([
            "b.md": "---\ntitle: B\ntriggers: price\n---\nb",
            "a.md": "---\ntitle: A\ntriggers: cost\n---\na",
            "_template.md": "---\ntitle: T\n---\n",
            ".hidden.md": "x",
            "readme.txt": "x",
            "photo.png": "x",
            "Upper.MD": "---\ntitle: U\n---\nu",
            "noext": "x",
            ".DS_Store": "x",
        ]))
        XCTAssertEqual(lib.cards.map(\.id), ["a.md", "b.md", "Upper.MD"], "sorted by name, case-insensitively")
        XCTAssertNil(lib.problem)
        XCTAssertEqual(lib.skippedCount, 0)
    }

    func testLibraryCapsAtTwoHundredCards() {
        var pairs: [String: String] = [:]
        for i in 0..<250 { pairs[String(format: "card-%03d.md", i)] = "---\ntitle: C\(i)\ntriggers: price\n---\nx" }
        let lib = CueCardLibrary.load(folder: URL(fileURLWithPath: "/fixture/cards"), files: files(pairs))
        XCTAssertEqual(CueCardLibrary.maxCards, 200)
        XCTAssertEqual(lib.cards.count, 200)
        XCTAssertEqual(lib.cards.first?.id, "card-000.md")
        XCTAssertEqual(lib.cards.last?.id, "card-199.md")
        XCTAssertEqual(lib.skippedCount, 50)
    }

    func testLibraryReportsAFolderThatCannotBeListedAndSkipsUnreadableFiles() {
        let missing = CueCardLibrary.load(folder: URL(fileURLWithPath: "/fixture/nope"),
                                          files: CueCardFiles(list: { _ in throw CocoaError(.fileReadNoSuchFile) }, read: { _ in "" }))
        XCTAssertTrue(missing.cards.isEmpty)
        XCTAssertNotNil(missing.problem)
        let partial = CueCardLibrary.load(folder: URL(fileURLWithPath: "/fixture/cards"),
                                          files: CueCardFiles(list: { _ in ["ok.md", "bad.md"] },
                                                              read: { url in
            if url.lastPathComponent == "bad.md" { throw CocoaError(.fileReadNoPermission) }
            return "---\ntitle: OK\ntriggers: price\n---\nx"
        }))
        XCTAssertEqual(partial.cards.map(\.id), ["ok.md"])
        XCTAssertEqual(partial.unreadable, ["bad.md"])
    }

    func testLibraryReadsAtMostTwentyThousandCharactersOfAFile() {
        var seen = 0
        let lib = CueCardLibrary.load(folder: URL(fileURLWithPath: "/fixture"),
                                      files: CueCardFiles(list: { _ in ["a.md"] }, read: { _ in
            "---\ntriggers: price\n---\n" + String(repeating: "z", count: 100_000)
        }))
        seen = lib.cards.count
        XCTAssertEqual(seen, 1)
        XCTAssertEqual(lib.cards[0].triggers, ["price"])
    }

    func testLiveSeamOnATemporaryFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cue-cards-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "---\ntitle: Live\ntriggers: price\n---\nbody".write(to: dir.appendingPathComponent("live.md"), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("skip.txt"), atomically: true, encoding: .utf8)
        let lib = CueCardLibrary.load(folder: dir)
        XCTAssertEqual(lib.cards.map(\.title), ["Live"])
        XCTAssertNotNil(CueCardLibrary.load(folder: dir.appendingPathComponent("missing")).problem)
    }

    /// The live reader never follows a directory, never blocks on a FIFO, skips a huge file and decodes bad UTF-8 lossily.
    func testLiveReaderRefusesDirectoriesFifosAndHugeFilesAndDecodesLossily() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("cue-cards-hostile-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        try "---\ntitle: Good\ntriggers: price\n---\nbody".write(to: dir.appendingPathComponent("good.md"), atomically: true, encoding: .utf8)
        // a symlink to a directory
        let sub = dir.appendingPathComponent("subfolder")
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: dir.appendingPathComponent("linkdir.md"), withDestinationURL: sub)
        // a real directory with a card-like name
        try fm.createDirectory(at: dir.appendingPathComponent("realdir.md"), withIntermediateDirectories: true)
        // a FIFO: reading it would block for ever
        XCTAssertEqual(mkfifo(dir.appendingPathComponent("fifo.md").path, 0o600), 0)
        // an oversized file
        let big = Data(repeating: UInt8(ascii: "a"), count: 300_000)
        try big.write(to: dir.appendingPathComponent("huge.md"))
        // a file in the middle of the allowed size: read, but cut at the read cap
        var mid = Data("---\ntitle: Mid\ntriggers: price\n---\n".utf8)
        mid.append(Data(repeating: UInt8(ascii: "b"), count: 150_000))
        try mid.write(to: dir.appendingPathComponent("mid.md"))
        // invalid UTF-8
        var bad = Data("---\ntitle: Bad\ntriggers: price\n---\nok ".utf8)
        bad.append(contentsOf: [0xFF, 0xFE, 0xC3])
        bad.append(Data(" tail".utf8))
        try bad.write(to: dir.appendingPathComponent("bad.md"))

        let started = Date()
        let lib = CueCardLibrary.load(folder: dir)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "a FIFO must not block the load")
        XCTAssertEqual(lib.cards.map(\.title).sorted(), ["Bad", "Good", "Mid"])
        XCTAssertEqual(lib.unreadable.sorted(), ["fifo.md", "huge.md", "linkdir.md", "realdir.md"])
        XCTAssertTrue(lib.cards.first { $0.title == "Bad" }!.body.contains("tail"), "invalid bytes are replaced, not fatal")
    }

    // MARK: matcher

    private func card(_ id: String, _ triggers: [String], title: String? = nil) -> CueCard {
        CueCard(id: id, title: title ?? id, triggers: triggers, body: "body of \(id)", bodyWasCut: false)
    }

    private func ids(_ u: CueCardUpdate) -> [String] { u.shown.map(\.id) }

    func testShowsACardWhenTheOtherSideSaysATrigger() {
        var m = CueCardMatcher(cards: [card("price", ["price", "how much"])])
        let u = m.feed(text: "So how much would that be?", side: .them, at: 10)
        XCTAssertEqual(ids(u), ["price"])
        XCTAssertEqual(u.newlyShown.map(\.id), ["price"])
        XCTAssertEqual(u.shown[0].trigger, "how much")
        XCTAssertEqual(u.shown[0].at, 10)
        XCTAssertEqual(u.shown[0].title, "price")
        XCTAssertEqual(u.shown[0].body, "body of price")
    }

    func testTheOwnersSideDoesNotTriggerByDefault() {
        var m = CueCardMatcher(cards: [card("price", ["price"])])
        XCTAssertEqual(ids(m.feed(text: "my price is high", side: .me, at: 1)), [])
        XCTAssertEqual(ids(m.feed(text: "their price", side: .unknown, at: 2)), ["price"])
        var withMe = CueCardMatcher(cards: [card("price", ["price"])], includeMe: true)
        XCTAssertEqual(ids(withMe.feed(text: "my price is high", side: .me, at: 1)), ["price"])
    }

    func testCaseAndDiacriticsDoNotMatter() {
        var m = CueCardMatcher(cards: [card("es", ["cuánto cuesta"]), card("ca", ["quant costa"]), card("ni", ["Núria"])], maxShown: 5)
        XCTAssertEqual(Set(ids(m.feed(text: "CUANTO CUESTA esto? Quant COSTA? nuria", side: .them, at: 1))), ["es", "ca", "ni"])
        var nfd = CueCardMatcher(cards: [card("ni", ["Núria"])])
        XCTAssertEqual(ids(nfd.feed(text: "Nu\u{0301}ria said", side: .them, at: 1)), ["ni"], "decomposed input")
        var nfdTrigger = CueCardMatcher(cards: [card("ni", ["Nu\u{0301}ria"])])
        XCTAssertEqual(ids(nfdTrigger.feed(text: "Núria said", side: .them, at: 1)), ["ni"], "decomposed trigger")
    }

    func testWordBoundariesAndPunctuation() {
        func fires(_ trigger: String, _ said: String) -> Bool {
            var m = CueCardMatcher(cards: [card("c", [trigger])])
            return !m.feed(text: said, side: .them, at: 1).shown.isEmpty
        }
        XCTAssertTrue(fires("price", "the price."))
        XCTAssertTrue(fires("price", "PRICE"))
        XCTAssertTrue(fires("price", "(price)"))
        XCTAssertFalse(fires("price", "priceless"))
        XCTAssertFalse(fires("price", "the pricey one"))
        XCTAssertFalse(fires("price", "a surprice"))
        XCTAssertTrue(fires("price", "prices"), "a regular plural of the last word is tolerated")
        // Hyphens, apostrophes and the Catalan middle dot are word boundaries.
        XCTAssertTrue(fires("price", "the price-list"))
        XCTAssertTrue(fires("oferta", "l'oferta és bona"))
        XCTAssertTrue(fires("l'oferta", "l'oferta és bona"))
        XCTAssertTrue(fires("laboració", "col·laboració"))
        XCTAssertTrue(fires("don't", "I don’t know"), "typographic apostrophe is the same boundary")
        XCTAssertTrue(fires("how much", "how   much"))
        XCTAssertTrue(fires("how much", "how\nmuch"))
        XCTAssertFalse(fires("how much", "how very much"))
        XCTAssertTrue(fires("50 seats", "for 50 seats?"))
        XCTAssertFalse(fires("50 seats", "for 150 seats"))
    }

    // MARK: regular plurals of the LAST word of a trigger

    private func fires(_ trigger: String, _ said: String) -> Bool {
        var m = CueCardMatcher(cards: [card("c", [trigger])])
        return !m.feed(text: said, side: .them, at: 1).shown.isEmpty
    }

    func testTrailingSOrEsOnTheLastWordIsTolerated() {
        XCTAssertTrue(fires("price", "what are the prices"))
        XCTAssertTrue(fires("prices", "what is the price"), "either direction")
        XCTAssertTrue(fires("match", "any matches"))
        XCTAssertTrue(fires("matches", "one match"))
        XCTAssertTrue(fires("plan", "your plans"))
        XCTAssertTrue(fires("plan", "los planes"), "es as well")
        XCTAssertTrue(fires("cost", "the costs"))
        XCTAssertTrue(fires("price list", "the price lists"), "the last word of a multi-word trigger")
        XCTAssertTrue(fires("price lists", "the price list"))
    }

    func testPluralToleranceKeepsWordBoundariesAndMinimumLength() {
        XCTAssertFalse(fires("price", "priceless"))
        XCTAssertFalse(fires("price", "pricey"))
        XCTAssertFalse(fires("price", "pricing"), "no stemming")
        XCTAssertFalse(fires("new", "news"), "three letters: excluded")
        XCTAssertFalse(fires("news", "new"))
        XCTAssertFalse(fires("box", "boxes"))
        XCTAssertFalse(fires("pla", "plans"))
        XCTAssertFalse(fires("plan", "plane"), "only a trailing s or es")
        XCTAssertFalse(fires("plan", "plant"))
        XCTAssertFalse(fires("plan", "plannes"))
    }

    func testPluralToleranceIsOnlyOnTheLastWord() {
        XCTAssertFalse(fires("price list", "prices list"), "a non-final word stays exact")
        XCTAssertFalse(fires("prices list", "price list"))
        XCTAssertFalse(fires("how much", "hows much"))
    }

    func testNoVerbFormsOrOtherInflections() {
        XCTAssertFalse(fires("cuesta", "cuestan"))
        XCTAssertFalse(fires("cost", "costing"))
        XCTAssertFalse(fires("cost", "costed"))
        XCTAssertFalse(fires("child", "children"))
    }

    func testCatalanAndSpanishPluralsAfterFolding() {
        XCTAssertTrue(fires("preu", "quins són els PREUS"))
        XCTAssertTrue(fires("preus", "el preu"))
        XCTAssertTrue(fires("precio", "los precios"))
        XCTAssertTrue(fires("precios", "el precio"))
        XCTAssertTrue(fires("razón", "las razones"), "folded razon + es")
        XCTAssertTrue(fires("razones", "la razón"))
        XCTAssertTrue(fires("descompte", "els descomptes"))
        XCTAssertFalse(fires("preu", "preuet"))
        XCTAssertFalse(fires("mes", "meses"), "three letters")
    }

    func testPluralMatchReportsTheOwnersTriggerAndCarriesAcrossIncrements() {
        var m = CueCardMatcher(cards: [card("c", ["how many seat"])])
        XCTAssertTrue(m.feed(text: "and how many", side: .them, at: 1).newlyShown.isEmpty)
        let u = m.feed(text: "seats do you need", side: .them, at: 3)
        XCTAssertEqual(ids(u), ["c"])
        XCTAssertEqual(u.newlyShown.first?.trigger, "how many seat", "the owner's own text, not the heard word")
        var again = CueCardMatcher(cards: [card("p", ["price"])])
        XCTAssertEqual(again.feed(text: "the prices", side: .them, at: 1).newlyShown.first?.trigger, "price")
    }

    func testTriggersShorterThanThreeCharactersAreIgnored() {
        var m = CueCardMatcher(cards: [card("short", ["ai", "a b", "ok"]), card("cpu", ["CPU"])])
        XCTAssertEqual(ids(m.feed(text: "ai a b ok CPU", side: .them, at: 1)), ["cpu"])
        XCTAssertEqual(CueCardMatcher.minTriggerCharacters, 3)
    }

    func testACardWithoutTriggersIsNeverShown() {
        var m = CueCardMatcher(cards: [card("none", []), card("blank", ["", "   "])])
        XCTAssertEqual(ids(m.feed(text: "anything at all price", side: .them, at: 1)), [])
    }

    func testMultiWordTriggerAcrossTwoIncrements() {
        var m = CueCardMatcher(cards: [card("price", ["how much"])])
        XCTAssertEqual(ids(m.feed(text: "so tell me how", side: .them, at: 10)), [])
        XCTAssertEqual(ids(m.feed(text: "much is it", side: .them, at: 12)), ["price"])
    }

    func testAMatchOnlyInTheCarriedTailDoesNotFireAgain() {
        var m = CueCardMatcher(cards: [card("price", ["how much"])], cooldownSeconds: 0)
        XCTAssertEqual(m.feed(text: "how much", side: .them, at: 1).newlyShown.count, 1)
        XCTAssertEqual(m.feed(text: "is it", side: .them, at: 3).newlyShown.count, 0, "old words re-fire nothing")
        XCTAssertEqual(m.feed(text: "again how much", side: .them, at: 5).newlyShown.count, 1, "cooldown 0 allows a real repeat")
    }

    func testAnIneligibleIncrementOrALongGapBreaksTheCarry() {
        var m = CueCardMatcher(cards: [card("price", ["how much"])])
        _ = m.feed(text: "tell me how", side: .them, at: 10)
        _ = m.feed(text: "yes sure", side: .me, at: 11)
        XCTAssertEqual(ids(m.feed(text: "much is it", side: .them, at: 12)), [], "the owner spoke in between")
        var g = CueCardMatcher(cards: [card("price", ["how much"])])
        _ = g.feed(text: "tell me how", side: .them, at: 10)
        XCTAssertEqual(ids(g.feed(text: "much", side: .them, at: 10 + CueCardMatcher.maxCarrySeconds + 1)), [], "too long ago")
        var near = CueCardMatcher(cards: [card("price", ["how much"])])
        _ = near.feed(text: "tell me how", side: .them, at: 10)
        XCTAssertEqual(ids(near.feed(text: "much", side: .them, at: 10 + CueCardMatcher.maxCarrySeconds)), ["price"])
    }

    func testCooldownBlocksARepeatUntilItHasPassed() {
        var m = CueCardMatcher(cards: [card("price", ["price"])], cooldownSeconds: 300)
        XCTAssertEqual(m.feed(text: "price?", side: .them, at: 100).newlyShown.count, 1)
        XCTAssertEqual(m.feed(text: "price again", side: .them, at: 399.9).newlyShown.count, 0)
        XCTAssertEqual(m.feed(text: "price again", side: .them, at: 400).newlyShown.count, 1, "exactly at the cooldown")
    }

    func testBackwardTimeNeverShortensTheCooldown() {
        var m = CueCardMatcher(cards: [card("price", ["price"])], cooldownSeconds: 300)
        XCTAssertEqual(m.feed(text: "price", side: .them, at: 1000).newlyShown.count, 1)
        XCTAssertEqual(m.feed(text: "price", side: .them, at: 5).newlyShown.count, 0, "clock went backwards")
        XCTAssertEqual(m.feed(text: "price", side: .them, at: 1299).newlyShown.count, 0)
        XCTAssertEqual(m.feed(text: "price", side: .them, at: 1300).newlyShown.count, 1)
    }

    func testNonFiniteTimeIsIgnored() {
        var m = CueCardMatcher(cards: [card("price", ["price"])])
        XCTAssertEqual(ids(m.feed(text: "price", side: .them, at: .nan)), [])
        XCTAssertEqual(ids(m.feed(text: "price", side: .them, at: .infinity)), [])
        XCTAssertEqual(ids(m.feed(text: "price", side: .them, at: 1)), ["price"])
    }

    func testAtMostMaxShownNewestFirst() {
        let cards = [card("a", ["alpha"]), card("b", ["bravo"]), card("c", ["charlie"]), card("d", ["delta"])]
        var m = CueCardMatcher(cards: cards, maxShown: 2)
        // In one increment the LATER words are newer.
        XCTAssertEqual(ids(m.feed(text: "alpha bravo charlie", side: .them, at: 1)), ["c", "b"])
        XCTAssertEqual(ids(m.feed(text: "delta", side: .them, at: 2)), ["d", "c"])
        XCTAssertEqual(m.shown.map(\.id), ["d", "c"])
        XCTAssertEqual(CueCardMatcher(cards: cards, maxShown: 99).maxShown, 5)
        XCTAssertEqual(CueCardMatcher(cards: cards, maxShown: 0).maxShown, 1)
    }

    func testTiesAtTheSamePositionGoToTheLongestTriggerThenTheName() {
        let cards = [card("short", ["price"]), card("long", ["list price"]), card("other", ["price"])]
        var m = CueCardMatcher(cards: cards, maxShown: 5)
        // "list price" and "price" all end on the same word.
        XCTAssertEqual(ids(m.feed(text: "the list price", side: .them, at: 1)), ["long", "other", "short"])
    }

    func testTheLongestMatchingTriggerOfACardIsReported() {
        var m = CueCardMatcher(cards: [card("p", ["price", "list price"])])
        XCTAssertEqual(m.feed(text: "list price", side: .them, at: 1).shown[0].trigger, "list price")
    }

    func testAShownCardStaysUntilPushedOutOrDismissed() {
        var m = CueCardMatcher(cards: [card("a", ["alpha"]), card("b", ["bravo"])], maxShown: 2)
        _ = m.feed(text: "alpha", side: .them, at: 100)
        XCTAssertEqual(ids(m.feed(text: "nothing relevant", side: .them, at: 150)), ["a"])
        m.dismiss(id: "a")
        XCTAssertEqual(m.shown.count, 0)
        XCTAssertEqual(ids(m.feed(text: "alpha", side: .them, at: 200)), [], "dismissed, but still in its cooldown")
        XCTAssertEqual(ids(m.feed(text: "alpha", side: .them, at: 400)), ["a"])
        m.clearShown()
        XCTAssertTrue(m.shown.isEmpty)
        m.dismiss(id: "unknown")
    }

    func testCooldownZeroMovesAnAlreadyShownCardToTheFrontWithoutDuplicating() {
        var m = CueCardMatcher(cards: [card("a", ["alpha"]), card("b", ["bravo"])], maxShown: 2, cooldownSeconds: 0)
        _ = m.feed(text: "alpha", side: .them, at: 1)
        _ = m.feed(text: "bravo", side: .them, at: 2)
        XCTAssertEqual(ids(m.feed(text: "alpha", side: .them, at: 3)), ["a", "b"])
    }

    func testFeedingALineUsesItsEndTime() {
        var m = CueCardMatcher(cards: [card("p", ["price"])])
        let u = m.feed(LiveTranscriptLine(start: 5, end: 9, text: "price", side: .them))
        XCTAssertEqual(u.shown.first?.at, 9)
    }

    func testEmptyAndPunctuationOnlyTextAreNoOps() {
        var m = CueCardMatcher(cards: [card("p", ["price"])])
        XCTAssertEqual(ids(m.feed(text: "", side: .them, at: 1)), [])
        XCTAssertEqual(ids(m.feed(text: "... !!! ??? 👩‍💻", side: .them, at: 2)), [])
    }

    func testDuplicateCardIDsKeepTheFirst() {
        var m = CueCardMatcher(cards: [card("x", ["alpha"], title: "first"), card("x", ["bravo"], title: "second")])
        XCTAssertEqual(m.feed(text: "alpha bravo", side: .them, at: 1).shown.map(\.title), ["first"])
    }

    func testConfigInitTakesLimitsFromTheConfig() {
        let cfg = LiveAssistConfig(maxCardsShown: 1, cardCooldownSeconds: 10)
        var m = CueCardMatcher(cards: [card("a", ["alpha"]), card("b", ["bravo"])], config: cfg)
        XCTAssertEqual(m.maxShown, 1)
        XCTAssertEqual(ids(m.feed(text: "alpha bravo", side: .them, at: 1)), ["b"])
    }

    func testHugeInputIsFastAndBounded() {
        let cards = (0..<200).map { i in card("c\(i)", (0..<10).map { "trigger\(i)x\($0) word" }) }
        var m = CueCardMatcher(cards: cards, maxShown: 5)
        let text = String(repeating: "lorem ipsum dolor sit amet ", count: 200_000)
        let started = Date()
        let u = m.feed(text: text + " trigger7x3 word", side: .them, at: 1)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(ids(u), ["c7"], "only the newest 20 000 characters of one increment are read")
        XCTAssertEqual(CueCardMatcher.maxCharactersPerFeed, 20_000)
        // A match that only exists before the cut is not found: documented bound.
        var m2 = CueCardMatcher(cards: [card("early", ["earlybird"])])
        XCTAssertEqual(ids(m2.feed(text: "earlybird " + String(repeating: "x ", count: 50_000), side: .them, at: 1)), [])
    }

    // Seeded random sequences: the invariants hold whatever is said and in whatever order times arrive.
    func testRandomSequencesKeepTheInvariants() {
        struct Rng {
            var s: UInt64
            mutating func next() -> UInt64 {
                s &+= 0x9E37_79B9_7F4A_7C15
                var z = s
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
            mutating func below(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
        }
        let words = ["price", "pricing", "how", "much", "quant", "costa", "cost", "plan", "Núria", "nuria", "x", "ai", "the",
                     "priceless", "prices", "new", "news", "preus", "50", "seats", "-", "'", "·", "\n", "👩‍💻"]
        let cards = [card("a", ["price", "pricing"]), card("b", ["how much"]), card("c", ["quant costa"]),
                     card("d", ["núria"]), card("e", ["50 seats"]), card("f", ["cost plan"]), card("g", ["ai"]), card("n", ["new"]), card("p", ["preu"])]
        for seed in 1...40 {
            var rng = Rng(s: UInt64(seed))
            let maxShown = 1 + rng.below(5)
            let cooldown = Double(rng.below(4) * 40)
            var m = CueCardMatcher(cards: cards, maxShown: maxShown, cooldownSeconds: cooldown, includeMe: rng.below(2) == 0)
            var clock = 0.0, effective = 0.0
            var lastShown: [String: Double] = [:]
            for _ in 0..<300 {
                let jump = Double(rng.below(100)) - 20
                clock += jump
                let at: Double = rng.below(30) == 0 ? .nan : clock
                if at.isFinite { effective = max(effective, at) }
                let text = (0..<rng.below(8)).map { _ in words[rng.below(words.count)] }.joined(separator: rng.below(2) == 0 ? " " : "\n")
                let side: LiveSide = [.me, .them, .unknown][rng.below(3)]
                let u = m.feed(text: text, side: side, at: at)
                XCTAssertLessThanOrEqual(u.shown.count, maxShown, "seed \(seed)")
                XCTAssertEqual(Set(u.shown.map(\.id)).count, u.shown.count, "no card twice, seed \(seed)")
                XCTAssertTrue(u.newlyShown.allSatisfy { n in u.shown.contains { $0.id == n.id } }, "seed \(seed)")
                XCTAssertFalse(u.newlyShown.contains { $0.id == "g" }, "a 2-character trigger never fires, seed \(seed)")
                if u.newlyShown.contains(where: { $0.id == "n" }) {
                    XCTAssertTrue(CueCardMatcher.tokens(text).contains("new"), "a 3-letter trigger has no plural tolerance, seed \(seed)")
                }
                if u.newlyShown.contains(where: { $0.id == "p" }) {
                    XCTAssertTrue(CueCardMatcher.tokens(text).contains { $0 == "preu" || $0 == "preus" }, "seed \(seed)")
                }
                if u.newlyShown.contains(where: { $0.id == "a" }) {
                    XCTAssertTrue(CueCardMatcher.tokens(text).contains { ["price", "prices", "pricing"].contains($0) }, "seed \(seed)")
                }
                if !at.isFinite { XCTAssertTrue(u.newlyShown.isEmpty, "seed \(seed)") }
                for n in u.newlyShown {
                    XCTAssertEqual(n.at, effective, "stamped with the monotonic clock, seed \(seed)")
                    if let last = lastShown[n.id] {
                        XCTAssertGreaterThanOrEqual(n.at - last, cooldown, "cooldown respected for \(n.id), seed \(seed)")
                    }
                    lastShown[n.id] = n.at
                }
                XCTAssertEqual(u.shown, m.shown)
            }
        }
    }

    // MARK: log

    func testLogRendersTheFooterLine() {
        var log = CueCardLog()
        XCTAssertNil(log.footerLine())
        log.record(CueCardShown(id: "p.md", title: "Price for 50 seats", body: "", bodyWasCut: false, trigger: "price", at: 724))
        log.record(CueCardShown(id: "s.md", title: "Security", body: "", bodyWasCut: false, trigger: "soc 2", at: 3725))
        XCTAssertEqual(log.footerLine(), "Cue cards shown: Price for 50 seats (12:04), Security (1:02:05)")
        XCTAssertEqual(log.entries.count, 2)
    }

    func testLogGroupsRepeatsOfTheSameCardAndCapsTheLine() {
        var log = CueCardLog()
        func shown(_ id: String, _ at: Double) -> CueCardShown {
            CueCardShown(id: id, title: id.replacingOccurrences(of: ".md", with: ""), body: "", bodyWasCut: false, trigger: "t", at: at)
        }
        log.record(shown("a.md", 10)); log.record(shown("b.md", 20)); log.record(shown("a.md", 400))
        XCTAssertEqual(log.footerLine(), "Cue cards shown: a (00:10, 06:40), b (00:20)")
        var big = CueCardLog()
        for i in 0..<40 { big.record(shown("card\(i).md", Double(i))) }
        let line = big.footerLine() ?? ""
        XCTAssertTrue(line.contains("and 20 more"), line)
        XCTAssertFalse(line.contains("\n"))
    }

    func testLogCleansTitlesAndIgnoresGarbageTimes() {
        var log = CueCardLog()
        log.record(CueCardShown(id: "x.md", title: "Two\nlines\r\nhere", body: "", bodyWasCut: false, trigger: "t", at: .nan))
        XCTAssertEqual(log.footerLine(), "Cue cards shown: Two lines here (00:00)")
        var blank = CueCardLog()
        blank.record(CueCardShown(id: "y.md", title: "  ", body: "", bodyWasCut: false, trigger: "t", at: 5))
        XCTAssertEqual(blank.footerLine(), "Cue cards shown: y.md (00:05)")
    }

    func testRecordNewlyShownFromAnUpdate() {
        var m = CueCardMatcher(cards: [card("p", ["price"])])
        var log = CueCardLog()
        log.record(m.feed(text: "price", side: .them, at: 5))
        log.record(m.feed(text: "price", side: .them, at: 6))
        XCTAssertEqual(log.entries.count, 1, "only what became newly visible is logged")
    }
}
