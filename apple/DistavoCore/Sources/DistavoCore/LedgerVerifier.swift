import Foundation

// LedgerVerifier (Vikunja #3581): drop or flag facts-ledger rows the transcript does not support.
//
// The facts-first prompt asks the model for a ledger, one row per fact:
//     - fact | who said it | "short verbatim excerpt" | interpretation
// (a pipe-table row `| fact | who | excerpt | interpretation |` is read the same way).
// Nothing used to check it: in the 2026-10-16 field test only 4 of 16 rows had their fact
// inside their own quote, and a quote-substring check alone would have caught 3 of 12 bad rows.
//
// Per row, after normalisation (NFKC, lower case, accents folded, punctuation dropped,
// number words -> digits, so "dos mil tres" and "2003" compare equal):
//   (a) the quote must near-match the clean transcript: best token window with >= 0.85 of the
//       quote's tokens (an "..." in the quote splits it into parts that must each match);
//       otherwise the row is REMOVED;
//   (b) the fact's key tokens (numbers and proper-looking words, see `keyTokens`) must
//       occur in the quote (a one/two-letter spelling difference is accepted, which covers the
//       usual speech-to-text variants); otherwise the row is kept but marked "[unverified]".
// 1.21 (#4017) adds, on top of (a)/(b):
//   (c) every figure in the fact must be in the quote (digits or spoken numbers, thousands separators
//       folded: "30,000" vs a quote of "35 and 40,000" fails); otherwise the row is REMOVED, or only
//       marked [unverified] when its interpretation says "interpreted" (the speech-to-text dropped digits);
//   (d) the speaker field is CORRECTED to the speaker of the transcript turn that holds the quote, but
//       only when the field names a speaker the transcript uses: a label, the first name of a renamed
//       label, or a real name the OTHER rows of this ledger consistently put on one label (learned from
//       >= 2 rows, a majority, no second name on that label);
//   (e) trivia is DROPPED: a fact made only of a generic product/vendor name ("Teams", "AI"), a clock time
//       or an age, and rows whose interpretation is "unclear"/"none"/"possible transcription error";
//   (f) at most `maxRows` rows are kept (the first ones, in the model's order).
// Rows with fewer than three fields cannot be checked and are kept. Only the ledger section is
// touched, and only when the transcript can be tokenised into words (an unsegmented script such
// as Thai or Chinese is left alone rather than judged against a tokeniser that cannot read it).
//
// Pure: no I/O, so it is unit-tested without a model. Wired in `SummaryChecks.apply`.
public enum LedgerVerifier {

    public struct Result: Equatable, Sendable {
        public var text: String
        public var removed: Int
        public var flagged: Int
        /// Rows dropped as trivia, "unclear" rows, or over the row cap (#4017).
        public var dropped: Int = 0
        /// Rows whose speaker field was rewritten from the transcript turn holding the quote (#4017).
        public var corrected: Int = 0

        public init(text: String, removed: Int, flagged: Int, dropped: Int = 0, corrected: Int = 0) {
            self.text = text; self.removed = removed; self.flagged = flagged
            self.dropped = dropped; self.corrected = corrected
        }
    }

    /// Most rows kept in a ledger.
    public static let maxRows = 15

    /// Marker appended to a row whose quote is real but does not contain its fact.
    public static let unverifiedMarker = " [unverified]"
    /// Minimum share of the quote's tokens that must appear in one transcript window.
    public static let quoteThreshold = 0.85

    // MARK: Entry point

    public static func verify(_ summary: String, transcript: String) -> Result {
        let lines = summary.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { isLedgerHeading($0) }) else {
            return Result(text: summary, removed: 0, flagged: 0)
        }
        let end = lines[(start + 1)...].firstIndex { $0.hasPrefix("#") } ?? lines.count
        let source = tokens(transcript)
        guard source.count >= 20, !looksUnsegmented(source) else {
            return Result(text: summary, removed: 0, flagged: 0)
        }
        let index = TokenIndex(source)

        let turns = Turn.parse(transcript)
        let names = learnNames(rows: lines[(start + 1)..<end].compactMap { Row($0) }, turns: turns)

        var out = Array(lines[...start])
        var removed = 0, flagged = 0, dropped = 0, corrected = 0, kept = 0
        for line in lines[(start + 1)..<end] {
            guard let row = Row(line) else { out.append(line); continue }
            if isTrivia(row) { dropped += 1; continue }
            var verdict = judge(row, index: index)
            if verdict != .remove, let missing = missingFigure(row), missing {
                verdict = row.interpreted ? .flag : .remove
            }
            if verdict == .remove { removed += 1; continue }
            if kept >= maxRows { dropped += 1; continue }
            kept += 1
            var text = line
            if let fixed = speakerFix(row, turns: turns, names: names) { text = fixed; corrected += 1 }
            if verdict == .flag {
                flagged += 1
                if !text.hasSuffix(unverifiedMarker) { text = trimmedTrailing(text) + unverifiedMarker }
            }
            out.append(text)
        }
        out.append(contentsOf: lines[end...])
        return Result(text: out.joined(separator: "\n"), removed: removed, flagged: flagged,
                      dropped: dropped, corrected: corrected)
    }

    /// The footer sentences for a result ("3 ledger rows removed as unsupported."), "" parts dropped.
    public static func notes(for r: Result) -> [String] {
        var notes: [String] = []
        if r.removed > 0 { notes.append("\(r.removed) ledger \(r.removed == 1 ? "row" : "rows") removed as unsupported by the transcript") }
        if r.dropped > 0 { notes.append("\(r.dropped) trivial ledger \(r.dropped == 1 ? "row" : "rows") dropped") }
        if r.corrected > 0 { notes.append("\(r.corrected) ledger \(r.corrected == 1 ? "speaker" : "speakers") corrected from the transcript") }
        if r.flagged > 0 { notes.append("\(r.flagged) ledger \(r.flagged == 1 ? "row" : "rows") marked [unverified]") }
        return notes
    }

    // MARK: Judging a row

    enum Verdict { case keep, flag, remove }

    // MARK: Hygiene (#4017)

    /// Generic product / vendor names that are not facts on their own.
    static let genericNames: Set<String> = [
        "teams", "microsoft", "ai", "zoom", "google", "meet", "slack", "email", "outlook", "excel",
        "word", "windows", "mac", "linux", "iphone", "android", "chrome", "linkedin", "whatsapp",
    ]

    /// Digit strings in `text` with thousands separators folded ("30,000" -> "30000"; "2.5" kept).
    static func figures(in text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let chars = Array(text)
        for (i, ch) in chars.enumerated() {
            if ch.isASCII && ch.isNumber { cur.append(ch); continue }
            let next: Character = i + 1 < chars.count ? chars[i + 1] : " "
            if !cur.isEmpty, ch == "," || ch == ".", next.isASCII, next.isNumber {
                if ch == "." { cur.append(ch) }
                continue
            }
            if !cur.isEmpty { out.append(cur); cur = "" }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// True when the row is a clock time / age / generic-name fact, or its interpretation is "unclear".
    static func isTrivia(_ row: Row) -> Bool {
        let junk: Set<String> = ["unclear", "none", "n/a", "unknown"]
        for extra in row.extra {
            let e = extra.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " .*_\""))
            if junk.contains(e) || e.contains("possible transcription error") { return true }
        }
        let f = row.fact.lowercased()
        if f.range(of: #"^\s*\d{1,2}([:.]\d\d)?\s*(a\.?m\.?|p\.?m\.?)\s*$"#, options: .regularExpression) != nil { return true }
        if f.range(of: #"^\s*\d{1,3}\s*(years?|yrs?)[ -]old\b"#, options: .regularExpression) != nil { return true }
        let keys = keyTokens(row.fact)
        return !keys.isEmpty && keys.allSatisfy { genericNames.contains($0) }
    }

    /// nil when the fact has no figure; otherwise whether some figure of the fact is NOT in the quote.
    static func missingFigure(_ row: Row) -> Bool? {
        let wanted = figures(in: row.fact)
        guard !wanted.isEmpty else { return nil }
        let have = Set(figures(in: row.quote) + tokens(row.quote).filter { $0.allSatisfy { $0.isNumber } })
        return wanted.contains { !have.contains($0) }
    }

    /// Names the ledger uses for speakers the transcript only labels (`SPEAKER_00`), learned from the rows.
    struct SpeakerNames {
        var labelByName: [String: String] = [:]      // lower-cased name -> transcript label
        var display: [String: String] = [:]          // lower-cased name -> spelling as first written
        func spelling(of label: String) -> String? {
            labelByName.first { $0.value == label }.flatMap { display[$0.key] }
        }
    }

    /// The transcript turn label that is the only holder of the row's quote (nil when none or several).
    static func soleHolder(_ row: Row, turns: [Turn]) -> String? {
        guard row.fields.count >= 3 else { return nil }
        // First quote part with at least 3 tokens ("..." and the Unicode ellipsis both split a quote).
        let parts = row.quote.components(separatedBy: CharacterSet(charactersIn: "\u{2026}")).flatMap { $0.components(separatedBy: "...") }
        guard let q = parts.map({ tokens($0) }).first(where: { $0.count >= 3 }) else { return nil }
        let holders = turns.filter { $0.index.bestCoverage(of: q) >= quoteThreshold }
        guard Set(holders.map { $0.label.lowercased() }).count == 1 else { return nil }
        return holders.first?.label
    }

    /// The transcript label a speaker field names: the label itself, the one label whose first word is that
    /// name ("Marc" -> "Marc Riera"), or the label the other rows consistently put that name on. nil if unknown.
    static func labelFor(_ who: String, labels: [String], names: SpeakerNames) -> String? {
        let w = who.lowercased()
        if let exact = labels.first(where: { $0.lowercased() == w }) { return exact }
        let byFirstWord = Set(labels.filter { $0.lowercased().split(separator: " ").first.map(String.init) == w })
        if byFirstWord.count == 1 { return byFirstWord.first }
        return names.labelByName[w]
    }

    /// Roles and placeholders are not names to learn ("Both", "Unknown", "Recruiter", "Speaker 1").
    static func isPersonLike(_ who: String) -> Bool {
        let stop: Set<String> = ["both", "all", "everyone", "unknown", "unclear", "group", "team", "n/a", "none",
                                 "recruiter", "interviewer", "interviewee", "candidate", "speaker", "other", "owner"]
        let w = who.lowercased()
        guard !stop.contains(w), !w.contains("speaker"), !who.contains(where: { $0.isNumber }) else { return false }
        return who.first?.isUppercase == true
    }

    /// Learn name -> label for the names the transcript does not use, from rows whose quote has one holder:
    /// a name needs at least two such rows, more than half of them on one label, and no other name may claim
    /// that label (two spellings of one person, or a mixed-up pair, are left alone).
    static func learnNames(rows: [Row], turns: [Turn]) -> SpeakerNames {
        let labels = turns.map(\.label)
        var votes: [String: [String: Int]] = [:]
        var names = SpeakerNames()
        for row in rows where row.fields.count >= 3 {
            guard labelFor(row.who, labels: labels, names: SpeakerNames()) == nil, isPersonLike(row.who),
                  let holder = soleHolder(row, turns: turns) else { continue }
            let key = row.who.lowercased()
            votes[key, default: [:]][holder, default: 0] += 1
            if names.display[key] == nil { names.display[key] = row.who }
        }
        var claimed: [String: String] = [:]
        for (name, perLabel) in votes {
            let total = perLabel.values.reduce(0, +)
            guard total >= 2, let top = perLabel.max(by: { $0.value < $1.value }), top.value * 2 > total else { continue }
            claimed[name] = top.key
        }
        var claims: [String: Int] = [:]
        for l in claimed.values { claims[l, default: 0] += 1 }
        names.labelByName = claimed.filter { claims[$0.value] == 1 }
        return names
    }

    /// The line with its speaker field replaced, when the quote sits only in turns of one other known speaker.
    /// `who` may be a label, the first name of a renamed label, or (#4017) a name learned from the other rows.
    static func speakerFix(_ row: Row, turns: [Turn], names: SpeakerNames = SpeakerNames()) -> String? {
        let labels = turns.map(\.label)
        guard row.fields.count >= 3,
              let current = labelFor(row.who, labels: labels, names: names),
              let holder = soleHolder(row, turns: turns),
              holder.lowercased() != current.lowercased() else { return nil }
        // A turn the cleaner could not attribute is no speaker to move a row to.
        guard holder.uppercased() != "SPEAKER_UNKNOWN" else { return nil }
        var fields = row.fields
        // Written the way the ledger spells that speaker (a learned name), else as the transcript label.
        fields[1] = names.spelling(of: holder) ?? holder
        return row.isTable ? "| " + fields.joined(separator: " | ") + " |" : row.bullet + fields.joined(separator: " | ")
    }

    /// One `[LABEL]` block of the clean transcript.
    struct Turn {
        let label: String
        let index: TokenIndex
        static func parse(_ transcript: String) -> [Turn] {
            var turns: [Turn] = []
            var label: String?
            var body: [String] = []
            func flush() {
                if let l = label { turns.append(Turn(label: l, index: TokenIndex(LedgerVerifier.tokens(body.joined(separator: " "))))) }
            }
            for line in transcript.components(separatedBy: "\n") {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("["), t.hasSuffix("]"), t.count > 2 { flush(); label = String(t.dropFirst().dropLast()); body = [] }
                else { body.append(t) }
            }
            flush()
            return turns
        }
    }

    private static func judge(_ row: Row, index: TokenIndex) -> Verdict {
        let quoteParts = row.quote.components(separatedBy: CharacterSet(charactersIn: "…"))
            .flatMap { $0.components(separatedBy: "...") }
            .map { tokens($0) }
            .filter { $0.count >= 2 }
        let parts = quoteParts.isEmpty ? [tokens(row.quote)] : quoteParts
        // (a) no quote, or a quote that is not in the transcript: unsupported.
        guard !parts.allSatisfy({ $0.isEmpty }),
              parts.allSatisfy({ $0.isEmpty || index.bestCoverage(of: $0) >= quoteThreshold })
        else { return .remove }
        // (b) the fact itself must show up in its own quote.
        let quote = Set(parts.flatMap { $0 } + figures(in: row.quote).flatMap { $0.contains(".") ? $0.components(separatedBy: ".") : [$0] })
        // The day is written in English whatever was spoken (`SpokenDays.promptRule`): a quote without one cannot show it.
        let keys = keyTokens(SpokenDays.hasEnglishDay(row.quote) ? row.fact : SpokenDays.withoutDay(row.fact))
        guard !keys.isEmpty else { return .keep }          // nothing checkable ("who said it" style facts)
        return keys.contains(where: { key in quote.contains { matches(key, $0) } }) ? .keep : .flag
    }

    /// Equal, or a small spelling difference in a long enough word (speech-to-text variants).
    static func matches(_ key: String, _ word: String) -> Bool {
        if key == word { return true }
        let n = min(key.count, word.count)
        guard n >= 5 else { return false }
        return editDistance(key, word, limit: n >= 8 ? 2 : 1) != nil
    }

    /// What must be found in the quote: numbers, and proper-looking words (capitalised, or with a
    /// capital inside: "Slurm", "IR35", "GB300"; the first word of a multi-word fact is only
    /// capitalised because it starts the fact). Plain lower-case words are NOT checked: a note
    /// written in English about a Catalan meeting states "deadline" where the quote says "termini",
    /// and flagging every such row would drown the real problems.
    static func keyTokens(_ fact: String) -> [String] {
        let words = fact.components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
            .filter { !$0.isEmpty }
        // Whole figures (thousands separators folded) plus letter+digit codes ("IR35"); decimals split.
        var keys = figures(in: fact).flatMap { $0.contains(".") ? $0.components(separatedBy: ".") : [$0] }
        keys += tokens(fact).filter { t in t.contains(where: { $0.isNumber }) && t.contains(where: { $0.isLetter }) }
        for (i, w) in words.enumerated() where w.contains(where: { $0.isLetter }) {
            let capitalised = w.first!.isUppercase && (words.count == 1 || i > 0)
            let innerCapital = w.dropFirst().contains(where: { $0.isUppercase })
            if capitalised || innerCapital { keys.append(contentsOf: tokens(w).filter { $0.count >= 2 }) }
        }
        return keys
    }

    // MARK: Rows

    struct Row {
        let fact: String, quote: String
        let fields: [String], isTable: Bool, bullet: String
        var who: String { fields[1] }
        /// Fields after the quote (interpretation and anything else).
        var extra: [String] { Array(fields.dropFirst(3)) }
        var interpreted: Bool { extra.contains { $0.lowercased().contains("interpreted") } }
        init?(_ line: String) {
            var body = line.trimmingCharacters(in: .whitespaces)
            isTable = body.hasPrefix("|")
            var bullet = "- "
            if body.hasPrefix("|") {
                body.removeFirst()
                if body.hasSuffix("|") { body.removeLast() }
            } else if body.hasPrefix("- ") || body.hasPrefix("* ") {
                bullet = String(body.prefix(2))
                body.removeFirst(2)
            } else { return nil }
            let fields = body.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 3 else { return nil }
            // Table header and separator rows are not facts.
            if fields.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { return nil }
            if fields[0].lowercased() == "fact" { return nil }
            self.fields = fields
            self.bullet = bullet
            fact = fields[0]
            // The bracket `SpokenDays` asks for is the model's, not the speaker's.
            quote = SpokenDays.withoutSide(fields[2]).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”«»'‘’ *_"))
        }
    }

    static func isLedgerHeading(_ line: String) -> Bool {
        guard line.hasPrefix("#") else { return false }
        let t = line.drop(while: { $0 == "#" }).trimmingCharacters(in: CharacterSet(charactersIn: " *_:\t"))
        return t.lowercased() == "facts ledger"
    }

    private static func trimmedTrailing(_ s: String) -> String {
        var s = s
        while let l = s.last, l == " " || l == "\t" { s.removeLast() }
        return s
    }

    // MARK: Normalisation

    /// NFKC, lower case, accents folded, everything that is not a letter or digit a separator,
    /// spoken numbers collapsed to digits.
    static func tokens(_ text: String) -> [String] {
        let folded = text.precomposedStringWithCompatibilityMapping
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .lowercased()
        var words: [String] = []
        var current = ""
        for ch in folded {
            if ch.isLetter || ch.isNumber { current.append(ch) }
            else if !current.isEmpty { words.append(current); current = "" }
        }
        if !current.isEmpty { words.append(current) }
        return NumberWords.collapse(words)
    }

    /// Median word length beyond which the text has no usable word boundaries (Thai, Chinese...).
    private static func looksUnsegmented(_ words: [String]) -> Bool {
        let lengths = words.map(\.count).sorted()
        return lengths[lengths.count / 2] > 15
    }

    /// Bounded Levenshtein distance; nil when above `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int? {
        let a = Array(a), b = Array(b)
        if abs(a.count - b.count) > limit { return nil }
        var prev = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...max(b.count, 1) where !b.isEmpty {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count] <= limit ? prev[b.count] : nil
    }

    // MARK: Transcript index

    /// The transcript's tokens, searched with a sliding window.
    struct TokenIndex {
        let words: [String]
        init(_ words: [String]) { self.words = words }

        /// Best share of `quote`'s tokens found together in any window of the quote's length
        /// (plus 20% slack for words the speaker repeated or the cleaner dropped).
        func bestCoverage(of quote: [String]) -> Double {
            guard !quote.isEmpty, !words.isEmpty else { return 0 }
            var need: [String: Int] = [:]
            for q in quote { need[q, default: 0] += 1 }
            let size = min(words.count, quote.count + quote.count / 5)
            var have: [String: Int] = [:]
            var matched = 0
            var best = 0
            for i in 0..<words.count {
                let w = words[i]
                if let n = need[w] {
                    have[w, default: 0] += 1
                    if have[w]! <= n { matched += 1 }
                }
                if i >= size {
                    let old = words[i - size]
                    if let n = need[old] {
                        if have[old]! <= n { matched -= 1 }
                        have[old]! -= 1
                    }
                }
                if matched > best { best = matched; if best == quote.count { break } }
            }
            return Double(best) / Double(quote.count)
        }
    }
}

// MARK: - Spoken numbers

/// Collapses runs of English / Catalan / Spanish number words into digits ("dos mil tres" -> "2003",
/// "twenty five" -> "25"). Deliberately small: units, teens, tens, hundreds, thousand, million.
/// Accents are already folded when this runs.
enum NumberWords {
    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14,
        "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19,
        // Catalan
        "un": 1, "una": 1, "dos": 2, "dues": 2, "tres": 3, "quatre": 4, "cinc": 5, "sis": 6,
        "set": 7, "vuit": 8, "nou": 9, "deu": 10, "onze": 11, "dotze": 12, "tretze": 13, "catorze": 14,
        "quinze": 15, "setze": 16, "disset": 17, "divuit": 18, "dinou": 19,
        // Spanish (dos/tres shared with Catalan)
        "cero": 0, "uno": 1, "cuatro": 4, "cinco": 5, "seis": 6, "siete": 7, "ocho": 8, "nueve": 9,
        "diez": 10, "once": 11, "doce": 12, "trece": 13, "catorce": 14, "quince": 15, "dieciseis": 16,
        "diecisiete": 17, "dieciocho": 18, "diecinueve": 19,
    ]
    private static let tens: [String: Int] = [
        "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "vint": 20, "trenta": 30, "quaranta": 40, "cinquanta": 50, "seixanta": 60, "setanta": 70, "vuitanta": 80, "noranta": 90,
        "veinte": 20, "treinta": 30, "cuarenta": 40, "cincuenta": 50, "sesenta": 60, "setenta": 70, "ochenta": 80, "noventa": 90,
    ]
    /// Words that ARE a hundreds value ("cien", "doscientos") ...
    private static let hundreds: [String: Int] = [
        "cent": 100, "cien": 100, "ciento": 100,
        "doscientos": 200, "trescientos": 300, "cuatrocientos": 400, "quinientos": 500,
        "seiscientos": 600, "setecientos": 700, "ochocientos": 800, "novecientos": 900,
    ]
    /// ... and words that multiply the unit before them ("two hundred", "dos cents").
    private static let hundredMultipliers: Set<String> = ["hundred", "cents", "centes", "cientos"]
    private static let thousands: Set<String> = ["mil", "thousand"]
    private static let millions: Set<String> = ["million", "milio", "milions", "millon", "millones"]
    /// Ordinary words that are also number words: a lone one of these is left as a word.
    private static let ambiguous: Set<String> = ["un", "una", "uno", "one", "set", "deu", "nou", "cent", "once", "sis", "dos", "tres", "vint", "cien", "mil"]
    static let maxRun = 12
    /// Values above this are not spoken numbers; the run flushes instead of growing.
    private static let ceiling = 1_000_000_000_000

    /// `a * b + c`, or nil when it would pass `ceiling` (never traps).
    private static func scaled(_ a: Int, by b: Int) -> Int? {
        let (v, overflow) = a.multipliedReportingOverflow(by: b)
        return overflow || v > ceiling ? nil : v
    }
    private static func sum(_ a: Int, _ b: Int) -> Int? {
        let (v, overflow) = a.addingReportingOverflow(b)
        return overflow || v > ceiling ? nil : v
    }

    private static let bridges: Set<String> = ["i", "y", "and"]

    private static func isNumberWord(_ w: String) -> Bool {
        units[w] != nil || tens[w] != nil || hundreds[w] != nil || hundredMultipliers.contains(w)
            || thousands.contains(w) || millions.contains(w)
    }

    /// Replace each maximal run of number words with its value; other tokens pass through.
    static func collapse(_ words: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < words.count {
            guard isNumberWord(words[i]) else { out.append(words[i]); i += 1; continue }
            var run = [words[i]]
            var j = i + 1
            // A run is at most `maxRun` words (a longer one continues as the next run), so the
            // arithmetic below stays far from overflow whatever the transcript holds.
            while j < words.count, run.count < maxRun {
                if isNumberWord(words[j]) { run.append(words[j]); j += 1 }
                // "treinta y dos", "trenta i dos": the bridge word belongs to the number.
                else if bridges.contains(words[j]), j + 1 < words.count, tens[run.last!] != nil,
                        units[words[j + 1]] != nil { j += 1 }
                // "two hundred and fifty": "and" after a hundreds word, before a tens/units word.
                else if words[j] == "and", j + 1 < words.count,
                        hundredMultipliers.contains(run.last!) || hundreds[run.last!] != nil,
                        tens[words[j + 1]] != nil || units[words[j + 1]] != nil { j += 1 }
                else { break }
            }
            if run.count == 1 && ambiguous.contains(run[0]) { out.append(run[0]) }
            else { out.append(contentsOf: values(of: run)) }
            i = j
        }
        return out
    }

    /// Value(s) of a run as digit strings. A run that is not one number ("eight fifty") becomes
    /// consecutive numbers ("8", "50"), which still compare equal to the same words elsewhere.
    private static func values(of run: [String]) -> [String] {
        var results: [Int] = []
        var total = 0, current = 0
        var last = 0                       // 0 none, 1 unit, 2 tens, 3 hundreds, 4 thousand+
        func flush() { if last != 0 { results.append(sum(total, current) ?? ceiling) }; total = 0; current = 0; last = 0 }
        for w in run {
            if let u = units[w] {
                if last == 1 { flush() }
                current += u; last = 1
            } else if let t = tens[w] {
                if last == 1 || last == 2 { flush() }
                current += t; last = 2
            } else if let h = hundreds[w] {
                if last == 1 || last == 2 || last == 3 { flush() }
                current += h; last = 3
            } else if hundredMultipliers.contains(w) {
                if last == 1, let v = scaled(current, by: 100) { current = v }
                else { if last != 0 { flush() }; current = 100 }
                last = 3
            } else if thousands.contains(w) {
                if let v = scaled(current == 0 ? 1 : current, by: 1000), let t = sum(total, v) { total = t }
                else { flush() }
                current = 0; last = 4
            } else if millions.contains(w) {
                if let v = scaled(current == 0 ? 1 : current, by: 1_000_000), let t = sum(total, v) { total = t }
                else { flush() }
                current = 0; last = 4
            }
        }
        flush()
        return results.map(String.init)
    }
}
