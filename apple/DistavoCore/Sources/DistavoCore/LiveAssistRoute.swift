// LiveAssistRoute.swift — how Catch me up and Ask reach the local model. Spec: docs/live-assist.md.
//
// The same route as Ask Your Notes (`AskNotes.chooseTarget`, docs/ask-local-only.md): the Ollama endpoint is
// resolved ONCE per request, every address must be local (loopback, RFC 1918, link-local, ULA), and the pinned
// endpoint is what the completion uses; anything unverifiable fails closed and nothing is sent. The answer goes
// through the `AskDeps.complete` the app wires (its no-redirect, no-proxy session).
//
// Differences from Ask, all deliberate:
//  - Ollama only. When summaries are set to the on-device model (`summarise.backend` "embedded" with
//    `embedded_enabled`), the live helpers are off with a reason: the on-device model is busy or slow while
//    the recorder and the live transcriber run, and two on-device generations at once are not allowed.
//  - A hard timeout (`defaultTimeout`, 60 s) per request: a live answer that comes later is useless.
//  - `num_predict` is set to the helper's own output budget.
// `endpointReason` is the check the panel runs when it opens, to disable the buttons with a reason for an
// endpoint that is not local; a server that does not resolve (it may only be down) leaves them on.

import Foundation

public struct LiveTimeoutError: LocalizedError, Equatable {
    public let seconds: Double
    public var errorDescription: String? {
        "The local model did not answer within \(Int(seconds.rounded())) seconds."
    }
}

public enum LiveAssistRoute {
    public static let defaultTimeout: TimeInterval = 60

    public enum Resolved {
        case model(LiveModel, contextSize: Int)
        case unavailable(String)
    }

    /// nil = the summary backend can serve the live helpers.
    public static func backendReason(_ config: Config) -> String? {
        let s = config.summarise
        guard s.backend == "embedded", s.embeddedEnabled else { return nil }
        return "Catch me up and Ask use Ollama. Summaries are set to the on-device model, so they are off."
    }

    /// nil = nothing known against the configured endpoint (local, or not resolvable right now).
    public static func endpointReason(_ config: Config,
                                      resolver: @escaping NetworkScope.HostResolver = NetworkScope.systemResolver) async -> String? {
        if let why = backendReason(config) { return why }
        let s = config.summarise
        let url = s.backend == "local" ? s.local.url : s.server.url
        switch await AskEndpointGuard.resolveBounded(url, resolver: resolver) {
        case .success: return nil
        case .failure(let f): return f.kind == .unresolved ? nil : f.message
        }
    }

    /// The model for ONE request (resolve again for the next: the endpoint is checked every time).
    public static func resolve(config: Config, deps: AskDeps, timeout: TimeInterval = defaultTimeout) async -> Resolved {
        if let why = backendReason(config) { return .unavailable(why) }
        switch await AskNotes.chooseTarget(config, deps) {
        case .use(let target, let endpoint):
            guard case .ollama = target, let endpoint else {
                return .unavailable("Catch me up and Ask need a local Ollama server.")
            }
            let complete = UncheckedSendable(deps.complete)
            let base = config.summarise.options
            let model: LiveModel = { prompt, maxTokens in
                var options = base
                options.numPredict = maxTokens
                return try await withTimeout(timeout) {
                    try await complete.value(prompt, target, options, maxTokens, endpoint)
                }
            }
            return .model(model, contextSize: AskBackend.contextSize(target, options: base))
        case .deferred(let why), .refused(let why), .failed(let why):
            return .unavailable(why)
        }
    }

    /// Runs `operation`, or throws `LiveTimeoutError` after `seconds` (the operation is cancelled).
    public static func withTimeout<T>(_ seconds: TimeInterval,
                                      _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let box = UncheckedSendable(operation)
        return try await withThrowingTaskGroup(of: UncheckedSendable<T>.self) { group in
            group.addTask { UncheckedSendable(try await box.value()) }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw LiveTimeoutError(seconds: seconds)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw LiveTimeoutError(seconds: seconds) }
            return first.value
        }
    }
}

/// Carries a value the compiler cannot prove Sendable across a task boundary. Used only for closures and values
/// that are never mutated after capture.
struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
