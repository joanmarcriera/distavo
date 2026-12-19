import SwiftUI
import DistavoCore

/// Recording pane, "Names later" section: "Ask Me Later" on the question after a recording (`recording.ask_later`,
/// #4020) and the participants question for files dropped into the recordings folder
/// (`notes.ask_participants_for_dropped_files`, #4012). Both are off until switched on and never hold a
/// recording back: it is processed without names and the note is updated when you answer.
struct NamesLaterSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TourSection("Names later", anchor: "names-later") {
            if MeetingCaptureController.isSupported {
                Toggle("Offer Ask Me Later on the question after a recording",
                       isOn: $model.draft.recording.askLater)
                    .withHelp("For back-to-back calls: the question about who was in the meeting gets a third button, Ask Me Later, with a delay (15 minutes by default, 5 minutes, 1 hour, or after your next call). The recording is processed straight away without names. When the time comes a notification asks \"Who was in your 14:30 meeting?\"; clicking it opens the same form, and what you add updates the note (the previous version is kept). If you ignore it, it asks once more and then stops. It waits while you are recording, and the question is never offered for a day-mode session, a silence stop, the length limit or a quit.")
            }
            Toggle("Ask who is in a file added to the recordings folder",
                   isOn: $model.draft.notes.askParticipantsForDroppedFiles)
                .withHelp("When a recording that did not come from Distavo's own recorder (a phone file, a download) is about to be processed, a notification \"Who is in <file>?\" opens the participants form, prefilled from the recording of the same call or from recent meetings, with a line saying where. The file is never held back: it is processed without names and your answer updates the note. Asked once per file, and not at all when more than three files arrive together.")
        }
    }
}
