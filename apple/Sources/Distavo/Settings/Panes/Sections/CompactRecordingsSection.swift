import SwiftUI
import DistavoCore

/// Recording pane, "Compact recordings" (Vikunja #6670, `RecordingCompaction`). Two buttons, one pass at a time, one Stop:
///  - "Compact recordings (lossless)" (every edition): finished recordings that already have a note go to Apple Lossless,
///    one at a time, after comparing every sample with the original. Float32 takes (every recording made before 1.24)
///    are left alone unless every sample is already an exact 24-bit value, which in practice they are not.
///  - "Convert old recordings to 16-bit…" (owner's decision of 2026-12-07; NOT in the App Store edition until a sandboxed
///    run has proved the Bin): NOT lossless. Those Float32 takes become 16-bit Apple Lossless (the format new recordings
///    already use), roughly a quarter of the size; the originals are moved to the Bin. Since 2026-12-08 that includes
///    older takes in a WAVE container, but only under the recorder's exact file name (`RecordingCompaction.isFloatTake`);
///    any other WAVE file is an import and is left alone. Three guards before anything
///    runs: a tick box ("I understand this is not lossless and cannot be redone from the converted file", never
///    persisted, reset when the pane appears and when a pass starts) enables the button; the button shows a
///    confirmation with the count and size; the confirmation's Convert is destructive and Cancel is the cancel role (no
///    reliance on a default-button shortcut). The confirmation is a SwiftUI alert on the button's row, never
///    `NSAlert.runModal`: a modal there stops the main run loop and with it the recorder's once-a-second tick (cap, silence,
///    storage and call-end stops).
/// Only the owner's click starts either; nothing runs by itself, and there is no menu suggestion for the lossy one.
struct CompactRecordingsSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var controller: WatcherController
    #if !EDITION_APPSTORE
    @State private var estimating = false
    @State private var understood = false
    @State private var pendingConversion: RecordingCompaction.FloatTakeEstimate?
    #endif

    init(model: SettingsModel) {
        self.model = model
        self.controller = model.controller
    }

    private var losslessHelp: String {
        let base = "Stores finished recordings in a smaller lossless format (Apple Lossless), usually about half the size again for 16-bit recordings. Every sample is decoded and compared with the original before the original is replaced; a recording that cannot be checked, or that would not get smaller, is left exactly as it is. File names, notes and the transcript viewer are unaffected. It runs one recording at a time and never starts while you are recording. Stop, or starting a recording, abandons the file in hand and leaves it untouched; you can continue later. Only recordings made by Distavo's own recorder are converted; a file you imported is never touched. Recordings made before 1.24 are 32-bit float, which this format cannot hold exactly, so this button leaves them alone; recordings made in the 16-bit format qualify."
        #if !EDITION_APPSTORE
        return base + " The button below is for the 32-bit recordings, and it is not lossless."
        #else
        return base
        #endif
    }

    var body: some View {
        if MeetingCaptureController.isSupported {
            TourSection("Compact recordings", anchor: "compact-recordings") {
                HStack {
                    if controller.isCompacting {
                        Button("Stop") { controller.cancelCompaction() }
                    } else {
                        Button("Compact recordings (lossless)") { controller.startCompaction() }
                    }
                    if let status = controller.compactionStatus {
                        Text(status).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .withHelp(losslessHelp)
                #if !EDITION_APPSTORE
                convertRows
                #endif
            }
        }
    }

    #if !EDITION_APPSTORE
    private var convertRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("I understand this is not lossless and cannot be redone from the converted file", isOn: $understood)
            HStack {
                Button("Convert old recordings to 16-bit…") { prepareConversion() }
                    .disabled(controller.isCompacting || estimating || !understood)
                if estimating { ProgressView().controlSize(.small) }
            }
            // On the row, not on the Section: a Form's section does not reliably present it.
            .alert("Convert old recordings to 16-bit?", isPresented: Binding(
                get: { pendingConversion != nil }, set: { if !$0 { pendingConversion = nil } }),
                   presenting: pendingConversion) { _ in
                Button("Cancel", role: .cancel) {}
                Button("Convert", role: .destructive) {
                    understood = false
                    controller.startFloatConversion()
                }
            } message: { estimate in
                Text(Self.confirmationText(estimate))
            }
        }
        .withHelp("Recordings made before 1.24 are stored as 32-bit float. This turns them into 16-bit, the format new recordings already use, and stores them in Apple Lossless: roughly a quarter of the size. It is not lossless: each sample is rounded to the nearest 16-bit value, which is inaudible for speech, and Distavo checks that no sample moved by more than half a 16-bit step before anything is replaced. Loud peaks beyond full scale are clipped, as they are in new recordings; a recording with a lot of clipping, or one that cannot be checked, is left as it is. The converted file takes the original's place in one step and the original is then moved to the Bin, not deleted, so disk space is freed only when you empty the Bin. In the Bin it is called \"<name> (32-bit original).caf\"; Put Back returns that file next to the recording (not as the recording), and the next pass will say it is there. If the Bin cannot be used, the original is kept as it was. File names, dates, notes and the transcript viewer are unaffected. An older recording stored as a WAV file is converted only while it still has the name the recorder gave it (Meeting, date and time); any other WAV file counts as one you imported and is never touched. It uses the same one-at-a-time pass and the same Stop as the button above, and never starts while you are recording.")
        .onAppear { understood = false }
    }

    private func prepareConversion() {
        guard !estimating, !controller.isCompacting, understood else { return }
        estimating = true
        Task {
            let estimate = await controller.estimateFloatConversion()
            estimating = false
            if let estimate, estimate.count > 0 {
                pendingConversion = estimate
            } else {
                controller.compactionStatus = estimate == nil
                    ? "Could not read the recordings folder."
                    : "No 32-bit recordings with a finished note were found."
            }
        }
    }

    /// The facts the owner is asked to accept: count, size, not lossless, clipping, the Bin.
    static func confirmationText(_ e: RecordingCompaction.FloatTakeEstimate) -> String {
        let size = ByteCountFormatter.string(fromByteCount: e.bytes, countStyle: .file)
        let atLeast = e.capped ? "at least " : ""
        return "\(atLeast)\(e.count) recording\(e.count == 1 ? "" : "s") (\(atLeast)\(size)) are stored as 32-bit float. "
            + "Converting them to 16-bit, the format new recordings already use, is not lossless: each sample is rounded to the "
            + "nearest 16-bit value, loud peaks beyond full scale are clipped as in new recordings, and the files become roughly "
            + "a quarter of the size. The originals are moved to the Bin, not deleted, so disk space is freed only when you "
            + "empty the Bin, where each one is called \"<name> (32-bit original).caf\". Names, dates and notes stay as they are. "
            + "Recordings that cannot be checked are left untouched."
    }
    #endif
}
