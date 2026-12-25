#if EDITION_DIRECT
import SwiftUI
import AppKit
import DistavoCore

/// Settings > Recording > "Day mode" (docs/day-mode.md). Direct edition only: this file compiles to nothing
/// elsewhere. Logic: `DayModeConsent`, `DayModeConfig` (DistavoCore).
///
/// Day mode is off until the owner answers one question on THIS Mac; the answer is stored as a hash of the
/// Mac's hardware id, so a config copied to another Mac leaves it off there.
struct DayModeSection: View {
    @ObservedObject var model: SettingsModel
    @State private var ownerVoiceRemembered = false

    private var allowed: Bool {
        DayModeConsent.isAllowed(model.draft.dayMode, hardwareID: MachineIdentity.hardwareID)
    }

    var body: some View {
        TourSection("Day mode", anchor: "day-mode") {
            if allowed {
                HStack {
                    Text(model.draft.dayMode.allowedOn.isEmpty
                         ? "Allowed on this Mac."
                         : "Allowed on this Mac since \(model.draft.dayMode.allowedOn).")
                    Spacer()
                    Button("Switch Off on This Mac") {
                        model.draft.dayMode = DayModeConsent.withdrawing(model.draft.dayMode)
                    }
                }
                .withHelp("The menu's Record the Day records for 2, 4, 8 or 10 hours, or until you stop, and cuts the time into sessions; each session gets its own note. Nothing is asked during the day. Press Save for a change here to take effect.")
                Stepper("A session ends after \(model.draft.dayMode.sessionSilenceMinutes) min without sound",
                        value: $model.draft.dayMode.sessionSilenceMinutes, in: DayModeConfig.silenceMinutesRange)
                    .withHelp("When nothing is heard on the microphone or from the Mac for this long, the session is saved and transcribed, and the next one starts with the next sound. A stretch in which nothing was heard is never saved.")
                Toggle("Do not transcribe takes in which nobody speaks",
                       isOn: $model.draft.dayMode.skipSilentTakes)
                    .withHelp("A take in which no speech is heard (an empty room, a fan, hiss) is set aside without being transcribed, so no note is written from invented words. Its recording is always kept, also when the option below is on; Process now transcribes it. A take with Quick Notes or a key moment is always transcribed. It uses the voice model that Recognise remembered voices downloads; without that model every take is transcribed as before.")
                Toggle("Delete sessions in which my voice is not heard",
                       isOn: $model.draft.dayMode.deleteWithoutMyVoice)
                    .withHelp("So that conversations you were not part of are not kept: when none of the voices in a session is yours, its recording and transcript are deleted for good (not moved to the Bin) and only the time stays in the day log. When Distavo cannot tell (your voice is not remembered, somebody spoke too little, or a voice is neither clearly yours nor clearly somebody else's) the session is kept and its note says why. This is off until you switch it on: while it is off such sessions are kept, each with a line in its note saying it would have been deleted.")
                if !model.draft.transcribe.voiceProfiles {
                    SettingCaption("“Recognise remembered voices” (Transcription) is off, so Distavo cannot tell whether you were in a session: every session is kept and marked.")
                } else if !ownerVoiceRemembered {
                    SettingCaption("Your own voice is not remembered yet, so every session is kept and marked. Rename yourself in a note with your name from Settings, General, and tick “Recognise them automatically next time”.")
                }
            } else {
                if DayModeConsent.isForAnotherMac(model.draft.dayMode, hardwareID: MachineIdentity.hardwareID) {
                    SettingCaption("Day mode was allowed on another Mac. It is off here until you allow it on this one.")
                }
                HStack {
                    Text("Record for hours and get a note for every stretch of talk.")
                    Spacer()
                    Button("Allow on This Mac…") { ask() }
                        .disabled(MachineIdentity.hardwareID == nil)
                }
                .withHelp("Day mode records the microphone and what this Mac plays for 2, 4, 8 or 10 hours, or until you stop, and cuts that time into sessions. It is off until you allow it on this Mac, and the answer is stored for this Mac only: settings copied to another Mac leave it off there. Do not allow it on a Mac that belongs to an employer or a client unless they have agreed.")
            }
            Color.clear.frame(height: 0).onAppear { reload() }
        }
    }

    private func reload() {
        let store = VoiceProfileStore.load(supportDir: NameGlossary.defaultSupportDir, model: VoiceProfileStore.builtInModel)
        ownerVoiceRemembered = store.names.contains { VoiceRecognition.isOwner($0, noteOwner: model.draft.noteOwner) }
    }

    /// The one question. Cancel is the default answer.
    private func ask() {
        let alert = NSAlert()
        alert.messageText = "Allow day mode on this Mac?"
        alert.informativeText = DayModeConsent.explanation
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Allow on This Mac")
        let box = NSButton(checkboxWithTitle: DayModeConsent.question, target: nil, action: nil)
        box.state = .off
        alert.accessoryView = box
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        guard box.state == .on else {
            let note = NSAlert()
            note.messageText = "Day mode stays off"
            note.informativeText = "Tick the box to confirm that this Mac is yours or that its owner has agreed."
            note.runModal()
            return
        }
        model.draft.dayMode = DayModeConsent.allowing(model.draft.dayMode, hardwareID: MachineIdentity.hardwareID)
    }
}
#endif
