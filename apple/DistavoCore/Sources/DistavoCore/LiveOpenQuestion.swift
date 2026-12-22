// LiveOpenQuestion.swift — `live_assist.open_question`: the last question the OTHER side asked, pinned at the top of
// the Live Assist panel until it is answered, replaced or too old, so the owner does not lose the thread. Spec:
// docs/live-assist.md. Deterministic, no model, and it never writes or offers an answer.
//
// Input: the lines of the live log, sorted by start, with the echo already removed (`LiveAssistFeed.log.lines`), the
// feed's `isTentative` (tentative text is never read), and the clock of the recording (`now`, seconds).
//
// LAG, honestly. Final lines reach the log a median 8 s (p95 about 12 s) after they end (`docs/live-transcript-spike.md`),
// and the rules read final text only, so a question is pinned about 10 s after it was asked, and an answer closes it
// about as late. A quick answer can even arrive in the same update as the question: then the question is never
// pinned. The rules below are chosen so that this delay does not turn into a wrong state.
//
// Rules (each one is pinned by `LiveOpenQuestionTests`):
//  - A QUESTION is a final `.them` line whose last sentence is a question that counts for `QuestionsAsked`: it ends in
//    "?" (also the Spanish "¿...?"), has at least 4 words, and is not a statement with a bare confirmation tag
//    ("..., right?"). The same function (`QuestionsAsked.endsWithQuestion`) decides; the text pinned is that last
//    sentence (`questionSentences(in:).last`), cut like the note's list (200 characters). A `.me` line is never
//    pinned, and neither is a `.unknown` line (single-stream test audio has no sides).
//  - Only the NEWEST question is considered. A newer question replaces an older one, answered or not; an older
//    question never comes back after the newer one was answered.
//  - ANSWERED: the owner (`.me`) has said at least `answerWords` (8) words in total in final lines that END after the
//    question line's end minus `answerOverlapSeconds` (1.5 s). A quick answer that starts while the question is
//    still being transcribed (overlap) counts; words that ended before that do not. The other side talking on does
//    not answer it. Echo lines are not in the input, so an echo of the question through the microphone is no answer.
//  - EXPIRY: more than `expirySeconds` (120) after the question STARTED, it is dropped. A clock before the question
//    does not expire it. A non-finite `now` means the end of the log.
//  - ONE ROOM (`roomSince` = where the current room stretch began, LiveRoomMode.swift): nobody can be told apart, so
//    any final line of any side can ask, only lines since `roomSince` are looked at, the label says "Asked:", and
//    "answered" is ONE later line of `answerWords` words or more that is not itself a question.
//  - COST: the lines are sorted, so only the last two minutes are found by a binary search and looked at, never the
//    whole call (`recent`).

import Foundation

public struct LiveOpenQuestion: Equatable, Sendable {
    public static let answerWords = 8
    public static let expirySeconds = 120.0
    public static let answerOverlapSeconds = 1.5

    /// Start of the line that carries the question (seconds from the start of the recording).
    public var start: Double
    public var text: String
    /// False in a room: who asked is not known.
    public var fromThem: Bool = true

    /// "[mm:ss] They asked: …", as the panel prints it (the panel draws it with `Text(verbatim:)`).
    public var label: String { "[\(LiveTime.label(start))] \(fromThem ? "They asked" : "Asked"): \(text)" }

    /// The lines that start no earlier than `from`, found by binary search (`lines` sorted by start).
    static func recent(_ lines: [LiveTranscriptLine], from: Double) -> ArraySlice<LiveTranscriptLine> {
        var lo = 0, hi = lines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lines[mid].start >= from { hi = mid } else { lo = mid + 1 }
        }
        return lines[lo...]
    }

    public static func current(lines: [LiveTranscriptLine], now: Double,
                               isTentative: (LiveTranscriptLine) -> Bool = { _ in false },
                               roomSince: Double? = nil) -> LiveOpenQuestion? {
        guard let last = lines.last else { return nil }
        let clock: Double
        if now.isFinite { clock = now } else {
            let tailEnd = lines.suffix(64).map { $0.end.isFinite ? max($0.end, $0.start) : $0.start }.max() ?? last.start
            guard tailEnd.isFinite else { return nil }
            clock = tailEnd
        }
        let from = max(clock - expirySeconds, roomSince ?? -.infinity)
        let window = recent(lines, from: from).filter { $0.start.isFinite && !isTentative($0) }
        if roomSince != nil { return inRoom(window) }
        guard let asked = window.last(where: { $0.side == .them && QuestionsAsked.endsWithQuestion($0.text) }) else { return nil }
        let askedEnd = asked.end.isFinite ? max(asked.end, asked.start) : asked.start
        let mine = window.filter { $0.side == .me && ($0.end.isFinite ? max($0.end, $0.start) : $0.start) > askedEnd - answerOverlapSeconds }
            .reduce(0) { $0 + ConversationTurns.wordCount($1.text) }
        guard mine < answerWords else { return nil }
        guard let text = QuestionsAsked.questionSentences(in: asked.text).last else { return nil }
        return LiveOpenQuestion(start: asked.start, text: QuestionsAsked.quote(text))
    }

    private static func inRoom(_ window: [LiveTranscriptLine]) -> LiveOpenQuestion? {
        guard let i = window.lastIndex(where: { QuestionsAsked.endsWithQuestion($0.text) }),
              let text = QuestionsAsked.questionSentences(in: window[i].text).last,
              !window[(i + 1)...].contains(where: { ConversationTurns.wordCount($0.text) >= answerWords })
        else { return nil }
        return LiveOpenQuestion(start: window[i].start, text: QuestionsAsked.quote(text), fromThem: false)
    }
}
