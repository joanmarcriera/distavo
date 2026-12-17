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

    /// How many of the newest lines the panel holds (the whole call stays in the controller's log).
    static let shownLines = 300

    @Published var isActive = false
    @Published var isLive = false
    /// Why live assist does not run, or what went wrong; nil = nothing to say.
    @Published var notice: String?
    /// A passing state, e.g. "Loading the live text model…".
    @Published var status: String?
    @Published var canPause = false
    @Published var paused = false { didSet { if paused != oldValue { onPauseChanged?(paused) } } }
    @Published private(set) var lines: [Line] = []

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
    /// "Busy" / "Waiting…" for a request that was not sent right away.
    @Published var requestNote: String?

    // Live coach (docs/live-assist.md): three deterministic helpers, each shown only when its option is on.
    @Published var openQuestionOn = false
    /// "[mm:ss] They asked: …" while the other side's last question is open; nil = nothing pinned.
    @Published var openQuestion: String?
    @Published var talkBalanceOn = false
    /// The one quiet line; nil under a minute of speech. `talkBalanceOver` only changes its colour.
    @Published var talkBalance: String?
    @Published var talkBalanceOver = false

    var onPauseChanged: ((Bool) -> Void)?
    var onDismissCard: ((String) -> Void)?
    var onCatchUp: (() -> Void)?
    var onAsk: ((String) -> Void)?
    var onOpenCardsFolder: (() -> Void)?

    func begin(config: LiveAssistConfig) {
        reset()
        isActive = true
        cueCardsOn = config.cueCardsOn
        catchUpOn = config.catchUpOn
        catchUpMinutes = config.catchUpMinutes
        askOn = config.askOn
    }

    /// The recording stopped: the live text is thrown away.
    func end() { reset() }

    func reset() {
        isActive = false; isLive = false; notice = nil; status = nil; canPause = false; paused = false
        lines = []; cueCardsOn = false; cards = []; cardsNote = nil
        catchUpOn = false; askOn = false; modelReason = nil; catchUpBusy = false; catchUpLines = []
        catchUpMessage = nil; askBusy = false; question = ""; answer = nil; requestNote = nil
        openQuestionOn = false; openQuestion = nil; talkBalanceOn = false; talkBalance = nil; talkBalanceOver = false
    }

    func show(_ feed: LiveAssistFeed) {
        lines = feed.tail(Self.shownLines).map { l in
            Line(id: "\(l.side.rawValue)-\(l.start)", time: LiveTime.label(l.start),
                 who: l.side == .me ? "me" : l.side == .them ? "them" : "?",
                 text: l.text, tentative: feed.isTentative(l))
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
        case .answer(let text, _): answer = text
        case .notSaid: answer = LiveAsk.notSaidPhrase
        case .failed(let why): answer = why
        }
    }

    func catchUp() { guard canRequest else { return }; onCatchUp?() }

    func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canRequest, !q.isEmpty else { return }
        onAsk?(q)
    }

    var canRequest: Bool { isActive && modelReason == nil }
}
