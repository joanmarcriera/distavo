import SwiftUI
import DistavoCore

/// General pane, "Transcription copies" (`WorkWavCleanup`): how much the copies made for transcription take, the
/// key that removes them after a day, and a button that removes them now. All rules live in DistavoCore.
struct WorkWavSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var controller: WatcherController

    init(model: SettingsModel) {
        self.model = model
        self.controller = model.controller
    }

    var body: some View {
        TourSection("Transcription copies", anchor: "work-wavs") {
            Toggle("Remove transcription copies after a day", isOn: $model.draft.storage.removeWorkWavs)
                .withHelp("To transcribe a recording Distavo first makes a smaller copy of it in the work folder. With this on, a copy is removed once its recording is finished, the copy is over a day old, and the recording is still there with the same length. If anything is uncertain (the recording was moved or deleted, is only in iCloud, or does not match), the copy is kept. Notes, saved transcripts and your recordings are never touched; if a copy is needed again it is made again from the recording.")
            HStack {
                Text(controller.workWavPlan?.summaryLine ?? "Transcription copies: counting…")
                    .font(.callout)
                Spacer()
                if let plan = controller.workWavPlan, !plan.delete.isEmpty {
                    Button(plan.freeButtonTitle) { controller.freeWorkWavs() }
                        .disabled(controller.workWavBusy)
                }
            }
            .task { await controller.refreshWorkWavPlan() }
            if let caption = controller.workWavPlan?.keptCaption {
                SettingCaption(caption)
            }
        }
    }
}
