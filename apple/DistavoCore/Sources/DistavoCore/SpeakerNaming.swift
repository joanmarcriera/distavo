// SpeakerNaming.swift — "right-click a speaker in the transcript window to name them": the DECISIONS, pure.
//
// The window only renders what `plan` says and sends the typed name through `check` before it asks the
// controller to rename (`SpeakerRename.apply`, the same path as Notes > Rename Speakers) and, when the owner
// ticked it, to remember the voice.
// - Items. An unnamed speaker (an engine label `SPEAKER_nn`) gets "Name This Speaker…" and, when the note owner
//   is a usable name, "This Is Me" (which maps the label to that name). A named speaker (the owner included)
//   gets "Rename…". A segment with no speaker (nil, blank, `SPEAKER_UNKNOWN`, the viewer's "Unlabelled") gets
//   nothing: there is no label to rename.
// - "Remember this voice" is OFFERED (`offerRemember`) only while voice profiles are on (never in the App Store
//   edition: the caller passes false there) and only for the items that open a name sheet; "This Is Me" has no
//   tick, so it never stores a voice. Nothing is remembered unless the owner ticks it (`voicesToRemember`).
// - A typed name passes `SpeakerRename.normalised` (the rules of the rename sheet: not empty, no square
//   brackets or line breaks, at most `maxNameLength`) and is not an engine label. A name another speaker of the
//   same recording already has is a MERGE (`SpeakerRename.merges`): the window says so and asks first, because a
//   merge cannot be undone from the app.
// - A window that is behind the disk never renames (`freshness`): "This Is Me" on SPEAKER_01 after another window
//   named SPEAKER_02 as the owner would otherwise MERGE two people silently, because `check` runs against the speakers
//   the window loaded. The window compares `TranscriptEditStore.fingerprint` with the one it loaded, both when the item
//   is chosen and when the name is applied; a difference reloads the transcript and stops with `staleMessage`.

import Foundation

public enum SpeakerNaming {

    public enum Item: Equatable, Sendable {
        case nameThisSpeaker
        case thisIsMe
        case rename

        /// Whether the sheet this item opens may carry "Remember this voice".
        public var canRemember: Bool { self != .thisIsMe }

        /// The right-click menu row, as the transcript window titles it (the tour's example uses the same words).
        public var menuTitle: String {
            switch self {
            case .nameThisSpeaker: return "Name This Speaker\u{2026}"
            case .thisIsMe: return "This Is Me"
            case .rename: return "Rename\u{2026}"
            }
        }
    }

    public struct Plan: Equatable, Sendable {
        public var items: [Item]
        public var offerRemember: Bool
    }

    public enum Refusal: Equatable, Sendable {
        case empty, malformed, looksLikeLabel

        public var message: String {
            switch self {
            case .empty: return "A name cannot be empty."
            case .malformed:
                return "Names cannot contain square brackets or line breaks (max \(SpeakerRename.maxNameLength) characters)."
            case .looksLikeLabel: return "That is a label from the transcription, not a name."
            }
        }
    }

    public enum Check: Equatable, Sendable {
        /// The name is the label itself: nothing to do.
        case unchanged
        case ok(String)
        /// The name is another speaker's: applying it merges the two.
        case merge(String)
        case invalid(Refusal)
    }

    public enum Freshness: Equatable, Sendable {
        /// What the window shows is what is on disk.
        case proceed
        /// The disk moved on: reload the transcript, say `staleMessage`, change nothing.
        case reloadAndStop
    }

    public static let staleMessage = "The transcript changed. Try again."

    /// Whether the window's copy (`loaded`, its fingerprint when it read the files) is still what is on disk (`now`).
    /// Nothing loaded is not proof of anything: stop.
    public static func freshness<F: Equatable>(loaded: F?, now: F) -> Freshness {
        guard let loaded, loaded == now else { return .reloadAndStop }
        return .proceed
    }

    /// A label the engine invented, or no speaker at all.
    private static func isAnonymous(_ label: String?) -> Bool {
        guard let label else { return true }
        return !SpeakerColours.isPerson(label)
    }

    public static func plan(label: String?, noteOwner: String, voiceProfilesOn: Bool) -> Plan {
        guard let label, !isAnonymous(label) else { return Plan(items: [], offerRemember: false) }
        let named = !VoiceRecognition.isLabel(TranscriptCleaner.normaliseSpace(label))
        var items: [Item] = named ? [.rename] : [.nameThisSpeaker]
        if !named, let owner = usableOwner(noteOwner), !owner.isEmpty { items.append(.thisIsMe) }
        return Plan(items: items, offerRemember: voiceProfilesOn)
    }

    /// The note owner as a speaker name, or nil when it could not be one (empty, malformed, a label).
    public static func usableOwner(_ noteOwner: String) -> String? {
        if case .ok(let name) = check(label: "SPEAKER_00", name: noteOwner, present: []) { return name }
        return nil
    }

    public static func check(label: String, name: String, present: [String]) -> Check {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .invalid(.empty) }
        let normalised: [String: String]
        do {
            normalised = try SpeakerRename.normalised([label: trimmed])
        } catch SpeakerRenameError.emptyName {
            return .invalid(.empty)
        } catch {
            return .invalid(.malformed)
        }
        guard let new = normalised.values.first else { return .unchanged }
        if VoiceRecognition.isLabel(new) { return .invalid(.looksLikeLabel) }
        return SpeakerRename.merges(normalised, present: present).isEmpty ? .ok(new) : .merge(new)
    }

    /// The names whose voice is stored after the rename: the one ticked, when voice profiles are on and it is
    /// a real name.
    public static func voicesToRemember(name: String, ticked: Bool, voiceProfilesOn: Bool) -> [String] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ticked, voiceProfilesOn, !trimmed.isEmpty, !VoiceRecognition.isLabel(trimmed) else { return [] }
        return [trimmed]
    }
}
