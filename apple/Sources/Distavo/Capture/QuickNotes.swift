import SwiftUI
import AppKit
import DistavoCore

/// "Quick Notes…" while the built-in recorder runs (Vikunja #2949).
///
/// `QuickNotesModel` owns the typed lines of ONE recording. The recorder knows
/// the final recording name when it starts (the take is written as
/// `<name>.wav.part` beside it), so the base is known up front and the lines are
/// persisted straight into the final sidecar `<base>.scratchpad.json` after every
/// edit. That makes it crash-safe with no temp-file rename: a crash leaves the
/// `.wav.part`, `MeetingRecorder.recoverOrphanedRecordings` turns it into the
/// same `<name>.wav`, and the sidecar is already waiting under its base. The
/// pipeline cannot read the sidecar early because it never sees a `.part`.
/// A cancelled ("Stop and delete") recording deletes the sidecar; a too-short one
/// simply never reaches the summariser. Nothing is sent anywhere.
@MainActor
final class QuickNotesModel: ObservableObject {

    struct Item: Identifiable, Equatable {
        let id = UUID()
        var offsetSeconds: Int
        var text: String
        var flagged: Bool
    }

    @Published private(set) var items: [Item] = []
    @Published var draft = ""
    @Published var objectiveDraft = ""
    /// Who is in the meeting, typed while recording; pre-fills the participants question at stop.
    @Published var people = "" {
        didSet {
            guard people != oldValue else { return }
            if isActive, let startedAt { peopleAt = Int(Date().timeIntervalSince(startedAt)) }
            persist()
        }
    }
    /// When `people` was last edited, in seconds of this recording: a split sends the names to that part.
    private var peopleAt: Int?
    @Published private(set) var isActive = false
    /// People from the people pages, offered in the panel (set by the capture controller).
    var peopleSuggestions: () -> [PeoplePages.Known] = { [] }
    /// Read once when the panel opens (the pages are files: never from the view body).
    @Published private(set) var known: [PeoplePages.Known] = []
    /// What was typed in People for the recording that just ended (read by the stop path, then cleared).
    private(set) var lastPeople = ""

    /// The "[ ]" points of this recording that were heard so far, as `PointsToCover.key`s: ticked in this panel only
    /// (it is hidden from screen sharing; the Live Assist panel is not, so it shows nothing about points). Set by
    /// the live assist controller while live text runs; empty otherwise, and the panel is then exactly as before.
    @Published private(set) var heardPoints: Set<String> = []

    func setHeardPoints(_ keys: Set<String>) { if keys != heardPoints { heardPoints = keys } }

    /// True when `text` is a "[ ]" point that has been heard.
    func isHeard(_ text: String) -> Bool {
        guard !heardPoints.isEmpty, let point = PointsToCover.point(fromTyped: text) else { return false }
        return heardPoints.contains(PointsToCover.key(point))
    }

    /// The typed notes as the sidecar and the prompt see them; the one source of the points for the note and the ticks.
    var pad: ScratchpadNotes { snapshot() }

    /// "Mark key moment" button in the panel (Vikunja #2950); set by the capture controller.
    var onMarkKeyMoment: (() -> Void)?

    private var workDir: URL?
    private var base: String?
    private var startedAt: Date?
    private var panel: NSPanel?

    /// A recording started: lines typed from now on belong to `base`.
    func begin(workDir: URL, base: String, startedAt: Date) {
        end()
        self.workDir = workDir; self.base = base; self.startedAt = startedAt
        items = []; draft = ""; objectiveDraft = ""; people = ""; peopleAt = nil; lastPeople = ""; isActive = true
        heardPoints = []
    }

    /// An objective for this meeting: a must-include line, so the note says what the meeting did about it.
    func commitObjective() {
        guard isActive, let startedAt else { return }
        let line = ScratchpadNotes.objective(objectiveDraft, offsetSeconds: Int(Date().timeIntervalSince(startedAt)))
        objectiveDraft = ""
        guard let line else { return }
        items.append(Item(offsetSeconds: line.offsetSeconds, text: line.text, flagged: line.flagged))
        persist()
    }

    /// Bumped to put the cursor in the People field ("People…" in the Live Assist panel).
    @Published private(set) var peopleFocusRequests = 0
    /// The last request the view acted on: a panel opened by the request acts on it when it appears.
    var peopleFocusHandled = 0

    func showPeople() {
        guard isActive else { return }
        peopleFocusRequests += 1
        showPanel()
    }

    func addPerson(_ p: PeoplePages.Known) { people = PeoplePages.adding(p, to: people) }

    /// The recording stopped (kept): an uncommitted draft is committed (so a
    /// note typed but not yet Returned survives Stop or a silence auto-stop),
    /// everything is flushed to disk, the sidecar stays and the panel closes.
    func end() {
        commitDraft()
        commitObjective()
        lastPeople = snapshot().cleanPeople ?? ""
        flush()
        reset()
    }

    private func reset() {
        // The recording is forgotten BEFORE the panel closes: a field that commits its text while closing
        // must find nothing to write to (it once could bring back the notes of a deleted recording).
        pending?.cancel(); pending = nil
        isActive = false; workDir = nil; base = nil; startedAt = nil
        panel?.close(); panel = nil
        items = []; draft = ""; objectiveDraft = ""; people = ""
    }

    /// The recording was thrown away: nothing may outlive it.
    func endAndDelete() {
        pending?.cancel(); pending = nil
        if let workDir, let base { ioQueue.sync { ScratchpadNotes.delete(workDir: workDir, base: base) } }
        reset()
    }

    /// Commit the draft as a line stamped with the current recording offset.
    func commitDraft() {
        guard isActive, let startedAt else { return }
        let line = ScratchpadNotes.Line(typed: draft, offsetSeconds: Int(Date().timeIntervalSince(startedAt)))
        draft = ""
        guard !line.text.isEmpty else { return }
        items.append(Item(offsetSeconds: line.offsetSeconds, text: line.text, flagged: line.flagged))
        persist()
    }

    func toggleFlag(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].flagged.toggle(); persist()
    }

    func delete(_ id: UUID) { items.removeAll { $0.id == id }; persist() }

    func setText(_ id: UUID, _ text: String) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items[i].text = text; persist()
    }

    /// Disk writes happen off the main thread, serially.
    private let ioQueue = DispatchQueue(label: "uk.co.riera.distavo.quicknotes", qos: .utility)
    private var pending: DispatchWorkItem?
    /// Quiet period before a burst of edits is written (typing is not I/O-bound).
    private static let debounce: TimeInterval = 0.5

    private func snapshot() -> ScratchpadNotes {
        let named = !people.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var pad = ScratchpadNotes(lines: items.map { .init(offsetSeconds: $0.offsetSeconds, text: $0.text, flagged: $0.flagged) },
                                  people: named ? people : nil)
        pad.peopleAt = named ? peopleAt : nil
        return pad
    }

    /// Schedule a debounced write; `flush()` (at `end()`) makes it final.
    private func persist() {
        guard let workDir, let base else { return }
        let pad = snapshot()
        pending?.cancel()
        let work = DispatchWorkItem { Self.write(pad, workDir: workDir, base: base) }
        pending = work
        ioQueue.asyncAfter(deadline: .now() + Self.debounce, execute: work)
    }

    /// Cancel any pending write and write the current state now.
    private func flush() {
        pending?.cancel(); pending = nil
        guard let workDir, let base else { return }
        let pad = snapshot()
        ioQueue.sync { Self.write(pad, workDir: workDir, base: base) }
    }

    /// Write (or, when empty, remove) the sidecar. A failed write is only
    /// logged: losing a note must never disturb the recording.
    private nonisolated static func write(_ pad: ScratchpadNotes, workDir: URL, base: String) {
        if !pad.hasContent { ScratchpadNotes.delete(workDir: workDir, base: base); return }
        do { try pad.save(workDir: workDir, base: base) }
        catch { print("[Distavo] could not save the quick notes: \(error.localizedDescription)") }
    }

    // MARK: Panel

    /// Show (or raise) the floating panel. No-op when no recording is running.
    func showPanel() {
        guard isActive else { return }
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        known = peopleSuggestions()
        let panel = QuickNotesPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 400),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = "Quick Notes"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        // Typed notes are private: keep the panel out of screen shares and recordings.
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.contentViewController = NSHostingController(rootView: QuickNotesView(model: self))
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
    }
}

/// A non-activating panel that can still take keyboard input, so typing a note
/// does not pull focus away from the meeting window.
private final class QuickNotesPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct QuickNotesView: View {
    @ObservedObject var model: QuickNotesModel
    @FocusState private var peopleFocused: Bool

    private func focusPeopleIfAsked() {
        guard model.peopleFocusRequests != model.peopleFocusHandled else { return }
        model.peopleFocusHandled = model.peopleFocusRequests
        DispatchQueue.main.async { peopleFocused = true }   // after the panel is key
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Objective of this meeting…  (Return to add)", text: $model.objectiveDraft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.commitObjective() }
                .help("The note will say, under Highlights, what the meeting did about each objective")
            HStack {
                TextField("People in this meeting, e.g. Anna (Acme) - buyer, Pere", text: $model.people)
                    .textFieldStyle(.roundedBorder)
                    .focused($peopleFocused)
                    .help("Fills “Other participants” when you stop the recording; you can still edit it there")
                if !model.known.isEmpty {
                    Menu("Add") {
                        ForEach(model.known, id: \.name) { p in Button(p.participantsEntry) { model.addPerson(p) } }
                    }
                    .fixedSize()
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    if model.items.isEmpty {
                        Text("Type a note and press Return. Start with ! to flag it as must-include.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.items) { item in
                        HStack(spacing: 6) {
                            Text(ScratchpadNotes.timestamp(item.offsetSeconds))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            if model.isHeard(item.text) {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
                                    .help("Heard in the call (matched by keyword)")
                                    .accessibilityLabel("Heard")
                            }
                            TextField("", text: Binding(get: { item.text }, set: { model.setText(item.id, $0) }))
                                .textFieldStyle(.plain)
                                .foregroundStyle(model.isHeard(item.text) ? Color.secondary : Color.primary)
                            Button { model.toggleFlag(item.id) } label: {
                                Image(systemName: item.flagged ? "star.fill" : "star")
                                    .foregroundStyle(item.flagged ? Color.yellow : Color.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help(item.flagged ? "Flagged: the note must cover this" : "Flag as must-include")
                            Button { model.delete(item.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                                .help("Delete this note")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            TextField("Note…  (Return to add, ! to flag)", text: $model.draft)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.commitDraft() }
            Button { model.onMarkKeyMoment?() } label: { Label("Mark key moment", systemImage: "bookmark") }
                .help("Drops a marker at this point; the note lists it and you can export a clip around it")
            Text("Saved on this Mac with the recording, hidden from screen sharing. The summary lists each note under Highlights.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(minWidth: 340, minHeight: 300)
        .onAppear { focusPeopleIfAsked() }
        .onChange(of: model.peopleFocusRequests) { _, _ in focusPeopleIfAsked() }
    }
}
