import Foundation

public struct OllamaError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// One finished `/api/generate` answer: the text and what the server said about how it ended.
public struct OllamaGeneration: Equatable, Sendable {
    public var text: String
    /// `done_reason` was "length": the answer hit `num_predict` and was cut off mid-sentence.
    public var hitOutputLimit: Bool
    /// `eval_count`, the tokens the model wrote, when the server reports it.
    public var outputTokens: Int?
}

/// Port of the Ollama calls in `meeting_pipeline/summarise.py`.
/// NOTE: `url` is always a user-controlled endpoint — Distavo has no cloud path.
public struct OllamaClient {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    /// One request on this client's session (for extensions in other files).
    func session(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    /// GET {url}/api/tags — reachable iff HTTP 200 (errors swallowed → false).
    public func reachable(_ url: String, timeout: TimeInterval = 4, headers: [String: String] = [:]) async -> Bool {
        guard let endpoint = URL(string: url.trimmedTrailingSlashes() + "/api/tags") else { return false }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = timeout
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    /// POST {url}/api/generate — returns the trimmed `response` text or throws.
    public func generate(
        url: String, model: String, prompt: String,
        options: SummariseOptions, timeout: TimeInterval = 3600,
        headers: [String: String] = [:]
    ) async throws -> String {
        try await generateDetailed(url: url, model: model, prompt: prompt, options: options,
                                   timeout: timeout, headers: headers).text
    }

    /// `generate` plus how the answer ended (`done_reason`, `eval_count`). Failures map exactly as before.
    public func generateDetailed(
        url: String, model: String, prompt: String,
        options: SummariseOptions, timeout: TimeInterval = 3600,
        headers: [String: String] = [:]
    ) async throws -> OllamaGeneration {
        guard let endpoint = URL(string: url.trimmedTrailingSlashes() + "/api/generate") else {
            throw OllamaError("invalid Ollama URL")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }   // e.g. Host when the URL host was pinned to an IP (Ask)
        // "think": false — thinking models (gemma4) reason by default on Ollama, burn the
        // token budget and degenerate into empty/looping notes (Vikunja #2666). Notes need
        // the answer only, so always opt out.
        let body: [String: Any] = [
            "model": model, "prompt": prompt, "stream": false, "think": false,
            "options": options.asPayload,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response): (Data, URLResponse)
        let began = Date()
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ServerFailure.transportError(error, service: "Ollama", url: url,
                                                  elapsed: Date().timeIntervalSince(began)) { OllamaError($0) }
        }
        // Ollama is there and the model is not (not pulled yet, or still downloading): that passes, so it is no verdict.
        if (response as? HTTPURLResponse)?.statusCode == 404,
           let why = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["error"] as? String,
           why.contains("model"), why.contains("not found") {
            throw RetryableDependencyError("Ollama does not have the model \(model) yet. In Terminal: ollama pull \(model)",
                                           server: "Ollama", awaitsModel: true)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServerFailure.statusError(code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                                            service: "Ollama") { OllamaError($0) }
        }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            throw OllamaError("Ollama returned a response that isn't valid JSON: \(preview)")
        }
        let text = ((json["response"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw OllamaError("Ollama returned an empty response.") }
        return OllamaGeneration(text: text, hitOutputLimit: (json["done_reason"] as? String) == "length",
                                outputTokens: (json["eval_count"] as? NSNumber)?.intValue)
    }
}
