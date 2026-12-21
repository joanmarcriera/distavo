// SpokenDone.swift — cockpit piece 2: what the owner SAID in a finished session, offered as proposals on the day board
// ("Heard today"; spec docs/superpowers/specs/2026-12-18-spoken-proposals-design.md, docs/day-board.md). Pure and
// deterministic: no model call, no Ollama fallback, no voice matching, no write. Nothing here ticks anything: a
// proposal is a row with "Tick" / "Not this", and only the owner's click ticks (through the board's existing tick
// path). Off unless `cockpit.spoken_proposals` and `cockpit.day_board` are both on.
//
// A. SPOKEN DONE (`SpokenDone.proposals`). In one finished session, a SENTENCE said by the owner that
//    1. has a completion word (`completionWords`, one table: English, Catalan, Spanish; whole words, case and
//       diacritics ignored: "done", "enviat", "terminada"),
//    2. has NO "not yet" word in the same sentence (`notYetWords`, `notYetPhrases`: negations, futures, modals and
//       conditionals: "not", "no", "need", "will", "if", "once", "when", "until", "could", "would", "can", "might",
//       "almost", "yet", "going to", "to do", ...; si, quan, falta, he de, encara, podria, gairebé, ...; cuando,
//       hasta, tengo que, aún, podría, casi, nunca, ...; any one of them silences the sentence, so "not done but I
//       sent the invoice" proposes nothing: recall is given up for precision; "mañana" is a future except in
//       "esta mañana"),
//    3. is not a question: ends with "?", holds a "¿", or OPENS with an auxiliary or interrogative ("Is the
//       proposal sent", "Did you", "Has enviado"; Whisper often drops the "?"),
//    4. is not taken back: the NEXT sentence (same segment or the next one) does not open with "no", "wait", "sorry",
//       "actually" ("espera", "perdón", "de fet", "en realidad"),
//    5. is not about somebody else: the subject of the completion word is not they/he/she (ell, ellos, ...) nor a
//       capitalised name ("Pere sent me", "Pedro ha enviado") unless that word is one of the item's own words
//       ("Proposal sent"). A passive keeps its subject out of this ("The proposal to Anna is sent"),
//    matches an OPEN item through the points-to-cover rule (`PointsToCover`: at least 60% of the item's content
//    words are heard in THE SENTENCE, not in the transcript; stems by that file's suffix list) AND at least 2 of
//    them: an item with fewer than 2 content words ("Call Anna": only `anna`) is never proposed, and one heard
//    word is never enough. When one sentence matches several items the one with the most content words heard
//    wins; a tie proposes none. One proposal per item per session, from the earliest matching sentence. Items are
//    today's objectives and the open tasks of today's notes, and only the owner's own: an item with an `owner:`
//    that is not the note owner (`DayBoard.isNoteOwner`) is never ticked from the owner's sentence, and a task of
//    a NOTE only by a sentence said at or after that note's session start (a 14:00 task is not done by what was
//    said at 08:05; objectives of the day file are exempt).
//
//    LIMITS, by design. The match works inside ONE language: "Ja he enviat la proposta al client" does not tick
//    "Send the proposal to the client" (only "client" is shared) and a cross-language fixture pins that as the
//    expected result. It is a keyword match, not understanding: verbs rarely help ("send"/"sent", "enviar"/"enviat"
//    share too few letters), so nouns carry the match, and a one-word-per-sentence summary can match an item whose
//    words were said about something else. A sentence is a piece of ONE segment (a sentence cut across two
//    segments is not joined). The owner clicks "Tick" or "Not this"; a wrong guess costs one click.
//
// WHO IS THE OWNER (`SpokenOwner.labels`), without a model. A speaker label counts as the owner when it is
//    - named like the note owner (full name, or first name: `QuestionsAsked.ownerLabels`), or called "Me"/"Myself";
//    - an engine label (`SPEAKER_nn`) that `.speaker-names.json` maps to such a name;
//    - the recording's own channel label for the owner (`TranscriptMeta.ownerSpeaker`, written for a take captured
//      per channel: SPEAKER_00 is the microphone) whatever `note_owner` says: this is per-recording evidence, the
//      global `user_speaker` setting is NOT used (SPEAKER_00 is an arbitrary person in a diarised call);
//    - the ONLY speaker of a solo session (exactly one label in the segments) when that label is an engine label
//      nobody has named otherwise. THIS IS THE ONE GUESS: a solo recording is assumed to be the owner's own voice
//      memo. It is made only when the recording gives no reason against it (`SpokenProposals.soloGuessAllowed`):
//      the base name is a recorder take (`DroppedFileSheet.isRecorderTake`), the who-was-there answer does not
//      say two or more people spoke, and the matched calendar event (if any) has fewer than two attendees. A
//      played-back video that passes all that is still not told apart from the owner.
//    A name that is only a VOICE GUESS (`by_voice` in `.speaker-names.json`, not yet confirmed by the owner in
//    Rename Speakers) never counts: a wrong voice match must not tick the owner's tasks. With the default
//    `note_owner` ("Me") and no label of those kinds, nobody is the owner and nothing is proposed.
//
// B. SPOKEN PLAN (`SpokenPlan.offer`). A finished SOLO session of the owner (the rule above) whose first 60 words
//    hold a plan cue (`planCues`: "plan for today", "today's plan", "pla per avui", "avui he de", "plan para hoy",
//    "hoy tengo que", ...) and whose own note has at least one open `- [ ]` line offers "Use these N as today's
//    plan". The cues all say "today" (no bare "my plan"). Open tasks are counted with the same filter as proposals
//    (unassigned or the owner's own). Accepting writes ONE objective line to the day file through `DayPlan.append`
//    (its Stamp guard, lock and re-read): it names the recording and its note and gives the count; it never copies
//    the task boxes (they would be listed twice by Action Items). A note with no such task, a session of two
//    speakers, a session without a cue and a solo session the guess guard refuses offer nothing.
//
// IDS. A proposal id is `<item>:<occurrence>`, both hashes (FNV-1a, stable across launches): `<item>` of the item's
// own id (note path + line hash + ordinal), `<occurrence>` of the base name and the segment start in whole seconds;
// a plan's is `plan:<hash of the base>`. A rebuild gives the same ids; no id holds a word of any text. The store
// (`CockpitStore`) keeps ids and outcomes only.
//
// TEXT. What a row shows comes from notes and transcripts: control and bidi characters are dropped, spaces
// collapsed, the length capped (`maxHeardCharacters`, `maxItemCharacters`); the window renders it with
// `Text(verbatim:)`, never as Markdown.

import Foundation

enum SpokenText {
    /// Whole words of `text`, lowercased and diacritics folded; an apostrophe separates ("d'avui" -> d, avui) except
    /// the English contractions, which become words first ("haven't" -> have not, "I'll" -> i will).
    static func tokens(_ text: String) -> [String] {
        var s = text.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2018}", with: "'")
        s = s.replacingOccurrences(of: #"(?i)n't\b"#, with: " not", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)'ll\b"#, with: " will", options: .regularExpression)
        return s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .split(whereSeparator: { !($0.isLetter || $0.isNumber) })
            .map { String($0) }
    }

    /// `text` without control, format and separator characters, spaces collapsed, at most `limit` characters
    /// (cut at a word, "…" added).
    static func clean(_ text: String, limit: Int) -> String {
        var out = String.UnicodeScalarView()
        for u in text.unicodeScalars {
            if u.properties.isWhitespace { out.append(" "); continue }
            switch u.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: continue
            default: out.append(u)
            }
        }
        let s = String(out).split(separator: " ").joined(separator: " ")
        guard s.count > limit else { return s }
        let head = String(s.prefix(limit - 1))
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
            return String(head[..<space]) + "…"
        }
        return head + "…"
    }

    struct Sentence { var text: String; var isQuestion: Bool }

    /// The sentences of one segment: they end at ".", "?", "!" or "…" (a run like "?!" counts once) followed by a
    /// space or the end, so "3.5" does not split. A sentence is a question when its closing run holds "?" or it
    /// holds a Spanish "¿".
    static func sentences(_ text: String) -> [Sentence] {
        var out: [Sentence] = []
        var current = ""
        func flush(closing run: String) {
            let t = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { out.append(Sentence(text: t, isQuestion: run.contains("?") || t.contains("¿"))) }
            current = ""
        }
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            i += 1
            guard ".?!…".contains(c) else { continue }
            var run = String(c)
            while i < chars.count, ".?!…".contains(chars[i]) { current.append(chars[i]); run.append(chars[i]); i += 1 }
            if i >= chars.count || chars[i].isWhitespace { flush(closing: run) }
        }
        flush(closing: "")
        return out
    }
}

public enum SpokenDone {
    public static let maxHeardCharacters = 160
    public static let maxItemCharacters = 120
    /// An item needs this many content words, and a sentence must say this many of them.
    public static let minContentWords = 2

    /// One open item the owner may have said was done.
    public struct OpenItem: Equatable, Sendable {
        public var item: ActionItem
        /// A line of today's day file (an objective), not a task of a note: it is ticked through `DayPlan`.
        public var isObjective: Bool
        /// The start of the session of the note a task is in: a sentence said before it cannot tick the task.
        /// nil for an objective of the day file (and for an unknown start).
        public var noteStart: Date?
        public init(item: ActionItem, isObjective: Bool, noteStart: Date? = nil) {
            self.item = item; self.isObjective = isObjective; self.noteStart = noteStart
        }
    }

    public struct Proposal: Equatable, Sendable, Identifiable {
        public var id: String
        public var base: String
        /// The start of the sentence's segment in the recording.
        public var seconds: Double
        /// Session start + `seconds`.
        public var heardAt: Date
        /// The sentence, cleaned and capped (a tooltip: the owner can check what was heard).
        public var heard: String
        public var item: ActionItem
        public var isObjective: Bool
        /// The item part of `id`: an accepted item is not proposed again that day.
        public var itemKey: String
        /// The item's text, cleaned and capped.
        public var itemText: String
    }

    /// The completion words, folded, by language. One table.
    static let completionWords: [(language: String, words: [String])] = [
        ("en", ["done", "finished", "sent", "completed", "shipped", "delivered", "closed", "submitted", "booked", "paid", "signed"]),
        ("ca", ["fet", "feta", "fets", "fetes", "acabat", "acabada", "enviat", "enviada", "tancat", "tancada", "lliurat",
                "lliurada", "completat", "completada"]),
        ("es", ["hecho", "hecha", "terminado", "terminada", "enviado", "enviada", "cerrado", "cerrada", "entregado",
                "entregada", "completado", "completada", "acabado", "acabada"]),
    ]

    /// Words that put a sentence in the future or in the negative: any one silences it. Folded.
    static let notYetWords: [(language: String, words: [String])] = [
        ("en", ["not", "no", "never", "will", "gonna", "need", "needs", "must", "should", "tomorrow", "later", "pending",
                "if", "once", "when", "until", "unless", "could", "would", "can", "might", "almost", "nearly", "yet"]),
        ("ca", ["no", "falta", "faltan", "cal", "demà", "després", "pendent", "si", "quan", "fins", "gairebé", "mai", "encara", "podria"]),
        ("es", ["no", "falta", "faltan", "mañana", "luego", "pendiente", "pendientes", "si", "cuando", "hasta", "casi", "nunca",
                "aún", "aun", "podría"]),
    ]

    /// "esta mañana" / "aquesta" / "this" before "mañana": this morning, not tomorrow.
    static let notFutureBefore: [String: Set<String>] = ["manana": ["esta", "aquesta", "this"]]

    /// A sentence that OPENS with one of these is a question even when the transcript lost its "?".
    static let questionOpeners: Set<String> = ["is", "are", "did", "do", "does", "have", "has", "was", "were", "heu", "habeis", "qui", "quien"]

    /// A sentence that opens with one of these takes back the one before it.
    static let retractionOpeners: Set<String> = ["no", "wait", "sorry", "actually", "espera", "perdo", "perdon"]
    static let retractionPhrases: [[String]] = [["de", "fet"], ["en", "realidad"], ["en", "realitat"]]

    /// Perfect-tense auxiliaries between a subject and a completion word (by the completion word's language).
    static let perfectAuxiliaries: [String: Set<String>] = [
        "en": ["have", "has", "had", "ve", "s"], "ca": ["he", "has", "ha", "hem", "heu", "han"], "es": ["he", "has", "ha", "hemos", "habeis", "han"],
    ]
    /// Pronouns that make the sentence somebody else's (by the completion word's language: Catalan "he" is not "he").
    static let otherPronouns: [String: Set<String>] = [
        "en": ["they", "he", "she"], "ca": ["ell", "ella", "ells", "elles"], "es": ["ella", "ellos", "ellas"],
    ]
    /// Capitalised words before a completion word that are not a person's name.
    static let notNames: Set<String> = ["i", "we", "ok", "okay", "yes", "yeah", "yep", "right", "so", "well", "then", "now", "and", "but",
                                        "also", "ja", "si", "vale", "be", "doncs", "ya", "y", "e", "perfecte", "perfecto", "bueno"]

    /// Multi-word forms of the same (token sequences, folded when compared).
    static let notYetPhrases: [(language: String, phrases: [String])] = [
        ("en", ["going to", "to do", "have to", "has to", "about to", "still need"]),
        ("ca", ["he de", "he d", "hem de", "hem d", "haure de", "haure d", "tinc que", "hi ha que"]),
        ("es", ["tengo que", "hay que", "tenemos que", "voy a"]),
    ]

    private static let completionSet = Set(completionWords.flatMap { $0.words.map { SpokenText.tokens($0).joined() } })
    private static let notYetSet = Set(notYetWords.flatMap { $0.words.flatMap { SpokenText.tokens($0) } })
    private static let notYetSequences: [[String]] = notYetPhrases.flatMap { $0.phrases.map { SpokenText.tokens($0) } }

    static func contains(_ tokens: [String], sequence: [String]) -> Bool {
        guard !sequence.isEmpty, tokens.count >= sequence.count else { return false }
        for start in 0...(tokens.count - sequence.count) where Array(tokens[start..<(start + sequence.count)]) == sequence { return true }
        return false
    }

    /// The part of an id that follows the item: `<item>:<occurrence>`.
    static func makeID(itemID: String, base: String, seconds: Double) -> (id: String, itemKey: String) {
        let itemKey = ActionItems.stableHash(itemID)
        let occurrence = ActionItems.stableHash("\(base)|\(Int(seconds.rounded()))")
        return ("\(itemKey):\(occurrence)", itemKey)
    }

    /// The language of a completion word (folded).
    private static let completionLanguage: [String: String] = {
        var m: [String: String] = [:]
        for (lang, words) in completionWords { for w in words { m[SpokenText.tokens(w).joined()] = lang } }
        return m
    }()

    /// The folded words that could be the subject of a completion word in `sentence` and are somebody else: a
    /// pronoun (they, he, she, ...) or a capitalised name before the verb (perfect auxiliaries skipped).
    static func otherSubjects(in sentence: String) -> Set<String> {
        var out = Set<String>()
        // A clause at a time: "I sent it to Anna, done" has no subject for "done" but "I".
        for clause in sentence.split(whereSeparator: { ",;:–—".contains($0) }) {
            let raw = clause.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
            let folded = raw.map { $0.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
            for k in folded.indices {
                guard let lang = completionLanguage[folded[k]] else { continue }
                var j = k - 1
                while j >= 0, perfectAuxiliaries[lang]?.contains(folded[j]) == true { j -= 1 }
                guard j >= 0 else { continue }
                let f = folded[j]
                if otherPronouns[lang]?.contains(f) == true { out.insert(f); continue }
                if raw[j].first?.isUppercase == true, f.count > 1, !notNames.contains(f), !PointsToCover.stopWords.contains(f) { out.insert(f) }
            }
        }
        return out
    }

    /// True when `tokens` carry a not-yet word or phrase (see the header).
    static func isNotYet(_ tokens: [String]) -> Bool {
        for (i, t) in tokens.enumerated() where notYetSet.contains(t) {
            if i > 0, notFutureBefore[t]?.contains(tokens[i - 1]) == true { continue }
            return true
        }
        return notYetSequences.contains { contains(tokens, sequence: $0) }
    }

    static func isQuestion(_ sentence: SpokenText.Sentence, tokens: [String]) -> Bool {
        sentence.isQuestion || tokens.first.map { questionOpeners.contains($0) } == true
    }

    static func retracts(_ sentence: SpokenText.Sentence) -> Bool {
        let t = SpokenText.tokens(sentence.text)
        guard let first = t.first else { return false }
        return retractionOpeners.contains(first) || retractionPhrases.contains { Array(t.prefix($0.count)) == $0 }
    }

    /// Proposals for one finished session, in time order. `ownerLabels` are the speaker labels of the owner
    /// (`SpokenOwner.labels`); `ownerName` decides whose an item with an `owner:` is.
    public static func proposals(base: String, segments: TranscriptSegments, ownerLabels: Set<String>, ownerName: String,
                                 openItems: [OpenItem], sessionStart: Date) -> [Proposal] {
        guard !ownerLabels.isEmpty else { return [] }
        struct Candidate { var open: OpenItem; var terms: [PointsToCover.Term] }
        let candidates: [Candidate] = openItems.compactMap { o in
            guard !o.item.isDone, !DayBoard.isPlaceholder(o.item.title),
                  o.item.owner == nil || DayBoard.isNoteOwner(o.item.owner, ownerName: ownerName) else { return nil }
            let terms = PointsToCover.terms(of: o.item.title)
            return terms.count >= minContentWords ? Candidate(open: o, terms: terms) : nil
        }
        guard !candidates.isEmpty else { return [] }
        let ordered = segments.sanitised().segments.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        let flat = ordered.flatMap { seg in SpokenText.sentences(seg.text).map { (seg: seg, sentence: $0) } }
        var taken = Set<String>()
        var out: [Proposal] = []
        for (i, entry) in flat.enumerated() {
            let (seg, sentence) = (entry.seg, entry.sentence)
            guard let label = seg.speaker, ownerLabels.contains(label) else { continue }
            let tokens = SpokenText.tokens(sentence.text)
            guard tokens.contains(where: { completionSet.contains($0) }), !isQuestion(sentence, tokens: tokens), !isNotYet(tokens),
                  !(i + 1 < flat.count && retracts(flat[i + 1].sentence)) else { continue }
            let heardAt = sessionStart.addingTimeInterval(seg.start)
            var spoken = SpokenWords()
            spoken.add(sentence.text)
            var best: [Candidate] = []
            var top = 0
            for c in candidates {
                if !c.open.isObjective, let start = c.open.noteStart, start > heardAt { continue }
                let heard = PointsToCover.heardTerms(c.terms, in: spoken).count
                guard heard >= minContentWords, PointsToCover.isMatched(c.terms, heard: heard) else { continue }
                if heard > top { top = heard; best = [c] } else if heard == top { best.append(c) }
            }
            guard best.count == 1, let win = best.first else { continue }   // a tie proposes none
            let ownWords = Set(win.terms.map(\.key))
            guard otherSubjects(in: sentence.text).isSubset(of: ownWords) else { continue }
            let ids = makeID(itemID: win.open.item.id, base: base, seconds: seg.start)
            guard taken.insert(ids.itemKey).inserted else { continue }
            out.append(Proposal(
                id: ids.id, base: base, seconds: seg.start, heardAt: heardAt,
                heard: SpokenText.clean(sentence.text, limit: maxHeardCharacters), item: win.open.item,
                isObjective: win.open.isObjective, itemKey: ids.itemKey,
                itemText: SpokenText.clean(win.open.item.title, limit: maxItemCharacters)))
        }
        return out
    }
}

// MARK: - Who is the owner

public enum SpokenOwner {
    /// The speaker labels of `segments` that are the owner (see the file header). `names` is the recording's
    /// `.speaker-names.json`, `channelOwner` the recording's own owner label (`TranscriptMeta.ownerSpeaker`).
    public static func labels(segments: TranscriptSegments, names: SpeakerNames?, noteOwner: String, channelOwner: String?,
                              soloGuessAllowed: Bool = true) -> Set<String> {
        let raw = Set(segments.segments.compactMap(\.speaker))
        guard !raw.isEmpty else { return [] }
        let guessed = Set((names?.byVoice ?? []).map { $0.lowercased() })
        func isMe(_ s: String) -> Bool { ["me", "myself"].contains(s.trimmingCharacters(in: .whitespaces).lowercased()) }
        var out = Set<String>()
        for l in QuestionsAsked.ownerLabels(noteOwner: noteOwner, ownerSpeaker: nil, among: raw) where !guessed.contains(l.lowercased()) {
            out.insert(l)
        }
        for l in raw where isMe(l) && !guessed.contains(l.lowercased()) { out.insert(l) }
        if let names {
            for l in raw {
                guard let n = names.names[l], !guessed.contains(n.lowercased()) else { continue }
                if isMe(n) || !QuestionsAsked.ownerLabels(noteOwner: noteOwner, ownerSpeaker: nil, among: [n]).isEmpty { out.insert(l) }
            }
        }
        if let c = channelOwner?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, c.lowercased() != "unknown",
           let match = raw.first(where: { $0.lowercased() == c.lowercased() }) {
            out.insert(match)
        }
        if soloGuessAllowed, raw.count == 1, let only = raw.first, isEngineLabel(only), names?.names[only] == nil { out.insert(only) }
        return out
    }

    /// `SPEAKER_00`: a label the diariser gave, which nobody has named.
    static func isEngineLabel(_ s: String) -> Bool {
        s.range(of: #"^SPEAKER_\d{1,3}$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

// MARK: - A plan spoken

public enum SpokenPlan {
    /// The first this-many words of a solo session are looked at for a cue.
    public static let cueWords = 60

    public struct Offer: Equatable, Sendable, Identifiable {
        public var id: String
        public var base: String
        /// The start of the session.
        public var heardAt: Date
        /// The open task lines of the session's own note.
        public var taskCount: Int
        /// The one line `DayPlan.append` writes.
        public var objectiveLine: String
    }

    /// Cues, by language (token sequences, folded when compared).
    static let planCues: [(language: String, phrases: [String])] = [
        ("en", ["plan for today", "today's plan", "today i want", "today i need", "today i will", "today i have to",
                "priorities for today", "objectives for today", "things to do today", "goals for today"]),
        ("ca", ["pla per avui", "pla d'avui", "el pla d'avui", "avui he de", "avui he d", "avui hem de", "avui hem d", "avui toca",
                "avui vull", "prioritats d'avui", "prioritats per avui", "objectius d'avui", "els objectius d'avui", "objectius per avui"]),
        ("es", ["plan para hoy", "plan de hoy", "el plan de hoy", "hoy tengo que", "hoy voy a", "hoy quiero", "prioridades de hoy",
                "prioridades para hoy", "objetivos de hoy", "los objetivos de hoy", "objetivos para hoy"]),
    ]

    private static let cueSequences: [[String]] = planCues.flatMap { $0.phrases.map { SpokenText.tokens($0) } }

    public static func offer(base: String, segments: TranscriptSegments, ownerLabels: Set<String>, ownerName: String, noteText: String,
                             sessionStart: Date, timeZone: TimeZone, soloAllowed: Bool) -> Offer? {
        guard soloAllowed else { return nil }
        let ordered = segments.sanitised().segments.enumerated()
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        let labels = Set(ordered.compactMap(\.speaker))
        guard labels.count == 1, let only = labels.first, ownerLabels.contains(only) else { return nil }
        let words = ordered.map(\.text).joined(separator: " ").split(whereSeparator: { $0.isWhitespace }).prefix(cueWords)
        let tokens = SpokenText.tokens(words.joined(separator: " "))
        guard cueSequences.contains(where: { SpokenDone.contains(tokens, sequence: $0) }) else { return nil }
        let count = ActionItems.parse(noteText).filter {
            !$0.isDone && !DayBoard.isPlaceholder($0.title) && ($0.owner == nil || DayBoard.isNoteOwner($0.owner, ownerName: ownerName))
        }.count
        guard count > 0 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
        let name = SpokenText.clean(base, limit: 80)
        let line = "Plan from the \(f.string(from: sessionStart)) recording: \(count) task\(count == 1 ? "" : "s") (note \"\(name)\")"
        return Offer(id: "plan:" + ActionItems.stableHash("plan|\(base)"), base: base, heardAt: sessionStart,
                     taskCount: count, objectiveLine: line)
    }
}
