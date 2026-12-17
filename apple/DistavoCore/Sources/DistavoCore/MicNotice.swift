import Foundation

// MicNotice.swift — the buttons of the "your microphone is silent" notification and what each click does
// (Vikunja #3930, #4022). Pure: the app target only renders it (UNNotificationCategory, NSAlert pop-up, NSWorkspace).
//
//  * `MicNoticePlan`   which buttons for which diagnosis. Follows `MicDiagnosis.actions`; "Switch Input…" is dropped
//                      when there is no other real input to switch to. A notification's buttons belong to its
//                      CATEGORY, so every button set a plan can have is listed in `allCategories` and registered once.
//  * `MicSettingsTarget` which System Settings pane "Open Microphone Settings" opens (Privacy for a permission
//                      problem, Sound > Input otherwise). Opened only on the owner's click, never by itself.
//  * `MicInputChooser` what the "Switch Input…" pop-up lists: real inputs only (the loopbacks and Distavo's own
//                      aggregate are out, `MicCandidates.isReal`), names sanitised, the current one marked.
//  * `MicNoticeClick`  a click that arrives after the recording ended (or on another recording's notice).
//  * `MicManualSwitch` what to do with the chosen input once the chooser closed (the pop-up is modal: the recording
//                      may have ended, or the device been unplugged, while it was open).
//  * `MicInputMute`    the verdict from the Core Audio mute / input-volume readings the app takes of the current input.

public enum MicNoticeButton: String, CaseIterable, Sendable {
    case openSettings = "distavo.mic.settings"
    case switchInput = "distavo.mic.switch"
    case ignore = "distavo.mic.ignore"

    public var title: String {
        switch self {
        case .openSettings: return "Open Microphone Settings"
        case .switchInput: return "Switch Input\u{2026}"
        case .ignore: return "Ignore"
        }
    }

    /// nil for anything that is not one of the three buttons (the banner's default tap, a dismissal).
    public init?(actionID: String) {
        guard let b = MicNoticeButton(rawValue: actionID) else { return nil }
        self = b
    }

    fileprivate var short: String {
        switch self { case .openSettings: return "settings"; case .switchInput: return "switch"; case .ignore: return "ignore" }
    }
}

public enum MicSettingsTarget: String, Equatable, Sendable {
    /// Privacy & Security > Microphone: the permission is the problem.
    case privacyMicrophone
    /// Sound settings (the Input tab is one click in): the device is the problem.
    case soundInput

    public var urlString: String {
        switch self {
        case .privacyMicrophone: return "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .soundInput: return "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        }
    }
}

public struct MicNoticePlan: Equatable, Sendable {
    public let buttons: [MicNoticeButton]
    public let settings: MicSettingsTarget

    public static let categoryPrefix = "distavo.micsilent."
    public var categoryID: String { Self.categoryID(for: buttons) }
    private static func categoryID(for buttons: [MicNoticeButton]) -> String {
        categoryPrefix + buttons.map(\.short).joined(separator: "-")
    }

    /// `otherInputs`: real inputs the recording could move to besides the one it is on (`MicInputChooser.otherInputs`).
    public static func make(diagnosis: MicDiagnosis.Result, otherInputs: Int) -> MicNoticePlan {
        var buttons: [MicNoticeButton] = diagnosis.actions.map {
            switch $0 {
            case .openMicrophoneSettings: return .openSettings
            case .switchInput: return .switchInput
            case .ignore: return .ignore
            }
        }
        if otherInputs < 1 { buttons.removeAll { $0 == .switchInput } }
        let permissionProblem = diagnosis.cause == .permissionDenied || diagnosis.cause == .permissionNotAsked
            || diagnosis.cause == .permissionRestricted
        return MicNoticePlan(buttons: buttons, settings: permissionProblem ? .privacyMicrophone : .soundInput)
    }

    /// Every distinct button set `make` can return (all permissions, with and without a named input, muted or not,
    /// with and without another input): the app registers one notification category for each.
    public static var allCategories: [MicNoticePlan] {
        var seen = Set<String>()
        var out: [MicNoticePlan] = []
        let permissions: [MicDiagnosis.Permission] = [.granted, .denied, .undetermined, .restricted]
        for p in permissions {
            for name in [nil, "x"] as [String?] {
                for muted in [false, true] {
                    for others in [0, 1] {
                        let plan = make(diagnosis: MicDiagnosis.diagnose(permission: p, inputName: name, inputMuted: muted),
                                        otherInputs: others)
                        if seen.insert(plan.categoryID).inserted { out.append(plan) }
                    }
                }
            }
        }
        return out
    }

    /// The buttons of a registered category id (nil for an id that is not one of ours).
    public static func buttons(forCategory id: String) -> [MicNoticeButton]? {
        allCategories.first { $0.categoryID == id }?.buttons
    }
}

public struct MicInputChoice: Equatable, Sendable {
    public let id: String
    /// Sanitised, capped, never empty, distinct within the list.
    public let title: String
    public let isCurrent: Bool
    /// What the pop-up shows: the title, with "(current)" on the input the recording is on.
    public var label: String { isCurrent ? title + " (current)" : title }
}

public enum MicInputChooser {
    /// Real inputs (the current one first when it is a real one), each id once.
    public static func choices(devices: [InputDeviceInfo], currentID: String?) -> [MicInputChoice] {
        let ordered = MicCandidates.ordered(devices: devices, defaultID: currentID)
        var used: [String: Int] = [:]
        return ordered.map { d in
            var title = RecordingInput.sanitisedName(d.name)
            if title.isEmpty { title = RecordingInput.sanitisedName(d.id) }
            if title.isEmpty { title = "Input" }
            // Two devices called alike (two identical USB microphones) must stay tellable apart.
            let n = (used[title] ?? 0) + 1
            used[title] = n
            if n > 1 { title += " (\(n))" }
            return MicInputChoice(id: d.id, title: title, isCurrent: d.id == currentID)
        }
    }

    /// How many real inputs the recording could move to (the current one does not count).
    public static func otherInputs(devices: [InputDeviceInfo], currentID: String?) -> Int {
        choices(devices: devices, currentID: currentID).filter { !$0.isCurrent }.count
    }
}

public enum MicNoticeClick {
    public enum Outcome: Equatable, Sendable {
        /// Carry the click out.
        case act
        /// The recording the notice was about has ended.
        case recordingEnded
        /// Another recording is running now: a left-over notice must never act on it.
        case otherRecording
    }

    /// `noticeToken` is the token the notice was posted with, `currentToken` the running recording's (nil = none).
    /// "Open Microphone Settings" is harmless and still useful after the recording, so it always acts.
    public static func resolve(_ button: MicNoticeButton, noticeToken: String?, currentToken: String?) -> Outcome {
        if button == .openSettings { return .act }
        guard let currentToken else { return .recordingEnded }
        guard let noticeToken, noticeToken == currentToken else { return .otherRecording }
        return .act
    }

    /// The ONE notification for a stale click that would have changed something (nil for `.act`).
    public static func notice(for outcome: Outcome) -> (title: String, body: String)? {
        switch outcome {
        case .act: return nil
        case .recordingEnded: return MicManualSwitch.notice(for: .recordingEnded)
        case .otherRecording:
            return ("That warning is out of date", "That warning was for an earlier recording. The microphone was not changed.")
        }
    }
}

public enum MicManualSwitch {
    public enum Decision: Equatable, Sendable {
        case switchTo(String)
        case alreadyCurrent
        case recordingEnded
        case deviceGone
    }

    /// Re-checked AFTER the chooser closed (it is modal; the world moved on): the same recording must still be
    /// running, the chosen input still plugged in and a real one, and not the one already recording.
    public static func decide(chosenID: String, currentID: String?, available: [InputDeviceInfo],
                              noticeToken: String?, currentToken: String?) -> Decision {
        guard let currentToken, let noticeToken, currentToken == noticeToken else { return .recordingEnded }
        guard MicCandidates.ordered(devices: available, defaultID: nil).contains(where: { $0.id == chosenID }) else { return .deviceGone }
        if chosenID == currentID { return .alreadyCurrent }
        return .switchTo(chosenID)
    }

    /// The ONE notification for an outcome that changes nothing (nil for `.switchTo`).
    public static func notice(for decision: Decision) -> (title: String, body: String)? {
        switch decision {
        case .switchTo: return nil
        case .recordingEnded:
            return ("The recording has ended", "The microphone was not changed: the recording this warning was about has already ended.")
        case .deviceGone:
            return ("That input is no longer available", "The microphone was not changed: the input you chose has been unplugged or is not available.")
        case .alreadyCurrent:
            return ("Already recording from that input", "The microphone was not changed.")
        }
    }

    /// The switch itself failed. `stillOn` is the input the recording is on now (nil when unknown).
    public static func failureNotice(chosen: String, stillOn: String?) -> (title: String, body: String) {
        let c = RecordingInput.sanitisedName(chosen)
        let chosenName = c.isEmpty ? "the chosen input" : c
        if let stillOn, !RecordingInput.sanitisedName(stillOn).isEmpty {
            return ("Could not switch the microphone",
                    "Distavo could not use \(chosenName). It is still recording from \(RecordingInput.sanitisedName(stillOn)).")
        }
        return ("Could not switch the microphone", "Distavo could not use \(chosenName). Nothing was changed.")
    }
}

public enum MicInputMute {
    /// `muteFlags`: the Core Audio mute value of each element the device has (the main element, or each channel when
    /// there is none). `volumes`: its input volume scalars, likewise. A device without either property is not
    /// muted. Muted = every mute flag set, or every volume zero: one live channel is a live microphone.
    public static func isMuted(muteFlags: [UInt32], volumes: [Float]) -> Bool {
        if !muteFlags.isEmpty, muteFlags.allSatisfy({ $0 != 0 }) { return true }
        if !volumes.isEmpty, volumes.allSatisfy({ $0.isFinite && $0 <= 0.0001 }) { return true }
        return false
    }
}
