import SwiftUI
import AppKit
import DistavoCore

/// Recording pane, "Live assist" section (docs/live-assist.md): the master switch, the three helpers (cue cards,
/// Catch me up, Ask), the catch-up length, the cards folder, and the recording notice put on the clipboard when a
/// recording starts. Every key is off by default (`LiveAssistConfig`, `RecordingOptions`). Shown only where the
/// built-in recorder exists (macOS 14.4+).
struct LiveAssistSection: View {
    @ObservedObject var model: SettingsModel
    @State private var folderProblem: String?

    var body: some View {
        TourSection("Live assist", anchor: "live-assist") {
            Toggle("Live assist while recording", isOn: $model.draft.liveAssist.enabled)
                .withHelp("While the built-in recorder runs, a Live Assist panel shows the call as text as it is spoken, and the helpers below. The live text is thrown away when the recording stops: the note still comes from the finished recording.")
            SettingCaption("English meetings only for now. Everything stays on this Mac: live text uses the Fast (Parakeet) model, and Catch me up and Ask use your local Ollama server only.")
            if model.draft.liveAssist.enabled {
                // The live model whatever the transcription engine or pinned model is (docs/live-assist.md).
                if HardwareProbe.supportsEmbeddedTranscription { LiveModelInstallRow() }
                #if EDITION_DIRECT
                Toggle("Also during a day recording", isOn: $model.draft.liveAssist.dayMode)
                    .withHelp("Keeps one panel and its text across the whole day, runs the live model only while the panel is open or a call is on, and starts a new recording and note when a call begins or ends.")
                #endif
                Toggle("Cue cards", isOn: $model.draft.liveAssist.cueCards)
                    .withHelp("Your own cards, one Markdown file each, come up in the panel when the other side says one of their trigger words. No model is involved.")
                HStack {
                    Text("Cards folder")
                    TextField("", text: $model.draft.liveAssist.cueCardsFolder,
                              prompt: Text(verbatim: LiveAssistConfig.defaultCueCardsFolder))
                        .textFieldStyle(.roundedBorder)
                    Button("Open") { openFolder() }
                }
                if let folderProblem { SettingCaption("⚠︎ \(folderProblem)") }
                Toggle("Catch me up", isOn: $model.draft.liveAssist.catchUp)
                    .withHelp("A button in the panel: three short lines about the last few minutes, from your local model.")
                if model.draft.liveAssist.catchUp {
                    Stepper("Catch up on the last \(model.draft.liveAssist.catchUpMinutes) minutes",
                            value: $model.draft.liveAssist.catchUpMinutes, in: LiveAssistConfig.catchUpMinutesRange)
                }
                Toggle("Ask about the call", isOn: $model.draft.liveAssist.ask)
                    .withHelp("A question field in the panel, answered from the call so far by your local model, with times.")
                Toggle("Pin the question they just asked", isOn: $model.draft.liveAssist.openQuestion)
                    .withHelp("When the other side asks a question of four words or more, the panel pins it at the top with its time until you have said about eight words after it, they ask something else, or two minutes pass. It never writes an answer for you. Plain keyword rules, no model.")
                Toggle("Show who is talking", isOn: $model.draft.liveAssist.talkBalance)
                    .withHelp("One quiet line in the panel, such as “You 62% · them 38% · you have been talking for 2:10”: your share of the talk and how long you have gone on since they last said a sentence. Nothing shows until a minute of speech. After 150 seconds without them the line turns orange (colour only: no sound or popup; the limit is monologue_seconds in the config file). Plain arithmetic, no model.")
                Toggle("Tick my points to cover", isOn: $model.draft.liveAssist.pointsToCover)
                    .withHelp("Your own talking points, ticked in Quick Notes (which screen sharing does not show) as they come up in the call. Nothing about them appears in the Live Assist panel. Write a point in Quick Notes as a line that starts with [ ] (for example “[ ] pricing per seat”), before or during the call. A point counts as matched when most of its main words were said by anyone, so check the transcript before relying on it.")
                if model.draft.liveAssist.pointsToCover {
                    SettingCaption("Write a point in Quick Notes as a line starting with [ ], for example “[ ] pricing per seat”. It gets a tick there when it is heard. Matching is by keyword.")
                }
            }
            Toggle("Copy a recording notice when a recording starts", isOn: $model.draft.recording.noticeEnabled)
                .withHelp("Puts a short line on the clipboard, such as \u{201C}I'm recording this call for my own notes\u{201D}, and tells you so, to paste into the call chat. Distavo never sends it anywhere. Not during day mode.")
            if model.draft.recording.noticeEnabled {
                TextField("", text: $model.draft.recording.noticeText,
                          prompt: Text(verbatim: RecordingNotice.defaultText(language: nil)), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...4)
                SettingCaption("Leave empty for the built-in text (English, Catalan or Spanish, by the transcription language).")
            }
        }
    }

    private func openFolder() {
        let folder = model.draft.liveAssist.resolvedCueCardsFolder
        do {
            try CueCardFolder.prepare(folder)
            folderProblem = nil
            NSWorkspace.shared.open(folder)
        } catch {
            folderProblem = "Could not open \(folder.path): \(error.localizedDescription)"
        }
    }
}
