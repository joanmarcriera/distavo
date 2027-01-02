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
}
