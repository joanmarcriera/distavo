import Foundation
import DistavoCore

/// What the Live Assist panel shows (docs/live-assist.md). Filled by `LiveAssistController`; the panel only reads
/// it and calls the `on…` actions. Every string here that came from the transcriber, the model or a card file is
/// shown as plain text by the panel (`Text(verbatim:)`), never as Markdown.
@MainActor
final class LiveAssistModel: ObservableObject {
    struct Line: Identifiable, Equatable {
        let id: String
        let time: String
        let who: String
        let text: String
        let tentative: Bool
    }

    /// What the transcript area shows: a line, or a dividing line (two meetings of a day recording, or where
    /// speakers start or stop being told apart).
    enum Row: Identifiable, Equatable {
        case line(Line)
        case divider(id: String, label: String)

        var id: String {
            switch self {
            case .line(let l): return l.id
            case .divider(let id, _): return id
            }
        }
    }

    /// How many of the newest lines the panel holds (the whole call stays in the controller's log).
    static let shownLines = 300

    /// What an explicit Copy click asks for.
    enum Copy: Equatable { case wholeCall, lastMinutes(Int), catchUp, answer }
    /// A short answer to a Copy click, on the control that was pressed.
    struct CopyFeedback: Equatable { let what: Copy; let done: Bool }
    /// Where the panel is to scroll; `id` nil = the newest line. `count` makes two equal requests differ.
    struct ScrollRequest: Equatable { let id: String?; let count: Int }

    @Published var isActive = false
    @Published var isLive = false
    /// Why live assist does not run, or what went wrong; nil = nothing to say.
    @Published var notice: String?
    /// The notice is "the live model is not on this Mac": the panel offers to install it.
    @Published var needsModel = false
    /// A passing state, e.g. "Loading the live text model…".
    @Published var status: String?
    @Published var canPause = false
    @Published var paused = false { didSet { if paused != oldValue { onPauseChanged?(paused) } } }
    @Published private(set) var rows: [Row] = []

    // Find, follow and copy (docs/live-assist.md, "The panel"). The query and the text live in memory only.
    @Published var query = "" { didSet { if query != oldValue { queryChanged() } } }
    @Published private(set) var results = LiveSearchResults()
    /// The hit a jump went to; nil until Return or next/previous.
    @Published private(set) var currentHit: LiveSearchHit?
    @Published private(set) var follow = LiveFollowState()
    @Published private(set) var scrollRequest: ScrollRequest?
    /// Live text skipped audio or fell behind lately (`LiveBehindNotice`).
    @Published var behind = false
    @Published private(set) var copyFeedback: CopyFeedback?
    /// The call as last shown: what a search reads (all of it, not only the shown rows).
    private var feed = LiveAssistFeed()
    private var day: LiveDayTimeline?
    /// Non-nil = the rows are the ones around this hit, not the newest.
    private var jumpTarget: LiveSearchHit?
    private var scrolls = 0
    private var copies = 0
    /// A day recording's session: the text may start long after the day did, and the panel says so.
    @Published var dayScope = false
    /// The day's model is released because nobody is talking (`DayLiveSleep`): the panel says so.
    @Published var asleep = false
    /// Switched on while the recording was already running: the panel says the text starts now.
    @Published var startedLate = false

    @Published var cueCardsOn = false
    @Published var cards: [CueCardShown] = []
    @Published var cardsNote: String?

    @Published var catchUpOn = false
    @Published var catchUpMinutes = 3
    @Published var askOn = false
    /// Non-nil = Catch me up and Ask are disabled for this reason.
    @Published var modelReason: String?
    @Published var catchUpBusy = false
    @Published var catchUpLines: [String] = []
    @Published var catchUpMessage: String?
    @Published var askBusy = false
    @Published var question = ""
    @Published var answer: String?
    /// The answer is one (not a failure message), so it has a Copy button.
    @Published var answerCopyable = false
    /// "Busy" / "Waiting…" for a request that was not sent right away.
    @Published var requestNote: String?

    // Live coach (docs/live-assist.md): three deterministic helpers, each shown only when its option is on.
    @Published var openQuestionOn = false
    /// "[mm:ss] They asked: …" while the other side's last question is open; nil = nothing pinned.
    @Published var openQuestion: String?
    @Published var talkBalanceOn = false
    /// The one quiet line; nil under a minute of speech. In one room it says that nobody can be told apart.
    /// `talkBalanceOver` only changes its colour.
    @Published var talkBalance: String?
    @Published var talkBalanceOver = false

    // The button row (Direct edition): a recording is running, and it takes new-meeting marks.
    @Published var recording = false
    @Published var offersNewMeeting = false

    var onKeyMoment: (() -> Void)?
    var onNewMeeting: (() -> Void)?
    var onPeople: (() -> Void)?
    var onPauseChanged: ((Bool) -> Void)?
    var onDismissCard: ((String) -> Void)?
    /// nil = the stretch in Settings.
    var onCatchUp: ((Int?) -> Void)?
    var onCopy: ((Copy) -> Void)?
    var onAsk: ((String) -> Void)?
    var onOpenCardsFolder: (() -> Void)?

    func begin(config: LiveAssistConfig) {
        reset()
        isActive = true
        configure(config)
    }

    func configure(_ config: LiveAssistConfig) {
        cueCardsOn = config.cueCardsOn
        catchUpOn = config.catchUpOn
        catchUpMinutes = config.catchUpMinutes
        askOn = config.askOn
    }

    /// The recording stopped: the live text is thrown away.
    func end() { reset() }

    func reset() {
        isActive = false; isLive = false; notice = nil; needsModel = false
        status = nil; canPause = false; paused = false
        feed = LiveAssistFeed(); day = nil; jumpTarget = nil; follow = LiveFollowState()
        query = ""; results = LiveSearchResults(); currentHit = nil; scrollRequest = nil
        behind = false; copyFeedback = nil; answerCopyable = false
        rows = []; dayScope = false; asleep = false; startedLate = false; cueCardsOn = false; cards = []; cardsNote = nil
        catchUpOn = false; askOn = false; modelReason = nil; catchUpBusy = false; catchUpLines = []
        catchUpMessage = nil; askBusy = false; question = ""; answer = nil; requestNote = nil
        openQuestionOn = false; openQuestion = nil; talkBalanceOn = false; talkBalance = nil; talkBalanceOver = false
        recording = false; offersNewMeeting = false
    }

    func show(_ feed: LiveAssistFeed, day: LiveDayTimeline? = nil) {
        self.feed = feed
        self.day = day
        refreshResults()
        refreshRows()
    }

    /// The newest lines, or the ones around the hit a jump went to.
    private func refreshRows() {
        // In one room a line has no name (`who` empty), and a divider says where that changes (`LiveRoomMode`).
        let items = jumpTarget.map {
            LiveTranscriptSearch.excerpt(around: $0.id, at: $0.start, lines: feed.log.lines, room: feed.room, day: day)
        } ?? feed.room.items(follow.shown(feed.log.lines, newest: Self.shownLines), day: day)
        rows = items.map { item in
            switch item {
            case .line(let l, let named):
                return .line(Line(id: l.rowID, time: LiveTime.label(l.start),
                                  who: LiveSpeakerWord.word(l.side, named: named), text: l.text,
                                  tentative: feed.isTentative(l)))
            case .meeting(let d): return .divider(id: "meeting-\(d.at)", label: d.label)
            case .mode(let c): return .divider(id: "mode-\(c.at)-\(c.isRoom)", label: c.label)
            }
        }
    }

    // MARK: Find and follow

    private func refreshResults() {
        // With no query nothing is searched.
        let room = feed.room
        let new = query.isEmpty ? LiveSearchResults()
            : LiveTranscriptSearch.search(query, lines: feed.log.lines, named: { !room.isRoom(at: $0.start) })
        if new != results { results = new }
    }

    private func queryChanged() {
        currentHit = nil
        refreshResults()
        if follow.isJumped, LiveTranscriptSearch.words(query).isEmpty { latest() }
    }

    /// +1 = the next older match (the first press goes to the newest), -1 = newer.
    func step(_ delta: Int) {
        guard let hit = LiveTranscriptSearch.step(results.hits, from: currentHit, by: delta) else { return }
        currentHit = hit
        jumpTarget = hit
        follow.jumped()
        refreshRows()
        scroll(to: hit.id)
    }

    /// Escape, or the field's clear button.
    func clearSearch() { query = "" }

    /// Back to the newest line.
    func latest() {
        jumpTarget = nil
        currentHit = nil
        follow.latest()
        refreshRows()
        scroll(to: nil)
    }

    func scrolled(atBottom: Bool, movedUp: Bool) {
        var new = follow
        new.scrolled(atBottom: atBottom, movedUp: movedUp, lines: feed.log.lines, newest: Self.shownLines)
        guard new != follow else { return }
        let held = follow.heldFrom != nil
        follow = new
        // Back at the bottom after reading up: the rows that piled up above go, and the newest stays in view.
        if held, new.isFollowing, rows.count > Self.shownLines {
            refreshRows()
            scroll(to: nil)
        }
    }

    func finalLinesArrived(_ count: Int) {
        var new = follow
        new.finalLinesArrived(count)
        if new != follow { follow = new }
    }

    private func scroll(to id: String?) {
        scrolls += 1
        scrollRequest = ScrollRequest(id: id, count: scrolls)
    }

    // MARK: Copy

    func showCopied(_ what: Copy, done: Bool) {
        copies += 1
        let mine = copies
        copyFeedback = CopyFeedback(what: what, done: done)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if let self, self.copies == mine { self.copyFeedback = nil }
        }
    }

    func show(_ outcome: LiveCatchUpOutcome) {
        catchUpBusy = false
        switch outcome {
        case .lines(let l): catchUpLines = l; catchUpMessage = nil
        case .nothingNew: catchUpLines = []; catchUpMessage = "Nothing new to catch up on."
        case .failed(let why): catchUpLines = []; catchUpMessage = why
        }
    }

    func show(_ outcome: LiveAskOutcome) {
        askBusy = false
        switch outcome {
        case .answer(let text, _): answer = text; answerCopyable = true
        case .notSaid: answer = LiveAsk.notSaidPhrase; answerCopyable = true
        case .failed(let why): answer = why; answerCopyable = false
        }
    }

    func catchUp(minutes: Int? = nil) { guard canRequest else { return }; onCatchUp?(minutes) }

    func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canRequest, !q.isEmpty else { return }
        onAsk?(q)
    }

    var canRequest: Bool { isActive && modelReason == nil }
}
