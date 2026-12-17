import Foundation

// App tour (spec: docs/app-tour.md). Pure: what the tour says and which part of it a launch shows. The app target
// (`apple/Sources/Distavo/Tour/`, `Core/WatcherController+Tour.swift`) only renders it and keeps two UserDefaults
// values (`tour.lastSeenVersion`, `tour.showAfterUpdates`).
//
// Two tours come from one catalogue of steps:
//  * the FULL tour: the steps with `inFullTour`, in catalogue order; a new user sees it once, and Help > Take the Tour
//    shows it on demand. It holds the basics only (`since == nil`) and ends with "More you can switch on".
//  * WHAT'S NEW: the steps with a `since` version. After an update the steps whose version lies after the last version
//    the owner saw, up to and including the running one.
//
// `TourPlanner.plan` (rules, in this order; steps are always filtered to the edition):
//  0. Steps that need the built-in recorder (`needsRecorder`: macOS 14.4 or later) are left out when
//     `recorderAvailable` is false, in every tour.
//  1. Never onboarded = the full tour, whatever the versions or the opt-out say. The app never skips it for a busy
//     recorder (it is an ordinary window), so there is no "pending" state to remember.
//  2. A running version that does not parse = nothing (no automatic what's new from a version nobody can compare).
//  3. `showAfterUpdates == false` = nothing. It suppresses only the automatic what's new: never the first-run full
//     tour, and never the Help menu items (`onDemandFull`, `onDemandWhatsNew`).
//  4. No usable last-seen version (nil or garbage; someone who installed before the tour existed) counts as having
//     seen `TourCatalog.firstTourBaseline` (the release before the tour), so rule 5 applies: 1.23 -> 1.25 directly
//     shows the 1.24 and 1.25 steps.
//  5. Last seen < running = every step with last seen < since <= running. Empty = nothing.
//  6. Last seen >= running (same version or a downgrade) = nothing.
//
// Adding steps for a release: append `TourStep`s with `since: "<the release's MARKETING_VERSION>"` and
// `inFullTour: false` (ops/pre-tag-check.sh warns when a version has none). Every sentence must be true for every
// edition in `editions`; a feature that is off by default is described as something to switch on, naming the exact
// Settings pane and control. Plain text only: no markdown, no links, no em dash (`AppTourTests` enforces it).

/// The three editions of one codebase (`EDITION_DIRECT`, `EDITION_APPSTORE`, `EDITION_SETAPP`).
public enum TourEdition: String, CaseIterable, Sendable { case direct, appStore, setapp }

/// What "Show Me" opens. Data only: the app maps each case to an existing controller call.
public enum TourAction: Equatable, Sendable {
    case none
    case settings(SettingsPane)
    case notes
    case queue
    /// The Voices window (not in the App Store edition; it refuses while "Recognise remembered voices" is off,
    /// so a step about switching voices on points at the Transcription pane instead).
    case voices
    case todaysMeetings
    case recordingsFolder
    case notesFolder
}

public struct TourStep: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    /// Plain text, two to four short sentences: what it does and where to find it.
    public let body: String
    /// SF Symbol name.
    public let symbol: String
    /// The marketing version that introduced it ("1.24.0"); nil = part of the basics.
    public let since: String?
    public let editions: Set<TourEdition>
    public let inFullTour: Bool
    public let action: TourAction
    /// Needs the built-in recorder (`MeetingCaptureController.isSupported`, macOS 14.4 or later).
    public let needsRecorder: Bool

    public init(id: String, title: String, body: String, symbol: String, since: String? = nil,
                editions: Set<TourEdition> = Set(TourEdition.allCases), inFullTour: Bool,
                action: TourAction = .none, needsRecorder: Bool = false) {
        self.id = id; self.title = title; self.body = body; self.symbol = symbol; self.since = since
        self.editions = editions; self.inFullTour = inFullTour; self.action = action
        self.needsRecorder = needsRecorder
    }
}

/// "1.24.0" style version, compared numerically (1.10 is newer than 1.9). One to three numeric parts; a missing part
/// is 0 ("1.24" equals "1.24.0"); anything else (empty, letters, a fourth part, a sign, a suffix) is nil.
public struct TourVersion: Comparable, Equatable, Sendable {
    public let major: Int, minor: Int, patch: Int

    public init?(_ string: String?) {
        guard let string else { return nil }
        let parts = string.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var numbers: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else { return nil }
            numbers.append(n)
        }
        while numbers.count < 3 { numbers.append(0) }
        major = numbers[0]; minor = numbers[1]; patch = numbers[2]
    }

    public static func < (a: TourVersion, b: TourVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

public enum TourPlan: Equatable, Sendable {
    case full([TourStep])
    case whatsNew([TourStep])
    case nothing
}

public enum TourCatalog {
    /// The release before the tour existed: a user with no stored last-seen version is taken to have seen it.
    public static let firstTourBaseline = "1.23.0"

    /// Every step, in the order they are shown. The full tour is the `inFullTour` subset; what's new is the subset
    /// with a `since`, in this same order.
    public static let steps: [TourStep] = [
        // MARK: The full tour (basics)
        TourStep(
            id: "welcome", title: "Recordings become notes",
            body: "Distavo watches a folder for recordings and turns each new one into a Markdown meeting note with a clean transcript and a summary. Transcription runs on this Mac or on your own WhisperX server, and summaries come from your own Ollama. Nothing is sent to a cloud service.",
            symbol: "waveform", inFullTour: true),
        TourStep(
            id: "menubar", title: "The menu-bar icon",
            body: "Distavo lives in the menu bar as a waveform icon. It turns orange while transcribing, grey while a model loads, and shows a green check when a new note is ready; with the built-in recorder (macOS 14.4 or later) it is red while recording. Click it for Notes…, Processing Queue…, Process now, Settings… and Help. Pause watching, near the bottom, holds automatic processing.",
            symbol: "menubar.rectangle", inFullTour: true),
        TourStep(
            id: "record", title: "Record a meeting",
            body: "Record meeting in the menu records your microphone and the sound this Mac plays, so both sides of a call. macOS asks for permission the first time. When you stop, Distavo asks who was in the meeting, which helps the note name the speakers; you can skip it. Quick Notes… and Mark Key Moment appear in the menu while you record.",
            symbol: "record.circle", inFullTour: true, needsRecorder: true),
        TourStep(
            id: "folder", title: "Drop files into the watch folder",
            body: "Any recording that lands in the watch folder becomes a note: wav, m4a, mp3, flac, mov, mp4 and more. Point the folder at iCloud Drive or Google Drive, record on your phone, and each file is processed once it has synced. Process now and Process a recording with… in the menu start work at once. Choose the folders in Settings > General.",
            symbol: "folder", inFullTour: true, action: .recordingsFolder),
        TourStep(
            id: "queue", title: "The Processing Queue",
            body: "Processing Queue… in the menu lists each recording as waiting, transcribing, summarising or done, and says why when one was set aside. A recording that is too short, or that needs a server that cannot be reached, is held back rather than marked failed. A failed one shows in the menu with a Retry button.",
            symbol: "list.bullet.rectangle", inFullTour: true, action: .queue),
        TourStep(
            id: "notes", title: "The Notes window",
            body: "Notes… in the menu lists every note, newest meeting first, with a search field. For the selected note you can open the transcript, regenerate the summary, rename speakers, compare versions, export the transcript and ask questions about it. For action items, switch on Ask for tasks and decisions in Settings > Notes, then use Open Action Items… in the menu.",
            symbol: "note.text", inFullTour: true, action: .notes),
        TourStep(
            id: "engines", title: "Engines and languages",
            body: "Settings > Transcription picks the engine: Built-in (this Mac) or your own WhisperX server. With the built-in engine and the language on Automatic, Distavo chooses the model by spoken language, including Catalan and Spanish. Settings > Summaries picks your Ollama server or Ollama on this Mac; on macOS 26 you can also switch on on-device summaries (preview). Settings > Notes sets the language of the note.",
            symbol: "cpu", inFullTour: true, action: .settings(.transcription)),
        TourStep(
            id: "people", title: "People pages",
            body: "Update People Pages in the menu writes one Markdown page per person you have confirmed: a speaker you renamed in the Notes window or, after a recording, someone named in the who-was-in-the-meeting answer. Meeting Brief… lists the last meetings and open tasks per person, and Merge People… joins two spellings of one name. The name notes use for you is set in Settings > Notes > People.",
            symbol: "person.2", inFullTour: true, action: .notes),
        TourStep(
            id: "voices", title: "Remembered voices",
            body: "Distavo can remember how a voice sounds, so later meetings name that speaker for you. Switch on Recognise remembered voices in Settings > Transcription, then tick Recognise them automatically next time when you rename a speaker. Name Voices… in the menu groups the voices of past recordings so you can name them. A voiceprint is kept only for people you choose, on this Mac.",
            symbol: "person.wave.2", editions: [.direct, .setapp], inFullTour: true, action: .settings(.transcription)),
        TourStep(
            id: "privacy", title: "Your files and your privacy",
            body: "Recordings, transcripts and notes are plain files on this Mac, by default under Documents/Distavo; the menu opens the notes and recordings folders. Distavo sends nothing to a cloud service. Only servers you set up yourself, such as Ollama or WhisperX, receive audio or text, and Ask only talks to a server on your own computer or network.",
            symbol: "lock.shield", inFullTour: true, action: .notesFolder),
        TourStep(
            id: "more", title: "More you can switch on",
            body: "Many options are off until you turn them on. Settings > Notes has extra note sections, such as conversation statistics and questions asked, and Settings > Recording has more choices for recording and for what happens when a recording finishes. Help > What's New in This Version… shows what the current release added, and Help > Take the Tour… runs this tour again.",
            symbol: "slider.horizontal.3", inFullTour: true, action: .settings(.recording)),

        // MARK: What's new in 1.24.0
        TourStep(
            id: "schedule", title: "Scheduled recording",
            body: "Distavo can read your calendar and either remind you when a meeting starts or record it for you. A morning notification says how many meetings you have, and Today's Meetings… in the menu lets you choose for each one. It is off until you switch on Offer to record my calendar meetings in Settings > Recording > Scheduled recording, where calendar access is asked for too.",
            symbol: "calendar.badge.clock", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "live-assist", title: "Live assist",
            body: "While the built-in recorder runs, a Live Assist panel shows the call as text. It can show your own cue cards, give a Catch me up summary of the last minutes, and answer questions about the call so far, using your own Ollama. English meetings only, on an Apple silicon Mac with the Fast model already downloaded. Switch it on in Settings > Recording > Live assist.",
            symbol: "text.bubble", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "live-coach", title: "Keeping the thread in a call",
            body: "Three more helpers for Live assist, none of which uses a model. The panel can pin the question the other side just asked until you answer it, and show your share of the talking and how long you have been speaking. Lines you start with [ ] in Quick Notes… are your points to cover: they are ticked there as they come up, and a note can list which were matched. Settings > Recording > Live assist and Settings > Notes > Conversation.",
            symbol: "checklist", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "recording-notice", title: "A recording notice for the call",
            body: "When a recording starts, Distavo can put a short line on your clipboard, such as I'm recording this call for my own notes, to paste into the call chat. Distavo never sends it for you, and you can write your own wording. Switch it on in Settings > Recording > Live assist, under Copy a recording notice when a recording starts.",
            symbol: "doc.on.clipboard", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "note-sections", title: "Two new note sections",
            body: "A note can now end with Conversation statistics (talk share, turns, longest turn, questions, pace) and Questions asked, which lists each question and whether someone answered it. Both are worked out from the timed transcript, with no model. Switch them on in Settings > Notes > Conversation.",
            symbol: "chart.bar", since: "1.24.0", inFullTour: false, action: .settings(.notes)),
        TourStep(
            id: "ask-later", title: "Ask Me Later, names for files",
            body: "For back-to-back calls, the who-was-in-the-meeting question gets an Ask Me Later button: the note is written at once and a notification asks again later, and your answer updates it. Distavo can also ask who is in a recording you drop into the folder. Both are off until you switch them on in Settings > Recording > Names later.",
            symbol: "clock.arrow.circlepath", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "two-meetings", title: "Was this two meetings?",
            body: "When you stop a recording of an hour or more with a long quiet gap and plenty of talk on each side, Distavo can ask whether it was two meetings back to back. Split in Two cuts it at the gap and gives each half its own note and speakers; Keep as One changes nothing. Switch it on in Settings > Recording > Meeting recorder.",
            symbol: "rectangle.split.2x1", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "new-meeting-mark", title: "Mark a new meeting",
            body: "For a call that runs straight into the next, the menu can offer Mark New Meeting while you record: click it when the next meeting begins. The recording carries on untouched; when you stop, Distavo cuts it at each mark and asks who was in each part. Remove Last New-Meeting Mark takes a wrong click back. Switch it on in Settings > Recording > New meeting marker, which also has an optional shortcut.",
            symbol: "flag", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "day-mode", title: "Day mode",
            body: "Day mode records for 2, 4, 8 or 10 hours, or until you stop, and cuts the time into sessions, each with its own note. Every session is kept unless you switch on deleting those in which your voice is not heard, which also needs Recognise remembered voices on and your own voice remembered. Download edition only, and off until you allow it on this Mac in Settings > Recording > Day mode.",
            symbol: "sun.max", since: "1.24.0", editions: [.direct], inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "mic-silent", title: "A silent microphone, early",
            body: "If nothing reaches your microphone while the other side of a call is audible, Distavo says so in a notification a few seconds in, with the likely reason (no permission, muted, the wrong input). Its buttons are Open Microphone Settings, Switch Input… (moves the running recording to another microphone) and Ignore. Nothing opens until you click.",
            symbol: "mic.slash", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "recording-size", title: "Smaller recordings",
            body: "New recordings are stored as 16-bit audio, half the size of before; pick Full quality in Settings > Recording > Recording size to keep 32-bit. The same pane has Compact recordings (lossless), which re-stores finished 16-bit recordings in a smaller lossless format after checking every sample against the original, and nothing happens until you click it. The menu also warns when the disk holding your recordings has less than 25 GB free.",
            symbol: "internaldrive", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "convert-16bit", title: "Shrink your old recordings",
            body: "Recordings made before 1.24 are 32-bit. Settings > Recording > Convert old recordings to 16-bit… turns them into 16-bit, a quarter of the size. It is not lossless, so you tick a box, it tells you how many there are and asks first; the originals go to the Bin, and the space comes back when you empty it. Nothing runs until you click.",
            symbol: "arrow.down.right.and.arrow.up.left", since: "1.24.0", editions: [.direct, .setapp], inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "template-auto", title: "Auto for recordings with no template",
            body: "A recording that never got a template choice (you pressed Skip, files you dropped in, Ask Me Later) uses the Note template from Settings, which can be a stale one. Switch on Use Auto for recordings with no template chosen in Settings > Notes > Templates and, for templates like Interview or Stand-up, Distavo picks from the participants instead, or writes a standard note when nothing fits. Your own pick and folder rules still win.",
            symbol: "wand.and.stars", since: "1.24.0", inFullTour: false, action: .settings(.notes), needsRecorder: true),
        TourStep(
            id: "day-map", title: "A map of a long recording",
            body: "Switch on Show a day map when a long recording stops in Settings > Recording > Day map. When you stop a recording of an hour or more, Distavo draws where the conversations were and proposes where to cut. Cut and Save gives every conversation its own recording and note; Save as One Recording keeps it whole. Nothing is cut until you say so.",
            symbol: "map", since: "1.24.0", inFullTour: false, action: .settings(.recording), needsRecorder: true),
        TourStep(
            id: "voices-agree", title: "Surer names from voices",
            body: "With Recognise remembered voices on, Distavo now listens to several short stretches of each speaker and gives a name only when they agree. A label that sounds like more than one person is left without a name and the note says so. In recordings over 90 minutes, speakers are matched from part to part by voice.",
            symbol: "person.wave.2", since: "1.24.0", editions: [.direct, .setapp], inFullTour: false),
        TourStep(
            id: "tour-help", title: "The tour, from the Help menu",
            body: "Help > Take the Tour… runs the full tour again at any time. Help > What's New in This Version… shows just what the current release added. After an update Distavo shows what is new once; you can switch that off with the checkbox in the What's New window.",
            symbol: "questionmark.circle", since: "1.24.0", inFullTour: false),
    ]

    /// Whether a step belongs in a tour for this edition on this Mac.
    private static func applies(_ step: TourStep, edition: TourEdition, recorderAvailable: Bool) -> Bool {
        step.editions.contains(edition) && (recorderAvailable || !step.needsRecorder)
    }

    /// The full tour for an edition, in order. `from` is the catalogue (tests pass a synthetic one).
    public static func fullTour(edition: TourEdition, recorderAvailable: Bool = true,
                                from catalogue: [TourStep] = TourCatalog.steps) -> [TourStep] {
        catalogue.filter { $0.inFullTour && applies($0, edition: edition, recorderAvailable: recorderAvailable) }
    }

    /// Steps introduced after `after` and up to and including `upTo`, in catalogue order.
    public static func whatsNewSteps(after: TourVersion, upTo: TourVersion, edition: TourEdition,
                                     recorderAvailable: Bool = true,
                                     from catalogue: [TourStep] = TourCatalog.steps) -> [TourStep] {
        catalogue.filter { step in
            guard let since = TourVersion(step.since),
                  applies(step, edition: edition, recorderAvailable: recorderAvailable) else { return false }
            return since > after && since <= upTo
        }
    }

    /// Steps of exactly one version (`since` parses equal).
    fileprivate static func whatsNewSteps(of version: TourVersion, edition: TourEdition, recorderAvailable: Bool,
                                          from catalogue: [TourStep]) -> [TourStep] {
        catalogue.filter { TourVersion($0.since) == version && applies($0, edition: edition, recorderAvailable: recorderAvailable) }
    }
}

public enum TourPlanner {

    /// What a launch shows (rules in the file header). `current` is the running version, `lastSeen` the version the
    /// tour was last shown for (nil or garbage when it was never stored). `recorderAvailable` is
    /// `MeetingCaptureController.isSupported`. `catalogue` is for tests.
    public static func plan(current: String?, lastSeen: String?, onboarded: Bool,
                            showAfterUpdates: Bool, edition: TourEdition,
                            recorderAvailable: Bool = true,
                            catalogue: [TourStep] = TourCatalog.steps) -> TourPlan {
        guard onboarded else {
            return .full(TourCatalog.fullTour(edition: edition, recorderAvailable: recorderAvailable, from: catalogue))
        }
        guard let now = TourVersion(current), showAfterUpdates else { return .nothing }
        // A user with nothing stored installed before the tour: they have seen the release before it.
        guard let seen = TourVersion(lastSeen) ?? TourVersion(TourCatalog.firstTourBaseline), seen < now else { return .nothing }
        let steps = TourCatalog.whatsNewSteps(after: seen, upTo: now, edition: edition,
                                              recorderAvailable: recorderAvailable, from: catalogue)
        return steps.isEmpty ? .nothing : .whatsNew(steps)
    }

    /// Help > Take the Tour….
    public static func onDemandFull(edition: TourEdition, recorderAvailable: Bool = true,
                                    catalogue: [TourStep] = TourCatalog.steps) -> [TourStep] {
        TourCatalog.fullTour(edition: edition, recorderAvailable: recorderAvailable, from: catalogue)
    }

    /// Help > What's New in This Version…: the steps of the running version; when it has none, those of the newest
    /// version that has steps (no upper bound: a development build ahead of its bump still shows something).
    /// Empty only when the catalogue has no what's new step for the edition (on this Mac) at all.
    public static func onDemandWhatsNew(current: String?, edition: TourEdition, recorderAvailable: Bool = true,
                                        catalogue: [TourStep] = TourCatalog.steps) -> [TourStep] {
        if let now = TourVersion(current) {
            let own = TourCatalog.whatsNewSteps(of: now, edition: edition, recorderAvailable: recorderAvailable, from: catalogue)
            if !own.isEmpty { return own }
        }
        let versions = catalogue.compactMap { step -> TourVersion? in
            step.editions.contains(edition) && (recorderAvailable || !step.needsRecorder) ? TourVersion(step.since) : nil
        }
        guard let newest = versions.max() else { return [] }
        return TourCatalog.whatsNewSteps(of: newest, edition: edition, recorderAvailable: recorderAvailable, from: catalogue)
    }
}
