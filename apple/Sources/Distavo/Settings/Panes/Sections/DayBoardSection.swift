#if EDITION_DIRECT
import SwiftUI
import DistavoCore

/// Recording pane, "Day board" section (docs/day-board.md; Direct edition only). One switch, off by default, also for
/// fresh installs. Off means no menu item, no window, no timer and no file.
struct DayBoardSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TourSection("Day board", anchor: "day-board") {
            Toggle("Show the Day Board window", isOn: $model.draft.cockpit.dayBoard)
                .withHelp("One window to keep open all day: today's sessions on a day line, who was in them with what is open between you, the open tasks of today's notes and your objectives for the day, typed there and kept in notes/days/ as a Markdown checklist. It reads finished notes only (no live text, no model). The window asks macOS to leave it out of screen sharing and recordings, which depends on the macOS version and the sharing app: press Cover when you share your screen. It writes only that day file, and only when you type an objective, tick one or press Add to today.")
            Toggle("Offer ticks and a plan from what I said", isOn: $model.draft.cockpit.spokenProposals)
                .disabled(!model.draft.cockpit.dayBoard)
                .withHelp("Adds a \"Heard today\" section to the board. From a finished session only (never a recording that is still running, never live), when you said an open task or objective was done, it offers to tick it; when you spoke a plan at the start of a solo recording, it offers to add one line to today's objectives. It is a keyword match inside one language, so it can be wrong or miss: every row has a Tick (or Use) button and a Not this button. Nothing is ticked or written without your click. It needs the Day Board window switched on and the speaker labels of your recordings to say which voice is yours (your name in Rename Speakers, or a solo recording).")
            SettingCaption("Proposals come only from finished sessions, and nothing is ticked without a click.")
            SettingCaption("A window of today's sessions, the people in them and your objectives. It asks macOS to leave it out of screen sharing and recordings; use Cover when you share your screen.")
        }
    }
}
#endif
