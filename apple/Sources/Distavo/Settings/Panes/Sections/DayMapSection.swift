import SwiftUI
import DistavoCore

/// Recording pane, "Day map" section (design 2026-12-09-day-map-design.md). One switch; off by default, also for
/// fresh installs. `day_map_unattended` and `end_on_sleep` are deliberately not offered here. Shown where the
/// built-in recorder exists, in all three editions.
struct DayMapSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TourSection("Day map", anchor: "day-map") {
            Toggle("Show a day map when a long recording stops",
                   isOn: $model.draft.recording.dayMap)
                .withHelp("When you stop a long recording that holds several meetings and stretches of your own work, Distavo shows a map of it: where the conversations are and where it was quiet. You can correct the map, then cut the recording into one recording per conversation plus one day log for the stretches in between, or save it as one. Nothing you said is lost: every second goes into one of the parts, and the original is only removed once they are written. As for any recording, a long silent end of a part is trimmed. If nobody answers for ten minutes, or you start another recording, it is saved as one. Who was there is asked afterwards, in a window that stays open.")
        }
    }
}
