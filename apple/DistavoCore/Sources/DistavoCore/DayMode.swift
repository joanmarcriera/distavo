// DayMode.swift — settings, the per-Mac permission and the per-take sidecar of day mode ("record the day").
// Spec: docs/day-mode.md. The session rule is `DaySessionCutter`, the privacy rule `DayModeVoiceCheck`.
//
// Day mode is in the download (Direct) edition only: the app code is inside `#if EDITION_DIRECT`. What is
// here is pure and compiled into every edition, where nothing calls it.
//
// Permission (decision of 23 Nov 2026): the mode must not run on a Mac whose owner has not agreed (a client
// laptop). So it is off for every existing config and every fresh install, and "on" is not a flag: it is
// `allowed_machine`, a hash of THIS Mac's hardware id written when the owner answers the question in
// Settings. A config file copied, synced or migrated to another Mac carries a hash that does not match
// there, so day mode is off on that Mac until someone answers the question on it.

import CryptoKit
import Foundation

public struct DayModeConfig: Codable, Equatable, Sendable {
    /// `DayModeConsent.token` of the Mac this config allows day mode on; "" = not allowed anywhere.
    public var allowedMachine: String
    /// When the permission was given (yyyy-MM-dd), for the Settings text only.
    public var allowedOn: String
    /// Minutes without sound that end a session.
    public var sessionSilenceMinutes: Int
    /// Delete a session in which the owner's voice was not heard (decision of 23 Nov 2026). OFF by default
    /// (decided 2026-12-06: off on decode when the key is absent and for fresh installs; a config that saved
    /// `true` keeps it). Off = keep the session and say in the note that it would have been deleted.
    public var deleteWithoutMyVoice: Bool
    /// Ask the voice-activity detector first and set a take nobody spoke in aside without transcribing it, recording
    /// kept (`SpeechGate`, docs/day-mode.md "Empty rooms"). OFF on decode and for fresh installs.
    public var skipSilentTakes: Bool

    public static let silenceMinutesRange = 1...30
    public static let defaultSilenceMinutes = 4

    enum CodingKeys: String, CodingKey {
        case allowedMachine = "allowed_machine"
        case allowedOn = "allowed_on"
        case sessionSilenceMinutes = "session_silence_minutes"
        case deleteWithoutMyVoice = "delete_without_my_voice"
        case skipSilentTakes = "skip_silent_takes"
    }

    public init(allowedMachine: String = "", allowedOn: String = "",
                sessionSilenceMinutes: Int = DayModeConfig.defaultSilenceMinutes, deleteWithoutMyVoice: Bool = false,
                skipSilentTakes: Bool = false) {
        self.allowedMachine = allowedMachine
        self.allowedOn = allowedOn
        self.sessionSilenceMinutes = Self.clampSilence(sessionSilenceMinutes)
        self.deleteWithoutMyVoice = deleteWithoutMyVoice
        self.skipSilentTakes = skipSilentTakes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DayModeConfig()
        allowedMachine = (try? c.decodeIfPresent(String.self, forKey: .allowedMachine)).flatMap { $0 } ?? d.allowedMachine
        allowedOn = (try? c.decodeIfPresent(String.self, forKey: .allowedOn)).flatMap { $0 } ?? d.allowedOn
        sessionSilenceMinutes = Self.clampSilence(
            (try? c.decodeIfPresent(Int.self, forKey: .sessionSilenceMinutes)).flatMap { $0 } ?? d.sessionSilenceMinutes)
        deleteWithoutMyVoice = (try? c.decodeIfPresent(Bool.self, forKey: .deleteWithoutMyVoice)).flatMap { $0 } ?? d.deleteWithoutMyVoice
        skipSilentTakes = (try? c.decodeIfPresent(Bool.self, forKey: .skipSilentTakes)).flatMap { $0 } ?? d.skipSilentTakes
    }

    public static func clampSilence(_ m: Int) -> Int {
        min(max(m, silenceMinutesRange.lowerBound), silenceMinutesRange.upperBound)
    }
}

/// The per-Mac permission. `hardwareID` is the Mac's hardware UUID, read by the app (IOKit); nil when it could
/// not be read, and then nothing is ever allowed.
public enum DayModeConsent {
    /// What the question in Settings says. One place, so the tests and the window agree.
    public static let question = "This Mac is mine, or its owner has agreed to all-day recording."
    public static let explanation = "Day mode records the microphone and what this Mac plays for hours. "
        + "Do not switch it on on a Mac that belongs to an employer or a client unless they have agreed. "
        + "The answer is stored for this Mac only."

    /// What is stored instead of the hardware id itself (the config file may be synced or shared in a report).
    public static func token(hardwareID: String) -> String {
        let digest = SHA256.hash(data: Data(("distavo-day-mode:" + hardwareID.uppercased()).utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func isAllowed(_ config: DayModeConfig, hardwareID: String?) -> Bool {
        guard let hardwareID, !hardwareID.trimmingCharacters(in: .whitespaces).isEmpty,
              !config.allowedMachine.isEmpty else { return false }
        return config.allowedMachine == token(hardwareID: hardwareID)
    }

    /// The config after the owner answered yes on this Mac; unchanged when the hardware id is unknown.
    public static func allowing(_ config: DayModeConfig, hardwareID: String?, today: Date = Date(),
                                timeZone: TimeZone = .current) -> DayModeConfig {
        guard let hardwareID, !hardwareID.trimmingCharacters(in: .whitespaces).isEmpty else { return config }
        var out = config
        out.allowedMachine = token(hardwareID: hardwareID)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "yyyy-MM-dd"
        out.allowedOn = f.string(from: today)
        return out
    }

    public static func withdrawing(_ config: DayModeConfig) -> DayModeConfig {
        var out = config
        out.allowedMachine = ""; out.allowedOn = ""
        return out
    }

    /// A permission stored for another Mac (a copied or migrated config): Settings says so.
    public static func isForAnotherMac(_ config: DayModeConfig, hardwareID: String?) -> Bool {
        !config.allowedMachine.isEmpty && !isAllowed(config, hardwareID: hardwareID)
    }
}

/// `<base>.day.json` in the work folder: this take was recorded by day mode. Written when the take starts, so
/// a take recovered after a crash is still a day session; it moves with the other sidecars (prefix rule).
public struct DaySession: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version: Int
    /// Position of the take in its day, from 1.
    public var take: Int
    /// When the day recording was started.
    public var dayStarted: Date
    /// Set once the pipeline decided to KEEP the session. From then on it is never deleted: a retry, a
    /// reprocess or a later file of the same name does not get a second verdict.
    public var kept: Bool?
    /// The line the note carries when the session was kept without knowing the owner was in it.
    public var keptNote: String?
    /// When this recording started, for a take that was cut at new-meeting marks (`DaySessionParts`); nil otherwise.
    public var started: Date?
    /// Why the take this recording was cut from must not be deleted (`DayModeVoiceCheck.Reason`); the voices are
    /// still judged, only deletion is ruled out. nil for a take that was not cut or had nothing to protect it.
    public var takeProtection: String?

    public init(take: Int, dayStarted: Date, kept: Bool? = nil, keptNote: String? = nil) {
        self.version = Self.currentVersion; self.take = take; self.dayStarted = dayStarted
        self.kept = kept; self.keptNote = keptNote
    }

    /// The same session, decided: kept, with `note` for its note (nil = the owner was heard).
    public func keeping(note: String?) -> DaySession {
        var out = self
        out.kept = true; out.keptNote = note
        return out
    }

    public static func url(workDir: URL, base: String) -> URL {
        workDir.appendingPathComponent("\(base).day.json")
    }

    public static func load(workDir: URL, base: String) -> DaySession? {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)),
              let s = try? decoder.decode(DaySession.self, from: data), s.version <= currentVersion else { return nil }
        return s
    }

    public func save(workDir: URL, base: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        try encoder.encode(self).write(to: Self.url(workDir: workDir, base: base), options: .atomic)
    }

    public static func remove(workDir: URL, base: String) {
        try? FileManager.default.removeItem(at: url(workDir: workDir, base: base))
    }
}

/// A day take cut at its new-meeting marks (`live_assist.day_mode`): every part is a day session of its own, so the
/// voice check, the protections and the too-short rule apply to each. The later parts get their `.day.json` BEFORE
/// the cut, so none can reach the pipeline, or be recovered at a later launch, without it.
public enum DaySessionParts {
    /// Copies the day session of `takeBase` (which stays the first part, started at `takeStarted`) to each later
    /// part with its own start. False, and nothing written, when the take was no day session.
    ///
    /// Whatever protected the whole take protects every part of it: when the owner typed Quick Notes or marked a
    /// key moment in it, or it is long enough to be transcribed in parts, no part can be deleted
    /// (`takeProtection`). `takeSeconds` is the whole take's length.
    @discardableResult
    public static func write(workDir: URL, takeBase: String, partBases: [String], starts: [Date],
                             takeStarted: Date, takeSeconds: Double) throws -> Bool {
        guard var session = DaySession.load(workDir: workDir, base: takeBase) else { return false }
        session.takeProtection = DayModeVoiceCheck.protection(
            ownerNotes: DayModeVoiceCheck.ownerTouched(workDir: workDir, base: takeBase),
            transcribedInParts: takeSeconds > LongRecording.thresholdSeconds, channelLabelled: false)?.rawValue
        session.started = takeStarted
        try session.save(workDir: workDir, base: takeBase)
        for (base, start) in zip(partBases, starts) {
            var part = session
            part.started = start
            try part.save(workDir: workDir, base: base)
        }
        return true
    }

    /// The parts that were never cut.
    public static func remove(workDir: URL, bases: [String]) {
        for base in bases { DaySession.remove(workDir: workDir, base: base) }
    }
}

/// The lengths the menu offers. nil hours = until Stop.
public enum DayModeLength: Equatable, Sendable, CaseIterable {
    case twoHours, fourHours, eightHours, tenHours, untilStopped

    public var hours: Int? {
        switch self {
        case .twoHours: return 2
        case .fourHours: return 4
        case .eightHours: return 8
        case .tenHours: return 10
        case .untilStopped: return nil
        }
    }
    public var seconds: TimeInterval? { hours.map { TimeInterval($0) * 3600 } }
    public var menuTitle: String {
        hours.map { "For \($0) Hours" } ?? "Until I Stop"
    }
}
