// LiveAssistPolicyTests - when live assist starts during a recording, and what the panel says when it does not.
import XCTest
@testable import DistavoCore

final class LiveAssistPolicyTests: XCTestCase {
    private func config(enabled: Bool = true, language: String = "auto", spoken: [String] = []) -> Config {
        var c = Config()
        c.liveAssist.enabled = enabled
        c.transcribe.language = language
        c.transcribe.spokenLanguages = spoken
        return c
    }

    private func decide(_ c: Config, day: Bool = false, hardware: Bool = true, model: Bool = true,
                        recording: String? = nil) -> LiveAssistDecision {
        LiveAssistPolicy.decide(config: c, isDayMode: day, hardwareSupported: hardware, modelPresent: model,
                                recordingLanguage: recording)
    }

    func testOffWhenTheMasterSwitchIsOff() {
        XCTAssertEqual(decide(config(enabled: false)), .off)
    }

    func testOffDuringDayModeWhateverElseIsTrue() {
        XCTAssertEqual(decide(config(), day: true), .off)
        XCTAssertEqual(decide(config(language: "ca"), day: true, model: false), .off)
    }

    // live_assist.day_mode: a day take is like any other recording, with the same language and model checks.
    private func dayOn(enabled: Bool = true, language: String = "auto") -> Config {
        var c = config(enabled: enabled, language: language)
        c.liveAssist.dayMode = true
        return c
    }

    func testDayTakeStartsWithTheDayKeyAndKeepsEveryOtherCheck() {
        XCTAssertEqual(decide(dayOn(), day: true), .start(canPause: true))
        XCTAssertEqual(decide(dayOn(language: "ca"), day: true), .blocked(LiveAssistPolicy.englishOnly))
        XCTAssertEqual(decide(dayOn(), day: true, model: false), .blocked(LiveAssistPolicy.modelMissing))
        XCTAssertEqual(decide(dayOn(), day: true, hardware: false), .blocked(LiveAssistPolicy.needsAppleSilicon))
    }

    func testTheDayKeyCountsOnlyWithTheMasterSwitch() {
        XCTAssertEqual(decide(dayOn(enabled: false), day: true), .off)
        XCTAssertEqual(decide(dayOn(enabled: false), day: false), .off)
    }

    func testTheDayKeyChangesNothingOutsideADay() {
        for language in ["auto", "en", "ca"] {
            XCTAssertEqual(decide(dayOn(language: language)), decide(config(language: language)), language)
        }
    }

    func testStartsWithLanguageOnAutoAndOffersPause() {
        XCTAssertEqual(decide(config(language: "auto")), .start(canPause: true))
        XCTAssertEqual(decide(config(language: "")), .start(canPause: true))
        XCTAssertEqual(decide(config(language: " AUTO ")), .start(canPause: true))
    }

    func testStartsWithEnglishPinnedAndNeedsNoPause() {
        XCTAssertEqual(decide(config(language: "en")), .start(canPause: false))
        XCTAssertEqual(decide(config(language: "en-GB")), .start(canPause: false))
        XCTAssertEqual(decide(config(language: "EN_us")), .start(canPause: false))
    }

    func testPinnedNonEnglishIsBlockedWithTheEnglishOnlyReason() {
        XCTAssertEqual(decide(config(language: "ca")), .blocked(LiveAssistPolicy.englishOnly))
        XCTAssertEqual(decide(config(language: "es")), .blocked(LiveAssistPolicy.englishOnly))
        XCTAssertEqual(LiveAssistPolicy.englishOnly, "Live text is available for English meetings only.")
    }

    func testAKnownNonEnglishRecordingLanguageBlocksEvenOnAuto() {
        XCTAssertEqual(decide(config(), recording: "ca"), .blocked(LiveAssistPolicy.englishOnly))
        XCTAssertEqual(decide(config(), recording: "en"), .start(canPause: false))
        XCTAssertEqual(decide(config(), recording: "auto"), .start(canPause: true))
    }

    func testAutoStartsWhateverLanguagesTheOwnerSpeaks() {
        // Language on auto starts (with Pause offered), even when "Languages I speak" leaves English out.
        XCTAssertEqual(decide(config(spoken: ["ca", "es"])), .start(canPause: true))
        XCTAssertEqual(decide(config(spoken: ["ca", "en"])), .start(canPause: true))
        XCTAssertEqual(decide(config(language: "en", spoken: ["ca"])), .start(canPause: false))
    }

    func testMissingModelBlocksAndNeverDownloads() {
        guard case .blocked(let why) = decide(config(), model: false) else { return XCTFail("expected blocked") }
        XCTAssertEqual(why, LiveAssistPolicy.modelMissing)
        XCTAssertTrue(why.contains("Fast"))
    }

    func testUnsupportedHardwareBlocks() {
        XCTAssertEqual(decide(config(), hardware: false), .blocked(LiveAssistPolicy.needsAppleSilicon))
    }

    func testLanguageReasonComesBeforeTheModelReason() {
        XCTAssertEqual(decide(config(language: "ca"), model: false), .blocked(LiveAssistPolicy.englishOnly))
    }

    // MARK: Route for Catch me up and Ask

    func testOnDeviceSummariesDisableTheModelHelpers() {
        var c = Config()
        c.summarise.backend = "embedded"
        c.summarise.embeddedEnabled = true
        XCTAssertNotNil(LiveAssistRoute.backendReason(c))
        c.summarise.embeddedEnabled = false   // the kill switch: embedded falls back to Ollama
        XCTAssertNil(LiveAssistRoute.backendReason(c))
        c.summarise.backend = "server"
        XCTAssertNil(LiveAssistRoute.backendReason(c))
    }

    func testPublicEndpointIsReportedAndPrivateIsNot() async {
        var c = Config()
        c.summarise.backend = "server"
        c.summarise.server.url = "http://ollama.example.org:11434"
        let publicReason = await LiveAssistRoute.endpointReason(c, resolver: { _ in ["8.8.8.8"] })
        XCTAssertNotNil(publicReason)
        let privateReason = await LiveAssistRoute.endpointReason(c, resolver: { _ in ["192.168.0.5"] })
        XCTAssertNil(privateReason)
        // A server that does not resolve may only be down: asking will say so then, the button stays.
        let downReason = await LiveAssistRoute.endpointReason(c, resolver: { _ in [] })
        XCTAssertNil(downReason)
    }

    private func deps(resolved: [String], answer: String, delay: UInt64 = 0,
                      seen: SeenBox = SeenBox()) -> AskDeps {
        AskDeps(ollamaReachable: { _ in true },
                complete: { prompt, _, options, maxTokens, endpoint in
                    seen.record(prompt: prompt, numPredict: options.numPredict, maxTokens: maxTokens,
                                pinned: endpoint != nil)
                    if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                    return answer
                },
                resolver: { _ in resolved })
    }

    final class SeenBox: @unchecked Sendable {
        var prompt = "", numPredict = 0, maxTokens = 0, pinned = false
        func record(prompt: String, numPredict: Int, maxTokens: Int, pinned: Bool) {
            self.prompt = prompt; self.numPredict = numPredict; self.maxTokens = maxTokens; self.pinned = pinned
        }
    }

    func testResolveGivesAModelThatGoesThroughThePinnedLocalEndpoint() async throws {
        var c = Config()
        c.summarise.backend = "server"
        c.summarise.server.url = "http://127.0.0.1:11434"
        let seen = SeenBox()
        guard case .model(let model, let contextSize) = await LiveAssistRoute.resolve(
            config: c, deps: deps(resolved: ["127.0.0.1"], answer: "ok", seen: seen)) else {
            return XCTFail("expected a model")
        }
        XCTAssertGreaterThan(contextSize, 0)
        let answer = try await model("hello", 77)
        XCTAssertEqual(answer, "ok")
        XCTAssertEqual(seen.prompt, "hello")
        XCTAssertEqual(seen.maxTokens, 77)
        XCTAssertEqual(seen.numPredict, 77)
        XCTAssertTrue(seen.pinned)
    }

    func testResolveRefusesAPublicEndpointAndSendsNothing() async {
        var c = Config()
        c.summarise.backend = "server"
        c.summarise.server.url = "http://ollama.example.org:11434"
        let seen = SeenBox()
        guard case .unavailable(let why) = await LiveAssistRoute.resolve(
            config: c, deps: deps(resolved: ["8.8.8.8"], answer: "x", seen: seen)) else {
            return XCTFail("expected unavailable")
        }
        XCTAssertFalse(why.isEmpty)
        XCTAssertEqual(seen.prompt, "")
    }

    func testResolveRefusesOnDeviceSummaries() async {
        var c = Config()
        c.summarise.backend = "embedded"
        c.summarise.embeddedEnabled = true
        guard case .unavailable = await LiveAssistRoute.resolve(config: c, deps: deps(resolved: ["127.0.0.1"], answer: "x")) else {
            return XCTFail("expected unavailable")
        }
    }

    func testTheModelTimesOut() async {
        var c = Config()
        c.summarise.backend = "local"
        c.summarise.local.url = "http://127.0.0.1:11434"
        guard case .model(let model, _) = await LiveAssistRoute.resolve(
            config: c, deps: deps(resolved: ["127.0.0.1"], answer: "late", delay: 3_000_000_000), timeout: 0.2) else {
            return XCTFail("expected a model")
        }
        do {
            _ = try await model("p", 10)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertTrue(error is LiveTimeoutError)
        }
    }

    // MARK: Request gate

    func testGateRunsOneQueuesOneAndRefusesTheRest() {
        var gate = LiveRequestGate<String>()
        XCTAssertEqual(gate.submit("a", outsideBusy: false), .run)
        XCTAssertEqual(gate.submit("b", outsideBusy: false), .queued)
        XCTAssertEqual(gate.submit("c", outsideBusy: false), .busy)
        XCTAssertEqual(gate.finished(outsideBusy: false), "b")       // the queued one runs next
        XCTAssertTrue(gate.isRunning)
        XCTAssertNil(gate.finished(outsideBusy: false))
        XCTAssertFalse(gate.isRunning)
    }

    func testGateQueuesWhileThePipelineIsBusyAndReleasesWhenFree() {
        var gate = LiveRequestGate<String>()
        XCTAssertEqual(gate.submit("a", outsideBusy: true), .queued)
        XCTAssertEqual(gate.submit("b", outsideBusy: true), .busy)
        XCTAssertNil(gate.startQueued(outsideBusy: true))
        XCTAssertEqual(gate.startQueued(outsideBusy: false), "a")
        XCTAssertTrue(gate.isRunning)
        gate.reset()
        XCTAssertFalse(gate.isRunning)
        XCTAssertNil(gate.queued)
    }

    func testQueuedRequestWaitsWhenAPipelinePassBeganDuringTheRunningOne() {
        var gate = LiveRequestGate<String>()
        XCTAssertEqual(gate.submit("a", outsideBusy: false), .run)
        XCTAssertEqual(gate.submit("b", outsideBusy: false), .queued)
        XCTAssertNil(gate.finished(outsideBusy: true))          // the pass is busy now: "b" waits
        XCTAssertFalse(gate.isRunning)
        XCTAssertEqual(gate.queued, "b")
        XCTAssertNil(gate.startQueued(outsideBusy: true))       // still busy
        XCTAssertEqual(gate.startQueued(outsideBusy: false), "b")   // free: not stranded
        XCTAssertTrue(gate.isRunning)
        XCTAssertNil(gate.finished(outsideBusy: false))
        XCTAssertFalse(gate.isRunning)
    }

    func testFinishedWithNothingQueuedStopsWhetherOrNotOutsideIsBusy() {
        var gate = LiveRequestGate<String>()
        XCTAssertEqual(gate.submit("a", outsideBusy: false), .run)
        XCTAssertNil(gate.finished(outsideBusy: true))
        XCTAssertFalse(gate.isRunning)
        XCTAssertNil(gate.queued)
    }

    // MARK: Switch first, then the probes (F6)

    func testSwitchedOffIsKnownBeforeAnyProbe() {
        XCTAssertTrue(LiveAssistPolicy.isOff(config: config(enabled: false), isDayMode: false))
        XCTAssertTrue(LiveAssistPolicy.isOff(config: config(enabled: true), isDayMode: true))
        XCTAssertFalse(LiveAssistPolicy.isOff(config: config(enabled: true), isDayMode: false))
    }

    // MARK: Gap as silence in bounded blocks (F2)

    func testSilenceBlocksAddUpToTheGapAndStayBounded() {
        XCTAssertEqual(LiveSilence.blockSizes(total: 0, block: 16_000), [])
        XCTAssertEqual(LiveSilence.blockSizes(total: -5, block: 16_000), [])
        XCTAssertEqual(LiveSilence.blockSizes(total: 100, block: 16_000), [100])
        XCTAssertEqual(LiveSilence.blockSizes(total: 32_000, block: 16_000), [16_000, 16_000])
        let threeMinutes = LiveSilence.blockSizes(total: 180 * 16_000, block: 16_000)
        XCTAssertEqual(threeMinutes.reduce(0, +), 180 * 16_000)
        XCTAssertTrue(threeMinutes.allSatisfy { $0 > 0 && $0 <= 16_000 })
        XCTAssertEqual(LiveSilence.blockSizes(total: 40_001, block: 16_000), [16_000, 16_000, 8_001])
    }

    // MARK: Cards folder

    func testOpeningTheCardsFolderCreatesItWithOneIgnoredExample() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("cue-cards")
        XCTAssertTrue(try CueCardFolder.prepare(folder))
        XCTAssertTrue(CueCardFolder.exampleFileName.hasPrefix("_"))
        let text = try String(contentsOf: folder.appendingPathComponent(CueCardFolder.exampleFileName), encoding: .utf8)
        XCTAssertTrue(text.contains("triggers:"))
        // The example is ignored by the library, and its own format parses as a real card would.
        XCTAssertTrue(CueCardLibrary.load(folder: folder).cards.isEmpty)
        XCTAssertFalse(CueCard.parse(fileName: "x.md", contents: text).triggers.isEmpty)
        // Second time: nothing is written again.
        XCTAssertFalse(try CueCardFolder.prepare(folder))
    }

    func testAFolderWithCardsGetsNoExample() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "---\ntitle: A\ntriggers: price\n---\nBody".write(to: folder.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        XCTAssertFalse(try CueCardFolder.prepare(folder))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(CueCardFolder.exampleFileName).path))
    }
}
