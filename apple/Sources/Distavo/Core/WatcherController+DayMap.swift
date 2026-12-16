import AppKit
import DistavoCore

// The day map's window and the day it shows, watcher side (docs/superpowers/specs/2026-12-09-day-map-design.md,
// amendment A). The capture controller (`MeetingCaptureController+DayMap.swift`) holds the take and cuts it; this
// file OWNS the window, so it survives the controller's stop path, and the model behind it.
//
// One window, two stages. Stage 1, the proposal: the owner sees the map of the take, corrects it and answers
// "Save as One Recording" or "Cut and Save". Stage 2, the day: one row per recording that was cut, with how far its
// note is and, for a conversation, a "Who was there?" field. A name typed there is saved as the late answer
// `LateAnswer.merged` + `applyLateAnswer` already handle (a note that exists is regenerated with its `.prev-` copy,
// one that has not started simply reads the sheet): nothing new is invented for it.
//
// The window can be closed and reopened. Closing it at stage 1 is the answer "Save as One Recording". The menu item
// "Day Map…" exists only with `recording.day_map` on, and only while a cut day is in memory or `.daymap.json`
// records of a take exist in the work folder whose recordings still exist (a quit during a cut leaves records of
// parts that were never published: those are not listed). The scan is off the main actor and capped.
//
// With the option off nothing here runs: no timer, no scan, no window, no menu item.

// MARK: - The model

/// One recording of the cut day, as the window shows it.
struct DayMapRow: Identifiable, Equatable {
    let base: String
    let kind: DayMap.Kind
    let kindTitle: String
    let clock: String
    let minutes: String
    let asksWhoWasThere: Bool
    var status: DayMapStop.PartStatus
    var noteExists: Bool
    /// The people saved for it, as the field shows them (what a commit is compared with).
    var names: String
    /// Who spoke when, once the timed transcript exists (`SpeakerBands`); `bandsStamp` is that file's date,
    /// so the band is rebuilt when a rename or an edit rewrites the transcript, and only then.
    var bands: SpeakerBands.Bands?
    var bandsStamp: Date?
    var id: String { base }
}

@MainActor
final class DayMapModel: ObservableObject {
    enum Stage: Equatable { case closed, proposal, cutting, day }

    @Published var stage: Stage = .closed
    /// Stage 1: the map as the owner has corrected it.
    @Published private(set) var map: DayMap.Map?
    @Published private(set) var takeStart = Date()
    /// Stage 2.
    @Published var rows: [DayMapRow] = []

    /// Set by the watcher: answers the proposal (exactly once), saves names, opens a note, closes the window.
    var decide: (@MainActor (DayMapDecision) -> Void)?
    var saveNames: (String, String) -> Void = { _, _ in }
    var openNote: (String) -> Void = { _ in }
    /// A click on a conversation's speaker band: the transcript window for that recording. The time clicked is
    /// passed on for when the viewer can open at a time; today it opens at the start.
    var openTranscript: (String, Double) -> Void = { _, _ in }
    var closeWindow: () -> Void = {}

    func begin(_ proposal: DayMapProposal) {
        map = proposal.map
        takeStart = proposal.takeStart
        stage = .proposal
    }

    func relabel(_ index: Int, as kind: DayMap.Kind) { map = map?.relabelling(index, as: kind) }
    func mergeWithPrevious(_ index: Int) { map = map?.mergingWithPrevious(index) }

    func saveAsOne() { decide?(.saveAsOne) }

    func cutAndSave() {
        guard let map, DayMapStop.canCut(map) else { return }
        decide?(.cutAndSave(map))
    }

    func showDay(_ rows: [DayMapRow]) {
        self.rows = rows
        stage = .day
    }

    /// The field of `base` was committed with `text`: saved only when it differs from what is saved. Returns what the
    /// field should show afterwards (a cleared field shows the saved names again: clearing never removes them).
    func commitNames(base: String, text: String) -> String {
        guard let index = rows.firstIndex(where: { $0.base == base }) else { return text }
        let clean = DayMapStop.cleanNames(text)
        guard !clean.isEmpty else { return rows[index].names }
        guard clean != rows[index].names else { return clean }
        rows[index].names = clean
        saveNames(base, clean)
        return clean
    }
}

/// State of the day map that an extension cannot hold itself (one instance, `WatcherController.dayMapRuntime`).
@MainActor
final class DayMapRuntime {
    let model = DayMapModel()
    /// Ten minutes without an answer at stage 1: the take is saved as one.
    var proposalTimer: Timer?
    /// Every 3 s while the day is on screen: how far each note is.
    var refreshTimer: Timer?
    var scanTask: Task<Void, Never>?
    nonisolated static let refreshSeconds: TimeInterval = 3
    /// Most `.daymap.json` files read in one scan.
    nonisolated static let scanLimit = 60
}

/// What a scan of the work folder found.
struct DayMapScanResult: Sendable {
    var day: DayMapStop.Day
    /// Saved people per base (conversations only).
    var names: [String: String]
}

// MARK: - The watcher's side

extension WatcherController: DayMapPresenting {

    // MARK: Wiring and availability

    /// Called once from `start()`: the capture controller shows its proposals through this watcher.
    func wireDayMap() {
        capture.dayMapHold.presenter = self
        let model = dayMapRuntime.model
        model.saveNames = { [weak self] base, names in self?.saveDayMapNames(base: base, names: names) }
        model.openNote = { [weak self] base in self?.openQueueNote(base) }
        model.openTranscript = { [weak self] base, _ in self?.showTranscriptViewer(base: base) }
        model.closeWindow = { [weak self] in self?.closeDayMapWindow() }
        DayMapWindowController.shared.onClose = { [weak self] in self?.dayMapWindowClosed() }
        guard config.recording.dayMap else { return }
        // Not at once: the work folder may still be resolving at launch.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            self?.refreshDayMapAvailability()
        }
    }

    /// Follows `recording.day_map`: the menu item is hidden (and nothing is read) with the option off.
    func refreshDayMapAvailability() {
        guard config.recording.dayMap else {
            dayMapAvailable = false
            return
        }
        if dayMapRuntime.model.stage == .day || dayMapRuntime.model.stage == .cutting {
            dayMapAvailable = true
            return
        }
        let (work, recordings, notes) = dayMapFolders()
        dayMapRuntime.scanTask?.cancel()
        dayMapRuntime.scanTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                Self.scanDayMap(workDir: work, recordingsDir: recordings, notesDir: notes)
            }.value
            guard !Task.isCancelled, let self, self.config.recording.dayMap else { return }
            if self.dayMapRuntime.model.stage != .cutting { self.dayMapAvailable = found != nil || self.dayMapRuntime.model.stage == .day }
        }
    }

    private func dayMapFolders() -> (work: URL, recordings: URL, notes: URL) {
        (Config.resolvePath(config.workDir), Config.resolvePath(config.recordingsDir), Config.resolvePath(config.notesDir))
    }

    /// The newest take that has records, from the work folder, with its parts' saved names. Records whose
    /// recording (or note) is gone are left out. Reads at most `scanLimit` records, newest first.
    nonisolated static func scanDayMap(workDir: URL, recordingsDir: URL, notesDir: URL) -> DayMapScanResult? {
        let fm = FileManager.default
        let suffix = ".daymap.json"
        guard let listing = try? fm.contentsOfDirectory(atPath: workDir.path) else { return nil }
        // Recorder file names sort by date, so a long folder is cut to its newest names before any file is touched.
        let names = listing.filter { $0.hasSuffix(suffix) }.sorted(by: >).prefix(400)
        guard !names.isEmpty else { return nil }
        let dated = names.map { name -> (base: String, modified: Date) in
            let path = workDir.appendingPathComponent(name).path
            let modified = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date) ?? .distantPast
            return (String(name.dropLast(suffix.count)), modified)
        }.sorted { $0.modified > $1.modified }.prefix(DayMapRuntime.scanLimit)

        // Which recordings still exist: the recordings folder's own listing (recorder takes live in its root).
        var existing = Set<String>()
        for name in (try? fm.contentsOfDirectory(atPath: recordingsDir.path)) ?? [] {
            var file = name
            if file.hasSuffix(".part") { file = String(file.dropLast(5)) }
            guard file.lowercased().hasSuffix(".wav") else { continue }
            existing.insert(DistavoState.baseFor(recordingsDir: recordingsDir, path: recordingsDir.appendingPathComponent(file)))
        }
        let store = try? DistavoState.Store(stateDir: workDir.appendingPathComponent(".state"), notesDir: notesDir)
        let stored: [DayMapStop.StoredRecord] = dated.compactMap { item in
            guard let record = DayMapRecord.load(workDir: workDir, base: item.base) else { return nil }
            let alive = existing.contains(item.base) || (store.map { fm.fileExists(atPath: $0.notePath(item.base).path) } ?? false)
            return alive ? DayMapStop.StoredRecord(base: item.base, record: record, modified: item.modified) : nil
        }
        guard let day = DayMapStop.day(from: stored) else { return nil }
        var saved: [String: String] = [:]
        for part in day.parts where part.asksWhoWasThere {
            saved[part.base] = DayMapStop.namesField(from: SpeakerHints.load(workDir: workDir, base: part.base)?.participants)
        }
        return DayMapScanResult(day: day, names: saved)
    }

    // MARK: DayMapPresenting

    func presentDayMapProposal(_ proposal: DayMapProposal, decide: @escaping @MainActor (DayMapDecision) -> Void) {
        let rt = dayMapRuntime
        rt.model.begin(proposal)
        rt.model.decide = { [weak self] decision in
            guard let self else { return }
            self.dayMapRuntime.proposalTimer?.invalidate()
            self.dayMapRuntime.proposalTimer = nil
            // Anything but a cut closes the window before the ordinary question can open; a cut keeps it.
            if case .cutAndSave = decision {} else { self.hideDayMapWindow(stage: .closed) }
            decide(decision)
        }
        rt.proposalTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: DayMapStop.unansweredSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dayMapRuntime.model.stage == .proposal else { return }
                self.log("Day map: nobody answered in \(Int(DayMapStop.unansweredSeconds / 60)) min, the recording is saved as one")
                self.dayMapRuntime.model.decide?(.saveAsOneQuietly)
            }
        }
        rt.proposalTimer = timer
        DayMapWindowController.shared.show(model: rt.model)
    }

    func dayMapProposalResolvedByRecorder() {
        dayMapRuntime.proposalTimer?.invalidate()
        dayMapRuntime.proposalTimer = nil
        dayMapRuntime.model.decide = nil
        hideDayMapWindow(stage: .closed)
    }

    func dayMapCutBegan() {
        dayMapRuntime.model.stage = .cutting
        dayMapAvailable = true
    }

    func dayMapCutEnded(_ day: DayMapStop.Day?) {
        let rt = dayMapRuntime
        rt.model.decide = nil
        guard let day else {
            hideDayMapWindow(stage: .closed)
            refreshDayMapAvailability()
            return
        }
        let workDir = Config.resolvePath(config.workDir)
        let names = Dictionary(uniqueKeysWithValues: day.parts.filter(\.asksWhoWasThere).map {
            ($0.base, DayMapStop.namesField(from: SpeakerHints.load(workDir: workDir, base: $0.base)?.participants))
        })
        showDayMapRows(day, names: names)
        dayMapAvailable = true
    }

    // MARK: The day

    private func showDayMapRows(_ day: DayMapStop.Day, names: [String: String]) {
        let rt = dayMapRuntime
        let store = store()
        rt.model.showDay(day.parts.map { part in
            var row = DayMapRow(base: part.base, kind: part.kind, kindTitle: part.kindTitle, clock: part.clock,
                                minutes: part.minutes, asksWhoWasThere: part.asksWhoWasThere, status: .waiting,
                                noteExists: false, names: names[part.base] ?? "")
            applyDayMapStatus(&row, store: store)
            return row
        })
        if DayMapWindowController.shared.isVisible { startDayMapRefresh() }
    }

    private func applyDayMapStatus(_ row: inout DayMapRow, store: DistavoState.Store?) {
        guard let store else { return }
        row.noteExists = FileManager.default.fileExists(atPath: store.notePath(row.base).path)
        row.status = DayMapStop.status(noteExists: store.isDone(row.base), processing: store.isProcessing(row.base),
                                       failed: store.isFailed(row.base))
        // The band of a conversation: read only when the transcript file is new or has changed.
        guard row.kind == .conversation else { return }
        let workDir = Config.resolvePath(config.workDir)
        let segmentsURL = TranscriptSegments.url(workDir: workDir, base: row.base)
        let stamp = (try? segmentsURL.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard stamp != row.bandsStamp else { return }
        row.bandsStamp = stamp
        row.bands = stamp == nil ? nil : TranscriptSegments.load(workDir: workDir, base: row.base)
            .map { SpeakerBands.build(segments: $0.segments, duration: nil) }
    }

    /// How far each note is: file-exists checks only, every few seconds while the day is on screen.
    private func refreshDayMapStatuses() {
        let model = dayMapRuntime.model
        guard model.stage == .day else { return }
        let store = store()
        var rows = model.rows
        for i in rows.indices { applyDayMapStatus(&rows[i], store: store) }
        if rows != model.rows { model.rows = rows }
    }

    private func startDayMapRefresh() {
        let rt = dayMapRuntime
        rt.refreshTimer?.invalidate()
        let timer = Timer.scheduledTimer(withTimeInterval: DayMapRuntime.refreshSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDayMapStatuses() }
        }
        timer.tolerance = 1
        rt.refreshTimer = timer
        refreshDayMapStatuses()
    }

    private func stopDayMapRefresh() {
        dayMapRuntime.refreshTimer?.invalidate()
        dayMapRuntime.refreshTimer = nil
    }

    /// Menu item "Day Map…": the day in memory, or the newest one the records on disk rebuild.
    func showDayMap() {
        let rt = dayMapRuntime
        switch rt.model.stage {
        case .day, .cutting, .proposal:
            DayMapWindowController.shared.show(model: rt.model)
            if rt.model.stage == .day { startDayMapRefresh() }
        case .closed:
            let (work, recordings, notes) = dayMapFolders()
            Task { [weak self] in
                let found = await Task.detached(priority: .userInitiated) {
                    Self.scanDayMap(workDir: work, recordingsDir: recordings, notesDir: notes)
                }.value
                guard let self else { return }
                guard let found else {
                    self.dayMapAvailable = false
                    return
                }
                self.showDayMapRows(found.day, names: found.names)
                DayMapWindowController.shared.show(model: self.dayMapRuntime.model)
                self.startDayMapRefresh()
            }
        }
    }

    // MARK: Window

    private func hideDayMapWindow(stage: DayMapModel.Stage) {
        stopDayMapRefresh()
        dayMapRuntime.model.stage = stage   // before closing: the close handler then has nothing to answer
        DayMapWindowController.shared.close()
    }

    func closeDayMapWindow() { DayMapWindowController.shared.close() }

    /// The title bar's close button, or any other way the window went away.
    private func dayMapWindowClosed() {
        let model = dayMapRuntime.model
        switch model.stage {
        case .proposal:
            model.decide?(.saveAsOneQuietly)   // saved as one with no question: a modal alert must not open from a closing window
        case .day:
            stopDayMapRefresh()
        case .cutting, .closed:
            break
        }
    }

    // MARK: Who was there

    /// A name typed in the day window: saved like a late answer. A note that exists is regenerated (the previous
    /// version is kept); one that has not started reads the sheet. Counts only in the log: names stay out of it.
    private func saveDayMapNames(base: String, names: String) {
        let workDir = Config.resolvePath(config.workDir)
        let before = SpeakerHints.load(workDir: workDir, base: base)
        let languageBefore = LanguageOverride.load(workDir: workDir, base: base)
        guard let line = DayMapStop.participantsLine(existing: before?.participants, names: names) else { return }
        let merged = LateAnswer.merged(existing: before, answer: SpeakerHints(participants: line))
        guard merged != before else { return }
        do { try merged.save(workDir: workDir, base: base) }
        catch {
            log("Day map: could not save who was there for a conversation")
            return
        }
        log("Day map: who was there saved for a conversation")
        applyLateAnswer(base: base, before: before, languageBefore: languageBefore)
    }
}
