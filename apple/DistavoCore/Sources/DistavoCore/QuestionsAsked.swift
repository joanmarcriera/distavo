import Foundation

// Questions asked: the `## Questions asked` section of a note (opt-in, `notes.questions_asked`).
//
// Deterministic, no model: the sentences of the timed transcript (`TranscriptSegments`) that end in "?" (also the
// Spanish "¿...?") and have at least 4 words, by speaker and time, and whether another speaker answered:
//
//     - [12:40] Anna: "Could you walk me through your last project?" — answered
//     - [13:25] Marc Riera (you): "Does that cover what you wanted to hear?" — no answer heard
//
// Rules (each one is pinned by `QuestionsAskedTests`):
// - Text is copied from the transcript, not reworded: only runs of spaces are collapsed, a double quote inside the
//   question becomes a single quote (the same convention as Tracked terms), and a question over 200 characters is cut
//   at a word and ends in "…". A Spanish question starts at its "¿" ("Vale, ¿qué opinas?" lists "¿qué opinas?").
// - Sentences end at ".", "?", "!" or "…" (runs like "?!" and "..." count once) when a space or the end follows, so
//   "3.5" does not split.
// - The time is the start of the segment the question starts in (mm:ss, h:mm:ss from one hour). A question split
//   across consecutive segments of one speaker ("Could you walk me" | "through it?") is found on the joined text of
//   the turn, as one question. Speaker labels are flattened to one line.
// - ANSWERED: another speaker starts a turn (consecutive segments of one speaker) of 6 or more words, at or after the
//   start of the question's segment and no later than 20 s after that segment ends. Nothing else counts as an
//   answer: the asker going on, or a short "yes", is "no answer heard".
// - A segment with no speaker label is "Unknown speaker"; a transcript with no label at all lists nothing (nobody to
//   attribute the questions to, and "answered" could not be judged). Neither does a transcript with ONE speaker
//   in all (the section; `find` still returns them): nobody could answer.
// - TAG STATEMENTS are not questions: "They will be in the contract, right?" (a last clause after a comma that is
//   a bare confirmation tag, `confirmationTags`, on a sentence that does not open with a question word,
//   `questionOpeners`). Whisper puts the "?" on those; they were 1 in 5 of the questions found in real calls.
//   "Do you have the budget, right?" stays. The same rule feeds `ConversationStats` (counts and reply delays).
// - Input is sanitised like `ConversationStats` (bad times drop the segment; zero-length segments stay) and put in
//   time order, so the list is chronological.
// - OWNER: the owner's own questions carry "(you)" after the name. The owner is the speaker named like `note_owner`
//   (full name, or the first name when the speaker was renamed to it, or the unique speaker whose first word is a
//   one-word `note_owner`), and the pipeline's resolved owner speaker label when an owner is configured at all.
//   The list stays one chronological list: questions put TO the owner are not split out.
// - CAP: at most 40 lines. When there are more, the unanswered questions are kept first (the earliest ones),
//   then answered ones fill the rest; what is shown stays chronological and a last line says "and N more questions".

public enum QuestionsAsked {

    public static let minWords = 4
    public static let answerMinWords = 6
    public static let answerWindowSeconds = 20.0
    public static let maxQuestions = 40
    public static let maxQuoteCharacters = 200

    public struct Question: Equatable, Sendable {
        public var seconds: Double
        public var speaker: String
        public var text: String
        public var answered: Bool
        public var isOwner: Bool
    }

    // MARK: Sentences

    /// The question sentences of `text` (4 words or more), in order, as written.
    public static func questionSentences(in text: String) -> [String] {
        sentences(in: text).compactMap { s in s.isQuestion ? countedQuestion(s.text) : nil }
    }

    /// The questions of one TURN, found on its joined text so a question split across two consecutive segments of
    /// the speaker is one question, with the index of the segment (`Turn.parts`) where it starts.
    static func questionSpans(in turn: ConversationTurns.Turn) -> [(text: String, part: Int)] {
        sentenceSpans(in: turn.text).compactMap { s in
            guard s.isQuestion, let q = countedQuestion(s.text) else { return nil }
            // A Spanish question starts at its "¿", which can sit in a later segment than the sentence start.
            let at = s.offset + (s.text.count - q.count)
            let part = turn.parts.lastIndex { $0.offset <= at } ?? 0
            return (q, part)
        }
    }

    /// True when the last sentence of `text` is a question that counts (`countedQuestion`).
    static func endsWithQuestion(_ text: String) -> Bool {
        guard let last = sentences(in: text).last, last.isQuestion else { return false }
        return countedQuestion(last.text) != nil
    }

    /// The question text of a sentence ending in "?", or nil when it does not count: under 4 words, or a statement
    /// with a bare confirmation tag (`isTagStatement`).
    private static func countedQuestion(_ sentence: String) -> String? {
        let q = questionText(sentence)
        guard ConversationTurns.wordCount(q) >= minWords, !isTagStatement(q) else { return nil }
        return q
    }

    /// A Spanish question starts at its last "¿".
    private static func questionText(_ sentence: String) -> String {
        guard let open = sentence.lastIndex(of: "¿") else { return sentence }
        return String(sentence[open...])
    }

    // MARK: Tag statements

    /// Confirmation tags that end a statement ("..., right?"): English, Catalan, Spanish. Closed list, whole last
    /// clause only.
    static let confirmationTags: Set<String> = [
        "right", "okay", "ok", "yeah", "yes", "huh", "eh", "no", "correct", "you know",
        "oi", "veritat", "vale", "d'acord", "dacord", "verdad", "cierto",
    ]

    /// Words that open a real question (English, Catalan, Spanish), diacritics folded. A sentence that opens with
    /// one stays a question whatever tag follows ("Do you have the budget, right?").
    static let questionOpeners: Set<String> = [
        "what", "why", "how", "who", "whom", "whose", "when", "where", "which", "do", "does", "did", "can", "could",
        "would", "will", "shall", "should", "is", "are", "was", "were", "have", "has", "had", "may", "might", "am",
        "que", "qui", "com", "quan", "on", "per", "quin", "quina", "quins", "quines", "pots", "puc", "pot", "podem",
        "podries", "vols", "voleu", "tens", "teniu", "es", "son", "ets", "esteu", "heu",
        "quien", "quienes", "como", "cuando", "donde", "por", "cual", "cuales", "cuanto", "cuanta", "puedes",
        "puede", "podemos", "podrias", "quieres", "quiere", "tienes", "tiene", "hay", "eres", "estas", "estan", "han",
    ]

    /// "Statement, tag?": the last clause after the final comma is a bare confirmation tag and the sentence does
    /// not open with a question word. Whisper puts the "?" on those ("They will be in the contract, right?"), but
    /// nobody was asked anything: 1 in 5 listed "questions" of the owner's real calls were of this kind.
    static func isTagStatement(_ question: String) -> Bool {
        var text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        while let l = text.last, !l.isLetter && !l.isNumber { text.removeLast() }     // "?", quotes, brackets
        guard let comma = text.lastIndex(of: ",") else { return false }
        let tag = SearchIndex.fold(String(text[text.index(after: comma)...]))
            .replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard confirmationTags.contains(tag) else { return false }
        let head = String(text[..<comma])
        guard let first = SearchIndex.tokens(SearchIndex.fold(head)).first else { return false }
        return !questionOpeners.contains(first)
    }

    private static let terminators: Set<Character> = [".", "?", "!", "…"]
    private static let closers: Set<Character> = ["\"", "'", "”", "’", ")", "]", "»"]

    static func sentences(in text: String) -> [(text: String, isQuestion: Bool)] {
        sentenceSpans(in: text).map { ($0.text, $0.isQuestion) }
    }

    /// `sentences` with the character offset of each sentence's first character in `text`.
    static func sentenceSpans(in text: String) -> [(text: String, isQuestion: Bool, offset: Int)] {
        let chars = Array(text)
        var out: [(text: String, isQuestion: Bool, offset: Int)] = []
        var start = 0, i = 0
        func emit(_ end: Int, question: Bool) {
            var first = start
            while first < end, chars[first].isWhitespace { first += 1 }
            let s = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !s.isEmpty { out.append((text: s, isQuestion: question, offset: first)) }
            start = end
        }
        while i < chars.count {
            guard terminators.contains(chars[i]) else { i += 1; continue }
            var j = i
            var question = false
            while j < chars.count, terminators.contains(chars[j]) { if chars[j] == "?" { question = true }; j += 1 }
            while j < chars.count, closers.contains(chars[j]) { j += 1 }
            if j == chars.count || chars[j].isWhitespace { emit(j, question: question) }
            i = max(j, i + 1)
        }
        if start < chars.count { emit(chars.count, question: false) }
        return out
    }

    // MARK: Finding

    /// Every question of the call, chronological (not capped).
    public static func find(in transcript: TranscriptSegments, ownerLabels: Set<String> = []) -> [Question] {
        guard let conv = ConversationTurns.prepare(transcript) else { return [] }
        var out: [Question] = []
        for turn in conv.turns {
            for (q, index) in questionSpans(in: turn) {
                let seg = turn.parts[index]      // the segment where the sentence starts: its time, its answer window
                let answered = conv.turns.contains {
                    $0.speaker != turn.speaker && $0.words >= answerMinWords
                        && $0.start >= seg.start && $0.start <= seg.end + answerWindowSeconds
                }
                out.append(Question(seconds: seg.start, speaker: turn.speaker, text: quote(q), answered: answered,
                                    isOwner: ownerLabels.contains(turn.speaker)))
            }
        }
        return out
    }

    /// Whitespace collapsed, no double quote inside, at most 200 characters (cut at a word, then "…").
    static func quote(_ text: String) -> String {
        let flat = TranscriptCleaner.normaliseSpace(text.replacingOccurrences(of: "\"", with: "'"))
        guard flat.count > maxQuoteCharacters else { return flat }
        var cut = String(flat.prefix(maxQuoteCharacters - 1))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > maxQuoteCharacters / 2 {
            cut = String(cut[..<space])
        }
        return cut.trimmingCharacters(in: .whitespaces) + "…"
    }

    // MARK: Owner

    /// The speaker labels of `among` that are the note owner (see the header). Empty when no owner is configured.
    public static func ownerLabels(noteOwner: String, ownerSpeaker: String?, among speakers: Set<String>) -> Set<String> {
        guard OwnerIdentity.isConfigured(noteOwner) else { return [] }
        var found = Set<String>()
        let name = TranscriptCleaner.normaliseSpace(noteOwner).lowercased()
        let first = OwnerIdentity.terms(noteOwner: noteOwner).last?.lowercased() ?? name
        let exact = speakers.filter { $0.lowercased() == name }
        if !exact.isEmpty {
            found.formUnion(exact)
        } else if name != first, !speakers.filter({ $0.lowercased() == first }).isEmpty {
            found.formUnion(speakers.filter { $0.lowercased() == first })
        } else if name == first {
            let byFirst = speakers.filter { $0.lowercased().split(separator: " ").first.map(String.init) == first }
            if byFirst.count == 1 { found.formUnion(byFirst) }
        }
        if let label = ownerSpeaker?.trimmingCharacters(in: .whitespacesAndNewlines),
           !label.isEmpty, label.lowercased() != "unknown",
           let match = speakers.first(where: { $0.lowercased() == label.lowercased() }) {
            found.insert(match)
        }
        return found
    }

    // MARK: Rendering

    /// The `## Questions asked` section for `transcript` (starts with a blank line, ends with "\n"), or "" when
    /// nobody asked anything. `ownerSpeaker` is the resolved owner label (`NoteContext.userSpeaker`).
    public static func section(segments transcript: TranscriptSegments, noteOwner: String, ownerSpeaker: String?) -> String {
        guard let conv = ConversationTurns.prepare(transcript) else { return "" }
        let speakers = Set(conv.segments.map(\.speaker))
        // One speaker (a memo, or a call the diariser gave one label): nobody could answer, so "no answer heard"
        // on every line would say something that was never checked.
        guard speakers.count > 1 else { return "" }
        let owners = ownerLabels(noteOwner: noteOwner, ownerSpeaker: ownerSpeaker, among: speakers)
        return section(find(in: transcript, ownerLabels: owners))
    }

    public static func section(_ questions: [Question]) -> String {
        guard !questions.isEmpty else { return "" }
        var shown = Array(questions.enumerated())
        if questions.count > maxQuestions {
            let unanswered = shown.filter { !$0.element.answered }
            let answered = shown.filter { $0.element.answered }
            shown = (unanswered + answered).prefix(maxQuestions).sorted { $0.offset < $1.offset }
        }
        var lines = ["", "## Questions asked", ""]
        for (_, q) in shown {
            lines.append("- [\(TrackedTerms.timestamp(q.seconds))] \(q.speaker)\(q.isOwner ? " (you)" : ""): \"\(q.text)\" — "
                         + (q.answered ? "answered" : "no answer heard"))
        }
        let more = questions.count - shown.count
        if more > 0 { lines.append("- _…and \(more) more \(more == 1 ? "question" : "questions")._") }
        return lines.joined(separator: "\n") + "\n"
    }
}
