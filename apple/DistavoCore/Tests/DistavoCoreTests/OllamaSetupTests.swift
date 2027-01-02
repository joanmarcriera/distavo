import XCTest
@testable import DistavoCore

final class OllamaSetupTests: XCTestCase {

    private func gb(_ n: UInt64) -> UInt64 { n << 30 }

    func testTheModelFitsTheMemory() {
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(8)), "gemma4:e2b")
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(16)), "gemma4:e4b")
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(18)), "gemma4:e4b")
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(24)), "gemma4:12b")
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(32)), "gemma4:26b")
        XCTAssertEqual(OllamaSetup.recommendedModel(memoryBytes: gb(128)), "gemma4:26b")
    }

    func testOnlyANewInstallGetsIt() throws {
        let fresh = Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: gb(16))
        XCTAssertEqual(fresh.summarise.server.model, "gemma4:e4b")
        XCTAssertEqual(OllamaSetup.pullCommand(for: fresh), "ollama pull gemma4:e4b")
        let old = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertEqual(old.summarise.server.model, "gemma4:26b", "an existing config keeps what it had")
    }

    func testStepsOnlyWhenOllamaOnThisMacIsTheWay() {
        func shows(_ c: Config = Config(), waiting: Int = 1, offered: Bool = false) -> Bool {
            OllamaSetup.showsSteps(config: c, transcriptsWaiting: waiting, onDeviceOffered: offered)
        }
        XCTAssertTrue(shows())
        XCTAssertFalse(shows(waiting: 0))
        XCTAssertFalse(shows(offered: true))
        XCTAssertFalse(shows(OnDeviceNotesOffer.switchedOn(Config())))
        var remote = Config()
        remote.summarise.server.url = "http://192.168.0.5:11434"
        XCTAssertFalse(shows(remote), "Ollama on another computer: a command for this Mac would mislead")
    }

    func testTheQueueOpensByItselfOnce() {
        XCTAssertTrue(OllamaSetup.opensQueue(hasANote: false, openedBefore: false, isRecording: false))
        XCTAssertFalse(OllamaSetup.opensQueue(hasANote: true, openedBefore: false, isRecording: false))
        XCTAssertFalse(OllamaSetup.opensQueue(hasANote: false, openedBefore: true, isRecording: false))
        XCTAssertFalse(OllamaSetup.opensQueue(hasANote: false, openedBefore: false, isRecording: true))
    }

    func testTheStepsFollowTheOllamaThatWouldBeUsed() {
        var c = Config(); c.summarise.backend = "local"; c.summarise.local.model = "llama3.1:8b"
        XCTAssertEqual(OllamaSetup.pullCommand(for: c), "ollama pull llama3.1:8b")
        XCTAssertTrue(OllamaSetup.showsSteps(config: c, transcriptsWaiting: 1, onDeviceOffered: false))
        c = Config(); c.summarise.backend = "embedded"; c.summarise.embeddedEnabled = false
        XCTAssertTrue(OllamaSetup.showsSteps(config: c, transcriptsWaiting: 1, onDeviceOffered: false), "the preview is off, so Ollama writes")
        c = Config(); c.summarise.server.url = "http://192.168.0.5:11434"
        XCTAssertEqual(OllamaSetup.remoteServer(for: c), "http://192.168.0.5:11434"); XCTAssertNil(OllamaSetup.pullCommand(for: c))
        c.summarise.allowLocalFallback = true
        XCTAssertNil(OllamaSetup.remoteServer(for: c)); XCTAssertEqual(OllamaSetup.pullCommand(for: c), "ollama pull \(c.summarise.local.model)")
        XCTAssertNil(OllamaSetup.remoteServer(for: Config())); XCTAssertNil(OllamaSetup.remoteServer(for: OnDeviceNotesOffer.switchedOn(c)))
    }

    func testAMacWithLittleMemoryIsTold() {
        XCTAssertNotNil(OllamaSetup.memoryWarning(memoryBytes: gb(8))); XCTAssertNil(OllamaSetup.memoryWarning(memoryBytes: gb(16)))
    }

    func testOnlyAPlainModelNameReachesTheCommandToPaste() {
        for name in ["gemma4:12b", "hf.co/someone/Model-GGUF:Q4_K_M", "registry.local:5000/team/model"] {
            XCTAssertEqual(OllamaSetup.pullCommand(model: name), "ollama pull \(name)")
        }
        for name in ["", "x; rm -rf ~", "x\nwhoami", "gemma4\n", "$(id)", "--help", "a b"] {
            XCTAssertEqual(OllamaSetup.pullCommand(model: name), "ollama pull \(OllamaSetup.recommendedModel())", name)
        }
    }
}
