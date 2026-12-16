import XCTest
@testable import DistavoCore

/// Vikunja #7048, second round: a deferral for a server that stays away must not go on in silence, a request
/// that timed out after running long is not an absence, and a plain HTTP 500 is retried only a few times.
final class DeferralPolicyTests: XCTestCase {

    private func serverError(limit: Int? = nil) -> RetryableDependencyError {
        RetryableDependencyError("Could not reach WhisperX at host. Check the server is running.",
                                 server: "WhisperX", retryLimit: limit)
    }

    // MARK: the decision

    func testDefersForeverWithoutALimit() {
        for attempts in [0, 1, 2, 3, 10, 500] {
            guard case .defer = DeferralPolicy.decide(error: serverError(), attemptsSoFar: attempts) else {
                return XCTFail("attempt \(attempts) must defer")
            }
        }
    }

    func testTheNoticeComesOnTheThirdDeferralOnlyOnce() {
        var notices: [Int] = []
        for attempts in 0..<12 {
            if case .defer(let notice) = DeferralPolicy.decide(error: serverError(), attemptsSoFar: attempts), notice != nil {
                notices.append(attempts)
            }
        }
        XCTAssertEqual(notices, [2], "attemptsSoFar 2 = the deferral that makes the count 3")
    }

    func testTheNoticeNamesTheServerTheReasonAndSettings() {
        guard case .defer(let notice) = DeferralPolicy.decide(error: serverError(), attemptsSoFar: 2) else { return XCTFail() }
        let text = notice ?? ""
        XCTAssertTrue(text.hasPrefix("Still waiting for WhisperX: "), text)
        XCTAssertTrue(text.contains("Could not reach WhisperX at host"), text)
        XCTAssertTrue(text.hasSuffix("check the URL in Settings."), text)
    }

    func testADeferralThatIsNotAServerGetsNoNotice() {
        // Apple Intelligence still downloading, a model download, a full disk: they have their own messages.
        let other = RetryableDependencyError("No internet connection")
        for attempts in 0..<6 {
            guard case .defer(let notice) = DeferralPolicy.decide(error: other, attemptsSoFar: attempts) else { return XCTFail() }
            XCTAssertNil(notice)
        }
    }

    func testALimitedErrorFailsOnceItsRetriesAreUsed() {
        let e = serverError(limit: 3)
        for attempts in 0..<3 {
            guard case .defer = DeferralPolicy.decide(error: e, attemptsSoFar: attempts) else { return XCTFail("retry \(attempts)") }
        }
        XCTAssertEqual(DeferralPolicy.decide(error: e, attemptsSoFar: 3), .fail(message: e.message))
        XCTAssertEqual(DeferralPolicy.decide(error: e, attemptsSoFar: 9), .fail(message: e.message))
    }

    // MARK: the mapping

    func testLongRunningTimeoutFailsButAnEarlyOneDefers() {
        let timeout = URLError(.timedOut)
        let early = ServerFailure.transportError(timeout, service: "Ollama", url: "http://host:11434", elapsed: 5) { OllamaError($0) }
        XCTAssertTrue(early is RetryableDependencyError)
        let long = ServerFailure.transportError(timeout, service: "Ollama", url: "http://host:11434", elapsed: 600) { OllamaError($0) }
        guard let failure = long as? OllamaError else { return XCTFail("a timeout after 10 minutes is not an absence: \(long)") }
        XCTAssertTrue(failure.message.contains("Could not reach Ollama"), failure.message)
        let edge = ServerFailure.transportError(timeout, service: "Ollama", url: "http://host:11434",
                                                elapsed: ServerFailure.longRunningSeconds - 1) { OllamaError($0) }
        XCTAssertTrue(edge is RetryableDependencyError)
    }

    func testOnlyTheTimeoutIsJudgedByHowLongItRan() {
        let dropped = ServerFailure.transportError(URLError(.networkConnectionLost), service: "WhisperX", url: "http://h:9000",
                                                   elapsed: 900) { WhisperXError($0) }
        XCTAssertTrue(dropped is RetryableDependencyError, "a connection that drops is an absence however long it ran")
    }

    func testServerDeferralsCarryTheServerKind() {
        let e = ServerFailure.transportError(URLError(.cannotConnectToHost), service: "WhisperX", url: "http://h:9000",
                                             elapsed: 0) { WhisperXError($0) }
        XCTAssertEqual((e as? RetryableDependencyError)?.server, "WhisperX")
        XCTAssertNil((e as? RetryableDependencyError)?.retryLimit)
    }

    func testPlainHTTP500IsRetriedThreeTimesThen4xxIsUnchanged() {
        let e500 = ServerFailure.statusError(code: 500, service: "Ollama") { OllamaError($0) }
        guard let retry = e500 as? RetryableDependencyError else { return XCTFail("500 must retry first: \(e500)") }
        XCTAssertEqual(retry.retryLimit, 3)
        XCTAssertEqual(retry.server, "Ollama")
        XCTAssertEqual(retry.message, "Ollama request failed: HTTP 500", "the failure text is the plain one")
        XCTAssertTrue(ServerFailure.statusError(code: 422, service: "Ollama") { OllamaError($0) } is OllamaError)
        XCTAssertNil((ServerFailure.statusError(code: 503, service: "Ollama") { OllamaError($0) } as? RetryableDependencyError)?.retryLimit)
    }

    // MARK: through the pipeline

    private func environment() throws -> (Config, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-deferral-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        return (cfg, input)
    }

    private func deps(_ transcribe: @escaping (URL, TranscribeConfig) async throws -> [String: Any]) -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: transcribe, ollamaReachable: { _ in true }, summarise: { _, _, _, _ in PipelineTests.validNote })
    }

    func testTheServerThatStaysAwayGetsOneNoticeOnTheThirdDeferral() async throws {
        let (cfg, input) = try environment()
        let d = deps { _, _ in throw RetryableDependencyError("Could not reach WhisperX at host.", server: "WhisperX") }
        var notices: [String?] = []
        for _ in 0..<5 {
            let r = await Pipeline.processOne(path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
            XCTAssertEqual(r.status, .deferred)
            notices.append(r.deferralNotice)
        }
        XCTAssertEqual(notices.map { $0 != nil }, [false, false, true, false, false])
    }

    func testHTTP500IsDeferredThreeTimesThenFailedWithItsMessage() async throws {
        let (cfg, input) = try environment()
        let d = deps { _, _ in throw RetryableDependencyError("Ollama request failed: HTTP 500", server: "Ollama", retryLimit: 3) }
        var statuses: [ProcessStatus] = []
        var last: ProcessResult?
        for _ in 0..<4 {
            last = await Pipeline.processOne(path: input, config: cfg, deps: d, stableChecks: 1, stableDelay: 0)
            statuses.append(last!.status)
        }
        XCTAssertEqual(statuses, [.deferred, .deferred, .deferred, .failed])
        XCTAssertEqual(last?.message, "Ollama request failed: HTTP 500")
        let store = try DistavoState.Store(
            stateDir: Config.resolvePath(cfg.workDir).appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        let base = DistavoState.baseFor(recordingsDir: Config.resolvePath(cfg.recordingsDir), path: input)
        XCTAssertTrue(store.isFailed(base))
    }

    // MARK: cancellation never shows as an error text

    func testALiveCatchUpCancelledMidRequestSaysCancelled() async {
        var log = LiveTranscriptLog()
        for i in 0..<12 {
            log.append(LiveTranscriptLine(start: Double(i) * 30, end: Double(i) * 30 + 25,
                                          text: (0..<10).map { "w\(i)x\($0)" }.joined(separator: " "), side: .them))
        }
        let outcome = await LiveCatchUp.run(log: log, now: 400, minutes: 3, language: nil, model: { _, _ in throw CancellationError() })
        XCTAssertEqual(outcome, .failed("Cancelled."))
        let ask = await LiveAsk.run(question: "What was said?", log: log, now: 400, language: nil, model: { _, _ in throw CancellationError() })
        XCTAssertEqual(ask, .failed("Cancelled."))
    }

    func testARegenerateCancelledMidRequestIsSkippedWithAPlainMessage() async throws {
        let root = TestTemp.root.appendingPathComponent("distavo-regen-cancel-\(UUID().uuidString)")
        var cfg = Config()
        cfg.recordingsDir = root.appendingPathComponent("recordings").path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        let notes = URL(fileURLWithPath: cfg.notesDir), work = URL(fileURLWithPath: cfg.workDir)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try "SPEAKER_00: hello there".write(to: Pipeline.cachedTranscriptURL(workDir: work, base: "demo"), atomically: true, encoding: .utf8)
        try "# Meeting notes\n\nOLD".write(to: notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        let d = PipelineDeps(convertToWav: { _, _ in }, transcribe: { _, _ in [:] }, ollamaReachable: { _ in true },
                             summarise: { _, _, _, _ in throw CancellationError() })
        let r = await Pipeline.regenerate(base: "demo", options: .init(), config: cfg, deps: d)
        XCTAssertEqual(r.status, .skipped)
        XCTAssertFalse(r.message.contains("CancellationError"), r.message)
        XCTAssertTrue(r.message.lowercased().contains("cancel"), r.message)
    }
}
