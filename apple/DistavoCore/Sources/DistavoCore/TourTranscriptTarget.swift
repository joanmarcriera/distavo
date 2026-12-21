import Foundation

// Tour "Show Me" on the speaker-colours step (docs/app-tour.md): which note's transcript to open. Pure; it reads the rows
// `NotesLibrary.scan` already returns (newest meeting first) and writes nothing.
//
// Rule: among the notes whose transcript can be opened (`NoteAction.openTranscript` available, the same test the Notes window
// uses) and that are not `@variant` runs (`scan` already leaves `.prev-` backups out), take the newest 10 and prefer the newest
// of those with two or more speakers, because colours and naming show on a meeting with more than one voice; with none of
// them, the newest. No such note = nil, and the app opens the Notes window instead.
public enum TourTranscriptTarget {

    /// How many candidates are looked at for a second speaker.
    public static let window = 10

    /// The short line shown in the transcript window the tour opened, and for how long (it also ends at the first click).
    public static let hint = "Right-click a speaker's name to name them."
    public static let hintSeconds: Double = 8

    /// The base of the note to open, or nil when no note has a transcript.
    public static func pick(rows: [NoteEntry]) -> String? {
        let candidates = rows.lazy
            .filter { !$0.isVariant && NotesLibrary.availability(.openTranscript, for: $0).isAvailable }
            .prefix(window)
        return (candidates.first { $0.speakerCount >= 2 } ?? candidates.first)?.base
    }
}
