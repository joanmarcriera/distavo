import Foundation

/// How the WhisperX and Ollama clients sort a failed request (Vikunja #7048). The rule of the pipeline is
/// "a temporarily-absent dependency defers; it never fails": `iterPending` skips a `.failed` base forever, so a
/// recording failed over a server that restarted a minute later is never retried.
///
/// * the server is away for a while -> `RetryableDependencyError` (the recording stays pending, backing off):
///   a connection that drops, a timeout, a refused or unreachable host, and HTTP 408, 429, 502, 503, 504
///   (a proxy, an overloaded or restarting server). The message is the same actionable text as before.
///   A TIMEOUT is judged by how long the request ran (`longRunningSeconds`): one that gave up early is a server
///   that did not answer (defer); one that ran for minutes was working on this file and is a failure.
/// * a plain HTTP 500 (an Ollama whose runner crashed or ran out of memory) -> retried for the first
///   `plainServerErrorRetries` attempts of that recording (`RetryableDependencyError.retryLimit`, counted by
///   `DeferralPolicy` from the deferral marker), then it fails with its message.
/// * a cancelled request (a pause, a quit) -> `CancellationError`: not a verdict on the file.
/// * anything else -> the client's own error, which fails the recording: a 4xx about the request or the audio,
///   an unreadable answer.
enum ServerFailure {
    /// A timeout after a request ran this long is not "the server is away".
    static let longRunningSeconds: TimeInterval = 120
    static let plainServerErrorRetries = 3

    static func isTransientStatus(_ code: Int) -> Bool {
        [408, 429, 502, 503, 504].contains(code)
    }

    static func isTransientTransport(_ error: Error, elapsed: TimeInterval) -> Bool {
        if (error as? URLError)?.code == .timedOut, elapsed >= longRunningSeconds { return false }
        if let urlError = error as? URLError, urlError.code == .resourceUnavailable { return true }
        return NetworkScope.describesOfflineFailure(error)
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        return (error as? URLError)?.code == .cancelled
    }

    /// The error to throw for a request that never produced a response.
    /// `elapsed`: seconds the request ran before it failed.
    static func transportError(_ error: Error, service: String, url: String, elapsed: TimeInterval,
                               make: (String) -> Error) -> Error {
        if isCancellation(error) { return CancellationError() }
        let message = NetworkScope.friendlyError(error, service: service, url: url)
        return isTransientTransport(error, elapsed: elapsed) ? RetryableDependencyError(message, server: service) : make(message)
    }

    /// The error to throw for a non-2xx answer.
    static func statusError(code: Int, service: String, make: (String) -> Error) -> Error {
        let message = "\(service) request failed: HTTP \(code)"
        if isTransientStatus(code) { return RetryableDependencyError(message + " - will retry", server: service) }
        if code == 500 { return RetryableDependencyError(message, server: service, retryLimit: plainServerErrorRetries) }
        return make(message)
    }
}
