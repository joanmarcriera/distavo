// LiveModelInstall.swift — "Install the Live Speech Model": what the button shows, when Live Assist is tried again,
// and where the download lands. Spec: docs/live-assist.md, "Installing the live speech model".
//
// The owner pressing the button is the consent, also during a recording. Distavo never starts it by itself.
//
// A half-downloaded folder must never count as installed (FluidAudio only checks that the files' folders exist, and
// loading such a folder makes it download again on its own). So the download goes to `stagingDirectory` and only a
// finished one is moved into place (`commit`).
//
// Retry (`retry`): only when this session was blocked for the missing model. An ordinary take starts live text if it
// still records; a day session is released (hold and notice cleared) and loads now if it is active and recording,
// else at its next tick or take.
//
// Test hook (DEBUG + test home only): `DISTAVO_TEST_MODEL_SOURCE=<folder>` makes the "download" a slow copy of that
// folder, so the whole path runs without the network. `DISTAVO_TEST_MODELS_DIR` pointing at an empty folder is how
// "missing" is simulated.

import Foundation

public enum LiveModelInstallState: Equatable, Sendable {
    case missing
    /// Another model operation (a transcription) holds the models; the download has not begun.
    case waiting
    case downloading(percent: Int)
    case preparing
    case failed(String)
    case installed

    public var inProgress: Bool {
        switch self {
        case .waiting, .downloading, .preparing: return true
        case .missing, .failed, .installed: return false
        }
    }

    public var offersInstall: Bool {
        switch self {
        case .missing, .failed: return true
        default: return false
        }
    }

    public var text: String {
        switch self {
        case .missing:
            return "The live speech model is not on this Mac (about \(LiveModelInstall.downloadMB) MB)."
        case .waiting: return "Waiting for the current transcription to finish\u{2026}"
        case .downloading(let percent): return "Downloading the live speech model: \(percent)%"
        case .preparing: return "Preparing the live speech model\u{2026}"
        case .failed(let why): return why
        case .installed: return "Live speech model: Installed"
        }
    }

    /// What is on disk now. A running install is left alone; a failure stays on screen until the model is there.
    public func refreshed(onDisk: Bool) -> LiveModelInstallState {
        if inProgress { return self }
        if onDisk { return .installed }
        if case .failed = self { return self }
        return .missing
    }

    /// One progress callback of the downloader. It reports the download as the first half of its fraction and the
    /// compile as the second, and starts again for each model file group: the percentage never goes back, and a late
    /// callback after the run ended changes nothing.
    public func progressed(fraction: Double, compiling: Bool) -> LiveModelInstallState {
        guard inProgress else { return self }
        if compiling || self == .preparing { return .preparing }
        let percent = fraction.isFinite ? Int(min(max(fraction * 200, 0), 100)) : 0
        if case .downloading(let before) = self { return .downloading(percent: max(before, percent)) }
        return .downloading(percent: percent)
    }
}

public enum LiveInstallRetry: Equatable, Sendable {
    case nothing
    /// An ordinary take that still records: start live text now.
    case startTake
    /// A day session that is active and recording: clear the hold and load now.
    case attachDay
    /// A day session that is not active, or between takes: clear the hold; the next tick or take loads it.
    case releaseDay
}

public enum LiveModelInstall {
    /// The catalog model live text runs on.
    public static let modelID = "parakeet-tdt-v3"
    public static var downloadMB: Int { EmbeddedModelCatalog.model(id: modelID).downloadMB }
    public static let buttonTitle = "Install the Live Speech Model"

    public static func retry(blockedOnModel: Bool, modelPresent: Bool, isDaySession: Bool, dayActive: Bool,
                             recording: Bool, attached: Bool) -> LiveInstallRetry {
        guard blockedOnModel, modelPresent, !attached else { return .nothing }
        if isDaySession { return dayActive && recording ? .attachDay : .releaseDay }
        return recording ? .startTake : .nothing
    }

    /// Why an install failed, in plain words.
    public static func failureText(_ error: Error) -> String {
        // The only retryable error on this path is the free-space check before the download.
        if error is RetryableDependencyError || isNoRoom(error as NSError) {
            return "Not enough free disk space: installing needs about \(downloadMB * 2) MB free."
        }
        if isNetwork(error as NSError) {
            return "No network, or the model server could not be reached. Check the connection and try again."
        }
        return "The install failed: \(error.localizedDescription)"
    }

    private static func chain(_ error: NSError) -> [NSError] {
        var all = [error]
        while all.count < 8, let next = all[all.count - 1].userInfo[NSUnderlyingErrorKey] as? NSError { all.append(next) }
        return all
    }

    private static func isNoRoom(_ error: NSError) -> Bool {
        chain(error).contains {
            ($0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC))
                || ($0.domain == NSCocoaErrorDomain && $0.code == NSFileWriteOutOfSpaceError)
        }
    }

    private static func isNetwork(_ error: NSError) -> Bool {
        chain(error).contains { $0.domain == NSURLErrorDomain }
    }

    // MARK: Staging

    /// Beside the model folder, on the same volume, with the same last component (the downloader derives its folder
    /// from it).
    public static func stagingDirectory(for model: URL) -> URL {
        model.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("parakeet-installing", isDirectory: true)
            .appendingPathComponent(model.lastPathComponent, isDirectory: true)
    }

    /// Move a finished download into place. The caller has already seen that `model` is not a complete model.
    public static func commit(staging: URL, to model: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: model.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: model.path) { try fm.removeItem(at: model) }
        try fm.moveItem(at: staging, to: model)
        try? fm.removeItem(at: staging.deletingLastPathComponent())
    }

    // MARK: Test hook

    public static let testSourceKey = "DISTAVO_TEST_MODEL_SOURCE"

    public static func testSource(environment: [String: String] = ProcessInfo.processInfo.environment,
                                  isTestHome: Bool = LiveTestAudio.isTestHome) -> URL? {
        #if DEBUG
        guard isTestHome, let p = environment[testSourceKey], !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
        #else
        return nil
        #endif
    }
}
