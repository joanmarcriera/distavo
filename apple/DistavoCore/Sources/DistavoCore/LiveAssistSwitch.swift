// LiveAssistSwitch.swift — the menu's "Live Assist…" and a change of its switches while something records.
// Spec: docs/live-assist.md, "Switching it on during a recording".
//
// Owner's rule (2026-12-22): no trip to Settings. The item is in the menu while ANY recording runs, and clicking it
// is the consent:
//  - `.show`: everything it needs is already on: just the panel.
//  - `.switchOn`: the master switch is off, or (day recording) `live_assist.day_mode` is: the click switches on what
//    is missing (`switchedOn`), the app saves it, and live text starts for the recording that runs now.
//  - `.explain(reason)`: it cannot run here (no Apple silicon, a meeting language pinned to non-English): the panel
//    shows why and nothing is switched on, so later recordings do not open a panel that only says no. A missing
//    live model is NOT one of these: it is switched on, and the panel offers to install the model.
//
// `follow` is the same rule for a Settings save (and for the click, after `switchedOn`): switched on during a
// recording = begin; switched off = end the live session; a session that is still wanted is left alone, so an
// unrelated save never restarts it and loses its text. Pure.

import Foundation

public enum LiveAssistSwitch {
    public enum Click: Equatable, Sendable {
        case show
        case switchOn
        case explain(String)
    }

    public enum Follow: Equatable, Sendable { case begin, end, nothing }

    /// Whether the menu offers "Live Assist…". Nothing about this Mac or the settings hides it.
    public static func offered(recording: Bool) -> Bool { recording }

    /// The config after the owner's click: the master switch, and for a day recording `day_mode` too.
    public static func switchedOn(_ config: Config, isDayMode: Bool) -> Config {
        var on = config
        on.liveAssist.enabled = true
        if isDayMode { on.liveAssist.dayMode = true }
        return on
    }

    public static func click(config: Config, isDayMode: Bool, hardwareSupported: Bool) -> Click {
        let on = switchedOn(config, isDayMode: isDayMode)
        guard on != config else { return .show }
        // The model is taken as present: without it the switch still goes on, and the panel offers the install.
        if case .blocked(let why) = LiveAssistPolicy.decide(config: on, isDayMode: isDayMode,
                                                            hardwareSupported: hardwareSupported, modelPresent: true) {
            return .explain(why)
        }
        return .switchOn
    }

    public static func follow(config: Config, isDayMode: Bool, recording: Bool, hasSession: Bool) -> Follow {
        guard recording else { return .nothing }
        let wanted = !LiveAssistPolicy.isOff(config: config, isDayMode: isDayMode)
        if wanted == hasSession { return .nothing }
        return wanted ? .begin : .end
    }
}
