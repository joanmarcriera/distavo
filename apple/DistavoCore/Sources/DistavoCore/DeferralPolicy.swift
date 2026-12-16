// DeferralPolicy.swift - what a RetryableDependencyError means for THIS recording (Vikunja #7048).
//
// `Pipeline.processOne` defers a recording while a dependency is away (backoff 60 s doubling to 30 min). Two
// things must not go on for ever in silence:
//  - a server that stays away: when the third deferral is made (`attemptsSoFar` 2, the count before it) the owner
//    gets ONE notification with the reason, "Still waiting for <server>: <reason>; check the URL in Settings."
//    Only for errors that name a server (the HTTP clients do); a model download or a full disk has its own words.
//    The later deferrals (4, 5, ...) say nothing more: one notice per recording.
//  - an error with a `retryLimit` (a plain HTTP 500: an Ollama whose runner crashed or ran out of memory):
//    retried that many times, then it fails with its own message, like any other failure.
// Pure: the pipeline passes `state.deferredAttempt(base)`.

import Foundation

public enum DeferralPolicy {
    /// The deferral that makes the count reach this number carries the notice.
    public static let noticeAtAttempt = 3

    public enum Action: Equatable, Sendable {
        /// Keep the recording pending; `notice` = the one notification text, when it is due.
        case `defer`(notice: String?)
        /// The retries are used up: fail with this message.
        case fail(message: String)
    }

    public static func decide(error: RetryableDependencyError, attemptsSoFar: Int) -> Action {
        if let limit = error.retryLimit, attemptsSoFar >= limit { return .fail(message: error.message) }
        guard let server = error.server, attemptsSoFar + 1 == noticeAtAttempt else { return .defer(notice: nil) }
        let reason = error.message.trimmingCharacters(in: CharacterSet(charactersIn: ". \n"))
        return .defer(notice: "Still waiting for \(server): \(reason); check the URL in Settings.")
    }
}
