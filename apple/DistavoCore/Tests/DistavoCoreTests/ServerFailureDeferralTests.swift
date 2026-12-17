import XCTest
@testable import DistavoCore

/// Vikunja #7048: "A temporarily-absent dependency defers; it never fails." A server that drops mid-request,
/// times out, refuses the connection or answers 502/503/504 is absent for a while: the recording stays pending
/// (`RetryableDependencyError`). A 4xx about the request, or audio the server cannot read, is a verdict and fails.
final class ServerFailureDeferralTests: XCTestCase {

    private func wav() throws -> URL {
        let url = TestTemp.root.appendingPathComponent("distavo-\(UUID().uuidString).wav")
        try Data([0, 1, 2, 3]).write(to: url)
        return url
    }

    private func status(_ code: Int, _ url: URL) -> (HTTPURLResponse, Data) {
        (HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
    }

    private func whisperx(_ handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> WhisperXClient {
        WhisperXClient(session: MockURLProtocol.session(handler))
    }

    private func transcribe(_ client: WhisperXClient) async throws {
        var cfg = TranscribeConfig()
        cfg.whisperxURL = "http://host:9000"
        _ = try await client.transcribe(wavURL: try wav(), config: cfg)
    }

    private func generate(_ client: OllamaClient) async throws {
        _ = try await client.generate(url: "http://host:11434", model: "m", prompt: "p", options: SummariseOptions())
    }

    private let transientCodes: [URLError.Code] = [
        .networkConnectionLost, .timedOut, .cannotConnectToHost, .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
    ]

    // MARK: WhisperX

    func testWhisperXConnectionProblemsDefer() async {
        for code in transientCodes {
            let client = whisperx { _ in throw URLError(code) }
            do { try await transcribe(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { /* deferred, as wanted */ }
            catch { XCTFail("\(code) must defer, got \(type(of: error)): \(error)") }
        }
    }

    func testWhisperXGatewayAndOverloadStatusesDefer() async {
        for code in [408, 429, 502, 503, 504] {
            let client = whisperx { req in self.status(code, req.url!) }
            do { try await transcribe(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { /* deferred */ }
            catch { XCTFail("HTTP \(code) must defer, got \(type(of: error)): \(error)") }
        }
    }

    func testWhisperXRequestProblemsStillFail() async {
        for code in [400, 401, 404, 413, 415, 422] {
            let client = whisperx { req in self.status(code, req.url!) }
            do { try await transcribe(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { XCTFail("HTTP \(code) is a verdict, not an absence") }
            catch let error as WhisperXError { XCTAssertTrue(error.message.contains("\(code)"), error.message) }
            catch { XCTFail("unexpected \(error)") }
        }
    }

    func testWhisperXUnreadableAnswerStillFails() async {
        let client = whisperx { req in (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("not json".utf8)) }
        do { try await transcribe(client); XCTFail("expected a throw") }
        catch is WhisperXError { /* failed, as before */ }
        catch { XCTFail("unexpected \(error)") }
    }

    func testWhisperXCancelledRequestIsACancellationNotAFailure() async {
        let client = whisperx { _ in throw URLError(.cancelled) }
        do { try await transcribe(client); XCTFail("expected a throw") }
        catch is CancellationError { /* a pause or quit: the file stays pending */ }
        catch { XCTFail("a cancelled request must not fail the recording: \(error)") }
    }

    func testWhisperXDeferralKeepsTheActionableMessage() async {
        let client = whisperx { _ in throw URLError(.cannotConnectToHost) }
        do { try await transcribe(client); XCTFail("expected a throw") }
        catch let error as RetryableDependencyError { XCTAssertTrue(error.message.contains("Could not reach WhisperX"), error.message) }
        catch { XCTFail("unexpected \(error)") }
    }

    // MARK: Ollama

    func testOllamaConnectionProblemsDefer() async {
        for code in transientCodes {
            let client = OllamaClient(session: MockURLProtocol.session { _ in throw URLError(code) })
            do { try await generate(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { /* deferred */ }
            catch { XCTFail("\(code) must defer, got \(type(of: error)): \(error)") }
        }
    }

    func testOllamaGatewayAndOverloadStatusesDefer() async {
        for code in [408, 429, 502, 503, 504] {
            let client = OllamaClient(session: MockURLProtocol.session { req in self.status(code, req.url!) })
            do { try await generate(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { /* deferred */ }
            catch { XCTFail("HTTP \(code) must defer, got \(type(of: error)): \(error)") }
        }
    }

    func testOllamaRequestProblemsStillFail() async {
        for code in [400, 401, 404] {   // 404 = the model is not installed; 500 retries first (DeferralPolicyTests)
            let client = OllamaClient(session: MockURLProtocol.session { req in self.status(code, req.url!) })
            do { try await generate(client); XCTFail("expected a throw for \(code)") }
            catch is RetryableDependencyError { XCTFail("HTTP \(code) is a verdict, not an absence") }
            catch let error as OllamaError { XCTAssertTrue(error.message.contains("\(code)"), error.message) }
            catch { XCTFail("unexpected \(error)") }
        }
    }

    func testOllamaCancelledRequestIsACancellationNotAFailure() async {
        let client = OllamaClient(session: MockURLProtocol.session { _ in throw URLError(.cancelled) })
        do { try await generate(client); XCTFail("expected a throw") }
        catch is CancellationError { }
        catch { XCTFail("a cancelled request must not fail the recording: \(error)") }
    }

    // MARK: Through the pipeline

    private func environment() throws -> (Config, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-defer-\(UUID().uuidString)")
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

    private func pipelineDeps(transcribe: @escaping (URL, TranscribeConfig) async throws -> [String: Any],
                              summarise: @escaping (String, SummariseTarget, SummariseOptions, NoteContext) async throws -> String)
        -> PipelineDeps {
        PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: transcribe, ollamaReachable: { _ in true }, summarise: summarise)
    }

    func testARecordingWhoseServerDropsMidRequestIsDeferredNotFailed() async throws {
        let (cfg, input) = try environment()
        let client = whisperx { _ in throw URLError(.networkConnectionLost) }
        let deps = pipelineDeps(
            transcribe: { wavURL, config in try await client.transcribe(wavURL: wavURL, config: config) },
            summarise: { _, _, _, _ in PipelineTests.validNote })
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .deferred)
        let store = try DistavoState.Store(
            stateDir: Config.resolvePath(cfg.workDir).appendingPathComponent(".state"),
            notesDir: Config.resolvePath(cfg.notesDir))
        let base = DistavoState.baseFor(recordingsDir: Config.resolvePath(cfg.recordingsDir), path: input)
        XCTAssertFalse(store.isFailed(base), "a deferred recording must never get a .failed marker")
    }

    func testASummaryServerThatAnswers503IsDeferredNotFailed() async throws {
        let (cfg, input) = try environment()
        let ollama = OllamaClient(session: MockURLProtocol.session { req in self.status(503, req.url!) })
        let deps = pipelineDeps(
            transcribe: { _, _ in ["segments": [["speaker": "SPEAKER_00", "text": "hello world"]]] },
            summarise: { transcript, target, options, context in
                guard case let .ollama(url, model) = target else { throw OllamaError("not ollama") }
                return try await ollama.generate(url: url, model: model, prompt: context.prompt(transcript: transcript), options: options)
            })
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .deferred)
    }

    func testAServerThatRejectsTheAudioStillFailsTheRecording() async throws {
        let (cfg, input) = try environment()
        let client = whisperx { req in self.status(422, req.url!) }
        let deps = pipelineDeps(
            transcribe: { wavURL, config in try await client.transcribe(wavURL: wavURL, config: config) },
            summarise: { _, _, _, _ in PipelineTests.validNote })
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(result.status, .failed)
    }
}
