import Foundation

// Features overview (spec: docs/features-overview.md; `FeatureCatalogTests`). Pure: every optional feature of the app in
// one list, what it does in one plain sentence, where in Settings it lives, how to read whether it is on from a `Config`
// and, for a plain on/off, the one config edit that switches it. The app target (`Settings/Panes/FeaturesPane.swift`) only
// renders it and saves the Config this file returns through the same Settings draft as every other pane.
//
// Rules:
//  1. One entry per feature, in the order shown, grouped by `FeatureGroup`. Text is plain British English, true in every
//     edition the entry is listed in: an App Store row never names a Direct-only thing (tested).
//  2. `keys` are the JSON paths of every config key the entry reads. A mechanical test walks the boolean leaves of an
//     encoded `Config` and fails when one is in neither `all` (some entry's `keys`) nor `excludedBooleanKeys`, so a new
//     option cannot be forgotten. The reasons in `excludedBooleanKeys` are part of the data.
//  3. An entry has a switch (`switchKey`) only when one boolean is the whole story. A permission, a folder, a model
//     download, a per-Mac consent, a shortcut or an irreversible change is never switched from the overview: the row shows
//     its state and `noSwitchReason`, and "Show in Settings" goes to the real control. Switching changes exactly
//     `switchKey` and nothing else (tested by diffing the encoded configs).
//  4. `requires` names an entry that must be on for this one to do anything (a Live assist helper without Live assist).
//     The helper keeps its own switch; the row says what it is waiting for.
//  5. The six pieces of the setup journey quote its sentence (`SetupJourney.what`) and a test checks their pane, editions
//     and on/off state agree, so the two lists cannot say different things.
//  6. "Changed from a new install" compares the entry's own keys with `Config.recommendedForThisMac()` (passed in, so a
//     test does not depend on this Mac). It is a comparison, not a recommendation.
//  7. No folder path or name of a person is ever put in a detail: a vault is shown by its folder name only.

/// How the overview groups its rows. `allCases` is the order shown.
public enum FeatureGroup: String, CaseIterable, Sendable {
    case recording, transcription, notes, peopleAndVoices, calendarAndSchedule, liveAssist, dayTools

    public var title: String {
        switch self {
        case .recording: return "Recording"
        case .transcription: return "Transcription"
        case .notes: return "Notes"
        case .peopleAndVoices: return "People and voices"
        case .calendarAndSchedule: return "Calendar and schedule"
        case .liveAssist: return "Live assist"
        case .dayTools: return "Day tools"
        }
    }
}

/// What the overview may need to know about this Mac to read an entry.
public struct FeatureContext: Equatable, Sendable {
    /// The Mac's hardware id (`DayModeConsent`), or nil when unknown.
    public var hardwareID: String?
    public init(hardwareID: String? = nil) { self.hardwareID = hardwareID }
}

public struct FeatureState: Equatable, Sendable {
    public var isOn: Bool
    /// "2 packs", "keeps every session": what is on, when a yes/no is not the whole answer. Never a path or a name.
    public var detail: String?
    public init(isOn: Bool, detail: String? = nil) { self.isOn = isOn; self.detail = detail }
}

/// One entry of the catalogue.
public struct Feature: Identifiable {
    public let id: String
    public let title: String
    /// One plain sentence: what it does.
    public let what: String
    public let group: FeatureGroup
    public let editions: Set<TourEdition>
    /// Drawn only on a Mac with the built-in recorder (macOS 14.4 or later).
    public let needsRecorder: Bool
    public let pane: SettingsPane
    /// A `SettingsAnchors` section in that pane; nil = the pane only.
    public let anchor: String?
    /// The words of the real control (or section) in Settings, byte for byte: a test finds them in the Settings sources.
    public let settingsControl: String
    /// JSON paths of every config key this entry reads.
    public let keys: [String]
    /// The one key a switch flips; nil = no switch here.
    public let switchKey: String?
    /// Why there is no switch (set exactly when `switchKey` is nil).
    public let noSwitchReason: String?
    /// The id of an entry that must be on for this one to do anything.
    public let requires: String?
    /// Extra words the search matches (besides title, sentence, group and place).
    public let keywords: [String]

    let read: (Config, FeatureContext) -> FeatureState
    let write: ((inout Config, Bool) -> Void)?

    public var canSwitch: Bool { write != nil }

    public func state(in config: Config, hardwareID: String? = nil) -> FeatureState {
        read(config, FeatureContext(hardwareID: hardwareID))
    }

    /// The config with this entry switched on or off, or nil when it has no switch here.
    public func switching(_ on: Bool, in config: Config) -> Config? {
        guard let write else { return nil }
        var out = config
        write(&out, on)
        return out
    }

    /// "Settings > Recording > Day board": where the real control is.
    public var settingsPlace: String {
        var s = "Settings > \(pane.title)"
        if let anchor, let a = SettingsAnchors.anchor(anchor, in: pane) { s += " > \(a.title)" }
        return s
    }
}

/// What the pane draws for one entry given a config.
public struct FeatureRow: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let what: String
    public let group: FeatureGroup
    public let pane: SettingsPane
    public let anchor: String?
    public let settingsPlace: String
    public let isOn: Bool
    public let detail: String?
    /// A plain on/off that the overview may flip.
    public let canSwitch: Bool
    public let noSwitchReason: String?
    /// The title of the entry this one needs, when that one is off ("Live assist").
    public let waitingFor: String?
    /// Differs from a new install in at least one of the entry's own keys.
    public let changedFromNewInstall: Bool

    /// The switch may be pressed: there is one, and either it would switch something OFF or what this needs is on.
    /// (Settings hides or disables a helper while its parent is off; the overview follows it.)
    public var switchEnabled: Bool { canSwitch && (isOn || waitingFor == nil) }

    /// Doing something: on, and not waiting for a parent that is off. What "N of M on" and "Only what is on" count.
    public var isActive: Bool { isOn && waitingFor == nil }
}

public enum FeatureFilter: String, CaseIterable, Sendable {
    case all, onlyOn, onlyChanged
    public var title: String {
        switch self {
        case .all: return "All features"
        case .onlyOn: return "Only what is on"
        case .onlyChanged: return "Only what differs from a new install"
        }
    }
}

public struct FeatureCounts: Equatable, Sendable {
    public let on: Int
    public let total: Int
    /// "7 of 38 on".
    public var label: String { "\(on) of \(total) on" }
}

public enum FeatureCatalog {

    // MARK: Entries

    private static let allEditions = Set(TourEdition.allCases)

    /// An entry with a plain on/off switch.
    private static func flag(
        _ id: String, _ title: String, _ what: String, _ group: FeatureGroup, editions: Set<TourEdition> = allEditions,
        recorder: Bool = false, pane: SettingsPane, anchor: String? = nil, control: String,
        key: String, path: WritableKeyPath<Config, Bool>, extraKeys: [String] = [], requires: String? = nil,
        keywords: [String] = [], detail: ((Config) -> String?)? = nil
    ) -> Feature {
        Feature(id: id, title: title, what: what, group: group, editions: editions, needsRecorder: recorder, pane: pane,
                anchor: anchor, settingsControl: control, keys: [key] + extraKeys, switchKey: key, noSwitchReason: nil,
                requires: requires, keywords: keywords,
                read: { c, _ in FeatureState(isOn: c[keyPath: path], detail: detail?(c)) },
                write: { c, on in c[keyPath: path] = on })
    }

    /// An entry shown but never switched here.
    private static func status(
        _ id: String, _ title: String, _ what: String, _ group: FeatureGroup, editions: Set<TourEdition> = allEditions,
        recorder: Bool = false, pane: SettingsPane, anchor: String? = nil, control: String,
        keys: [String], why: String, requires: String? = nil, keywords: [String] = [],
        read: @escaping (Config, FeatureContext) -> FeatureState
    ) -> Feature {
        Feature(id: id, title: title, what: what, group: group, editions: editions, needsRecorder: recorder, pane: pane,
                anchor: anchor, settingsControl: control, keys: keys, switchKey: nil, noSwitchReason: why,
                requires: requires, keywords: keywords, read: read, write: nil)
    }

    private static func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
        "\(n) \(n == 1 ? one : (many ?? one + "s"))"
    }

    /// The config keys that only features this edition does NOT have read (and no feature it has reads too): a file
    /// from another edition may carry them, and this edition keeps its own value for them without a word.
    public static func keys(notIn edition: TourEdition) -> Set<String> {
        let mine = Set(all.filter { $0.editions.contains(edition) }.flatMap(\.keys))
        let others = Set(all.filter { !$0.editions.contains(edition) }.flatMap(\.keys))
        return others.subtracting(mine)
    }

    public static let all: [Feature] = [

        // MARK: Recording
        flag("ask-speakers", "Ask who was there when a recording stops",
             "After you stop the built-in recorder, asks how many people spoke and who they were, so the note can name them.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-recorder",
             control: "Ask who was in the meeting when a recording stops",
             key: "ask_speakers_on_stop", path: \.askSpeakersOnStop, keywords: ["participants", "speakers", "question"]),
        flag("two-meetings", "Ask whether a long recording was two meetings",
             "When a recording of an hour or more has a long quiet gap, offers to cut it in two at the gap, one note for each.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-recorder",
             control: "Ask whether a long recording was two meetings",
             key: "recording.ask_two_meetings", path: \.recording.askTwoMeetings, keywords: ["split", "back to back"]),
        flag("mic-auto-switch", "Switch microphone if the first is silent",
             "If the selected microphone picks up nothing at the start, tries your other microphones one by one and tells you.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-recorder",
             control: "Switch to another microphone if the selected one is silent",
             key: "recording.mic_auto_switch", path: \.recording.micAutoSwitch, keywords: ["input", "silent"]),
        flag("suggest-stop", "Suggest stopping after silence",
             "Shows a notification offering to stop the recording when nothing has been heard for a set time.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-recorder",
             control: "Suggest stopping after silence",
             key: "suggest_stop_on_silence", path: \.suggestStopOnSilence, keywords: ["quiet"]),
        flag("auto-stop", "Stop automatically after silence",
             "Stops and keeps the recording when nothing has been heard for a set time, but only after some sound was heard.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-recorder",
             control: "Stop recording automatically after silence",
             key: "auto_stop_on_silence", path: \.autoStopOnSilence, keywords: ["quiet", "forgotten"]),
        status("record-shortcut", "Start and stop shortcut",
               "A keyboard shortcut that starts and stops a recording from any app.",
               .recording, recorder: true, pane: .recording, anchor: "start-stop-shortcut",
               control: "Start and stop a recording with a keyboard shortcut",
               keys: ["recording.record_hotkey_enabled"],
               why: "A shortcut can clash with another app, so it is set in Settings where the key is shown.",
               keywords: ["hotkey", "keyboard"],
               read: { c, _ in FeatureState(isOn: c.recording.recordHotkeyEnabled) }),
        status("key-moments-shortcut", "Key moments shortcut",
               "A keyboard shortcut that marks a key moment while recording, which becomes a clip and a line in the note.",
               .recording, recorder: true, pane: .recording, anchor: "key-moments",
               control: "Mark key moments with a keyboard shortcut",
               keys: ["recording.bookmark_hotkey_enabled"],
               why: "A shortcut can clash with another app, so it is set in Settings where the key is shown.",
               keywords: ["hotkey", "keyboard", "bookmark", "clip"],
               read: { c, _ in FeatureState(isOn: c.recording.bookmarkHotkeyEnabled) }),
        flag("new-meeting-marker", "Mark New Meeting",
             "Adds a menu item to mark where a new meeting starts in a long recording; at Stop it is cut there into separate notes.",
             .recording, recorder: true, pane: .recording, anchor: "new-meeting-marker",
             control: "Offer Mark New Meeting while recording",
             key: "recording.new_meeting_marker", path: \.recording.newMeetingMarker,
             extraKeys: ["recording.new_meeting_hotkey_enabled"], keywords: ["split", "back to back", "cut"],
             detail: { $0.recording.newMeetingHotkeyEnabled ? "with a shortcut" : nil }),
        flag("recording-notice", "Recording notice",
             "Copies a short line saying you are recording to the clipboard when a recording starts, to paste into the call chat.",
             .recording, recorder: true, pane: .recording, anchor: "live-assist",
             control: "Copy a recording notice when a recording starts",
             key: "recording.notice_enabled", path: \.recording.noticeEnabled, keywords: ["consent", "clipboard"]),
        flag("day-map", "Day map",
             "When you stop a long recording, shows where the conversations were and offers one recording for each.",
             .recording, recorder: true, pane: .recording, anchor: "day-map",
             control: "Show a day map when a long recording stops",
             key: "recording.day_map", path: \.recording.dayMap, keywords: ["split", "cut", "long recording"]),
        flag("ask-later", "Ask Me Later",
             "Adds Ask Me Later to the question after a recording, so names can be added when you are free and the note is updated.",
             .recording, recorder: true, pane: .recording, anchor: "names-later",
             control: "Offer Ask Me Later on the question after a recording",
             key: "recording.ask_later", path: \.recording.askLater, keywords: ["remind", "names", "participants"]),
        flag("ask-dropped-file", "Ask who is in a dropped file",
             "Asks who is in a recording you add to the recordings folder, without holding the file back.",
             .recording, pane: .recording, anchor: "names-later",
             control: "Ask who is in a file added to the recordings folder",
             key: "notes.ask_participants_for_dropped_files", path: \.notes.askParticipantsForDroppedFiles,
             keywords: ["import", "participants", "phone"]),
        flag("meeting-detection", "Meeting detection", SetupJourney.what(.meetingDetection),
             .recording, recorder: true, pane: .recording, anchor: "meeting-detection",
             control: "Offer to record when a call starts",
             key: "meeting_detection.enabled", path: \.meetingDetection.enabled,
             extraKeys: ["meeting_detection.browser_detection"], keywords: ["zoom", "teams", "call", "browser"],
             detail: { $0.meetingDetection.browserDetection ? "also watches browsers" : nil }),
        flag("stop-when-call-ends", "Stop when the call ends",
             "Stops and saves a recording about a minute after the call app lets go of the microphone.",
             .recording, recorder: true, pane: .recording, anchor: "meeting-detection",
             control: "Stop recording when the call ends",
             key: "meeting_detection.stop_when_call_ends", path: \.meetingDetection.stopWhenCallEnds,
             requires: "meeting-detection", keywords: ["end", "hang up"]),
        status("compact-after-note", "Shrink recordings after the note",
               "Replaces a WAV recording with the smaller copy used for transcription once its note is written.",
               .recording, pane: .recording, control: "Shrink recordings once the note is written",
               keys: ["compact_recordings_after_note"],
               why: "The original recording is gone once it is shrunk, so this is chosen in Settings where that is explained.",
               keywords: ["disk", "space", "size", "compact"],
               read: { c, _ in FeatureState(isOn: c.compactRecordingsAfterNote) }),

        // MARK: Transcription
        flag("remove-work-wavs", "Remove transcription copies",
             "After processing, removes the copy of a recording made for transcription once it is a day old and the recording is still there.",
             .transcription, pane: .general, anchor: "work-wavs",
             control: "Remove transcription copies after a day",
             key: "storage.remove_work_wavs", path: \.storage.removeWorkWavs, keywords: ["disk", "space", "size", "wav", "clean"]),
        status("language-packs", "Language packs",
               "Community Whisper models for languages the standard ones handle poorly, used for meetings in that language.",
               .transcription, pane: .transcription, control: "Language packs",
               keys: ["transcribe.language_packs"],
               why: "Each pack is a download of several hundred megabytes and needs enough memory, so it is chosen in Settings.",
               keywords: ["hebrew", "thai", "tamil", "welsh", "norwegian", "language", "download"],
               read: { c, _ in
                   let n = c.transcribe.languagePacks.count
                   return FeatureState(isOn: n > 0, detail: n > 0 ? plural(n, "pack") : nil)
               }),
        status("spoken-languages", "Languages I speak",
               "Limits language detection to the languages you name, so a short clip is not mistaken for another one.",
               .transcription, pane: .transcription, anchor: "spoken-and-speakers", control: "Languages I speak",
               keys: ["transcribe.spoken_languages"],
               why: "It is a list of languages, not a yes or no, so it is edited in Settings.",
               keywords: ["language", "detection", "catalan", "spanish"],
               read: { c, _ in
                   let n = c.transcribe.spokenLanguages.count
                   return FeatureState(isOn: n > 0, detail: n > 0 ? plural(n, "language") : nil)
               }),
        status("vocabulary", "Vocabulary and replacements",
               "Words for the transcriber to listen for, and spelling fixes applied to the transcript.",
               .transcription, pane: .transcription, anchor: "vocabulary", control: "Vocabulary",
               keys: ["transcribe.vocabulary", "transcribe.replacements", "transcribe.replacement_packs"],
               why: "It is lists of words and rules, not a yes or no, so it is edited in Settings.",
               keywords: ["glossary", "dictionary", "jargon", "spelling", "names"],
               read: { c, _ in
                   var parts: [String] = []
                   if !c.transcribe.vocabulary.isEmpty { parts.append(plural(c.transcribe.vocabulary.count, "term")) }
                   if !c.transcribe.replacements.isEmpty { parts.append(plural(c.transcribe.replacements.count, "rule")) }
                   if !c.transcribe.replacementPacks.isEmpty { parts.append(plural(c.transcribe.replacementPacks.count, "pack")) }
                   return FeatureState(isOn: !parts.isEmpty, detail: parts.isEmpty ? nil : parts.joined(separator: ", "))
               }),

        // MARK: Notes
        flag("action-items", "Tasks and decisions",
             "Writes tasks as tickable checkboxes with an owner and a due date, plus a list of decisions, and lists open ones from the menu.",
             .notes, pane: .notes, anchor: "action-items", control: "Ask for tasks and decisions",
             key: "summarise.action_items", path: \.summarise.actionItems, keywords: ["action items", "todo", "reminders", "checkbox"]),
        flag("apply-corrections", "Apply transcription corrections",
             "Applies the corrections the summary lists for misheard words to the rest of the note.",
             .notes, pane: .notes, anchor: "action-items", control: "Apply transcription corrections to the note",
             key: "summarise.apply_corrections", path: \.summarise.applyCorrections, keywords: ["spelling", "misheard"]),
        flag("link-duplicate-calls", "Link a call captured twice",
             "When the same call is recorded twice, notes it in the footer and offers the first recording's participants for the second.",
             .notes, pane: .notes, anchor: "action-items", control: "Link a call captured twice",
             key: "notes.link_duplicate_calls", path: \.notes.linkDuplicateCalls, keywords: ["duplicate", "twice", "phone"]),
        flag("note-warnings", "Warnings at the top of the note",
             "Puts what Distavo noticed about the recording in a box under the title, not only in the footer.",
             .notes, pane: .notes, anchor: "note-checks", control: "Warnings at the top of the note",
             key: "notes.warnings_on_top", path: \.notes.warningsOnTop, keywords: ["check this note", "callout"]),
        flag("facts-at-end", "Facts list at the end of the note",
             "Opens the note with its summary and puts the list of facts, with their quotes, last.",
             .notes, pane: .notes, anchor: "note-checks", control: "Facts list at the end of the note",
             key: "notes.facts_at_end", path: \.notes.factsAtEnd, keywords: ["ledger", "quotes", "order", "summary first"]),
        flag("resolve-dates", "Resolve dates like \u{201C}Friday\u{201D}",
             "Adds the real date after words such as tomorrow or Friday in tasks, worked out from the recording date.",
             .notes, pane: .notes, anchor: "note-checks", control: "Resolve dates like \u{201C}Friday\u{201D} in tasks",
             key: "summarise.resolve_relative_dates", path: \.summarise.resolveRelativeDates, keywords: ["due date", "tasks"]),
        flag("verify-steps", "Plan steps need a quote",
             "Keeps a plan step in the note only when the transcript contains the quote that supports it.",
             .notes, pane: .notes, anchor: "note-checks", control: "Plan steps need a quote from the meeting",
             key: "summarise.verify_steps", path: \.summarise.verifySteps, keywords: ["evidence", "unverified"]),
        flag("untouched-sheet-auto", "Pick a template for every recording",
             "Lets Auto choose the template for a recording nobody chose one for, using the participants and the start of the transcript.",
             .notes, pane: .notes, anchor: "templates", control: "Use Auto for recordings with no template chosen",
             key: "summarise.untouched_sheet_auto", path: \.summarise.untouchedSheetAuto, keywords: ["template", "auto", "meeting type"]),
        flag("conversation-stats", "Conversation statistics",
             "Adds a table to the note with each person's talk time, turns, questions, pace and filler words. Numbers only.",
             .notes, pane: .notes, anchor: "conversation", control: "Add conversation statistics to the note",
             key: "notes.conversation_stats", path: \.notes.conversationStats, keywords: ["talk time", "stats", "turns", "pace"]),
        flag("questions-asked", "Questions asked",
             "Adds a list of the questions of four words or more, who asked them and whether someone answered.",
             .notes, pane: .notes, anchor: "conversation", control: "List the questions that were asked",
             key: "notes.questions_asked", path: \.notes.questionsAsked, keywords: ["interview", "questions"]),
        flag("points-to-cover", "Points to cover",
             "Adds a list of the points you wrote in Quick Notes as [ ] lines, marked as matched or not matched by keyword.",
             .notes, pane: .notes, anchor: "conversation", control: "List the points I wanted to cover",
             key: "notes.points_to_cover", path: \.notes.pointsToCover, keywords: ["talking points", "checklist", "quick notes"]),
        flag("frontmatter", "Frontmatter",
             "Starts each note with a block of properties (date, language, tags) that Obsidian and other tools read.",
             .notes, pane: .notes, anchor: "obsidian", control: "Add frontmatter to notes",
             key: "notes.frontmatter", path: \.notes.frontmatter, keywords: ["yaml", "properties", "obsidian"]),
        flag("auto-title", "Suggested title",
             "Asks the summary model for a short title for each note.",
             .notes, pane: .notes, anchor: "obsidian", control: "Suggest a title",
             key: "notes.auto_title", path: \.notes.autoTitle, keywords: ["name"]),
        flag("auto-tags", "Suggested tags",
             "Asks the summary model for a few topic tags for each note.",
             .notes, pane: .notes, anchor: "obsidian", control: "Suggest tags",
             key: "notes.auto_tags", path: \.notes.autoTags, keywords: ["topics"]),
        status("tracked-terms", "Tracked terms",
               "Flags the words you list wherever they come up, with the time, the sentence and who said it.",
               .notes, pane: .notes, anchor: "obsidian", control: "Tracked terms",
               keys: ["notes.tracked_terms"],
               why: "It is a list of words, not a yes or no, so it is edited in Settings.",
               keywords: ["keywords", "gdpr", "project"],
               read: { c, _ in
                   let n = c.notes.trackedTerms.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
                   return FeatureState(isOn: n > 0, detail: n > 0 ? plural(n, "term") : nil)
               }),
        status("obsidian-vault", "Obsidian vault copy", SetupJourney.what(.obsidian),
               .notes, pane: .notes, anchor: "obsidian", control: "Obsidian & frontmatter",
               keys: ["notes.vault_dir"],
               why: "It needs a folder, which is chosen in Settings.",
               keywords: ["vault", "copy", "export", "markdown"],
               read: { c, _ in
                   guard c.notes.hasVault else { return FeatureState(isOn: false) }
                   let name = (c.notes.vaultDir.trimmingCharacters(in: .whitespaces) as NSString).lastPathComponent
                   return FeatureState(isOn: true, detail: name.isEmpty ? nil : "copies to \u{201C}\(name)\u{201D}")
               }),
        flag("vault-daily-page", "Daily page in the vault",
             "Keeps one page for each day in the vault folder that links to that day's notes and lists their open tasks.",
             .notes, pane: .notes, anchor: "obsidian", control: "Keep a page for each day in the vault",
             key: "notes.vault_daily_page", path: \.notes.vaultDailyPage, requires: "obsidian-vault",
             keywords: ["obsidian", "day page", "daily"]),
        status("sales-export", "Sales call export",
               "Copies a note written with the Sales call template, with its recording, to a hand-off folder for your sales tool.",
               .notes, pane: .notes, anchor: "sales-calls", control: "Export sales calls automatically",
               keys: ["sales_export.enabled", "sales_export.folder"],
               why: "It needs a hand-off folder, which is chosen in Settings.",
               keywords: ["sales", "crm", "call log"],
               read: { c, _ in FeatureState(isOn: c.salesExport.enabled && !c.salesExport.folder.isEmpty) }),
        status("on-device-summaries", "On-device summaries",
               "Notes written on this Mac without Ollama: with Apple Intelligence, or with a model that Distavo downloads once where it offers one. A preview.",
               .notes, pane: .summaries, control: "Offer on-device summaries (preview)",
               keys: ["summarise.embedded_enabled"],
               why: "Settings offers it only on a Mac with Apple Intelligence ready or able to run a downloaded model, so it is switched on there.",
               keywords: ["apple intelligence", "foundation models", "gemma", "local", "backend"],
               read: { c, _ in FeatureState(isOn: c.summarise.embeddedEnabled) }),

        // MARK: People and voices
        flag("people-pages", "People pages", SetupJourney.what(.peoplePages),
             .peopleAndVoices, pane: .notes, anchor: "names-and-owners", control: "Update my people pages after every note",
             key: "notes.refresh_people_pages", path: \.notes.refreshPeoplePages, keywords: ["contacts", "directory"]),
        flag("known-people", "Use people pages in summaries",
             "Gives the role and organisation from a person's page to the summary, so it does not guess who works where.",
             .peopleAndVoices, pane: .notes, anchor: "names-and-owners", control: "Use my people pages in summaries",
             key: "summarise.known_people", path: \.summarise.knownPeople, keywords: ["role", "organisation"]),
        flag("name-check", "Check names in notes",
             "Pins your name in the summary, merges the spellings you list into one name and flags a person spelled several ways.",
             .peopleAndVoices, pane: .notes, anchor: "names-and-owners", control: "Check names in notes",
             key: "summarise.name_check", path: \.summarise.nameCheck, keywords: ["spelling", "owner"]),
        status("voices", "Remembered voices", SetupJourney.what(.voices),
               .peopleAndVoices, editions: [.direct, .setapp], pane: .transcription, anchor: "spoken-and-speakers",
               control: "Recognise remembered voices",
               keys: ["transcribe.voice_profiles"],
               why: "A voiceprint is biometric data and needs a model download, so it is chosen in Settings where that is explained.",
               keywords: ["voiceprint", "speaker", "recognise", "biometric"],
               read: { c, _ in FeatureState(isOn: c.transcribe.voiceProfiles) }),

        // MARK: Calendar and schedule
        status("calendar", "Calendar titles", SetupJourney.what(.calendar),
               .calendarAndSchedule, pane: .notes, anchor: "calendar", control: "Name notes after the calendar event",
               keys: ["calendar.enabled", "calendar.rename_recordings", "calendar.attendees_as_participants"],
               why: "macOS asks for calendar access, which is allowed from the button in Settings.",
               keywords: ["event", "attendees", "rename", "permission"],
               read: { c, _ in
                   guard c.calendar.enabled else { return FeatureState(isOn: false) }
                   return FeatureState(isOn: true, detail: c.calendar.renameRecordings ? "also renames recordings" : nil)
               }),
        status("scheduled-recording", "Scheduled recording",
               "Offers to record, or records, meetings from your calendar, and can show a morning list of the day's meetings.",
               .calendarAndSchedule, recorder: true, pane: .recording, anchor: "scheduled-recording",
               control: "Offer to record my calendar meetings",
               keys: ["schedule.enabled", "schedule.default_plan"],
               why: "It needs calendar access and notifications, which are allowed from Settings.",
               keywords: ["calendar", "auto-record", "digest", "remind", "morning"],
               read: { c, _ in
                   guard c.schedule.enabled else { return FeatureState(isOn: false) }
                   let plan: String
                   switch c.schedule.defaultPlan {
                   case .skip: plan = "does nothing unless you choose"
                   case .remind: plan = "reminds by default"
                   case .record: plan = "records by default"
                   }
                   return FeatureState(isOn: true, detail: plan)
               }),

        // MARK: Live assist
        status("live-assist", "Live assist",
               "While recording, shows the call as text in a panel on this Mac, for English meetings. The live text is thrown away at Stop.",
               .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Live assist while recording",
               keys: ["live_assist.enabled"],
               why: "It downloads a speech model the first time and works for English only, so it is chosen in Settings.",
               keywords: ["live", "panel", "transcript", "call"],
               read: { c, _ in FeatureState(isOn: c.liveAssist.enabled) }),
        flag("live-cue-cards", "Cue cards",
             "Shows your own cards in the panel when the other side says one of their trigger words.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Cue cards",
             key: "live_assist.cue_cards", path: \.liveAssist.cueCards, requires: "live-assist", keywords: ["battlecard", "prompts"]),
        flag("live-catch-up", "Catch me up",
             "A button in the panel that sums up the last few minutes with your local model.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Catch me up",
             key: "live_assist.catch_up", path: \.liveAssist.catchUp, requires: "live-assist", keywords: ["summary", "ollama"]),
        flag("live-ask", "Ask about the call",
             "A question field in the panel, answered from the call so far by your local model.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Ask about the call",
             key: "live_assist.ask", path: \.liveAssist.ask, requires: "live-assist", keywords: ["question", "ollama"]),
        flag("live-open-question", "Pin the open question",
             "Pins the last question the other side asked, with its time, until you have answered it.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Pin the question they just asked",
             key: "live_assist.open_question", path: \.liveAssist.openQuestion, requires: "live-assist", keywords: ["unanswered"]),
        flag("live-talk-balance", "Talk balance",
             "Shows your share of the talk and how long you have been speaking since the other side last did.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Show who is talking",
             key: "live_assist.talk_balance", path: \.liveAssist.talkBalance, requires: "live-assist", keywords: ["monologue", "share"]),
        flag("live-points", "Tick my points to cover",
             "Ticks your own talking points in Quick Notes as they are said in the call.",
             .liveAssist, recorder: true, pane: .recording, anchor: "live-assist", control: "Tick my points to cover",
             key: "live_assist.points_to_cover", path: \.liveAssist.pointsToCover, requires: "live-assist",
             keywords: ["talking points", "checklist", "quick notes"]),
        flag("live-day-mode", "Live assist in day mode",
             "Keeps live assist running across a day recording; a call starting or ending begins a new meeting with its own note.",
             .liveAssist, editions: [.direct], recorder: true, pane: .recording, anchor: "live-assist",
             control: "Also during a day recording", key: "live_assist.day_mode", path: \.liveAssist.dayMode,
             requires: "live-assist", keywords: ["day mode", "all day", "new meeting"]),

        // MARK: Day tools
        status("day-mode", "Day mode",
               "Records for hours and cuts the day into sessions. Sessions without your voice can optionally be deleted. Allowed per Mac.",
               .dayTools, editions: [.direct], recorder: true, pane: .recording, anchor: "day-mode", control: "Day mode",
               keys: ["day_mode.allowed_machine", "day_mode.allowed_on", "day_mode.delete_without_my_voice"],
               why: "It needs your agreement for this Mac and can delete recordings, so it is allowed in Settings.",
               keywords: ["all day", "record the day", "sessions", "consent"],
               read: { c, ctx in
                   guard !c.dayMode.allowedMachine.isEmpty else { return FeatureState(isOn: false) }
                   // The permission names one Mac: with no id for this Mac there is nothing to compare it with, so it is not on.
                   guard let id = ctx.hardwareID else { return FeatureState(isOn: false) }
                   if !DayModeConsent.isAllowed(c.dayMode, hardwareID: id) {
                       return FeatureState(isOn: false, detail: "allowed on another Mac")
                   }
                   return FeatureState(isOn: true,
                                       detail: c.dayMode.deleteWithoutMyVoice ? "deletes sessions without my voice" : "keeps every session")
               }),
        flag("skip-silent-takes", "Skip takes nobody spoke in",
             "In day mode, a take in which no speech is heard is kept without being transcribed.",
             .dayTools, editions: [.direct], recorder: true, pane: .recording, anchor: "day-mode",
             control: "Do not transcribe takes in which nobody speaks",
             key: "day_mode.skip_silent_takes", path: \.dayMode.skipSilentTakes, requires: "day-mode",
             keywords: ["empty room", "silence", "voice activity"]),
        flag("day-board", "Day Board", SetupJourney.what(.dayBoard),
             .dayTools, editions: [.direct], pane: .recording, anchor: "day-board", control: "Show the Day Board window",
             key: "cockpit.day_board", path: \.cockpit.dayBoard, keywords: ["cockpit", "today", "objectives", "plan"]),
        flag("spoken-proposals", "Heard today",
             "On the Day Board, offers to tick a task or objective you said you finished, and to turn a plan you spoke into one line.",
             .dayTools, editions: [.direct], pane: .recording, anchor: "day-board", control: "Offer ticks and a plan from what I said",
             key: "cockpit.spoken_proposals", path: \.cockpit.spokenProposals, requires: "day-board",
             keywords: ["proposals", "done", "ticks", "spoken"]),
    ]

    public static func feature(_ id: String) -> Feature? { all.first { $0.id == id } }

    // MARK: Boolean keys left out on purpose

    /// Boolean keys of `Config` that are in no entry, each with the reason. A test fails for a boolean key that is neither
    /// here nor in an entry's `keys`, so a new option has to be added to the overview or excluded here with a reason.
    public static let excludedBooleanKeys: [String: String] = [
        "watch_enabled": "The pause switch for watching the folder, kept in General and the menu; basic operation, not an optional feature.",
        "transcribe.diarize": "Separating speakers is part of basic transcription and is on unless a recording has one voice.",
        "transcribe.channel_speakers": "No Settings control; a hand-edited option for stereo recordings.",
        "transcribe.fuzzy_vocabulary": "No Settings control; a hand-edited refinement of the vocabulary list.",
        "summarise.allow_local_fallback": "A connection choice in Summaries (where Ollama runs), not an optional feature.",
        "summarise.neutral_default": "No Settings control; set by a new install and not changed by hand.",
        "summarise.non_meeting_guard": "No Settings control; a safety check that stays as it is.",
        "meeting_detection.allow_frontmost_fallback": "No Settings control; a hand-edited fallback for call apps that hide the microphone.",
        "recording.day_map_unattended": "Exists in the config but nothing reads it yet.",
        "recording.end_on_sleep": "Exists in the config but nothing reads it yet.",
        "recording.storage_format_chosen": "Internal flag that remembers the recording format was picked by hand, not a feature.",
    ]

    // MARK: Rows

    /// The rows for an edition and a Mac, in catalogue order. `freshInstall` is what a new install would have
    /// (`Config.recommendedForThisMac()`); `hardwareID` lets Day mode tell this Mac's consent from a copied config's.
    public static func rows(
        config: Config, edition: TourEdition, hasRecorder: Bool,
        freshInstall: Config = Config.recommendedForThisMac(), hardwareID: String? = nil
    ) -> [FeatureRow] {
        let mine = leafValues(config), theirs = leafValues(freshInstall)
        let ctx = FeatureContext(hardwareID: hardwareID)
        let available = all.filter { $0.editions.contains(edition) && (hasRecorder || !$0.needsRecorder) }
        return available.map { f in
            let s = f.read(config, ctx)
            var waiting: String?
            if let r = f.requires, let parent = feature(r), !parent.read(config, ctx).isOn { waiting = parent.title }
            return FeatureRow(
                id: f.id, title: f.title, what: f.what, group: f.group, pane: f.pane, anchor: f.anchor,
                settingsPlace: f.settingsPlace, isOn: s.isOn, detail: s.detail, canSwitch: f.canSwitch,
                noSwitchReason: f.noSwitchReason, waitingFor: waiting,
                changedFromNewInstall: f.keys.contains { mine[$0] != theirs[$0] })
        }
    }

    /// The config with one entry switched, or `config` unchanged when the id is unknown or the entry has no switch here.
    public static func setting(_ id: String, to on: Bool, in config: Config) -> Config {
        feature(id)?.switching(on, in: config) ?? config
    }

    // MARK: Filters, search, counts, groups

    public static func apply(_ filter: FeatureFilter, to rows: [FeatureRow]) -> [FeatureRow] {
        switch filter {
        case .all: return rows
        case .onlyOn: return rows.filter(\.isActive)
        case .onlyChanged: return rows.filter(\.changedFromNewInstall)
        }
    }

    /// Case- and diacritic-insensitive; every word of `query` must be in the title, sentence, group, place or keywords.
    public static func filter(_ rows: [FeatureRow], query: String) -> [FeatureRow] {
        let terms = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty { return rows }
        return rows.filter { r in
            let extra = feature(r.id)?.keywords ?? []
            let hay = fold(([r.title, r.what, r.group.title, r.settingsPlace] + extra).joined(separator: " \n "))
            return terms.allSatisfy { hay.contains($0) }
        }
    }

    public static func counts(_ rows: [FeatureRow]) -> FeatureCounts {
        FeatureCounts(on: rows.filter(\.isActive).count, total: rows.count)
    }

    /// The rows by group in `FeatureGroup.allCases` order, catalogue order inside; a group with no row is not listed.
    public static func grouped(_ rows: [FeatureRow]) -> [(group: FeatureGroup, rows: [FeatureRow])] {
        FeatureGroup.allCases.compactMap { g in
            let r = rows.filter { $0.group == g }
            return r.isEmpty ? nil : (g, r)
        }
    }

    // MARK: Internals

    private static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// Every leaf of the encoded config as "a.b.c" -> a printed value (arrays with sorted keys), for comparing two configs.
    static func leafValues(_ config: Config) -> [String: String] {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(config), let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var out: [String: String] = [:]
        func walk(_ v: Any, _ path: String) {
            if let d = v as? [String: Any] { for (k, x) in d { walk(x, path.isEmpty ? k : path + "." + k) } }
            else if JSONSerialization.isValidJSONObject([v]),
                    let d = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys]) {
                out[path] = String(decoding: d, as: UTF8.self)
            } else { out[path] = "\(v)" }
        }
        walk(root, "")
        return out
    }
}
