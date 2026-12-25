import SwiftUI
import AppKit
import DistavoCore

/// The Live Assist panel (docs/live-assist.md): a floating, resizable, non-activating panel like Quick Notes,
/// opened when live assist starts and from the menu ("Live Assist…"), closed when the recording stops.
///
/// SCREEN SHARING: this panel is an ordinary window for screen sharing and screen recording. It deliberately does
/// NOT set `sharingType = .none` (nor hide itself from capture any other way): live assist must never be a hidden
/// aid during a call. This is a product decision, not an oversight; Quick Notes differs on purpose (the owner's
/// typed notes are private).
///
/// TEXT: everything from the transcriber, the model or a cue-card file is rendered with `Text(verbatim:)` (a line
/// with search highlights with `AttributedString(_: String)`, which is as literal): never Markdown, never
/// `AttributedString(markdown:)`, no link detection.
@MainActor
final class LiveAssistPanelController {
    private var panel: NSPanel?

    #if EDITION_DIRECT
    static let minHeight: CGFloat = 522   // the button row and the find row
    #else
    static let minHeight: CGFloat = 490
    #endif

    /// On screen: what keeps the live model loaded in a day recording.
    var isOpen: Bool { panel?.isVisible ?? false }

    func show(model: LiveAssistModel) {
        if let panel { panel.orderFront(nil); return }
        let panel = LiveAssistNSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.title = "Live Assist"
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false   // the find field and the live text are never part of saved window state
        panel.contentViewController = NSHostingController(rootView: LiveAssistView(model: model))
        // The hosting controller shrinks the window to the view's minimum size, which cut the status line and the
        // Ask field off (seen on the first launch check, 4 Dec 2026): give it its size back.
        panel.contentMinSize = NSSize(width: 340, height: Self.minHeight)
        panel.setContentSize(NSSize(width: 420, height: Self.minHeight + 100))
        panel.setFrameAutosaveName("LiveAssistPanel")
        if !panel.setFrameUsingName("LiveAssistPanel") { panel.center() }
        // A size saved before the find row is shorter than the view needs now.
        if let content = panel.contentView, content.frame.height < Self.minHeight {
            panel.setContentSize(NSSize(width: content.frame.width, height: Self.minHeight))
        }
        panel.orderFront(nil)
        self.panel = panel
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

/// Non-activating, but it can take typing (the Ask field) without pulling focus from the call window.
private final class LiveAssistNSPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct LiveAssistView: View {
    @ObservedObject var model: LiveAssistModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.notice {
                Text(verbatim: notice).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.needsModel { LiveModelInstallRow(saysMissing: false) }
            if let status = model.status {
                Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
            }
            if model.asleep {
                Text(verbatim: DayLiveSleep.pausedLine).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if EDITION_DIRECT
            actions
            #endif
            if model.canPause && model.isLive {
                Toggle("Pause live text", isOn: $model.paused)
                    .help("For a meeting that is not in English: live text is English only for now. The recording goes on.")
            }
            if model.openQuestionOn, let asked = model.openQuestion { openQuestion(asked) }
            if model.talkBalanceOn, let balance = model.talkBalance { talkBalance(balance) }
            if model.cueCardsOn { cards }
            if model.behind {
                Text(verbatim: LiveBehindNotice.line).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !model.rows.isEmpty || !model.query.isEmpty { find }
            transcript
            if model.catchUpOn { catchUp }
            if model.askOn { ask }
            if let note = model.requestNote {
                Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
            }
            if (model.catchUpOn || model.askOn), let why = model.modelReason {
                Text(verbatim: why).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(minWidth: 340, maxWidth: .infinity, minHeight: LiveAssistPanelController.minHeight,
               maxHeight: .infinity, alignment: .topLeading)
    }

    #if EDITION_DIRECT
    /// The menu's actions, within reach during the call. People opens Quick Notes (which screen sharing does not
    /// show) on its people field: nothing about who is in the meeting is typed or shown in this panel.
    private var actions: some View {
        HStack(spacing: 8) {
            Button { model.onKeyMoment?() } label: { Label("Key Moment", systemImage: "bookmark") }
                .help("Mark this moment; the note lists it")
                .accessibilityLabel("Mark a key moment")
            if model.offersNewMeeting {
                Button { model.onNewMeeting?() } label: { Label("New Meeting", systemImage: "rectangle.split.2x1") }
                    .help("A new meeting begins now: it gets its own recording and note")
                    .accessibilityLabel("Mark a new meeting")
            }
            Button { model.onPeople?() } label: { Label("People\u{2026}", systemImage: "person.2") }
                .help("Type who is in the meeting, in Quick Notes")
                .accessibilityLabel("Type who is in this meeting")
        }
        .disabled(!model.recording)
    }
    #endif

    /// The other side's last question, until it is answered, replaced or two minutes old. Plain text only; there is
    /// no "answer" button: the panel never writes anything for the owner.
    private func openQuestion(_ label: String) -> some View {
        Text(verbatim: label)
            .font(.callout.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.14)))
    }

    /// One quiet line. Past the monologue limit only its colour changes: no sound, notification or popup.
    private func talkBalance(_ line: String) -> some View {
        Text(verbatim: line)
            .font(.caption)
            .foregroundStyle(model.talkBalanceOver ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var cards: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Cue cards").font(.headline)
                Spacer()
                Button("Open Cue Cards Folder") { model.onOpenCardsFolder?() }
            }
            if let note = model.cardsNote {
                Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.cards, id: \.id) { card in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(verbatim: card.title).font(.body.bold())
                        Spacer()
                        Button { model.onDismissCard?(card.id) } label: { Image(systemName: "xmark") }
                            .buttonStyle(.borderless)
                            .help("Dismiss this card")
                    }
                    Text(verbatim: card.body).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: "Heard \u{201C}\(card.trigger)\u{201D} at \(LiveTime.label(card.at))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
            }
        }
    }

    private static func whoColour(_ who: String) -> Color {
        switch who {
        case "me": return SpeakerColour.textColor(SpeakerColours.liveMe)
        case "them": return SpeakerColour.textColor(SpeakerColours.liveOther)
        default: return .secondary
        }
    }

    /// Find over the whole call, and Copy. Typing only counts and highlights; Return or the arrows move there.
    private var find: some View {
        HStack(spacing: 6) {
            TextField("Find in this call\u{2026}", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { model.step(1) }
                .onExitCommand { model.clearSearch() }   // Escape, on this field only
                .accessibilityLabel("Find in this call")
            if !model.query.isEmpty {
                Text(verbatim: LiveTranscriptSearch.counter(model.results.hits, current: model.currentHit))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                Button { model.step(1) } label: { Image(systemName: "chevron.up") }
                    .help("Older match")
                    .accessibilityLabel("Older match")
                    .disabled(model.results.hits.isEmpty)
                Button { model.step(-1) } label: { Image(systemName: "chevron.down") }
                    .help("Newer match")
                    .accessibilityLabel("Newer match")
                    .disabled(model.results.hits.isEmpty)
                Button { model.clearSearch() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
                    .help("Clear the search")
                    .accessibilityLabel("Clear the search")
            }
            copyMenu
        }
    }

    /// These clicks copy to this Mac's clipboard only (no Universal Clipboard). A Cmd-C on selected text is the
    /// system's own copy, without that mark.
    private var copyMenu: some View {
        Menu(copyMenuTitle) {
            Button(model.dayScope ? "This Meeting" : "Whole Call") { model.onCopy?(.wholeCall) }
            ForEach(LiveCatchUp.menuMinutes, id: \.self) { minutes in
                Button(LiveCatchUp.minutesLabel(minutes)) { model.onCopy?(.lastMinutes(minutes)) }
            }
        }
        .fixedSize()
        .disabled(model.rows.isEmpty)
        .help("Copy the live text to this Mac\u{2019}s clipboard")
    }

    private var copyMenuTitle: String {
        switch model.copyFeedback?.what {
        case .wholeCall, .lastMinutes: return model.copyFeedback?.done == true ? "Copied" : "No text"
        default: return "Copy"
        }
    }

    private func copyButton(_ what: LiveAssistModel.Copy, label: String) -> some View {
        let done = model.copyFeedback == LiveAssistModel.CopyFeedback(what: what, done: true)
        return Button { model.onCopy?(what) } label: { Image(systemName: done ? "checkmark" : "doc.on.doc") }
            .buttonStyle(.borderless)
            .help(label)
            .accessibilityLabel(label)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    if (model.dayScope || model.startedLate) && model.rows.isEmpty && model.notice == nil && !model.asleep {
                        Text("Live text starts now.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(model.rows) { row in
                        switch row {
                        case .line(let line): transcriptLine(line)
                        case .divider(_, let label): meetingDivider(label)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")   // what following scrolls to
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // Follow the newest line until the reader scrolls up (`LiveFollowState`).
                .background(ScrollPositionReader { model.scrolled(atBottom: $0, movedUp: $1) })
            }
            .frame(minHeight: model.needsModel ? 40 : 120)   // room for the install row at the smallest size
            .onChange(of: model.rows) { _, _ in
                if model.follow.isFollowing { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.scrollRequest) { _, request in
                guard let request else { return }
                DispatchQueue.main.async {   // after the new rows are laid out
                    if let id = request.id { proxy.scrollTo(id, anchor: .center) }
                    else { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .overlay(alignment: .bottomTrailing) {   // over the text: it never moves the layout
                if let title = model.follow.buttonTitle {
                    // A solid fill of its own: a prominent button turns see-through in a panel that is not key.
                    Button { model.latest() } label: {
                        Text(verbatim: title).font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Color.accentColor))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(title)
                    .padding(6)
                }
            }
        }
    }

    private func transcriptLine(_ line: LiveAssistModel.Line) -> some View {
        let mark = model.results.marks[line.id]
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: line.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            // Two fixed colours from the transcript palette: "me" and the other side. The word stays as text; there
            // is no live matching of individual people. No word and no colour in one room (`LiveRoomMode`).
            if !line.who.isEmpty {
                Text(verbatim: line.who).font(.caption.bold())
                    .foregroundStyle(Self.whoColour(line.who))
                    .background(mark?.who == true ? Color(nsColor: .findHighlightColor).opacity(0.5) : Color.clear)
            }
            highlighted(line.text, words: mark?.words ?? [])
                .foregroundStyle(line.tentative ? Color.secondary : Color.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        // The line a jump went to.
        .background(line.id == model.currentHit?.id ? Color.accentColor.opacity(0.18) : Color.clear)
    }

    private func highlighted(_ text: String, words: Set<Int>) -> Text {
        guard !words.isEmpty else { return Text(verbatim: text) }
        var out = AttributedString()
        for segment in LiveTranscriptSearch.segments(text, words: words) {
            var piece = AttributedString(segment.text)   // literal: no Markdown, no links
            if segment.isMatch {
                piece.backgroundColor = Color(nsColor: .findHighlightColor)
                piece.foregroundColor = Color.black
            }
            out += piece
        }
        return Text(out)
    }

    private func meetingDivider(_ label: String) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack { Divider() }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var catchUp: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button("Catch me up") { model.catchUp() }
                    .disabled(!model.canRequest || model.catchUpBusy)
                    .help("Three short lines about the last \(model.catchUpMinutes) minutes, from the local model")
                Menu {
                    ForEach(LiveCatchUp.menuMinutes, id: \.self) { minutes in
                        Button(LiveCatchUp.minutesLabel(minutes)) { model.catchUp(minutes: minutes) }
                    }
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(!model.canRequest || model.catchUpBusy)
                .help("Catch me up on the last 1, 5 or 10 minutes")
                .accessibilityLabel("Catch me up on a chosen stretch")
                if model.catchUpBusy { ProgressView().controlSize(.small) }
                if !model.catchUpLines.isEmpty {
                    Spacer()
                    copyButton(.catchUp, label: "Copy the catch-up")
                }
            }
            ForEach(Array(model.catchUpLines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: "\u{2022} " + line).font(.callout).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let message = model.catchUpMessage {
                Text(verbatim: message).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var ask: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("Ask about this call…", text: $model.question)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { model.ask() }
                    .disabled(!model.canRequest)
                Button("Ask") { model.ask() }
                    .disabled(!model.canRequest || model.askBusy
                              || model.question.trimmingCharacters(in: .whitespaces).isEmpty)
                if model.askBusy { ProgressView().controlSize(.small) }
            }
            if let answer = model.answer {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: answer).font(.callout).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.answerCopyable {
                        Spacer(minLength: 4)
                        copyButton(.answer, label: "Copy the answer")
                    }
                }
            }
        }
    }
}

/// Where the enclosing scroll view stands, told whenever its visible part moves or changes size. It reads only; the
/// rule is `LiveFollowState.scrolled`.
private struct ScrollPositionReader: NSViewRepresentable {
    let changed: @MainActor (_ atBottom: Bool, _ movedUp: Bool) -> Void

    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.changed = changed }

    final class Reader: NSView {
        var changed: (@MainActor (Bool, Bool) -> Void)?
        private var tracker = LiveScrollTracker()
        private var userScrolled = false
        private var pending = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil, let scroll = enclosingScrollView else { return }
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: scroll.contentView)
            // A trackpad, wheel or scroller scroll, and nothing the app does itself.
            NotificationCenter.default.addObserver(self, selector: #selector(scrolledByUser(_:)),
                                                   name: NSScrollView.didLiveScrollNotification, object: scroll)
            // Text can grow without the view moving: look then too, so the heights a move is judged by are current.
            if let document = scroll.documentView {
                document.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(moved(_:)),
                                                       name: NSView.frameDidChangeNotification, object: document)
            }
        }

        @objc private func scrolledByUser(_ note: Notification) {
            userScrolled = true
            look()
        }

        @objc private func moved(_ note: Notification) { look() }

        /// Look once the change has settled: in the middle of a resize the view has moved but not yet grown.
        private func look() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.settled() }
            }
        }

        private func settled() {
            pending = false
            guard let scroll = enclosingScrollView, let document = scroll.documentView else { return }
            let visible = scroll.documentVisibleRect
            // Distances from the top of the text, whichever way the view counts.
            let top = document.isFlipped ? visible.minY : document.bounds.height - visible.maxY
            let seen = tracker.observe(top: top, visible: visible.height, document: document.bounds.height,
                                       userScrolled: userScrolled)
            userScrolled = false
            changed?(seen.atBottom, seen.movedUp)
        }
    }
}
