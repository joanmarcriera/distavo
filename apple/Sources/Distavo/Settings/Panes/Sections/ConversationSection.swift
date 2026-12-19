import SwiftUI
import DistavoCore

/// "Conversation" in the Notes pane: two opt-in sections added at the end of the note, worked out from the timed
/// transcript with plain arithmetic (no model): `ConversationStats` and `QuestionsAsked` in DistavoCore hold the
/// rules and the tests. Both keys are off for a config written before they existed and for fresh installs.
struct ConversationSection: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        TourSection("Conversation", anchor: "conversation") {
            Toggle("Add conversation statistics to the note", isOn: $model.draft.notes.conversationStats)
                .withHelp("Adds a small table at the end of the note, one row per person: talk time and share, number of turns, longest turn, questions asked, the usual time they took to reply to a question, words per minute and filler words (um, uh, “o sigui”, “o sea”…) per 100 words, plus the length of the call and how often the speaker changed. Only numbers, no judgement. People with under 10 seconds of talk are grouped as “Others”. Needs a timed transcript (the built-in engines, or WhisperX with timings); without one nothing is added. Uses no summary model.")
            Toggle("List the questions that were asked", isOn: $model.draft.notes.questionsAsked)
                .withHelp("Adds a “Questions asked” list at the end of the note: every question of four words or more, with who asked it, the time, and whether someone else answered within 20 seconds (a reply of six words or more). Your own questions are marked “(you)” when your name is set under People. The wording is copied from the transcript. Up to 40 are listed, unanswered ones first. Needs a timed transcript; uses no summary model.")
            Toggle("List the points I wanted to cover", isOn: $model.draft.notes.pointsToCover)
                .withHelp("Adds a “Points to cover” list after the questions: each Quick Notes line that starts with [ ] (for example “[ ] pricing per seat”) is listed as matched, with the first time, the words found and who said it, or as not matched. It is matched by keyword (most of the point’s main words said by anyone), so check the transcript before relying on it. The lines are plain text, not tasks, so they never appear in Action Items. Works in every language; needs a timed transcript; uses no summary model.")
            SettingCaption("Write a point in Quick Notes as a line that starts with [ ]. Take effect on the next note or regenerate.")
        }
    }
}
