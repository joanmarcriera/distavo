import Foundation

// Settings anchors (spec: docs/app-tour.md, "Show Me lands on the thing"). A tour step that points into Settings names
// the SECTION it means as a plain-string anchor; the Settings window scrolls to that section and highlights it for a few
// seconds. This file is the registry: which anchors exist, in which pane, under which section title, in which editions.
//
// Rules, all tested (`TourTeachesTests`):
//  * every anchor a step names exists for the pane the step opens;
//  * a step is never shown where its anchor does not exist: the anchor's editions contain the step's, and an anchor that
//    needs the built-in recorder belongs only to a step that needs it;
//  * the registry and the Settings sources agree exactly: each entry is marked in the app by one
//    `TourSection("<title>", anchor: "<id>")` and nothing else is, so the two cannot drift apart.
// An anchor is a plain string and never a user's text.

public struct SettingsAnchor: Equatable, Sendable {
    public let id: String
    public let pane: SettingsPane
    /// The section's heading as Settings shows it.
    public let title: String
    public let editions: Set<TourEdition>
    /// The section is drawn only on a Mac with the built-in recorder (macOS 14.4 or later).
    public let needsRecorder: Bool

    init(_ id: String, _ pane: SettingsPane, _ title: String,
         editions: Set<TourEdition> = Set(TourEdition.allCases), needsRecorder: Bool = false) {
        self.id = id; self.pane = pane; self.title = title; self.editions = editions; self.needsRecorder = needsRecorder
    }
}

public enum SettingsAnchors {

    public static let all: [SettingsAnchor] = [
        // General
        SettingsAnchor("work-wavs", .general, "Transcription copies"),
        SettingsAnchor("settings-file", .general, "Settings file"),
        // Recording
        SettingsAnchor("meeting-recorder", .recording, "Meeting recorder", needsRecorder: true),
        SettingsAnchor("day-mode", .recording, "Day mode", editions: [.direct], needsRecorder: true),
        SettingsAnchor("names-later", .recording, "Names later"),
        SettingsAnchor("recording-size", .recording, "Recording size", needsRecorder: true),
        SettingsAnchor("compact-recordings", .recording, "Compact recordings", needsRecorder: true),
        SettingsAnchor("scheduled-recording", .recording, "Scheduled recording", needsRecorder: true),
        SettingsAnchor("new-meeting-marker", .recording, "New meeting marker", needsRecorder: true),
        SettingsAnchor("day-map", .recording, "Day map", needsRecorder: true),
        SettingsAnchor("live-assist", .recording, "Live assist", needsRecorder: true),
        SettingsAnchor("day-board", .recording, "Day board", editions: [.direct]),
        SettingsAnchor("meeting-detection", .recording, "Meeting detection", needsRecorder: true),
        SettingsAnchor("key-moments", .recording, "Key moments", needsRecorder: true),
        SettingsAnchor("start-stop-shortcut", .recording, "Start / stop shortcut", needsRecorder: true),
        // Notes
        SettingsAnchor("templates", .notes, "Templates"),
        SettingsAnchor("obsidian", .notes, "Obsidian & frontmatter"),
        SettingsAnchor("conversation", .notes, "Conversation"),
        SettingsAnchor("calendar", .notes, "Calendar"),
        SettingsAnchor("action-items", .notes, "Action items"),
        SettingsAnchor("note-checks", .notes, "Checks on the note"),
        SettingsAnchor("names-and-owners", .notes, "Names and owners"),
        SettingsAnchor("sales-calls", .notes, "Sales calls"),
        // Transcription
        SettingsAnchor("engine", .transcription, "Engine"),
        SettingsAnchor("spoken-and-speakers", .transcription, "Spoken language and speakers"),
        SettingsAnchor("vocabulary", .transcription, "Vocabulary"),
    ]

    public static func anchor(_ id: String, in pane: SettingsPane) -> SettingsAnchor? {
        all.first { $0.id == id && $0.pane == pane }
    }

    public static func ids(in pane: SettingsPane) -> [String] { all.filter { $0.pane == pane }.map(\.id) }
}
