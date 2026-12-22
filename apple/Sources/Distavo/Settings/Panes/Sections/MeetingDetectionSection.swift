import SwiftUI
import DistavoCore

/// Recording pane, "Meeting detection" section (Vikunja #2945): offer to record
/// when a listed call app is running and the microphone is in use. Off by default.
/// Shown only where the built-in recorder exists (macOS 14.4+).
struct MeetingDetectionSection: View {
    @ObservedObject var model: SettingsModel
    @State private var newApp = ""

    var body: some View {
        TourSection("Meeting detection", anchor: "meeting-detection") {
            Toggle("Offer to record when a call starts", isOn: $model.draft.meetingDetection.enabled)
                .withHelp("While this is on, Distavo checks about once a second whether one of the apps below is capturing from the microphone, and then shows a notification with Record and Not now buttons. Nothing is recorded until you click Record. It reads only which apps are running and which are using the microphone - it never listens to or opens the microphone. Google Meet in a browser is detected only if you switch on \"Also watch browsers\" below; then any other microphone use in a browser (a voice message, a dictation site) also prompts, because a browser does not say which tab is using the microphone and Distavo never reads tab titles. Some apps capture audio from a helper process under a different name; if a call is not detected, add that helper's bundle id.")
            SettingCaption("Nothing is recorded until you click Record.")
            if model.draft.meetingDetection.enabled {
                Stepper("Not now snoozes that app for \(model.draft.meetingDetection.snoozeMinutes) min",
                        value: $model.draft.meetingDetection.snoozeMinutes,
                        in: MeetingDetectionConfig.snoozeMinutesRange, step: 5)
                Toggle("Also watch browsers (Google Meet, calls on the web)", isOn: $model.draft.meetingDetection.browserDetection)
                    .withHelp("Chrome, Safari, Arc, Edge, Firefox, Brave, Vivaldi and Opera. An offer appears when one of them starts using the microphone. Distavo cannot tell which tab, so the offer says only that the browser is using the microphone. Off by default.")
                Toggle("Stop recording when the call ends", isOn: $model.draft.meetingDetection.stopWhenCallEnds)
                    .withHelp("When a listed call app (or a watched browser) has been using the microphone during a recording and then releases it for a minute, Distavo stops and saves the recording. The calendar end never stops a recording, so a meeting that overruns is kept whole. A short drop (a reconnect) does not count, and a call counts only after it has used the microphone for 90 seconds in a row, so a voice clip or dictation does not. If you press Record before joining the call, nothing stops until the call has started and ended. Some apps may release the microphone while you are muted: a mute of more than a minute could then stop the recording. FaceTime and Safari calls may not be recognised (they capture through system helpers), in which case nothing stops. Off by default.")
                ForEach(model.draft.meetingDetection.apps, id: \.self) { id in
                    HStack {
                        Text(MeetingDetectionConfig.displayName(forBundleID: id))
                        if MeetingDetectionConfig.knownNames[id] != nil {
                            Text(id).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            model.draft.meetingDetection.apps.removeAll { $0 == id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Stop watching \(id)")
                    }
                }
                HStack {
                    TextField("Add an app by bundle id, e.g. com.google.Chrome", text: $newApp)
                        .onSubmit(addApp)
                    Button("Add", action: addApp)
                        .disabled(!MeetingDetectionConfig.isPlausibleBundleID(newApp.trimmingCharacters(in: .whitespaces)))
                    Button("Reset list") { model.draft.meetingDetection.apps = MeetingDetectionConfig.defaultApps }
                }
                if !newApp.isEmpty, !MeetingDetectionConfig.isPlausibleBundleID(newApp.trimmingCharacters(in: .whitespaces)) {
                    SettingCaption("A bundle id looks like com.company.app (letters, digits, dots, hyphens).")
                }
                SettingCaption("Browsers are watched only if the switch above is on.")
            }
        }
    }

    private func addApp() {
        let id = newApp.trimmingCharacters(in: .whitespaces)
        guard MeetingDetectionConfig.isPlausibleBundleID(id) else { return }   // keep text so the caption shows
        if !model.draft.meetingDetection.apps.contains(id) { model.draft.meetingDetection.apps.append(id) }
        newApp = ""
    }
}
