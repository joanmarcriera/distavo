import Foundation
import DistavoCore

/// The marks of ONE running recording (`NewMeetingMarks`, Vikunja #6668) and the optional global hotkey that
/// drops one. Marks live in memory only (see the header of `NewMeetingMarks.swift` for why: a crash leaves the
/// `.part` that start-up recovery saves as one recording). The recording itself is never touched while it runs.
///
/// The hotkey follows `KeyMomentsModel` exactly: Carbon `RegisterEventHotKey` (no permission, sandbox safe),
/// registered only while a recording runs and only with `recording.new_meeting_marker` on, its failure mirrored to
/// `hotkeyErrorKey` for Settings. Its id (3) is distinct from the key-moment (1) and record (2) shortcuts, so the
/// three share one installed handler.
@MainActor
final class NewMeetingMarkModel {
    /// UserDefaults key the Settings section reads to show a registration failure.
    static let hotkeyErrorKey = "distavo.newMeeting.hotkeyError"

    /// The shortcut problem the owner was last told about, so it is said once per change (survives `end()`).
    var lastNotifiedProblem: String?

    private(set) var marks = NewMeetingMarks()
    private var startUptime: TimeInterval = 0
    private var running = false
    private let hotkey = KeyMomentHotkey(id: 3, label: "new-meeting")
    private var onPress: (@MainActor () -> Void)?

    var count: Int { marks.count }
    /// A recording with the marker switched on is running.
    var isRunning: Bool { running }

    /// A recording started; `startUptime` is the monotonic clock reading the tick clock of the recorder began at.
    /// Returns a message when the hotkey was requested but could not be registered.
    @discardableResult
    func begin(startUptime: TimeInterval, hotkey spec: HotkeySpec?, onPress: @escaping @MainActor () -> Void) -> String? {
        end()
        self.startUptime = startUptime
        self.onPress = onPress
        running = true
        return updateHotkey(spec)
    }

    /// (Re)register the hotkey for the running recording, or release it with nil.
    @discardableResult
    func updateHotkey(_ spec: HotkeySpec?) -> String? {
        hotkey.unregister()
        UserDefaults.standard.removeObject(forKey: Self.hotkeyErrorKey)
        guard running, let spec, let onPress else { return nil }
        if let failure = hotkey.register(spec, onPress: onPress) {
            UserDefaults.standard.set(failure, forKey: Self.hotkeyErrorKey)
            return failure
        }
        return nil
    }

    /// Adds a mark at the elapsed time of `uptime`. The elapsed seconds, or nil when refused.
    func mark(atUptime uptime: TimeInterval) -> Double? {
        guard running else { return nil }
        let elapsed = uptime - startUptime
        return marks.add(at: elapsed) ? elapsed : nil
    }

    /// Takes the latest mark back; its time, or nil when there is none.
    func removeLast() -> Double? { running ? marks.removeLast() : nil }

    /// The recording ended (or was thrown away) or the option was switched off: no marks, no hotkey.
    func end() {
        hotkey.unregister()
        UserDefaults.standard.removeObject(forKey: Self.hotkeyErrorKey)
        marks = NewMeetingMarks()
        onPress = nil
        running = false
    }
}
