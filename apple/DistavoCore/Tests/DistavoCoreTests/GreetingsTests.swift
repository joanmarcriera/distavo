import XCTest
@testable import DistavoCore

final class GreetingsTests: XCTestCase {
    private func talk(_ turns: (Int, String)...) -> String {
        turns.map { "[SPEAKER_0\($0.0)]\n\($0.1)\n" }.joined(separator: "\n")
    }

    func testTheOneGreetedIsTheOther() {
        let block = Greetings.promptBlock(talk((0, "Good morning, Daniel. Today I'd like to go through the shops."), (1, "Good morning, Nora. Yes, please.")))
        XCTAssertTrue(block.contains("- SPEAKER_00 greets Daniel, so SPEAKER_00 is not Daniel: Daniel is SPEAKER_01."))
        XCTAssertTrue(block.contains("- SPEAKER_01 greets Nora, so SPEAKER_01 is not Nora: Nora is SPEAKER_00."))
    }

    func testOtherLanguages() {
        for (said, name) in [("Bon dia, Marta. Com va?", "Marta"), ("Hola, Diego. ¿Qué tal?", "Diego"), ("Bonjour Hugo. Où en est-on ?", "Hugo"),
                             ("Guten Morgen, Jonas. Wie weit?", "Jonas"), ("Goedemorgen Bram. Hoe ging de beurs?", "Bram"), ("Olá, João!", "João")] {
            XCTAssertEqual(Greetings.greeted(in: talk((0, said), (1, "Sí."))).names.map(\.name), [name], said)
        }
    }

    func testWithMoreSpeakersOnlyWhoItIsNot() {
        let block = Greetings.promptBlock(talk((0, "Hi Ana."), (1, "Hello."), (2, "Shall we start?")))
        XCTAssertTrue(block.contains("- SPEAKER_00 greets Ana, so SPEAKER_00 is not Ana.\n"))
        XCTAssertFalse(block.contains("Ana is"))
    }

    func testTheOwnerIsTheOtherOfTwo() {
        let t = talk((0, "Bon dia, Marta. Com va?"), (1, "Bé."))
        XCTAssertTrue(Greetings.promptBlock(t, owner: "Nora").contains("- If Nora, the note owner, is one of the two, that is SPEAKER_00."))
        XCTAssertFalse(Greetings.promptBlock(t, owner: "Me").contains("the note owner"))
        XCTAssertFalse(Greetings.promptBlock(t, owner: "Marc").contains("the note owner"), "Marta may be a misheard Marc")
        XCTAssertFalse(Greetings.promptBlock(t + "\n[SPEAKER_02]\nHola.", owner: "Nora").contains("the note owner"))
    }

    func testDoubtSaysNothing() {
        for t in [talk((0, "Good morning, Daniel. Morning, Nora. Shall we start?"), (1, "Yes.")),          // both sides in one turn
                  talk((0, "Hi Ana."), (1, "Hi Ana.")),                                                      // both greet the same name
                  talk((0, "Hello everyone."), (1, "Hallo Zusammen.")),
                  talk((0, "I said hello Daniel would like the sheet."), (1, "Morning sales were good. Hello again.")),
                  talk((0, "Good morning, Daniel."))] { XCTAssertEqual(Greetings.promptBlock(t), "", t) }
    }

    func testASecondNameOrAnIntroductionSaysNothing() {
        for said in ["Hi Ana, hi Tom.", "Hi Ana, Tom.", "Guten Tag, Müller, Firma Weber.", "Guten Morgen, Leute.", "Hello, Professor.", "Hey, Siri, stop."] {
            XCTAssertEqual(Greetings.promptBlock(talk((0, said), (1, "Hello. Shall we start?")), owner: "Nora"), "", said)
        }
        XCTAssertTrue(Greetings.promptBlock(talk((0, "Hi Ana, I wanted to ask you something."), (1, "Yes."))).contains("Ana is SPEAKER_01"))
    }

    func testSomebodyGreetedLaterMayNotBeInTheCall() {
        XCTAssertEqual(Greetings.promptBlock(talk((0, "Shall we start?"), (1, "Yes."), (0, "First the shop."), (1, "Oh, hi Ana! Come in."))), "")
    }

    func testNamesOrUnknownVoicesAmongTheLabelsSayNothing() {
        XCTAssertEqual(Greetings.promptBlock("[SPEAKER_00]\nShall we start?\n\n[Nora Vidal]\nHi Ana.\n\n[SPEAKER_01]\nHello.", owner: "Marc"), "")
        XCTAssertEqual(Greetings.promptBlock("[SPEAKER_00]\nGood morning, Daniel.\n\n[SPEAKER_UNKNOWN]\nMm."), "")
    }

    func testTheKnownOwnerIsNeverContradicted() {
        let t = talk((0, "Hi Bob. How are you?"), (1, "Fine."))
        XCTAssertEqual(Greetings.promptBlock(t, owner: "Robert", ownerSpeaker: "SPEAKER_01"), "")
        XCTAssertFalse(Greetings.promptBlock(t, owner: "Robert").contains("the note owner"), "Bob is Robert")
        XCTAssertFalse(Greetings.promptBlock(t, owner: "Robert", ownerSpeaker: "SPEAKER_00").contains("the note owner"))
        XCTAssertTrue(Greetings.promptBlock(talk((0, "Hi Ana."), (1, "Hi.")), owner: "Robert", ownerSpeaker: "SPEAKER_00").contains("Ana is SPEAKER_01"))
        XCTAssertTrue(Greetings.mayBe("Marc", "Joan Marc Riera")); XCTAssertTrue(Greetings.mayBe("Pepe", "José Ruiz")); XCTAssertFalse(Greetings.mayBe("Daniel", "Nora"))
    }

    func testAPartOfALongMeetingUsesTheWholeOfIt() {
        let part = talk((0, "Hi Ana."), (1, "Hello."))
        var context = NoteContext(noteOwner: "Nora", userSpeaker: "", promptStyle: .factsFirst)
        context.pinOwnerName = true
        context.wholeTranscript = part + "\n" + talk((2, "I am here too."))
        XCTAssertFalse(context.prompt(transcript: part).contains("Ana is SPEAKER_01"))
    }

    func testOnlyWithTheNameCheck() {
        let t = talk((0, "Good morning, Daniel."), (1, "Morning."))
        func has(_ on: Bool) -> Bool {
            Prompt.build(transcript: t, noteOwner: "Nora", userSpeaker: "", style: .factsFirst, pinOwnerName: on).contains("Who is who")
        }
        XCTAssertTrue(has(true)); XCTAssertFalse(has(false))
    }

    func testAnIntroductionWithACompanyIsNoGreeting() {
        for said in ["Guten Tag, Müller, von der Firma Weber.", "Buenos días, García, de Telefónica.", "Bonjour, Dupont, de chez Renault.",
                     "Buongiorno, Rossi, della ditta Weber.", "Bom dia, Silva, da Vodafone.", "Goedemorgen, Jansen, van de gemeente.",
                     "Hi, Tom, from Acme.", "Hi, Tom. From Acme.", "Hi, Tom, here.", "Hallo, Kollege.", "Morgen Abend.", "Morgen, Dienstag."] {
            XCTAssertEqual(Greetings.promptBlock(talk((0, said), (1, "Hello. Shall we start?")), owner: "Nora"), "", said)
        }
        for said in ["Hi Ana, do you have the list?", "Hi Ana. Here is the list.", "Hi Ana. Do you have it?"] {
            XCTAssertTrue(Greetings.promptBlock(talk((0, said), (1, "Yes."))).contains("Ana is SPEAKER_01"), said)
        }
    }

    func testAnOwnerMisheardWithAnotherLetter() {
        for (said, owner) in [("Jeff", "Geoff Hill"), ("Carl", "Karl Baum"), ("Catherine", "Katherine"), ("Cristina", "Kristina"), ("Kris", "Chris"),
                              ("Jerry", "Gerry"), ("Gill", "Jill"), ("Filip", "Philip"), ("Jörg", "Georg"), ("Elena", "Hélène"), ("Ivan", "Yvan")] {
            XCTAssertTrue(Greetings.mayBe(said, owner), said); XCTAssertTrue(Greetings.mayBe(owner.components(separatedBy: " ")[0], said), said)
        }
        XCTAssertFalse(Greetings.mayBe("Carl", "Sara")); XCTAssertFalse(Greetings.mayBe("Daniel", "Nora")); XCTAssertFalse(Greetings.mayBe("Tom", "Helen"))
    }

    private let mutual: [(Int, String)] = [(0, "Bonjour Daniel. On commence ?"), (1, "Bonjour Nora. Oui."), (0, "Très bien.")]

    func testBothNamesOnlyWhenBothGreetEachOther() {
        XCTAssertEqual(Greetings.bothNames(in: talk(mutual[0], mutual[1], mutual[2])), ["SPEAKER_00": "Nora", "SPEAKER_01": "Daniel"])
        XCTAssertEqual(Greetings.bothNames(in: talk(mutual[0], (1, "Oui."))), [:])
        XCTAssertEqual(Greetings.bothNames(in: talk(mutual[0], mutual[1], (2, "Salut."))), [:])
        XCTAssertEqual(Greetings.bothNames(in: talk(mutual[0], mutual[1]), owner: "Norah Pi", ownerSpeaker: "SPEAKER_00"),
                       ["SPEAKER_00": "Norah Pi", "SPEAKER_01": "Daniel"])
        XCTAssertEqual(Greetings.bothNames(in: talk(mutual[0], mutual[1]), owner: "Marc", ownerSpeaker: "SPEAKER_00"), [:])
    }

    func testTheNoteGetsTheNames() {
        let names = ["SPEAKER_00": "Nora", "SPEAKER_01": "Daniel"]
        let note = """
        ## Speakers
        SPEAKER_00: Consultant
        Daniel (SPEAKER_01)
        ## Actions
        | Envoyer | SPEAKER\\_00 | vendredi |
        - Nora (SPEAKER_00) parle avec SPEAKER_01, pas SPEAKER_012.
        """
        XCTAssertEqual(Greetings.naming(note, names), """
        ## Speakers
        Nora (SPEAKER_00): Consultant
        Daniel (SPEAKER_01)
        ## Actions
        | Envoyer | Nora | vendredi |
        - Nora parle avec Daniel, pas SPEAKER_012.
        """)
        for said in ["Daniel (SPEAKER_00)", "SPEAKER_00: Daniel", "**Nora** (SPEAKER_01)", "SPEAKER_01 (Nora)"] {
            let other = "## Speakers\n\(said)\n## Tasks\n- [ ] A — owner: SPEAKER_00"
            XCTAssertEqual(Greetings.naming(other, names), other, said)
        }
        XCTAssertEqual(Greetings.naming(note, [:]), note)
    }
}
