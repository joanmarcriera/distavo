// PointsToCover.swift — the owner's own talking points, ticked as they come up: `live_assist.points_to_cover` (ticks
// in the QUICK NOTES panel, never in the Live Assist panel: Quick Notes is hidden from screen sharing, the Live Assist
// panel is not; English only because live text is) and `notes.points_to_cover` (the `## Points to cover` section of
// the note, any language). Spec: docs/live-assist.md. Deterministic, no model.
//
// WHERE POINTS COME FROM. A Quick Notes line (`ScratchpadNotes`) whose text starts with "[ ]" or "- [ ]" ("[]" and
// "* [ ]" too), typed before or during the call; the point is everything after the marker, trimmed, at most 120
// characters. The leading "!" of a must-include line is already stripped by `ScratchpadNotes.Line`, so "![ ] x" works.
// "[x]" lines are not points. At most 12 points, in the order typed, duplicates (ignoring case) dropped. The panel and
// the note read them through the SAME reader, `parse(_: ScratchpadNotes?)` (the sanitised lines, with the prompt's
// caps), so both see the same list. The "[ ]" lines still reach the summary prompt exactly as before.
//
// THE MATCH (exactly this rule; `PointsToCoverTests` pins every example):
//  1. WORDS. Text and point are split on everything that is not a letter or a digit (so an apostrophe or a Catalan
//     middle dot is a boundary), diacritics folded, lowercased: the tokenizer of `LiveEchoFilter`. The case of the
//     POINT's words is looked at before folding (rule 2c).
//  2. CONTENT WORDS of a point: its distinct words of these kinds, in order:
//       a. a word with a digit in it, whatever its length ("20", "q3");
//       b. an ALL-CAPS token of 2 to 5 letters as typed in the point ("NDA", "SLA", "GPU", "API"), unless it is a
//          stop word;
//       c. a 3-letter word that is not a stop word;
//       d. a word of 4 or more letters that is not a stop word.
//     Kinds a, b and c are matched EXACTLY (equal to a spoken word, case and diacritics ignored); only kind d may
//     match by stem. The stop list (English, Catalan, Spanish) holds the function words of every length and the
//     empty everyday words "time, next, think, know, good, work, thing, back, call" and their Catalan/Spanish
//     equivalents: a point made only of them has no content word.
//  3. A KIND-d WORD IS HEARD when a spoken word is equal to it, or STEM-MATCHES it: both words are 4+ letters without
//     digits, they share a common prefix of at least 4 letters, and the rest of each word after that prefix (its
//     remainder) is empty or one of the suffixes `suffixes` (s, e, es, ed, d, r, er, ing, ion, ly, y, ies, al, a, o, as,
//     os, ar, ir, an, en, ant: all at most 3 letters). So "price"/"prices"/"pricing", "contract"/"contracts",
//     "budget"/"budgeting", "preu"/"preus", "presupuesto"/"presupuestos", "reunion"/"reuniones", "enviar"/"envio"
//     match; "timeline"/"time", "overview"/"over", "financial"/"final", "present"/"press", "database"/"data",
//     "plan"/"plant" and "contract"/"contractor" do not.
//  4. A POINT IS MATCHED when at least 60% of its content words are heard anywhere in the meeting, said by anybody
//     (integer test: heard * 10 >= content * 6, so 1 of 1, 2 of 2, 2 of 3, 3 of 4, 3 of 5, 4 of 6). There is no time
//     rule and no order rule: the words may come from different sentences and speakers.
//  5. A point with NO content word ("ask them") cannot be judged: it is never matched, and the note says "Not
//     checked" rather than "Not matched".
//  This is a keyword match, not understanding: it can match a point whose words were said about something else, and
//  miss one said in other words. The note says so on its last line.
//
// COST. The spoken words are indexed (`SpokenWords`: the exact set, plus buckets by the first 4 letters for the stem
// rule), so a 3-hour transcript (some 8 000 distinct words) with a dozen unmatched points costs milliseconds.
//
// LIVE (`PointsTracker`): keeps the index of everything final said so far (either side) and which points are
// matched; points can be set again mid-call and are matched against what was already said. Unticked first.
//
// NOTE (`section`): on the finished timed transcript (`TranscriptSegments`), so every language works. One plain line
// per point, in the order typed, NEVER checkbox syntax (`ActionItems` lists "- [ ]" lines of every note as tasks):
//
//     ## Points to cover
//
//     - Matched: pricing per seat (12:40; pricing, seat) (Marc)
//     - Not matched: contract length
//     - Not checked: ask them (no distinctive word to look for)
//
//     _Matched by keyword; check the transcript before relying on it._
//
// The time is the start of the first segment at which the words said so far match the point; the words are the
// point's own content words that were heard by then. The speaker is the label of that segment, written LAST as
// "(Name)" so that "Rename Speakers" rewrites it (`SpeakerRename` rewrites a human name only as `(Name)` at the end
// of a list item; a `SPEAKER_01` label is rewritten anywhere). A segment without a speaker label has no "(Name)".
// No points, or no timed segments: no section.

import Foundation

public enum PointsToCover {
    public static let maxPoints = 12
    public static let maxPointCharacters = 120
    public static let heardShare = (needed: 6, of: 10)     // 60%
    public static let minStemLetters = 4
    public static let footnote = "Matched by keyword; check the transcript before relying on it."

    /// The endings a stem match may differ by (rule 3). All at most 3 letters.
    public static let suffixes: Set<String> = ["s", "e", "es", "ed", "d", "r", "er", "ing", "ion", "ly", "y", "ies", "al",
                                               "a", "o", "as", "os", "ar", "ir", "an", "en", "ant"]

    // MARK: Parsing

    /// The text after a "[ ]" / "- [ ]" marker, nil when the line has none.
    static func pointText(_ raw: String) -> String? {
        var s = Substring(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if let f = s.first, "-*\u{2022}".contains(f) { s = s.dropFirst().drop(while: { $0.isWhitespace }) }
        guard s.first == "[" else { return nil }
        s = s.dropFirst()
        if s.first == " " { s = s.dropFirst() }
        guard s.first == "]" else { return nil }
        return String(s.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The points of the typed lines (see the header), at most `maxPoints`. Prefer `parse(_: ScratchpadNotes?)`,
    /// which is what the panel and the note both use.
    public static func parse(_ lines: [String]) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for raw in lines {
            guard let text = pointText(raw) else { continue }
            let point = String(text.prefix(maxPointCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !point.isEmpty, seen.insert(point.lowercased()).inserted else { continue }
            out.append(point)
            if out.count == maxPoints { break }
        }
        return out
    }

    /// The points of Quick Notes (the sanitised lines, so the same list and caps the prompt and the note see).
    public static func parse(_ pad: ScratchpadNotes?) -> [String] {
        guard let pad else { return [] }
        return parse(pad.sanitised().lines.map(\.text))
    }

    /// The point that one typed Quick Notes line stands for (as the shared reader sees it), nil when it is none.
    /// Lets Quick Notes find the line of a matched point.
    public static func point(fromTyped text: String) -> String? {
        parse(ScratchpadNotes(lines: [.init(offsetSeconds: 0, text: text)])).first
    }

    /// The key the panel compares points by: lowercased.
    public static func key(_ point: String) -> String { point.lowercased() }

    // MARK: Words

    /// Folded words that say nothing (English, Catalan, Spanish), of any length from 3: the function words and the
    /// everyday words "time, next, think, know, good, work, thing, back, call" with their inflections and equivalents.
    static let stopWords: Set<String> = Set([
        // English
        "the", "and", "for", "but", "not", "are", "was", "you", "our", "can", "may", "has", "had", "his", "her", "its",
        "who", "why", "how", "all", "any", "off", "out", "too", "yes", "get", "got", "let", "say", "see", "use", "via",
        "per", "nor", "yet", "did", "own", "now", "new", "way", "etc",
        "about", "also", "been", "being", "could", "does", "done", "each", "from", "have", "into", "just", "like", "made",
        "make", "many", "more", "most", "much", "need", "needs", "only", "other", "over", "should", "some", "than", "that",
        "their", "them", "then", "there", "these", "they", "this", "those", "very", "want", "were", "what", "when", "where",
        "which", "while", "will", "with", "would", "your", "yours", "because", "another",
        "ask", "asks", "asked", "asking", "tell", "said", "time", "times", "next", "think", "thinks", "thought", "know", "knows", "known", "good", "work", "works", "working",
        "worked", "thing", "things", "back", "call", "calls", "called", "calling",
        // Catalan
        "els", "les", "per", "que", "com", "amb", "una", "uns", "pel", "del", "tot", "hem", "heu", "han", "fer",
        "aixo", "aquest", "aquesta", "aquests", "aquestes", "perque", "pero", "tambe", "molt", "molta", "molts",
        "moltes", "tots", "totes", "cada", "algun", "alguna", "quan", "mateix", "doncs", "sobre", "entre", "fins", "estic",
        "esta", "estan", "esteu", "vull", "volem", "tinc", "tenim", "podem", "puc", "pots",
        "temps", "proxim", "seguent", "pensar", "penso", "saber", "bona", "bons", "bones", "feina", "treball", "cosa",
        "coses", "enrere", "trucada", "trucades", "truca",
        // Spanish
        "los", "las", "por", "con", "uno", "sus", "mis", "tus", "nos", "hay", "ser", "fue", "muy", "mas", "sin", "ese",
        "eso", "esa",
        "para", "como", "esto", "este", "estos", "estas", "tambien", "mucho", "mucha", "todo", "todos", "todas", "algo",
        "cuando", "donde", "hasta", "desde", "porque", "tiene", "tengo", "hacer",
        "puede", "quiero", "vamos", "ellos", "solo",
        "tiempo", "proximo", "siguiente", "creo", "bueno", "buena", "bien", "trabajo", "cosas", "atras", "llamada",
        "llamadas", "llamar",
    ] as [String])

    /// One content word of a point.
    struct Term: Equatable {
        /// The folded form that is compared.
        var key: String
        /// As the point spells it (lowercased; the caps of an acronym kept): what the note lists.
        var display: String
        /// Matched only when equal (digits, ALL-CAPS, 3 letters); otherwise it may stem-match.
        var exact: Bool
    }

    static func terms(of point: String) -> [Term] {
        var seen = Set<String>()
        var out: [Term] = []
        var raw = ""
        func flush() {
            guard !raw.isEmpty else { return }
            defer { raw = "" }
            let key = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            let hasDigit = raw.contains(where: \.isNumber)
            let caps = (2...5).contains(raw.count) && raw.allSatisfy { $0.isLetter && $0.isUppercase }
            var exact = false
            if hasDigit { exact = true }
            else if stopWords.contains(key) { return }
            else if caps { exact = true }
            else if key.count == 3 { exact = true }
            else if key.count < 4 { return }
            guard seen.insert(key).inserted else { return }
            out.append(Term(key: key, display: caps ? raw : raw.lowercased(), exact: exact))
        }
        for ch in point {
            if ch.isLetter || ch.isNumber { raw.append(ch) } else { flush() }
        }
        flush()
        return out
    }

    /// The distinct content words of a point (see the header), folded, in order.
    public static func contentWords(_ point: String) -> [String] { terms(of: point).map(\.key) }

    public static func isCheckable(_ point: String) -> Bool { !terms(of: point).isEmpty }

    // MARK: Matching

    /// The stem rule of the header (3): the two words are folded, 4+ letters, without digits.
    static func stemMatches(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= minStemLetters, b.count >= minStemLetters,
              !a.contains(where: \.isNumber), !b.contains(where: \.isNumber) else { return false }
        let x = Array(a), y = Array(b)
        var common = 0
        while common < x.count, common < y.count, x[common] == y[common] { common += 1 }
        guard common >= minStemLetters else { return false }
        let restX = String(x[common...]), restY = String(y[common...])
        return (restX.isEmpty || suffixes.contains(restX)) && (restY.isEmpty || suffixes.contains(restY))
    }

    /// The terms of a point that are heard among the spoken words.
    static func heardTerms(_ terms: [Term], in spoken: SpokenWords) -> [Term] {
        terms.filter { spoken.hears($0) }
    }

    static func isMatched(_ terms: [Term], heard: Int) -> Bool {
        !terms.isEmpty && heard * heardShare.of >= terms.count * heardShare.needed
    }

    /// The match of the header against the indexed spoken words.
    public static func match(_ point: String, spoken: SpokenWords) -> Bool {
        let t = terms(of: point)
        return isMatched(t, heard: heardTerms(t, in: spoken).count)
    }

    public static func match(_ point: String, text: String) -> Bool {
        var spoken = SpokenWords()
        spoken.add(text)
        return match(point, spoken: spoken)
    }

    // MARK: Note section

    /// The `## Points to cover` section (starts with a blank line, ends with "\n"), or "" when there is nothing to
    /// say: no points, or no usable timed segment.
    public static func section(points: [String], segments transcript: TranscriptSegments) -> String {
        let points = points.prefix(maxPoints).map { String($0.prefix(maxPointCharacters)) }
        guard !points.isEmpty else { return "" }
        let segments = transcript.sanitised().segments
            .enumerated()
            .filter { !$0.element.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }
            .map(\.element)
        guard !segments.isEmpty else { return "" }

        let all = points.map { terms(of: $0) }
        var firstMatch = [Int: (seconds: Double, speaker: String?, words: [String])]()
        var spoken = SpokenWords()
        for seg in segments {
            guard spoken.add(seg.text) else { continue }
            for i in points.indices where firstMatch[i] == nil && !all[i].isEmpty {
                let heard = heardTerms(all[i], in: spoken)
                guard isMatched(all[i], heard: heard.count) else { continue }
                let label = TranscriptCleaner.normaliseSpace(seg.speaker ?? "")
                    .replacingOccurrences(of: "(", with: "").replacingOccurrences(of: ")", with: "")
                firstMatch[i] = (seg.start, label.isEmpty ? nil : label, heard.map(\.display))
            }
        }
        var lines = ["", "## Points to cover", ""]
        for (i, p) in points.enumerated() {
            let text = TranscriptCleaner.normaliseSpace(p)
            if let m = firstMatch[i] {
                lines.append("- Matched: \(text) (\(TrackedTerms.timestamp(m.seconds)); \(m.words.joined(separator: ", ")))"
                             + (m.speaker.map { " (\($0))" } ?? ""))
            } else if !all[i].isEmpty {
                lines.append("- Not matched: \(text)")
            } else {
                lines.append("- Not checked: \(text) (no distinctive word to look for)")
            }
        }
        lines += ["", "_\(footnote)_"]
        return lines.joined(separator: "\n") + "\n"
    }
}

/// An index of the words said so far (folded): the exact set, and for words of 4+ letters without digits buckets by
/// their first 4 letters, so the stem rule looks at a handful of words, not all of them.
public struct SpokenWords: Equatable, Sendable {
    private var words = Set<String>()
    private var buckets: [String: Set<String>] = [:]

    public init() {}

    public var count: Int { words.count }

    /// Add the words of `text`; true when at least one was new.
    @discardableResult
    public mutating func add(_ text: String) -> Bool {
        var added = false
        for w in LiveEchoFilter.words(text) where words.insert(w).inserted {
            added = true
            if w.count >= PointsToCover.minStemLetters, !w.contains(where: \.isNumber) {
                buckets[String(w.prefix(PointsToCover.minStemLetters)), default: []].insert(w)
            }
        }
        return added
    }

    func contains(_ word: String) -> Bool { words.contains(word) }

    func hears(_ term: PointsToCover.Term) -> Bool {
        if words.contains(term.key) { return true }
        guard !term.exact else { return false }
        return buckets[String(term.key.prefix(PointsToCover.minStemLetters))]?
            .contains { PointsToCover.stemMatches(term.key, $0) } ?? false
    }
}

/// The live side: which points have come up so far. Fed the final lines (either side); pure state, in memory only.
public struct PointsTracker: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var text: String
        public var heard: Bool
        public var checkable: Bool
    }

    public private(set) var points: [String]
    private var heardFlags: [Bool]
    private var spoken = SpokenWords()

    public init(points: [String]) {
        self.points = []
        self.heardFlags = []
        setPoints(points)
    }

    /// Replace the list (points typed or removed mid-call). A new point is matched against everything said so far.
    public mutating func setPoints(_ new: [String]) {
        var seen = Set<String>()
        let kept = new.map { String($0.prefix(PointsToCover.maxPointCharacters)).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            .prefix(PointsToCover.maxPoints)
        points = Array(kept)
        heardFlags = points.map { PointsToCover.match($0, spoken: spoken) }
    }

    /// A line became final: its words count for every point not matched yet.
    public mutating func add(_ line: LiveTranscriptLine) {
        guard spoken.add(line.text) else { return }
        for i in points.indices where !heardFlags[i] { heardFlags[i] = PointsToCover.match(points[i], spoken: spoken) }
    }

    public var heardCount: Int { heardFlags.filter { $0 }.count }

    /// The matched points, as `PointsToCover.key`s: what Quick Notes ticks.
    public var heardKeys: Set<String> {
        Set(points.indices.filter { heardFlags[$0] }.map { PointsToCover.key(points[$0]) })
    }

    /// Unticked points first (typed order), then the matched ones (typed order).
    public var ordered: [Entry] {
        let all = points.indices.map { Entry(text: points[$0], heard: heardFlags[$0], checkable: PointsToCover.isCheckable(points[$0])) }
        return all.filter { !$0.heard } + all.filter { $0.heard }
    }
}
