// SpokenDue.swift — turn the spoken day in a task's "due:" into a date, in the language of the meeting.
//
// Asked for a date, gemma4:12b did the arithmetic itself and was often wrong ("on Tuesday" came back as a
// Monday or a day in the past), while it copied the spoken words correctly. So with
// `summarise.resolve_relative_dates` on, the Tasks section asks for the words (`ActionItemsPrompt.spokenDueRule`)
// and this pass writes the date:
//   "- [ ] Foto's sturen — owner: Bram; due: dinsdag" -> "...; due: 2026-10-20".
// In a table with a Deadline column (the layout without `summarise.action_items`) the words stay and the date
// follows them, as `RelativeDates` writes it: "| dinsdag |" -> "| dinsdag (Tue 20 Oct 2026) |".
// It writes one only when the words leave no doubt: today / tomorrow, one weekday (the first after the recording
// day), or a day and month (the first on or after it), with at most small words ("by", "voor", "avant le"), a
// part of the day ("tomorrow morning", "Freitagnachmittag") and a clock time around them. Any other word ("next Friday", "Friday in two weeks", "Monday or Tuesday") leaves the
// line as it was, words and all; `RelativeDates` may then add its own bracket.
// Names of days and months come from the system's locale data, so every language of the system works.
// Pure: no I/O, no clock.

import Foundation

public enum SpokenDue {
    private static let line = try! NSRegularExpression(
        pattern: #"^(\s*[-*] \[[ xX]\] .*\bdue:\s*)([^;]+?)\s*$"#, options: [.caseInsensitive])

    /// `languages`: tried in order, e.g. the meeting's, the note's. English is always tried last.
    public static func resolve(note: String, recordingDate: Date, timeZone: TimeZone, languages: [String]) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let day = cal.startOfDay(for: recordingDate)
        var seen = Set<String>()
        let lexicons = (languages + ["en"]).filter { !$0.isEmpty && $0 != "auto" && seen.insert($0).inserted }
            .map { Lexicon(language: $0, cal: cal) }
        func date(_ said: String) -> Date? {
            let words = withoutEcho(said)
            for lex in lexicons { if let d = lex.date(words, day: day, cal: cal) { return d } }
            return nil
        }
        var inFence = false
        var deadline: Int?      // the Deadline column of the table being read
        return note.components(separatedBy: "\n").map { raw in
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); return raw }
            if inFence { return raw }
            let ns = raw as NSString
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
                var cells = raw.components(separatedBy: "|")
                guard let at = deadline else {
                    deadline = cells.firstIndex { $0.trimmingCharacters(in: .whitespaces).lowercased() == "deadline" }
                    return raw
                }
                guard cells.indices.contains(at) else { return raw }
                let words = cells[at].trimmingCharacters(in: .whitespaces)
                guard let d = date(words) else { return raw }
                cells[at] = " \(words) (\(RelativeDates.full(d, cal))) "
                return cells.joined(separator: "|")
            }
            deadline = nil
            guard let m = line.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return raw }
            let words = ns.substring(with: m.range(at: 2))
            guard let d = date(words) else { return raw }
            return ns.substring(with: m.range(at: 1)) + iso(d, cal)
        }.joined(separator: "\n")
    }

    /// "Dinsdag (interpreted from 'Dinsdag')" -> "Dinsdag": the model sometimes repeats the words in a bracket.
    /// A bracket that says something else stays, and leaves the day in doubt.
    static func withoutEcho(_ said: String) -> String {
        guard let r = said.range(of: #"\s*\((interpreted from\s*)?["'“”‘’«»]?[^()]*?["'“”‘’«»]?\)$"#, options: [.regularExpression, .caseInsensitive])
        else { return said }
        let quotes = CharacterSet(charactersIn: "\"'“”‘’«»() ")
        let outside = said[..<r.lowerBound].trimmingCharacters(in: quotes).lowercased()
        let inside = said[r].replacingOccurrences(of: "interpreted from", with: "", options: .caseInsensitive).trimmingCharacters(in: quotes).lowercased()
        return outside == inside ? outside : said
    }

    static func iso(_ d: Date, _ cal: Calendar) -> String {
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// Small words that do not change which day is meant. Anything not listed here, not a day, a month or a
    /// time means "in doubt": a missing word costs a date, a wrong one here would write a false date.
    private static let harmless: [String: Set<String>] = [
        "en": ["by", "before", "on", "this", "the", "of", "at", "coming", "latest"],
        "nl": ["op", "voor", "tegen", "uiterlijk", "deze", "de", "om", "aanstaande"],
        "fr": ["avant", "d", "ici", "le", "ce", "pour", "au", "plus", "tard", "à", "a"],
        "de": ["bis", "am", "zum", "spätestens", "dem", "den", "der", "diesen", "um", "vor"],
        "nb": ["innen", "på", "til", "senest", "før", "den", "førstkommende"],
        "da": ["inden", "på", "til", "senest", "før", "den"],
        "sv": ["innan", "på", "till", "senast", "före", "den"],
        "ca": ["abans", "de", "del", "d", "el", "la", "per", "a", "al", "les", "aquest", "com", "molt", "tard"],
        "es": ["antes", "de", "del", "el", "para", "a", "al", "las", "la", "este", "como", "muy", "tarde"],
        "it": ["entro", "prima", "di", "il", "lo", "la", "per", "alle", "questo", "questa"],
        "pt": ["até", "antes", "de", "da", "do", "a", "o", "na", "no", "à", "às", "para", "esta", "este"],
    ]
    /// Parts of the day, also as the end of one word ("vrijdagmiddag"). Phrases are matched whole, so that "day"
    /// alone stays a doubt: "the day before Friday" is not Friday.
    private static let parts: [String: [String]] = [
        "en": ["morning", "afternoon", "evening", "night", "lunchtime", "end of the day", "end of day", "close of business",
               "first thing", "eod", "early", "late"],
        "nl": ["ochtend", "middag", "avond", "morgen", "vroeg", "eind van de dag", "einde van de dag"],
        "fr": ["matin", "après-midi", "soir", "midi", "fin de journée", "en fin de journée", "en début de journée"],
        "de": ["früh", "morgen", "vormittag", "mittag", "nachmittag", "abend", "ende des tages"],
        "nb": ["morgen", "tidlig", "formiddag", "ettermiddag", "kveld", "slutten av dagen"],
        "da": ["morgen", "tidligt", "formiddag", "eftermiddag", "aften"],
        "sv": ["morgon", "tidigt", "förmiddag", "eftermiddag", "kväll"],
        "ca": ["matí", "tarda", "vespre", "nit", "migdia", "primera hora", "final del dia", "final de dia"],
        "es": ["mañana", "por la mañana", "por la tarde", "por la noche", "noche", "mediodía", "primera hora", "final del día"],
        "it": ["mattina", "pomeriggio", "sera", "mezzogiorno", "fine giornata"],
        "pt": ["de manhã", "manhã", "tarde", "noite", "fim do dia", "final do dia"],
    ]
    private static let timeWords: Set<String> = [
        "am", "pm", "h", "o", "clock", "uur", "uhr", "kl", "klokken", "heures", "heure", "hores", "horas", "ore", "midday", "noon",
    ]
    private static let time = try! NSRegularExpression(pattern: #"^(\d{1,2}[:.]\d{2}h?|\d{1,2}h(\d{2})?|\d{1,2}(am|pm))$"#)
    private static let numericDate = try! NSRegularExpression(pattern: #"^(\d{1,2})\.(\d{1,2})\.$"#)

    private struct Lexicon {
        var weekdays: [String: Int] = [:]      // folded name -> 1 (Sunday) ... 7
        var months: [String: Int] = [:]
        var relative: [(words: [String], offset: Int)] = []
        var numbers: Set<String> = []          // "ten", "tien": only ever a clock time here
        var small: Set<String>
        var parts: [[String]] = []

        init(language: String, cal: Calendar) {
            let locale = Locale(identifier: language)
            let code = String(language.prefix { $0 != "-" && $0 != "_" })
            small = Set((SpokenDue.harmless[code == "no" ? "nb" : code] ?? []).map(Self.fold))
            parts = (SpokenDue.parts[code == "no" ? "nb" : code] ?? []).map(Self.tokens).sorted { $0.count > $1.count }
            let f = DateFormatter()
            f.calendar = cal
            f.locale = locale
            for symbols in [f.weekdaySymbols, f.standaloneWeekdaySymbols] {
                for (i, name) in (symbols ?? []).enumerated() {
                    weekdays[Self.fold(name)] = i + 1
                    // Portuguese: "terça-feira" is said "terça".
                    if name.hasSuffix("-feira") { weekdays[Self.fold(String(name.dropLast(6)))] = i + 1 }
                }
            }
            for symbols in [f.monthSymbols, f.standaloneMonthSymbols] {
                for (i, name) in (symbols ?? []).enumerated() { months[Self.fold(name)] = i + 1 }
            }
            let r = RelativeDateTimeFormatter()
            r.locale = locale
            r.dateTimeStyle = .named
            for n in 0...1 {
                let said = r.localizedString(from: DateComponents(day: n))
                // A language without a name for the day gives "in 1 day": not a word anybody uses here.
                if said.rangeOfCharacter(from: .decimalDigits) == nil { relative.append((Self.tokens(said), n)) }
            }
            let spell = NumberFormatter()
            spell.locale = locale
            spell.numberStyle = .spellOut
            for n in 1...12 { if let w = spell.string(from: NSNumber(value: n)) { numbers.insert(Self.fold(w)) } }
        }

        static func fold(_ s: String) -> String {
            s.lowercased().folding(options: [.diacriticInsensitive], locale: Locale(identifier: "en"))
        }

        static func tokens(_ s: String) -> [String] {
            let keep = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-:."))
            return fold(s).components(separatedBy: keep.inverted).compactMap { t in
                if SpokenDue.matches(SpokenDue.numericDate, t) { return t }
                let bare = t.trimmingCharacters(in: CharacterSet(charactersIn: "-:."))
                return bare.isEmpty ? nil : bare
            }
        }

        /// "vrijdagmiddag" -> "vrijdag", "middag"; "morgenochtend" -> "morgen", "ochtend".
        private func split(_ t: String) -> [String] {
            let heads = Array(weekdays.keys) + relative.compactMap { $0.words.count == 1 ? $0.words[0] : nil }
            for head in heads where t.count > head.count && t.hasPrefix(head) {
                let tail = String(t.dropFirst(head.count))
                for p in [tail, tail.hasPrefix("s") ? String(tail.dropFirst()) : tail] where parts.contains([p]) { return [head, p] }
            }
            return [t]
        }

        func date(_ words: String, day: Date, cal: Calendar) -> Date? {
            var rest = Self.tokens(words).flatMap(split)
            var offset: Int?
            // "el viernes por la mañana", "Freitag morgen": beside a weekday the word means the morning.
            if rest.contains(where: { weekdays[$0] != nil }) { removeParts(&rest) }
            for (phrase, n) in relative where !phrase.isEmpty {
                if let at = rest.indices.first(where: { rest[$0...].starts(with: phrase) }) {
                    guard offset == nil else { return nil }
                    offset = n
                    rest.removeSubrange(at..<(at + phrase.count))
                }
            }
            removeParts(&rest)
            var weekday: Int?, month: Int?, year: Int?
            var plain: [Int] = []
            var timed = false
            for t in rest {
                if let w = weekdays[t] {
                    guard weekday == nil else { return nil }
                    weekday = w
                } else if let m = months[t] {
                    guard month == nil else { return nil }
                    month = m
                } else if let (d, m) = SpokenDue.dayMonth(t) {
                    guard month == nil, plain.isEmpty else { return nil }
                    plain = [d]; month = m
                } else if SpokenDue.matches(SpokenDue.time, t) || SpokenDue.timeWords.contains(t) {
                    timed = true
                } else if let n = Self.ordinal(t) {
                    if n >= 2000, n < 2100 { guard year == nil else { return nil }; year = n } else { plain.append(n) }
                } else if !numbers.contains(t), !small.contains(t) {
                    return nil
                }
            }
            if let month {
                guard offset == nil, let d = plain.first, plain.count == 1 || timed else { return nil }
                return explicit(day: d, month: month, year: year, weekday: weekday, from: day, cal: cal)
            }
            guard year == nil else { return nil }
            let found: Date
            switch (offset, weekday) {
            case (let n?, nil): found = cal.date(byAdding: .day, value: n, to: day)!
            case (nil, let w?):
                let ahead = (w - cal.component(.weekday, from: day) + 7) % 7
                found = cal.date(byAdding: .day, value: ahead == 0 ? 7 : ahead, to: day)!
            default: return nil      // nothing, or both ("tomorrow Friday")
            }
            // "Friday 23": a number with no sign of being a time must be that day's own number.
            if !timed, let n = plain.first, plain.count > 1 || n != cal.component(.day, from: found) { return nil }
            return found
        }

        private func removeParts(_ rest: inout [String]) {
            for p in parts {
                while let at = rest.indices.first(where: { rest[$0...].starts(with: p) }) { rest.removeSubrange(at..<(at + p.count)) }
            }
        }

        /// "18", "18th", "1er" -> the number.
        private static func ordinal(_ t: String) -> Int? {
            let digits = t.prefix { $0.isNumber }
            guard !digits.isEmpty, ["", "st", "nd", "rd", "th", "er", "e"].contains(String(t.dropFirst(digits.count))) else { return nil }
            return Int(digits)
        }

        private func explicit(day d: Int, month: Int, year: Int?, weekday: Int?, from day: Date, cal: Calendar) -> Date? {
            let thisYear = cal.component(.year, from: day)
            for y in year.map({ [$0] }) ?? [thisYear, thisYear + 1] {
                let c = DateComponents(year: y, month: month, day: d)
                guard c.isValidDate(in: cal), let date = cal.date(from: c) else { continue }
                if year == nil, date < day { continue }
                // "Tuesday 19 January" must be a Tuesday, or one of the two was misheard.
                if let weekday, cal.component(.weekday, from: date) != weekday { return nil }
                return date
            }
            return nil
        }
    }

    private static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    /// "18.1." -> (18, 1)
    private static func dayMonth(_ t: String) -> (Int, Int)? {
        let ns = t as NSString
        guard let m = numericDate.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)),
              let d = Int(ns.substring(with: m.range(at: 1))), let mo = Int(ns.substring(with: m.range(at: 2))),
              (1...12).contains(mo) else { return nil }
        return (d, mo)
    }
}
