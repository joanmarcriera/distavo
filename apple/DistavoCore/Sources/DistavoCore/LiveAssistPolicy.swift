// LiveAssistPolicy.swift — whether live assist starts when a recording starts, and why not. Spec: docs/live-assist.md.
//
// One pure decision, made by the app (`LiveAssistController`) when a recording starts, when live assist is switched
// on during one (`LiveAssistSwitch`) and, in a day, each time the model is loaded:
//  - `.off`: say nothing and open no panel. The master switch `live_assist.enabled` is off, or the recording is a
//    day-mode take without `live_assist.day_mode`.
//  - `.blocked(reason)`: the owner asked for live assist but it cannot run for this recording; the panel opens and
//    shows the reason. No transcriber is started, nothing is downloaded.
//  - `.start(canPause:)`: start the live transcriber. `canPause` is true when the meeting language is not known
//    (`transcribe.language` on auto): the panel then offers "Pause live text" for a meeting that turns out not to
//    be English.
//
// Order of the checks (the first that applies wins): master switch, day mode, Apple silicon, language, model.
// Language is English only for now (measured in docs/live-transcript-spike.md: Parakeet has no Catalan, and a
// Catalan meeting through it is wrong-language text). A meeting is NOT English when:
//  - the per-recording language is known and is not English (it usually is not known at start: pass nil), or
//  - `transcribe.language` is pinned to a non-English code.
// On auto it starts, whatever "Languages I speak" says (the owner pauses it for a non-English meeting).
// Codes compare on their base, case-insensitively: "en", "EN", "en-GB", "en_US" are English; "", "auto" are auto.
// The model check never downloads: the Fast (Parakeet) model must already be on disk. When it is missing the panel
// offers to install it (`LiveModelInstall`: only the owner's click starts a download) and the decision is retried.
//
// `LiveRequestGate`: Catch me up and Ask send at most one request to the local model at a time. While one runs,
// or while a pipeline pass holds the machine (`outsideBusy`), ONE more is queued; anything beyond that is
// answered "busy" instead of piling up. A queued request never starts while outside work is busy, also when that
// work began while the previous request ran (`finished(outsideBusy:)`): it stays queued for `startQueued`.
//
// `isOff` is the first check of `decide` on its own: the app asks it BEFORE the hardware probe and the model-on-disk
// check, so nothing at all runs when the option is off. `LiveSilence` cuts a dropped-audio gap into bounded blocks so
// the clock advances without one array of the whole gap (a 3-minute model load is 11 MB per side).

import Foundation

public enum LiveAssistDecision: Equatable, Sendable {
    case off
    case blocked(String)
    case start(canPause: Bool)
}

public enum LiveAssistPolicy {
    public static let englishOnly = "Live text is available for English meetings only."
    public static let modelMissing = "Live text needs the Fast (Parakeet) transcription model (about \(LiveModelInstall.downloadMB) MB), which is not on this Mac yet. Press \u{201C}\(LiveModelInstall.buttonTitle)\u{201D} to get it; Distavo never downloads it by itself."
    public static let needsAppleSilicon = "Live text needs a Mac with Apple silicon."

    public static func decide(config: Config, isDayMode: Bool, hardwareSupported: Bool, modelPresent: Bool,
                              recordingLanguage: String? = nil) -> LiveAssistDecision {
        guard !isOff(config: config, isDayMode: isDayMode) else { return .off }
        guard hardwareSupported else { return .blocked(needsAppleSilicon) }
        // The most specific language wins: the recording's own, then the pinned setting.
        let known = [recordingLanguage ?? "", config.transcribe.language].first { !isAuto($0) }
        if let known, !isEnglish(known) { return .blocked(englishOnly) }
        guard modelPresent else { return .blocked(modelMissing) }
        return .start(canPause: known == nil)
    }

    /// Master switch off, or a day-mode take without `live_assist.day_mode`: live assist does not start and no
    /// probe is needed.
    public static func isOff(config: Config, isDayMode: Bool) -> Bool {
        !config.liveAssist.enabled || (isDayMode && !config.liveAssist.dayMode)
    }

    public static func isAuto(_ code: String) -> Bool {
        let c = code.trimmingCharacters(in: .whitespaces).lowercased()
        return c.isEmpty || c == "auto"
    }

    public static func isEnglish(_ code: String) -> Bool {
        let base = code.trimmingCharacters(in: .whitespaces).lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        return base == "en"
    }
}

public enum LiveRequestAdmission: Equatable, Sendable {
    /// Run it now.
    case run
    /// Waiting for the running request or the pipeline pass to end.
    case queued
    /// One is running and one is already waiting: show "busy", do not send it.
    case busy
}

/// At most one request running and one waiting (see the file header).
public struct LiveRequestGate<Request> {
    public private(set) var isRunning = false
    public private(set) var queued: Request?

    public init() {}

    public mutating func submit(_ request: Request, outsideBusy: Bool) -> LiveRequestAdmission {
        if !isRunning, !outsideBusy, queued == nil { isRunning = true; return .run }
        guard queued == nil else { return .busy }
        queued = request
        return .queued
    }

    /// The running request ended. Returns the queued one, which is now running, or nil (nothing runs). With outside
    /// work busy the queued one stays queued (nil): the caller keeps polling `startQueued`.
    public mutating func finished(outsideBusy: Bool) -> Request? {
        isRunning = false
        guard !outsideBusy, let next = queued else { return nil }
        queued = nil
        isRunning = true
        return next
    }

    /// Nothing runs and the outside work ended: the queued request starts (returned), or nil.
    public mutating func startQueued(outsideBusy: Bool) -> Request? {
        guard !isRunning, !outsideBusy, let next = queued else { return nil }
        queued = nil
        isRunning = true
        return next
    }

    public mutating func reset() { isRunning = false; queued = nil }
}

public enum LiveSilence {
    /// Sizes of the blocks that make up `total` silent samples, each at most `block` (none when `total <= 0`).
    public static func blockSizes(total: Int, block: Int) -> [Int] {
        guard total > 0, block > 0 else { return [] }
        var sizes = [Int](repeating: block, count: total / block)
        if total % block > 0 { sizes.append(total % block) }
        return sizes
    }
}
