import Foundation

public struct WhisperXError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Port of the WhisperX call in `meeting_pipeline/transcribe.py`: POST the WAV to
/// {url}/asr with query params + a multipart `audio_file` field, returning the
/// parsed JSON result (feed to `TranscriptCleaner.segments`).
///
/// The route/params mirror the working Python contract against Marc's
/// learnedmachine/whisperx-asr-service; the live harness confirms via /openapi.json.
public struct WhisperXClient {
    private let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    /// GET {url}/docs — reachable iff HTTP 200 (used by the settings Test button).
    public func reachable(_ url: String, timeout: TimeInterval = 4) async -> Bool {
        guard let endpoint = URL(string: url.trimmedTrailingSlashes() + "/docs") else { return false }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = timeout
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch {
            return false
        }
    }

    public func transcribe(
        wavURL: URL, config: TranscribeConfig, timeout: TimeInterval = 3600
    ) async throws -> [String: Any] {
        // "auto" is Distavo's own sentinel for the built-in engine's per-meeting
        // router (spec §5.2) — WhisperX has no such concept, so it must never
        // reach the server as a literal language value. Map it to "" (the
        // WhisperX server's own "detect for me" spelling) same as an empty
        // config value already does today.
        let language = EmbeddedModelCatalog.isAutomatic(config.language) ? "" : config.language
        var components = URLComponents(string: config.whisperxURL.trimmedTrailingSlashes() + "/asr")
        components?.queryItems = [
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "model", value: config.model),
            URLQueryItem(name: "output_format", value: "json"),
            URLQueryItem(name: "diarize", value: config.diarize ? "true" : "false"),
        ]
        // 0 = automatic (#3580): the server estimates the count; a stated count is sent as before.
        if config.numSpeakers > 0 {
            components?.queryItems?.append(URLQueryItem(name: "num_speakers", value: String(config.numSpeakers)))
        }
        // Custom vocabulary (Vikunja #2939): the whisper-asr-webservice /asr
        // contract spells the prompt `initial_prompt`. Sent only for a non-empty
        // glossary, so the request is byte-identical otherwise.
        // URLQueryItem leaves "+" (and "&", "=") raw in a value, so "C++" would
        // reach the server as "C  ": the prompt is percent-encoded by hand with
        // only RFC 3986 unreserved characters left bare. The other parameters
        // stay exactly as URLComponents encodes them.
        let initialPrompt = Vocabulary.transcriberPrompt(config.vocabulary)
        if !initialPrompt.isEmpty {
            var unreserved = CharacterSet.alphanumerics
            unreserved.insert(charactersIn: "-._~")
            let encoded = initialPrompt.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
            let existing = components?.percentEncodedQueryItems ?? []
            components?.percentEncodedQueryItems =
                existing + [URLQueryItem(name: "initial_prompt", value: encoded)]
        }
        guard let endpoint = components?.url else { throw WhisperXError("invalid WhisperX URL") }

        let boundary = "distavo-\(UUID().uuidString)"
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let audio = try Data(contentsOf: wavURL)
        request.httpBody = Self.multipartBody(
            boundary: boundary, fieldName: "audio_file",
            filename: wavURL.lastPathComponent, mimeType: "audio/wav", fileData: audio)

        let (data, response): (Data, URLResponse)
        let began = Date()
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ServerFailure.transportError(error, service: "WhisperX", url: config.whisperxURL,
                                                  elapsed: Date().timeIntervalSince(began)) { WhisperXError($0) }
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ServerFailure.statusError(code: (response as? HTTPURLResponse)?.statusCode ?? -1,
                                            service: "WhisperX") { WhisperXError($0) }
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw WhisperXError("WhisperX returned non-object JSON")
        }
        return json
    }

    /// Build a single-file `multipart/form-data` body (testable in isolation).
    static func multipartBody(
        boundary: String, fieldName: String, filename: String, mimeType: String, fileData: Data
    ) -> Data {
        var body = Data()
        func append(_ string: String) { body.append(string.data(using: .utf8)!) }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(fieldName)\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(mimeType)\r\n\r\n")
        body.append(fileData)
        append("\r\n--\(boundary)--\r\n")
        return body
    }
}
