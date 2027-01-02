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

    func testTheDownloadedModelIsOfferedOnlyWhereItRuns() {
        func offered(_ gb: UInt64, allow: Bool = true, silicon: Bool = true) -> String? {
            OnDeviceNotesOffer.downloadable(from: EmbeddedSummaryModelCatalog.selectable(memoryBytes: gb << 30, allowDownloaded: allow),
                                            isAppleSilicon: silicon)?.id
        }
        XCTAssertEqual(offered(16), "gemma-4-e4b")
        XCTAssertNil(offered(8))
        XCTAssertNil(offered(32, allow: false))
        XCTAssertNil(offered(32, silicon: false))
    }

    func testTheTextSaysTheSizeBeforeAnyDownload() {
        let text = OnDeviceNotesOffer.downloadText(EmbeddedSummaryModelCatalog.model(id: "gemma-4-e4b"))
        XCTAssertTrue(text.contains("about 5 GB"))
        XCTAssertTrue(text.contains("10 GB free"))
        let here = OnDeviceNotesOffer.downloadText(EmbeddedSummaryModelCatalog.model(id: "gemma-4-e4b"), installed: true)
        XCTAssertFalse(here.contains("GB"), here)
    }

    func testTheDownloadLineOnlyForADownloadedModelAndAWaitingTranscript() {
        let gemma = OnDeviceNotesOffer.switchedOn(Config(), model: "gemma-4-e4b")
        XCTAssertEqual(OnDeviceNotesOffer.awaitsDownload(config: gemma, transcriptsWaiting: 1)?.id, "gemma-4-e4b")
        XCTAssertNil(OnDeviceNotesOffer.awaitsDownload(config: gemma, transcriptsWaiting: 0))
        XCTAssertNil(OnDeviceNotesOffer.awaitsDownload(config: OnDeviceNotesOffer.switchedOn(Config()), transcriptsWaiting: 1))
        XCTAssertNil(OnDeviceNotesOffer.awaitsDownload(config: Config(), transcriptsWaiting: 1))
    }
}
