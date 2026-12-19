#if EDITION_DIRECT
import SwiftUI
import DistavoCore

/// What the day board shows and does (docs/day-board.md). The content is `DayBoardModel` (DistavoCore, tested); this
/// holds it plus the window's own state (the typed line, the cover, a one-line message) and forwards the owner's
/// actions to the controller, which writes only the day file.
@MainActor
final class DayBoardViewModel: ObservableObject {
    @Published var model: DayBoardModel?
    /// "Heard today" (cockpit piece 2): nil while `cockpit.spoken_proposals` is off, so nothing is drawn.
    @Published var spoken: SpokenProposalsModel?
    @Published var now = Date()
    @Published var typed = ""
    @Published var covered = false
    /// One line under the objectives: why something did not happen ("The day file changed outside the board...").
    @Published var message: String?
    /// Why a tick of a note's task did not happen ("Distavo is rewriting notes right now..."), in words.
    @Published var taskNotice: String?
    /// Tasks ticked a moment ago whose note has not been re-read yet: drawn ticked until the board refreshes.
    @Published var pendingTicks: Set<String> = []
    /// Proposal ids whose answer is being written right now: their buttons are off, so a second click does nothing.
    @Published var busySpoken: Set<String> = []

    var tickNote: (ActionItem) -> Void = { _ in }
    var add: (String) -> Void = { _ in }
    var toggle: (ActionItem, Bool) -> Void = { _, _ in }
    var addToToday: (ActionItem) -> Void = { _ in }
    var tickHeard: (SpokenDone.Proposal) -> Void = { _ in }
    var dismissHeard: (SpokenDone.Proposal) -> Void = { _ in }
    var usePlan: (SpokenPlan.Offer) -> Void = { _ in }
    var dismissPlan: (SpokenPlan.Offer) -> Void = { _ in }
    var openNote: (URL) -> Void = { _ in }
    var openVoices: () -> Void = {}
}

/// Every string that comes from a note, a page or the day file goes through `Text(verbatim:)`: never Markdown, never
/// a link made from note text. Shapes as well as colour carry meaning (solid block = note, thin line = no note yet,
/// outlined block = recording now), and states are written in words.
struct DayBoardView: View {
    @ObservedObject var model: DayBoardViewModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if !model.covered, let notice = model.taskNotice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.orange)
                    .padding(.horizontal, 18).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                Divider()
            }
            if model.covered {
                coveredView
            } else if let m = model.model {
                ribbon(m)
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 0) {
                        column(width: 280) { objectives(m) }.background(Color(nsColor: .controlBackgroundColor))
                        Divider()
                        column(width: nil) { sessions(m); heard(); people(m) }
                        Divider()
                        column(width: 300) { openFromToday(m) }.background(Color(nsColor: .controlBackgroundColor))
                    }
                    .frame(minWidth: 1000)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 22) { objectives(m); sessions(m); heard(); people(m); openFromToday(m) }
                            .padding(18)
                    }
                }
            } else {
                Text("Reading today's notes…").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 560, minHeight: 480)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Text(verbatim: model.model.map { Self.longDay.string(from: $0.day) } ?? "Today").font(.headline)
            recordingPill
            Spacer()
            Button { model.covered.toggle() } label: {
                Label(model.covered ? "Show" : "Cover", systemImage: model.covered ? "eye" : "eye.slash")
            }
            .keyboardShortcut("c", modifiers: [.control, .option, .command])
            .help("Hides everything private in this window (\u{2303}\u{2325}\u{2318}C). The recording status stays.")
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
    }

    @ViewBuilder private var recordingPill: some View {
        if let since = model.model?.recordingSince {
            Label { Text(verbatim: "Recording since \(Self.clock.string(from: since))") } icon: {
                Image(systemName: "record.circle.fill").foregroundStyle(.red)
            }
            .font(.callout)
        } else {
            Label { Text("Not recording") } icon: { Image(systemName: "circle") }
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var coveredView: some View {
        VStack(spacing: 10) {
            Image(systemName: "eye.slash").font(.largeTitle).foregroundStyle(.secondary)
            Text("Covered").font(.title3)
            Text("Press \u{2303}\u{2325}\u{2318}C or Show to see the board again.").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Ribbon

    private func ribbon(_ m: DayBoardModel) -> some View {
        let r = DayBoard.ribbon(m, now: model.now, timeZone: .current)
        return VStack(alignment: .leading, spacing: 4) {
            Canvas { ctx, size in
                let lineY: CGFloat = 26
                ctx.fill(Path(CGRect(x: 0, y: lineY, width: size.width, height: 1)), with: .color(.secondary.opacity(0.4)))
                for b in r.blocks {
                    let x = b.start * size.width, w = max(3, (b.end - b.start) * size.width)
                    switch b.kind {
                    case .note:
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: 14, width: w, height: 24), cornerRadius: 4), with: .color(.accentColor))
                    case .noNote:
                        ctx.fill(Path(roundedRect: CGRect(x: x, y: lineY - 2, width: max(w, 6), height: 5), cornerRadius: 2), with: .color(.secondary))
                    case .recording:
                        let rect = CGRect(x: x, y: 12, width: max(w, 6), height: 28)
                        ctx.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(.red), lineWidth: 2)
                    }
                }
                if let n = r.now {
                    ctx.fill(Path(CGRect(x: n * size.width - 1, y: 0, width: 2, height: 52)), with: .color(.red))
                }
            }
            .frame(height: 52)
            ZStack(alignment: .leading) {
                GeometryReader { g in
                    ForEach(r.hours, id: \.self) { h in
                        Text(verbatim: String(format: "%02d", h)).font(.caption2).foregroundStyle(.secondary)
                            .position(x: CGFloat(Double(h - r.startHour) / Double(r.endHour - r.startHour)) * g.size.width, y: 7)
                    }
                }
            }
            .frame(height: 14)
            HStack(spacing: 16) {
                legend(Color.accentColor, "Note ready", height: 10)
                legend(.secondary, "No note yet", height: 4)
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).stroke(.red, lineWidth: 1.5).frame(width: 18, height: 10)
                    Text("Recording now")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 22).padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Day line: \(m.sessions.count) sessions, \(m.sessions.filter { $0.state == .noteReady }.count) with a note"))
    }

    private func legend(_ colour: Color, _ text: String, height: CGFloat) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(colour).frame(width: 18, height: height); Text(text) }
    }

    // MARK: Columns

    private func column<Content: View>(width: CGFloat?, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .padding(18).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: width)
        .frame(maxWidth: width == nil ? .infinity : nil, maxHeight: .infinity)
    }

    private func title(_ s: String) -> some View { Text(s).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }

    // MARK: Objectives

    private func objectives(_ m: DayBoardModel) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            title("Today's objectives")
            if m.objectives.isEmpty { Text("None yet. Type what you want to deliver today.").foregroundStyle(.secondary).font(.callout) }
            ForEach(m.objectives) { item in
                Toggle(isOn: Binding(get: { item.isDone }, set: { model.toggle(item, $0) })) {
                    Text(verbatim: item.title).strikethrough(item.isDone).foregroundStyle(item.isDone ? .secondary : .primary)
                }
                .toggleStyle(.checkbox)
            }
            HStack {
                TextField("Add an objective", text: $model.typed).textFieldStyle(.roundedBorder)
                    .onSubmit { send() }
                    .disabled(!m.objectivesReadable)
                Button("Add") { send() }.disabled(model.typed.trimmingCharacters(in: .whitespaces).isEmpty || !m.objectivesReadable)
            }
            if !m.objectivesReadable {
                Text("Today's day file is not UTF-8 text, so the board will not edit it.").font(.caption).foregroundStyle(.secondary)
            }
            if let message = model.message { Text(verbatim: message).font(.caption).foregroundStyle(.orange) }
            if let carry = m.carryOver {
                title("From \(Self.shortDay.string(from: carry.day))")
                ForEach(carry.items) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: item.title).font(.callout)
                        Spacer(minLength: 6)
                        Button("Add to today") { model.addToToday(item) }.controlSize(.small)
                    }
                }
            }
        }
    }

    private func send() {
        let t = model.typed
        guard !t.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.add(t)
    }

    // MARK: Sessions and people

    private func sessions(_ m: DayBoardModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            title("Today's sessions")
            if m.sessions.isEmpty { Text("No session yet today.").foregroundStyle(.secondary).font(.callout) }
            ForEach(m.sessions) { s in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: Self.clock.string(from: s.start)).monospacedDigit().foregroundStyle(.secondary)
                    if let url = s.notePath {
                        Button { model.openNote(url) } label: { Text(verbatim: s.displayText).multilineTextAlignment(.leading) }
                            .buttonStyle(.link).help(s.title).accessibilityLabel(Text(verbatim: s.gist == nil ? s.title : "\(s.displayText), note \(s.title)"))
                    } else {
                        Text(verbatim: s.displayText).help(s.title)
                    }
                    Spacer(minLength: 8)
                    if let minutes = s.minutes { Text(verbatim: "\(minutes) min").foregroundStyle(.secondary).font(.callout) }
                    stateLabel(s)
                }
            }
        }
    }

    // MARK: Heard today (cockpit piece 2)

    /// Proposals made from finished sessions: nothing is ticked or written until a button is pressed. Everything that
    /// comes from a note or a transcript is drawn with `Text(verbatim:)`.
    @ViewBuilder private func heard() -> some View {
        if let spoken = model.spoken {
            VStack(alignment: .leading, spacing: 8) {
                title("Heard today")
                if spoken.isEmpty {
                    Text("Nothing to propose. Proposals come from finished sessions only, and nothing is ticked until you click.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                ForEach(spoken.done) { p in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "Heard \(Self.clock.string(from: p.heardAt)) \u{2192} tick \"\(p.itemText)\"?")
                            .multilineTextAlignment(.leading).help("You said: \(p.heard)")
                        Spacer(minLength: 8)
                        Button("Tick") { model.tickHeard(p) }.controlSize(.small).disabled(model.busySpoken.contains(p.id))
                            .accessibilityLabel(Text(verbatim: "Tick: \(p.itemText)"))
                        Button("Not this") { model.dismissHeard(p) }.controlSize(.small).disabled(model.busySpoken.contains(p.id))
                    }
                }
                ForEach(spoken.plans) { o in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "Heard \(Self.clock.string(from: o.heardAt)) \u{2192} use these \(o.taskCount) as today's plan?")
                            .multilineTextAlignment(.leading)
                            .help("Adds one line to today's objectives. The tasks stay in their note.")
                        Spacer(minLength: 8)
                        Button("Use") { model.usePlan(o) }.controlSize(.small).disabled(model.busySpoken.contains(o.id))
                        Button("Not this") { model.dismissPlan(o) }.controlSize(.small).disabled(model.busySpoken.contains(o.id))
                    }
                }
            }
        }
    }

    private func stateLabel(_ s: DayBoard.Session) -> some View {
        let (symbol, words, colour): (String, String, Color) = {
            switch s.state {
            case .noteReady: return ("checkmark.circle.fill", "Note ready", .green)
            case .processing: return ("gearshape", "Being processed", .orange)
            case .waiting: return ("clock", "Waiting its turn", .secondary)
            case .keptWithoutNote: return ("tray", "Kept without a note" + (s.reason.map { ": \($0)" } ?? ""), .secondary)
            }
        }()
        return Label { Text(verbatim: words) } icon: { Image(systemName: symbol) }
            .font(.caption).foregroundStyle(colour)
    }

    private func people(_ m: DayBoardModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("People today")
            if m.people.isEmpty {
                Text("Nobody named yet. Names come from Rename Speakers, the who-was-there answer and voices you asked Distavo to remember.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(m.people) { p in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        SpeakerColour.dot(forName: p.name)
                        Text(verbatim: p.name).font(.headline)
                        let about = [p.role, p.organisation].filter { !$0.isEmpty }.joined(separator: ", ")
                        if !about.isEmpty { Text(verbatim: about).foregroundStyle(.secondary).font(.callout) }
                        if p.byVoice {
                            Label { Text("recognised by voice") } icon: { Image(systemName: "waveform") }
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let last = p.lastEarlier {
                        Text(verbatim: "\(p.meetingsTotal) meetings · last before today \(Self.shortDay.string(from: last.date)), \(last.title)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    taskGroup("They owe", p.theyOwe)
                    taskGroup("You owe", p.youOwe)
                    taskGroup("Also open", p.alsoOpen)
                    if p.openCount == 0 { Text("Nothing open from their meetings.").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
            }
        }
    }

    @ViewBuilder private func taskGroup(_ name: String, _ rows: [DayBoard.TaskRow]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(rows.prefix(6)) { r in taskLine(r, showNote: true) }
                if rows.count > 6 { Text(verbatim: "and \(rows.count - 6) more").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    /// A task of a note. The box ticks it in the note (`ActionItems.toggle`, as in the Action Items window); the text
    /// opens the note. The accessibility label says what the box does.
    private func taskLine(_ r: DayBoard.TaskRow, showNote: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Toggle(isOn: Binding(get: { model.pendingTicks.contains(r.item.id) }, set: { if $0 { model.tickNote(r.item) } })) {
                EmptyView()
            }
            .toggleStyle(.checkbox).labelsHidden()
            .accessibilityLabel(Text(verbatim: "Mark done: \(r.item.title)"))
            .help("Ticks this task in its note")
            Button { model.openNote(r.notePath) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: r.item.title).multilineTextAlignment(.leading)
                    if showNote {
                        Text(verbatim: "· \(r.noteTitle) \(Self.shortDay.string(from: r.noteDate))").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .help("Opens the note")
        }
    }

    // MARK: Open from today

    private func openFromToday(_ m: DayBoardModel) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                title("Open from today")
                if m.openTasks.isEmpty { Text("No open task in today's notes.").foregroundStyle(.secondary).font(.callout) }
                ForEach(m.openTaskGroups) { g in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: Self.clock.string(from: g.session.start)).monospacedDigit().font(.caption.weight(.semibold))
                            Text(verbatim: g.session.displayText).font(.caption.weight(.semibold)).lineLimit(2)
                        }
                        .foregroundStyle(.secondary)
                        .help(g.session.title)
                        ForEach(g.tasks) { r in
                            VStack(alignment: .leading, spacing: 1) {
                                taskLine(r, showNote: false)
                                if let owner = r.item.owner { Text(verbatim: owner).font(.caption).foregroundStyle(.secondary).padding(.leading, 22) }
                            }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                title("To look at")
                if m.unnamedVoices.isEmpty && m.warnings.isEmpty { Text("Nothing to check.").foregroundStyle(.secondary).font(.callout) }
                if !m.unnamedVoices.isEmpty {
                    Button { model.openVoices() } label: {
                        Text(verbatim: "\(m.unnamedLabelCount) voice\(m.unnamedLabelCount == 1 ? "" : "s") still unnamed in \(m.unnamedVoices.count) note\(m.unnamedVoices.count == 1 ? "" : "s")")
                    }.buttonStyle(.link)
                }
                ForEach(m.warnings) { w in
                    Button { model.openNote(w.notePath) } label: {
                        Text(verbatim: "Check this note: \(w.title) (\(w.bullets.count))")
                    }.buttonStyle(.link)
                }
            }
        }
    }

    // MARK: Formats

    private static let longDay: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEEE d MMMM yyyy"; return f }()
    private static let shortDay: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEE d MMM"; return f }()
    private static let clock: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
}
#endif
