import SwiftUI
import AppKit
import DistavoCore

/// Recording pane, "New meeting marker" section (Vikunja #6668): "Mark New Meeting" in the menu while a recording
/// runs, and an optional global shortcut. At Stop the recording is cut at the marks, each part named by its own
/// start and asked about its own speakers. Off by default, also for fresh installs. Shown only where the built-in
/// recorder exists (macOS 14.4+), in all three editions.
struct NewMeetingMarkerSection: View {
    @ObservedObject var model: SettingsModel
    /// Set by the recorder when the last registration failed (combination taken, or the same as another shortcut).
    @AppStorage(NewMeetingMarkModel.hotkeyErrorKey) private var hotkeyError = ""

    var body: some View {
        TourSection("New meeting marker", anchor: "new-meeting-marker") {
            Toggle("Offer Mark New Meeting while recording",
                   isOn: $model.draft.recording.newMeetingMarker)
                .withHelp("For a call that runs straight into the next one without a stop. While a recording runs, the menu has Mark New Meeting: click it when the next meeting begins. The recording goes on untouched. When you stop, Distavo cuts it at each mark, names each part by its own start and asks who was in each one, so every meeting gets its own note. Every second is kept. A mark that would leave a part under 30 seconds is ignored, and Remove Last New-Meeting Mark takes a wrong click back. If Distavo quits or the disk cannot be written, the recording is saved whole; Notes > Split Recording… can cut it afterwards.")
            if model.draft.recording.newMeetingMarker {
                Toggle("Mark with a keyboard shortcut",
                       isOn: $model.draft.recording.newMeetingHotkeyEnabled)
                    .withHelp("The shortcut marks a new meeting from any app, without switching windows. It is only active during a recording and needs no extra permission. The menu bar icon flips for a moment to show it was heard; there is no sound, so nothing is added to the recording.")
                if model.draft.recording.newMeetingHotkeyEnabled {
                    HStack {
                        Text("Shortcut")
                        Spacer()
                        HotkeyRecorderField(spec: $model.draft.recording.newMeetingHotkey)
                            .frame(width: 130, height: 24)
                        Button("Reset") { model.draft.recording.newMeetingHotkey = .newMeetingDefault }
                            .disabled(model.draft.recording.newMeetingHotkey == .newMeetingDefault)
                    }
                    SettingCaption("Click the box, then press the keys (include ⌃, ⌥ or ⌘). Applies right away, even during a recording.")
                    if let clash = model.draft.recording.newMeetingHotkeyProblem {
                        SettingCaption("⚠︎ \(clash)")
                    } else if !hotkeyError.isEmpty {
                        SettingCaption("⚠︎ \(hotkeyError)")
                    }
                }
            }
        }
    }
}
