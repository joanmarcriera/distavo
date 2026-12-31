import XCTest
@testable import DistavoCore

final class OnDeviceNotesOfferTests: XCTestCase {

    private func shows(_ c: Config = Config(), waiting: Int = 1, ready: Bool = true, declined: Bool = false) -> Bool {
        OnDeviceNotesOffer.shows(config: c, transcriptsWaiting: waiting, ready: ready, declined: declined)
    }

    func testOnlyWhileATranscriptWaitsOnAMacThatCan() {
        XCTAssertTrue(shows())
        XCTAssertFalse(shows(waiting: 0))
        XCTAssertFalse(shows(ready: false))
        XCTAssertFalse(shows(declined: true))
    }

    func testNotWhenTheNotesAreAlreadyWrittenOnThisMac() {
        XCTAssertFalse(shows(OnDeviceNotesOffer.switchedOn(Config())))
    }

    func testTheDefaultStaysOffAndTheClickChangesNothingElse() {
        let before = Config()
        XCTAssertFalse(before.summarise.embeddedEnabled)
        var after = OnDeviceNotesOffer.switchedOn(before)
        XCTAssertTrue(after.summarise.embeddedEnabled)
        XCTAssertEqual(after.summarise.backend, "embedded")
        XCTAssertEqual(after.summarise.embeddedModel, "apple")
        after.summarise.embeddedEnabled = before.summarise.embeddedEnabled
        after.summarise.backend = before.summarise.backend
        after.summarise.embeddedModel = before.summarise.embeddedModel
        XCTAssertEqual(after, before)
    }

    func testThePipelineThenUsesApplesModel() async {
        let choice = await Pipeline.chooseSummariser(OnDeviceNotesOffer.switchedOn(Config()), reachable: { _ in false },
                                                     embeddedReadiness: { _ in .ready })
        XCTAssertEqual(choice, .use(.embedded(model: "apple")))
    }
}
