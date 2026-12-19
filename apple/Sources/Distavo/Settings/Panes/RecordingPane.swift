import SwiftUI
import DistavoCore

/// Recording: the built-in recorder's behaviour, short-recording handling,
/// compaction, and what to do automatically when a recording finishes.
struct RecordingPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        if MeetingCaptureController.isSupported {
            TourSection("Meeting recorder", anchor: "meeting-recorder") {
                Toggle("Ask who was in the meeting when a recording stops",
                       isOn: $model.draft.askSpeakersOnStop)
                    .withHelp("After you stop the built-in recorder, Distavo asks how many people spoke, your role and who the others were, and hands that to the summariser so the notes name the speakers and the follow-up email is written from your side. Skip the question any time.")
                Toggle("Ask whether a long recording was two meetings",
                       isOn: $model.draft.recording.askTwoMeetings)
                    .withHelp("When you stop a recording of an hour or more that has a quiet gap of a minute or more with at least ten minutes of talk on each side, Distavo asks whether it was two meetings back to back. Keep as One changes nothing. Split in Two cuts the recording at the gap and asks who was in each meeting, so each gets its own note and its own speakers; every second of the recording stays in one of the two. Not asked when Distavo stops the recording for silence or for the length limit, and never because of the length alone.")
                Toggle("Switch to another microphone if the selected one is silent",
                       isOn: $model.draft.recording.micAutoSwitch)
                    .withHelp("If nothing comes in from the microphone for the first few seconds, Distavo tries your other microphones one by one (virtual devices such as BlackHole are skipped) and tells you each time. If none of them picks up sound it goes back to the first and warns you. It never changes your Mac's input setting, and stops looking as soon as any microphone is heard.")
                // Silence handling (Vikunja #2665). Both are off by default:
                // an unwanted stop loses audio for good.
                HStack {
                    Toggle("Suggest stopping after silence", isOn: $model.draft.suggestStopOnSilence)
                    Stepper("\(model.draft.suggestStopSilenceMinutes) min",
                            value: $model.draft.suggestStopSilenceMinutes, in: Config.silenceMinutesRange)
                        .disabled(!model.draft.suggestStopOnSilence)
                    HelpButton(text: "When nothing has been heard on the microphone or the meeting audio for this long, Distavo shows a notification (and a menu item) offering to stop the recording or keep going. It stops by itself only with the setting below.")
                }
                // Forgotten recordings (D027): repeat the notice, then stop and keep.
                HStack {
                    Stepper(model.draft.recording.stopAfterUnansweredNotices == 0
                                ? "Suggest once per silence (no automatic stop)"
                                : "Repeat the suggestion, stop and keep after \(model.draft.recording.stopAfterUnansweredNotices) unanswered",
                            value: $model.draft.recording.stopAfterUnansweredNotices,
                            in: RecordingOptions.unansweredNoticesRange)
                        .disabled(!model.draft.suggestStopOnSilence)
                    HelpButton(text: "For a recording you forgot to stop. While the silence lasts the suggestion comes back every few minutes (the time above); when this many go unanswered, Distavo stops the recording, keeps it and processes it as usual. Never before something was heard, so a silent lobby is safe. Keep recording quiets it until the next sound. The notification also offers Stop and discard, which asks before deleting. 0 = one suggestion, never a stop.")
                }
                HStack {
                    Toggle("Stop recording automatically after silence", isOn: $model.draft.autoStopOnSilence)
                    Stepper("\(model.draft.autoStopSilenceMinutes) min",
                            value: $model.draft.autoStopSilenceMinutes, in: Config.silenceMinutesRange)
                        .disabled(!model.draft.autoStopOnSilence)
                    HelpButton(text: "Ends the recording, saves it and processes it as usual after this many minutes of silence on both the microphone and the meeting audio. It only applies once something has been heard, so waiting in a silent lobby never stops it. A very quiet meeting or a long pause can trigger it; choose Keep recording on the suggestion to prevent that.")
                }
                // Longest recording (RecordingDurationCap): on at 8 h for everyone, 0 = no limit.
                HStack {
                    Stepper(model.draft.recording.maxDurationHours == 0
                                ? "Never stop a recording because of its length"
                                : "Stop a recording after \(RecordingDurationCap.hoursLabel(model.draft.recording.maxDurationHours))",
                            value: $model.draft.recording.maxDurationHours, in: RecordingDurationCap.hoursRange)
                    HelpButton(text: "A safety net for a forgotten Stop. When a recording reaches this length Distavo stops it, saves it and transcribes it as usual, and tells you; ten minutes before, a notification says it is coming. Set it to 0 for no limit.")
                }
                if model.draft.suggestStopOnSilence, model.draft.autoStopOnSilence,
                   model.draft.autoStopSilenceMinutes <= model.draft.suggestStopSilenceMinutes {
                    SettingCaption("This stops the recording before the suggestion would appear.")
                }
            }
        }

        #if EDITION_DIRECT
        if MeetingCaptureController.isSupported { DayModeSection(model: model) }   // docs/day-mode.md
        #endif
        NamesLaterSection(model: model)   // #4020, #4012
        RecordingStorageSection(model: model)   // #6670
        CompactRecordingsSection(model: model)   // #6670, lossless ALAC
        if MeetingCaptureController.isSupported { MeetingDetectionSection(model: model) }
        if MeetingCaptureController.isSupported { RecordHotkeySection(model: model) }   // #4001
        if MeetingCaptureController.isSupported { ScheduledRecordingSection(model: model) }   // docs/scheduled-recording.md
        if MeetingCaptureController.isSupported { KeyMomentsSection(model: model) }   // #2950
        if MeetingCaptureController.isSupported { NewMeetingMarkerSection(model: model) }   // #6668
        if MeetingCaptureController.isSupported { DayMapSection(model: model) }   // day map
        if MeetingCaptureController.isSupported { LiveAssistSection(model: model) }   // docs/live-assist.md
        #if EDITION_DIRECT
        DayBoardSection(model: model)   // docs/day-board.md
        #endif

        Section("Recordings") {
            Stepper("Ignore recordings shorter than \(model.draft.minRecordingSeconds) s",
                    value: $model.draft.minRecordingSeconds, in: 0...120, step: 5)
                .withHelp("A recording under this length is set aside instead of producing an empty note — the menu offers to delete it. Set to 0 to transcribe everything.")
            Toggle("Shrink recordings once the note is written",
                   isOn: $model.draft.compactRecordingsAfterNote)
                .withHelp("The built-in recorder keeps a 48 kHz stereo take (about 1.4 GB per hour). Once the note is written, Distavo replaces WAV recordings with the 16 kHz mono copy the transcriber used — about 20x smaller. Other formats are left alone.")
        }

        Section {
            Toggle("Open the note", isOn: model.whenDoneBinding(.openNote))
            Toggle("Open the transcript", isOn: model.whenDoneBinding(.openTranscript))
            Toggle("Re-transcribe with a bigger model", isOn: model.whenDoneBinding(.retryTranscribeBigger))
                .disabled(!model.canRetryTranscribeBigger)
            if !model.canRetryTranscribeBigger {
                SettingCaption("Needs a specific built-in model chosen in Transcription (not Automatic) that has a bigger option for its language.")
            }
            Toggle("Re-summarise with a bigger model", isOn: model.whenDoneBinding(.retrySummariseBigger))
                .disabled(!model.canRetrySummariseBigger)
            if !model.canRetrySummariseBigger {
                SettingCaption("Set a “Bigger model” in Summaries to enable this.")
            }
        } header: {
            HStack {
                Text("When a recording finishes")
                HelpButton(text: "Run any of these automatically as soon as a recording is processed, instead of waiting to act from the menu. Tick as many as you like — the note/transcript actions just open a file; the re-run actions queue another pass in the background and save it alongside the original as its own note.")
            }
        }
    }
}
