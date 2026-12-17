import Foundation

// Conversation statistics: the `## Conversation statistics` section of a note (opt-in, `notes.conversation_stats`).
//
// Pure arithmetic on the timed transcript (`<base>.segments.json`, `TranscriptSegments`): no model, no
// judgement words, nothing but numbers. The section is a small Markdown table, one row per speaker, and one line
// under it for the whole call:
//
//     | Speaker | Talk time | Share | Turns | Longest turn | Questions | Median reply | Words/min | Fillers/100 words |
//     |---|---:|---:|---:|---:|---:|---:|---:|---:|
//     | Ben | 00:38 | 56% | 2 | 00:20 | 0 | 2.0 s | 52 | 6.1 |
//
//     Whole call: 01:15 long, 4 speaker changes.
//
// Rules (each one is pinned by `ConversationStatsTests`):
// - Input is sanitised first (`TranscriptSegments.sanitised()`: non-finite, negative or absurd times drop the
//   segment), blank-text segments are ignored, the rest is ordered by (start, end). A segment without a speaker
//   label is "Unknown speaker". A transcript with no speaker label at all (diarisation off) gets no section.
// - Speaker names are the labels the segments carry, which is what the note uses (after "Rename Speakers" the
//   sidecar and the note carry the new names).
// - A TURN is a run of consecutive segments of one speaker with nobody else's segment starting in between.
//   Turns are what "turns", "longest turn" and "speaker changes" (turns - 1) count.
// - TALK TIME is the union of a speaker's segment intervals (overlapping segments of one speaker count once;
//   silence between segments is not talk). SHARE is talk time over the sum of every speaker's talk time (people
//   who talk over each other each keep their own time, so shares are of talk, not of the clock).
// - QUESTIONS are the sentences `QuestionsAsked.questionSentences` finds: ending in "?", at least 4 words, and not
//   a statement with a bare tag ("..., right?"). The same number of lines the "Questions asked" section lists
//   (before its cap of 40; that section is left out for a one-speaker call, the count here is not).
// - MEDIAN REPLY: for a turn that follows a turn of another speaker whose LAST sentence is such a question, the gap
//   from the end of that question turn to the start of this turn; only gaps from 0 to 30 s count (an overlap or a
//   long silence is not a reply delay). The row of the speaker who replied shows the median; "–" with no reply.
// - PACE is words per minute of the speaker's own talk time. A word is a token with a letter or digit in it.
//   From under 10 s of talk (`minTalkSeconds`) it is "–": segments of zero length that still carry words gave
//   10 909 words/min on a folded "Others" row of a real call.
// - FILLERS per 100 words from a small list per language (`fillerPhrases`), whole words, case-insensitive. The
//   list follows the transcript language when it is known ("en", "ca", "es", any "-region" ignored); an unknown
//   or automatic language uses all three lists; a known language with no list shows "–". "like" is left out on
//   purpose: it is too often a real word.
// - A speaker with under 10 s of talk is folded into one "Others" row (their turns, questions and words add up;
//   the speaker changes of the whole-call line are still counted on the real turns), unless EVERY speaker is
//   under 10 s: then nobody is folded. A call with under 10 s of talk in all has no section.
// - QUESTIONS are counted per turn: a sentence split across two consecutive segments of one speaker counts once.
// - Labels are flattened to one line (whitespace runs, newlines too) and escaped for a table cell (`\` before `|`).
// - Numbers are rounded for reading (whole percent, whole words per minute, one decimal for seconds of delay and
//   fillers); times are mm:ss (h:mm:ss from one hour).

public enum ConversationStats {

    /// Speakers with less talk than this are folded into "Others".
    public static let minTalkSeconds = 10.0
    /// Reply gaps longer than this are not replies.
    public static let maxReplyGapSeconds = 30.0
    public static let othersLabel = "Others"

    public struct Row: Equatable, Sendable {
        public var label: String
        public var talkSeconds: Double
        /// Of the sum of every speaker's talk time, 0...1.
        public var share: Double
        public var turns: Int
        public var longestTurnSeconds: Double
        public var questions: Int
        /// nil when nobody replied to a question of this speaker's counterpart within 30 s.
        public var medianReplySeconds: Double?
        /// nil with under 10 s of talk time or no words.
        public var wordsPerMinute: Double?
        /// nil with no words, or when the transcript language has no filler list.
        public var fillersPer100: Double?
        public var isOthers: Bool
    }

    public struct Result: Equatable, Sendable {
        public var rows: [Row]
        public var totalTalkSeconds: Double
        /// End of the last segment.
        public var callSeconds: Double
        public var speakerChanges: Int
    }

    // MARK: Fillers

    /// Filler words and phrases for a language code; nil for a known language without a list. An unknown,
    /// empty or "auto" language returns every list, merged.
    public static func fillerPhrases(languageCode: String?) -> [String]? {
        let english = ["um", "umm", "uh", "uhh", "erm", "you know", "i mean"]
        let catalan = ["eh", "ehm", "o sigui", "vull dir"]
        let spanish = ["eh", "o sea", "en plan", "bueno"]
        let code = (languageCode ?? "").lowercased()
            .split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        switch code {
        case "en": return english
        case "ca": return catalan
        case "es": return spanish
        case "", "auto", "unknown":
            var seen = Set<String>()
            return (english + catalan + spanish).filter { seen.insert($0).inserted }
        default: return nil
        }
    }

    // MARK: Computing

    public static func compute(_ segments: TranscriptSegments, languageCode: String?) -> Result? {
        guard let conv = ConversationTurns.prepare(segments) else { return nil }
        let phrases = fillerPhrases(languageCode: languageCode)
        let regexes = (phrases ?? []).compactMap { Vocabulary.wholeWordRegex($0) }

        struct Acc {
            var talk = 0.0, coveredUntil = -Double.infinity
            var turns = 0, longest = 0.0, questions = 0, words = 0, fillers = 0
            var delays: [Double] = []
        }
        var acc: [String: Acc] = [:]
        // Talk time: the union of the speaker's own intervals, walked in start order.
        for seg in conv.segments {
            var a = acc[seg.speaker, default: Acc()]
            a.talk += max(0, seg.end - max(seg.start, a.coveredUntil))
            a.coveredUntil = max(a.coveredUntil, seg.end)
            let words = ConversationTurns.wordCount(seg.text)
            a.words += words
            for r in regexes {
                a.fillers += r.numberOfMatches(in: seg.text, range: NSRange(seg.text.startIndex..., in: seg.text))
            }
            acc[seg.speaker] = a
        }
        for (i, turn) in conv.turns.enumerated() {
            acc[turn.speaker, default: Acc()].turns += 1
            // Per TURN, so a question split across two segments of one speaker counts once (as `QuestionsAsked.find`).
            acc[turn.speaker, default: Acc()].questions += QuestionsAsked.questionSpans(in: turn).count
            acc[turn.speaker, default: Acc()].longest = max(acc[turn.speaker]!.longest, turn.talk)
            if i > 0, conv.turns[i - 1].speaker != turn.speaker, conv.turns[i - 1].endsWithQuestion {
                let gap = turn.start - conv.turns[i - 1].end
                if gap >= 0, gap <= maxReplyGapSeconds { acc[turn.speaker, default: Acc()].delays.append(gap) }
            }
        }
        let totalTalk = acc.values.reduce(0) { $0 + $1.talk }
        guard totalTalk >= minTalkSeconds else { return nil }

        func row(_ label: String, _ a: Acc, others: Bool) -> Row {
            Row(label: label, talkSeconds: a.talk, share: a.talk / totalTalk, turns: a.turns,
                longestTurnSeconds: a.longest, questions: a.questions,
                medianReplySeconds: median(a.delays),
                wordsPerMinute: a.talk >= minTalkSeconds && a.words > 0 ? Double(a.words) / (a.talk / 60) : nil,
                fillersPer100: phrases != nil && a.words > 0 ? Double(a.fillers) * 100 / Double(a.words) : nil,
                isOthers: others)
        }
        var kept: [Row] = []
        var folded = Acc()
        var foldedAny = false
        // When everybody is under the threshold nobody is folded: one "Others 100%" row says nothing.
        let foldNobody = !acc.values.contains { $0.talk >= minTalkSeconds }
        for (label, a) in acc {
            if foldNobody || a.talk >= minTalkSeconds { kept.append(row(label, a, others: false)); continue }
            foldedAny = true
            folded.talk += a.talk; folded.turns += a.turns; folded.longest = max(folded.longest, a.longest)
            folded.questions += a.questions; folded.words += a.words; folded.fillers += a.fillers
            folded.delays += a.delays
        }
        kept.sort { $0.talkSeconds != $1.talkSeconds ? $0.talkSeconds > $1.talkSeconds : $0.label < $1.label }
        if foldedAny { kept.append(row(othersLabel, folded, others: true)) }
        return Result(rows: kept, totalTalkSeconds: totalTalk,
                      callSeconds: conv.segments.map(\.end).max() ?? 0,
                      speakerChanges: max(0, conv.turns.count - 1))
    }

    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let s = values.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
    }

    // MARK: Rendering

    /// The `## Conversation statistics` section (starts with a blank line, ends with "\n"), or "" when the
    /// transcript has nothing to count.
    public static func section(segments: TranscriptSegments, languageCode: String?) -> String {
        guard let r = compute(segments, languageCode: languageCode) else { return "" }
        return section(r)
    }

    public static func section(_ r: Result) -> String {
        var lines = ["", "## Conversation statistics", "",
                     "| Speaker | Talk time | Share | Turns | Longest turn | Questions | Median reply | Words/min | Fillers/100 words |",
                     "|---|---:|---:|---:|---:|---:|---:|---:|---:|"]
        for row in r.rows {
            let cells = [
                escapedCell(row.label),
                clock(row.talkSeconds),
                "\(Int((row.share * 100).rounded()))%",
                "\(row.turns)",
                clock(row.longestTurnSeconds),
                "\(row.questions)",
                row.medianReplySeconds.map { String(format: "%.1f s", $0) } ?? "–",
                row.wordsPerMinute.map { "\(Int($0.rounded()))" } ?? "–",
                row.fillersPer100.map { String(format: "%.1f", $0) } ?? "–",
            ]
            lines.append("| " + cells.joined(separator: " | ") + " |")
        }
        let changes = r.speakerChanges
        lines += ["", "Whole call: \(clock(r.callSeconds)) long, \(changes) speaker change\(changes == 1 ? "" : "s")."]
        return lines.joined(separator: "\n") + "\n"
    }

    /// A table cell from free text: all whitespace (newlines too) flattened to single spaces, then `\` escaped
    /// BEFORE `|`, so a label ending in a backslash cannot turn the next `\|` into a separator.
    static func escapedCell(_ text: String) -> String {
        TranscriptCleaner.normaliseSpace(text)
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    /// mm:ss (h:mm:ss from one hour), rounded to the second.
    static func clock(_ seconds: Double) -> String { TrackedTerms.timestamp(seconds.rounded()) }
}

// MARK: - Shared preparation (turns), used by ConversationStats and QuestionsAsked

/// The transcript as the conversation features read it: clean segments in time order and the turns they form.
enum ConversationTurns {
    static let unknownSpeaker = "Unknown speaker"

    struct Seg: Equatable {
        var start: Double, end: Double, text: String, speaker: String
    }

    struct Part: Equatable {
        var start: Double, end: Double
        /// Character offset of the segment's text in `Turn.text` (segments are joined with one space).
        var offset: Int
    }

    struct Turn: Equatable {
        var speaker: String
        var start: Double
        var end: Double
        /// Union of the turn's segment intervals.
        var talk: Double
        var text: String
        var words: Int
        /// Each segment's times and where its text starts inside `text`.
        var parts: [Part]
        /// The last sentence of the turn is a question (`QuestionsAsked` rules).
        var endsWithQuestion: Bool
    }

    struct Prepared { var segments: [Seg]; var turns: [Turn] }

    /// nil when nothing usable is left, or when no segment carries a speaker label (nobody to attribute to).
    static func prepare(_ transcript: TranscriptSegments) -> Prepared? {
        let clean = transcript.sanitised().segments
        guard clean.contains(where: { ($0.speaker ?? "").isEmpty == false }) else { return nil }
        var segs: [(index: Int, seg: Seg)] = []
        for (i, s) in clean.enumerated() {
            let text = TranscriptCleaner.normaliseSpace(s.text)
            if text.isEmpty { continue }
            // One line, whatever the label holds: it ends up in a table cell and in a list line.
            let label = TranscriptCleaner.normaliseSpace(s.speaker ?? "")
            let speaker = label.isEmpty ? unknownSpeaker : label
            segs.append((i, Seg(start: s.start, end: s.end, text: text, speaker: speaker)))
        }
        segs.sort { a, b in
            if a.seg.start != b.seg.start { return a.seg.start < b.seg.start }
            if a.seg.end != b.seg.end { return a.seg.end < b.seg.end }
            return a.index < b.index
        }
        let ordered = segs.map(\.seg)
        guard !ordered.isEmpty else { return nil }

        var turns: [Turn] = []
        var covered = -Double.infinity
        for s in ordered {
            if var t = turns.last, t.speaker == s.speaker {
                t.talk += max(0, s.end - max(s.start, covered))
                covered = max(covered, s.end)
                t.end = max(t.end, s.end)
                t.parts.append(Part(start: s.start, end: s.end, offset: t.text.count + 1))
                t.text += " " + s.text
                t.words += wordCount(s.text)
                turns[turns.count - 1] = t
            } else {
                covered = s.end
                turns.append(Turn(speaker: s.speaker, start: s.start, end: s.end, talk: s.end - s.start,
                                  text: s.text, words: wordCount(s.text),
                                  parts: [Part(start: s.start, end: s.end, offset: 0)], endsWithQuestion: false))
            }
        }
        for i in turns.indices { turns[i].endsWithQuestion = QuestionsAsked.endsWithQuestion(turns[i].text) }
        return Prepared(segments: ordered, turns: turns)
    }

    /// Tokens with a letter or a digit in them.
    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).filter { tok in tok.contains { $0.isLetter || $0.isNumber } }.count
    }
}
