import AVFoundation
import AppKit
import DistavoCore

// State and playback for the audio-synced transcript viewer (Vikunja #2951).
// All timeline / edit / save logic lives in DistavoCore (`TranscriptLayout`,
// `TranscriptEditing`, `TranscriptEditStore`); this class wires it to an
// AVPlayer and to the SwiftUI window. Main-actor only.

/// A note the viewer's picker can open.
struct TranscriptNote: Identifiable, Equatable {
    let base: String
    var id: String { base }
}

/// What the viewer needs from the app to name a speaker (wired in `WatcherController+SpeakerNaming`). The
/// defaults do nothing, so a viewer built without them offers no naming.
struct TranscriptNamingHooks {
    var noteOwner: () -> String = { "" }
    var voiceProfilesOn: () -> Bool = { false }
    /// `SpeakerRename.apply` under the scan lock (`WatcherController.renameSpeakers`).
    var rename: (String, [String: String]) async -> Void = { _, _ in }
    /// `WatcherController.rememberVoices`; called only after a rename the owner ticked "Remember this voice" for.
    var remember: (String, [String]) async -> Void = { _, _ in }
    var enabled = false
}

/// One row of a speaker's right-click menu (or of the toolbar's Speakers menu).
struct SpeakerMenuEntry {
    let title: String
    let isEnabled: Bool
    let run: () -> Void
}

/// The "Name This Speaker…" / "Rename…" sheet is open for this.
struct SpeakerNamingRequest: Identifiable {
    let id = UUID()
    let label: String
    let item: SpeakerNaming.Item
    /// A name to start with (the owner's, for a "This Is Me" that would merge).
    let prefill: String
    let offerRemember: Bool
    /// The segments of the turn that was clicked: the reader stays there after the transcript is reloaded.
    let turn: [Int]
}

@MainActor
final class TranscriptViewerModel: ObservableObject {

    // MARK: Inputs (fixed for the window's life)
    let workDir: URL
    let notes: [TranscriptNote]
    /// Finds the source recording for a base (off the main thread; may walk a big folder).
    private let findSource: @Sendable (String) -> URL?
    /// Called after a successful save so the search index can pick up the new transcript.
    private let didSave: (String) -> Void
    /// Re-summarises the note from the saved transcript; returns a one-line outcome.
    private let resummarise: (String) async -> (ok: Bool, message: String)
    /// The replacement rules already in Settings (so a correction is not offered twice).
    private let knownRules: () -> [ReplacementRule]
    /// Adds rules (and any name-like terms) to Settings; "Learn from this transcript" (#3584).
    private let learn: ([ReplacementRule]) -> Void
    /// True while the note of a base is being re-summarised from elsewhere (the Notes window): that run read the
    /// transcript in two steps, so a save in between could give one note half of each.
    private let noteIsBeingRewritten: (String) -> Bool
    private let naming: TranscriptNamingHooks

    // MARK: Published state
    /// The one-line pointer the tour's Show Me puts in the window (`TourTranscriptTarget.hint`); view state only, never
    /// saved or logged. False for a transcript opened any other way.
    @Published var tourHintVisible = false
    @Published private(set) var base: String = ""
    /// nil = no timed transcript for this recording (read-only plain text).
    @Published private(set) var transcript: TranscriptSegments?
    @Published private(set) var layout: TranscriptLayout?
    /// What the text view shows when there is no layout.
    @Published private(set) var plainText = ""
    /// Bumped whenever the displayed text must be replaced wholesale.
    @Published private(set) var contentID = 0
    @Published var isEditing = false {
        didSet {
            if isEditing { highlight = nil; selectedSegments = [] }
            // What was selected while Edit was on counts again once it is off (nothing was typed).
            else if oldValue { selectionChanged(lastSelection) }
        }
    }
    private var lastSelection = NSRange(location: NSNotFound, length: 0)
    /// The segments under the selection while reading (not editing): what "Move to Speaker" acts on.
    @Published private(set) var selectedSegments: [Int] = []
    /// Set for one content load: the part to select instead of going back to the top.
    private(set) var selectAfterLoad: NSRange?
    @Published private(set) var dirty = false
    @Published private(set) var highlight: Int?
    @Published private(set) var isPlaying = false
    @Published var rate: Float = 1 { didSet { if isPlaying { player?.rate = rate } } }
    @Published private(set) var currentSeconds = 0
    @Published private(set) var durationSeconds = 0
    /// Why playback is unavailable, or nil when it works.
    @Published private(set) var playbackProblem: String?
    @Published private(set) var canRevert = false
    @Published private(set) var hasCleanTranscript = false
    @Published private(set) var busy = false
    /// One-line outcome of the last save / revert / re-summarise.
    @Published private(set) var message: String?
    /// True after a save in this session: the note no longer matches the transcript.
    @Published private(set) var noteIsStale = false
    /// Corrections made in the last save that could become replacement rules; empty = nothing to offer.
    @Published private(set) var learnable: [ReplacementRule] = []
    /// The files changed on disk while the window was open (offer a reload).
    @Published private(set) var changedOnDisk = false
    /// Cached per content load so a highlight tick never walks all lines.
    private(set) var headerRanges: [NSRange] = []
    private(set) var headerLineIndices: Set<Int> = []
    /// Per header (parallel to `headerRanges`): its speaker label (nil = no speaker) and palette index.
    private(set) var headerSpeakers: [String?] = []
    private(set) var headerColours: [Int] = []
    /// Set while the naming sheet is open.
    @Published var namingRequest: SpeakerNamingRequest?
    private var loaded: TranscriptEditStore.Fingerprint?

    private var editedText = ""
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var loadGeneration = 0

    var canPlay: Bool { player != nil && playbackProblem == nil }
    var canEdit: Bool { transcript != nil }

    init(workDir: URL, notes: [TranscriptNote], initial: String?,
         findSource: @escaping @Sendable (String) -> URL?,
         didSave: @escaping (String) -> Void,
         resummarise: @escaping (String) async -> (ok: Bool, message: String),
         knownRules: @escaping () -> [ReplacementRule] = { [] },
         learn: @escaping ([ReplacementRule]) -> Void = { _ in },
         noteIsBeingRewritten: @escaping (String) -> Bool = { _ in false },
         naming: TranscriptNamingHooks = TranscriptNamingHooks()) {
        self.naming = naming
        self.noteIsBeingRewritten = noteIsBeingRewritten
        self.workDir = workDir; self.notes = notes
        self.findSource = findSource; self.didSave = didSave; self.resummarise = resummarise
        self.knownRules = knownRules; self.learn = learn
        if let first = initial ?? notes.first?.base { select(first) }
    }

    // MARK: Loading

    func select(_ newBase: String) {
        guard !dirty else { return }
        teardownPlayer()
        base = newBase
        message = nil; noteIsStale = false; isEditing = false; learnable = []
        loadTranscript()
        loadPlayer()
    }

    private func loadTranscript(selecting segments: [Int] = []) {
        let cleanURL = Pipeline.cachedTranscriptURL(workDir: workDir, base: base)
        let clean = (try? String(contentsOf: cleanURL, encoding: .utf8)) ?? ""
        hasCleanTranscript = !clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        canRevert = TranscriptEditStore.isModified(workDir: workDir, base: base)
        loaded = TranscriptEditStore.fingerprint(workDir: workDir, base: base)
        changedOnDisk = false
        if let t = TranscriptSegments.load(workDir: workDir, base: base) {
            show(t, selecting: segments.filter(t.segments.indices.contains))
        } else {
            transcript = nil; layout = nil
            selectAfterLoad = nil; selectedSegments = []
            plainText = clean.isEmpty ? "No transcript was saved for this note." : clean
            editedText = plainText; dirty = false
            headerRanges = []; headerLineIndices = []
            headerSpeakers = []; headerColours = []
            contentID += 1
        }
    }

    private func show(_ t: TranscriptSegments, selecting segments: [Int] = []) {
        transcript = t
        lastSelection = NSRange(location: NSNotFound, length: 0)   // it was a range of the text shown before
        let l = TranscriptLayout(t)
        selectAfterLoad = l.range(ofSegments: segments)
        selectedSegments = segments
        layout = l; plainText = l.text; editedText = l.text
        let heads: [(range: NSRange, speaker: String?)] = l.lines.compactMap {
            if case .header(let who, _) = $0.kind { return ($0.range, who) } else { return nil }
        }
        headerRanges = heads.map(\.range)
        headerSpeakers = heads.map(\.speaker)
        let colourMap = SpeakerColours.indexes(labels: TranscriptEditing.speakers(in: t))
        headerColours = headerSpeakers.map { SpeakerColours.index(of: $0, in: colourMap) }
        headerLineIndices = l.headerLineIndices
        dirty = false; highlight = nil
        contentID += 1
    }

    // MARK: Editing

    /// The text view reports its full text after each (allowed) change.
    func textChanged(_ text: String) {
        editedText = text
        let isDirty = text != (layout?.text ?? plainText)
        if isDirty != dirty { dirty = isDirty }
        // Token ranges describe the pre-edit text: no highlight / seek until saved or discarded.
        if isDirty { highlight = nil }
    }

    // MARK: This part was someone else

    func selectionChanged(_ range: NSRange) {
        lastSelection = range
        let now = (isEditing || dirty) ? [] : (layout?.segmentIndices(in: range) ?? [])
        if now != selectedSegments { selectedSegments = now }
    }

    /// The speakers a part can be given to, in the order they first speak.
    var speakerChoices: [String] { transcript.map(TranscriptEditing.speakers) ?? [] }

    /// The speaker of the selected part when it is all one speaker's (that choice would change nothing).
    var selectionSpeaker: String? {
        guard let t = transcript else { return nil }
        let who = Set(selectedSegments.filter(t.segments.indices.contains).map { t.segments[$0].speaker ?? "" })
        return who.count == 1 ? who.first : nil
    }

    /// Two people came out as one speaker: the selected part now belongs to `speaker`, or to a new speaker
    /// (nil), who gets the next free label and is named afterwards in Notes > Rename Speakers. Saved at once
    /// like any transcript edit (originals kept, "Revert to original transcript" undoes it); the note is not
    /// touched until it is re-summarised.
    func moveSelection(to speaker: String?) {
        guard !dirty, !isEditing, !busy, let t = transcript, !selectedSegments.isEmpty else { return }
        guard !refusedWhileRewriting("Not changed") else { return }
        let moved = selectedSegments
        // A label the recording had before an edit or a rename is still taken.
        let who = speaker ?? TranscriptEditing.newSpeakerLabel(in: t, alsoUsed: TranscriptEditStore.takenLabels(workDir: workDir, base: base))
        let edited = TranscriptEditing.reassigning(moved, to: who, in: t)
        guard edited != t else { return }
        do {
            try TranscriptEditStore.save(edited, workDir: workDir, base: base, expecting: loaded)
        } catch let e as TranscriptEditStore.StoreError where e.changedOnDisk {
            changedOnDisk = true
            message = "Not changed: the transcript changed on disk (another action rewrote it) since this window loaded it. Reload to see the new transcript."
            return
        } catch {
            message = "Not changed: \(error.localizedDescription)"
            return
        }
        let count = zip(t.segments, edited.segments).filter { $0.speaker != $1.speaker }.count
        show(edited, selecting: moved)
        loaded = TranscriptEditStore.fingerprint(workDir: workDir, base: base)
        canRevert = TranscriptEditStore.isModified(workDir: workDir, base: base)
        hasCleanTranscript = true
        noteIsStale = true
        message = "\(count) part\(count == 1 ? "" : "s") moved to \(who). The note still shows the old speakers: re-summarise to rewrite it."
            + (speaker == nil ? " Give \(who) a name in Notes > Rename Speakers." : "")
        didSave(base)
    }

    // MARK: Naming a speaker (right-click on a speaker line, or the Speakers menu)

    /// A speaker can be named while the transcript is only being read: nothing unsaved, nothing else running.
    var canName: Bool { naming.enabled && transcript != nil && !dirty && !isEditing && !busy && !changedOnDisk }

    /// The right-click menu of header number `headerIndex`.
    func menuEntries(forHeader headerIndex: Int) -> [SpeakerMenuEntry] {
        guard headerSpeakers.indices.contains(headerIndex), headerRanges.indices.contains(headerIndex) else { return [] }
        let turn = layout?.segmentIndices(in: headerRanges[headerIndex]) ?? []
        return menuEntries(forSpeaker: headerSpeakers[headerIndex], turn: turn)
    }

    /// What the decision type allows for `label`, as rows (disabled while something else is going on).
    func menuEntries(forSpeaker label: String?, turn: [Int] = []) -> [SpeakerMenuEntry] {
        guard naming.enabled, let label else { return [] }
        let plan = SpeakerNaming.plan(label: label, noteOwner: naming.noteOwner(), voiceProfilesOn: naming.voiceProfilesOn())
        let allowed = canName
        return plan.items.map { item in
            let title = item.menuTitle
            return SpeakerMenuEntry(title: title, isEnabled: allowed) { [weak self] in
                self?.beginNaming(label: label, item: item, turn: turn)
            }
        }
    }

    /// The Speakers toolbar menu: every speaker that has something to offer, in the order they first speak.
    var speakerMenus: [(label: String, entries: [SpeakerMenuEntry])] {
        speakerChoices.compactMap { who in
            let entries = menuEntries(forSpeaker: who)
            return entries.isEmpty ? nil : (who, entries)
        }
    }

    /// False (after reloading and saying so) when the files on disk are no longer what this window loaded: another window
    /// may have named a speaker, and the speakers shown here would then be stale (`SpeakerNaming.freshness`).
    private func transcriptIsFresh(turn: [Int]) -> Bool {
        let now = TranscriptEditStore.fingerprint(workDir: workDir, base: base)
        switch SpeakerNaming.freshness(loaded: loaded, now: now) {
        case .proceed: return true
        case .reloadAndStop:
            namingRequest = nil
            loadTranscript(selecting: turn)
            message = SpeakerNaming.staleMessage
            return false
        }
    }

    func beginNaming(label: String, item: SpeakerNaming.Item, turn: [Int]) {
        guard canName, !refusedWhileRewriting("Not renamed"), transcriptIsFresh(turn: turn) else { return }
        let plan = SpeakerNaming.plan(label: label, noteOwner: naming.noteOwner(), voiceProfilesOn: naming.voiceProfilesOn())
        guard plan.items.contains(item) else { return }
        switch item {
        case .thisIsMe:
            guard let owner = SpeakerNaming.usableOwner(naming.noteOwner()) else {
                message = "Not renamed: set your name under Settings > Notes (Note owner) first."
                return
            }
            switch SpeakerNaming.check(label: label, name: owner, present: speakerChoices) {
            case .ok(let name): applyNaming(label: label, name: name, remember: false, turn: turn)
            case .merge:   // somebody here already has that name: the sheet says so and asks
                namingRequest = SpeakerNamingRequest(label: label, item: item, prefill: owner, offerRemember: false, turn: turn)
            case .unchanged: break
            case .invalid(let why): message = "Not renamed: " + why.message
            }
        case .nameThisSpeaker, .rename:
            namingRequest = SpeakerNamingRequest(label: label, item: item, prefill: item == .rename ? label : "",
                                                 offerRemember: plan.offerRemember && item.canRemember, turn: turn)
        }
    }

    /// For the sheet, as the name is typed.
    func check(name: String, for request: SpeakerNamingRequest) -> SpeakerNaming.Check {
        SpeakerNaming.check(label: request.label, name: name, present: speakerChoices)
    }

    /// Renames `label` everywhere (note, saved transcript, timestamps: `SpeakerRename.apply`, previous note kept)
    /// and reloads the transcript, keeping the reader at the turn they clicked. The voice is stored only when
    /// `remember` is true AND voice profiles are on.
    func applyNaming(label: String, name: String, remember: Bool, turn: [Int]) {
        guard canName, !refusedWhileRewriting("Not renamed"), transcriptIsFresh(turn: turn) else { return }
        let new: String
        switch SpeakerNaming.check(label: label, name: name, present: speakerChoices) {
        case .ok(let n), .merge(let n): new = n
        case .unchanged: namingRequest = nil; return
        case .invalid(let why): message = "Not renamed: " + why.message; return
        }
        namingRequest = nil
        let b = base, hooks = naming
        let voices = SpeakerNaming.voicesToRemember(name: new, ticked: remember, voiceProfilesOn: hooks.voiceProfilesOn())
        busy = true
        message = "Naming \(label)…"
        Task { [weak self] in
            await hooks.rename(b, [label: new])
            guard let self else { return }
            self.busy = false
            guard self.base == b else { return }
            self.loadTranscript(selecting: turn)
            let speakers = self.speakerChoices
            let done = speakers.contains(new) && !speakers.contains(label)
            self.message = done
                ? "\(label) is now \(new) in the transcript, the note and the timestamps. The previous note is kept."
                : "Not renamed: nothing was changed (see the notification)."
            if done, !voices.isEmpty { await hooks.remember(b, voices) }
        }
    }

    /// Says so and returns true while this note is being re-summarised: the transcript is not written under it.
    private func refusedWhileRewriting(_ what: String) -> Bool {
        guard noteIsBeingRewritten(base) else { return false }
        message = "\(what): this note is being re-summarised right now. Try again when it has finished\(dirty ? " (your edits are still shown)" : "")."
        return true
    }

    /// Throw away unsaved edits.
    func discardChanges() {
        guard let t = transcript else { return }
        show(t); isEditing = false; message = nil
    }

    /// Write the edited transcript (all-or-nothing, originals kept). Does NOT
    /// touch the note: that is "Re-summarise".
    @discardableResult
    func save() -> Bool {
        guard dirty, let t = transcript, let l = layout else { return true }
        guard !refusedWhileRewriting("Not saved") else { return false }
        guard let edits = l.edits(from: editedText, original: t) else {
            message = "Could not save: the transcript structure changed. Discard the changes and try again."
            return false
        }
        let edited = TranscriptEditing.applyEdits(edits, to: t)
        do {
            try TranscriptEditStore.save(edited, workDir: workDir, base: base, expecting: loaded)
        } catch let e as TranscriptEditStore.StoreError where e.changedOnDisk {
            changedOnDisk = true
            message = "Not saved: the transcript changed on disk (another action rewrote it) since this window loaded it. Your edits are still shown; reload to see the new transcript (this discards them)."
            return false
        } catch {
            message = "Not saved — nothing was changed: \(error.localizedDescription)"
            return false
        }
        learnable = CorrectionLearner.newRules(
            CorrectionLearner.suggestions(original: t.segments.map(\.text), edited: edited.segments.map(\.text)),
            existing: knownRules())
        show(edited)
        loaded = TranscriptEditStore.fingerprint(workDir: workDir, base: base)
        isEditing = false
        canRevert = TranscriptEditStore.isModified(workDir: workDir, base: base)
        hasCleanTranscript = true
        noteIsStale = true
        message = "Saved. The note still reflects the old transcript — re-summarise to rewrite it."
        didSave(base)
        return true
    }

    /// Add the corrections from the last save to Settings as replacements (and names as vocabulary).
    func learnCorrections() {
        let rules = learnable
        guard !rules.isEmpty else { return }
        learn(rules)
        learnable = []
        message = "Learned \(rules.count) correction\(rules.count == 1 ? "" : "s"): future transcripts use them. Re-summarise to apply them to this note."
    }

    func revertToOriginal() {
        guard !refusedWhileRewriting("Not reverted") else { return }
        do {
            try TranscriptEditStore.revert(workDir: workDir, base: base, expecting: loaded)
        } catch let e as TranscriptEditStore.StoreError where e.changedOnDisk {
            changedOnDisk = true
            message = "Not reverted: the transcript changed on disk since this window loaded it. Reload to see it."
            return
        } catch {
            message = "Not reverted — nothing was changed: \(error.localizedDescription)"
            return
        }
        isEditing = false
        loadTranscript()
        noteIsStale = true
        message = "Original transcript restored. Re-summarise to rewrite the note from it."
        didSave(base)
    }

    /// Drop unsaved edits and re-read the files (after `changedOnDisk`).
    func reloadFromDisk() {
        dirty = false; isEditing = false
        loadTranscript()
        message = "Reloaded from disk."
    }

    func resummariseNote() {
        guard !dirty, !busy else { return }
        busy = true
        message = "Re-summarising from the saved transcript…"
        let b = base
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.resummarise(b)
            self.busy = false
            // The picker is locked while busy, but never apply a result to another note.
            guard self.base == b else { return }
            if outcome.ok { self.noteIsStale = false }
            self.message = outcome.message
        }
    }

    // MARK: Playback

    private func loadPlayer() {
        loadGeneration += 1
        let gen = loadGeneration
        playbackProblem = nil; durationSeconds = 0; currentSeconds = 0
        guard transcript != nil else {
            playbackProblem = "Playback is off: no timestamps were saved for this recording."
            return
        }
        let b = base, find = findSource
        Task { [weak self] in
            let url = await Task.detached(priority: .userInitiated) { find(b) }.value
            guard let self, gen == self.loadGeneration else { return }
            guard let url else {
                self.playbackProblem = "Playback is off: the recording file was not found (moved, deleted or not in the recordings folder)."
                return
            }
            let asset = AVURLAsset(url: url)
            let playable = (try? await asset.load(.isPlayable)) ?? false
            let duration = (try? await asset.load(.duration)).map { $0.seconds } ?? 0
            guard gen == self.loadGeneration else { return }
            guard playable else {
                self.playbackProblem = "Playback is off: \(url.lastPathComponent) cannot be played."
                return
            }
            self.durationSeconds = duration.isFinite ? Int(duration) : 0
            self.attachPlayer(AVPlayerItem(asset: asset))
        }
    }

    private func attachPlayer(_ item: AVPlayerItem) {
        let p = AVPlayer(playerItem: item)
        player = p
        // ~10 Hz drives the highlight; it only touches the previous and current token.
        timeObserver = p.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.isPlaying = false } }
        objectWillChange.send()
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let whole = Int(seconds)
        if whole != currentSeconds { currentSeconds = whole }   // 1 Hz for the label
        guard !isEditing, !dirty, let l = layout else { return }
        let idx = l.tokenIndex(at: seconds)
        if idx != highlight { highlight = idx }
    }

    func togglePlay() {
        guard let p = player else { return }
        if isPlaying { p.pause(); isPlaying = false; return }
        // Play after the end restarts from the top (setting a rate at the end does nothing).
        let end = p.currentItem?.duration.seconds ?? 0
        if end.isFinite, end > 0, p.currentTime().seconds >= end - 0.05 { seek(to: 0, play: true) }
        else { p.rate = rate; isPlaying = true }
    }

    /// Click-to-seek: jump to the word at UTF-16 `index` and keep playing.
    func seek(characterIndex index: Int) {
        guard !dirty, let l = layout, let t = l.time(forCharacterIndex: index) else { return }
        seek(to: t, play: true)
    }

    func skip(_ delta: Double) {
        guard let p = player else { return }
        seek(to: max(0, p.currentTime().seconds + delta), play: isPlaying)
    }

    private func seek(to seconds: Double, play: Bool) {
        guard let p = player else { return }
        p.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        if !isEditing, !dirty, let l = layout { highlight = l.tokenIndex(at: seconds) }
        currentSeconds = Int(seconds)
        if play { p.rate = rate; isPlaying = true }
    }

    private func teardownPlayer() {
        if let o = timeObserver { player?.removeTimeObserver(o) }
        if let e = endObserver { NotificationCenter.default.removeObserver(e) }
        timeObserver = nil; endObserver = nil
        player?.pause(); player = nil
        isPlaying = false; highlight = nil
        loadGeneration += 1
    }

    /// Window closing.
    func shutdown() { teardownPlayer() }
}
