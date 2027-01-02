import Foundation

/// "Harbor Street started on Thursday": which Thursday? Measured with gemma4:12b (2 Jan 2027, docs/spoken-days.md): the model
/// tells what already happened from what is still to come, but picks the wrong week when it writes the date itself, with
/// a calendar in the prompt as well. So the prompt asks only for that distinction, in fixed words (`promptRule`), and
/// this pass writes the date:
///   "last Thursday (before the meeting)" -> "Thu 14 Jan 2027"; "viernes (after the meeting)" -> "viernes (Fri 22 Jan 2027)".
/// Nothing but a day followed by that bracket is touched. Pure: no I/O, no clock.
enum SpokenDays {
    static let promptRule = """

    - Spoken days: never turn a weekday, "yesterday" or "tomorrow" into a date yourself; the app does it afterwards. Decide only whether the thing had already happened at the meeting or was still to come, and write the day in English, in every section and whatever language was spoken, in one of these forms (only the exact words you quote from the meeting stay as they were said):
      - already happened: "last Thursday (before the meeting)", "yesterday (before the meeting)"
      - a plan, a promise or a deadline: "coming Thursday (after the meeting)", "tomorrow (after the meeting)"
    """

    private enum Day { case weekday(Int), offset(Int) }

    /// "-2" and "+2" have no name in the system's English, and its other names are not the only ones people use.
    private static let twoDays: [(Int, [String])] = [
        (2, ["the day after tomorrow", "day after tomorrow", "demà passat", "pasado mañana", "après-demain", "übermorgen", "overmorgen",
             "dopodomani", "depois de amanhã"]),
        (-2, ["the day before yesterday", "day before yesterday", "abans d'ahir", "abans-d'ahir", "antes de ayer", "anteayer", "avant-hier",
              "vorgestern", "eergisteren", "l'altro ieri", "altro ieri", "anteontem"]),
    ]
    /// "next Monday" and its like can mean two days: left as they are.
    private static let next = #"(?<!\b(?:next|week on|próximo|proximo|próxima|proxima|proper|propera|nächsten|nächster|nächste|volgende|prossimo|prossima) )"#

    /// "Thursday morning" in the languages the app reads; "mañana" and "Morgen" behind a weekday are this, not tomorrow.
    private static let part = #"(?:morning|afternoon|evening|night|noon|lunchtime|(?:por|a|de) la (?:mañana|tarde|noche)|al matí|a la tarda|al vespre"#
        + #"|matin|après-midi|soir|früh|morgen|vormittag|mittag|nachmittag|abend|ochtend|middag|avond|mattina|pomeriggio|sera|de manhã|à tarde|à noite)"#
    /// Words that move the day to another week, or repeat it: "next week, on Thursday", "two weeks ago on Thursday", "every Monday".
    private static let otherWeek = #"\b(?:weeks?|fortnight|ago|every|each|setman(?:a|es)|cada|semanas?|semaines?|chaque|wochen?|jede[nrs]?|week|weken|elke|iedere|settiman[ae]|ogni|todas? as|tots els|todos los|tous les)\b"#

    /// The clause around the phrase speaks of another week.
    private static func movesTheWeek(_ raw: String, _ phrase: Range<String.Index>) -> Bool {
        let stop = CharacterSet(charactersIn: ".;|:!?()")
        let before = raw[..<phrase.lowerBound].components(separatedBy: stop).last ?? ""
        let after = raw[phrase.upperBound...].components(separatedBy: stop).first ?? ""
        // Behind the day only what belongs to it: "Thursday (after the meeting) next week", not "..., then a busy week".
        return before.range(of: otherWeek, options: [.regularExpression, .caseInsensitive]) != nil
            || after.range(of: #"^,?(?: \p{L}+){0,3}? "# + otherWeek, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `text` without the bracket the prompt asks for.
    static func withoutSide(_ text: String) -> String {
        text.replacingOccurrences(of: #"\s*\((?:before|after) the meeting\)"#, with: "", options: [.regularExpression, .caseInsensitive])
    }

    private static let englishDay = #"\b(?:(?:mon|tues|wednes|thurs|fri|satur|sun)day|yesterday|tomorrow)\b"#

    static func hasEnglishDay(_ text: String) -> Bool { text.range(of: englishDay, options: [.regularExpression, .caseInsensitive]) != nil }

    /// `text` without "last Thursday (before the meeting)" and its like.
    static func withoutDay(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?:\b(?:last|coming) )?"# + englishDay + #"(?: \p{L}+)? \((?:before|after) the meeting\)"#, with: "",
                                  options: [.regularExpression, .caseInsensitive])
    }

    /// `languages`: the meeting's and the note's; the model sometimes keeps the spoken name of the day. English always counts.
    static func resolve(note: String, recordingDate: Date, timeZone: TimeZone, languages: [String]) -> String {
        guard note.range(of: " the meeting)", options: .caseInsensitive) != nil else { return note }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let today = cal.startOfDay(for: recordingDate)
        let names = dayNames(languages.filter { !$0.isEmpty && $0 != "auto" } + ["en"], cal)
        let any = names.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        guard let phrase = try? NSRegularExpression(
            pattern: next + #"\b(?:(?:the )?(last|coming) )?("# + any
                + ")( " + part + #")? \((before|after) the meeting\)"#,
            options: [.caseInsensitive]) else { return note }

        func resolved(_ raw: String, task: Bool) -> String {
            var out = raw
            for m in phrase.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).reversed() {
                func group(_ n: Int) -> String? { Range(m.range(at: n), in: raw).map { raw[$0].lowercased() } }
                guard let all = Range(m.range, in: raw), let word = Range(m.range(at: 2), in: raw),
                      let day = names[raw[word].lowercased()] else { continue }
                let before = group(4) == "before", which = group(1), part = Range(m.range(at: 3), in: raw).map { String(raw[$0]) } ?? ""
                // "coming Thursday (before the meeting)" contradicts itself.
                if let which, (which == "last") != before { continue }
                // "Send it on Thursday (before the meeting)" in a task may well be another meeting, still to come.
                if before, which == nil, case .weekday = day, task { continue }
                if case .weekday = day, movesTheWeek(raw, all) { continue }
                guard let date = date(day, before: before, today: today, cal: cal) else { continue }
                // The due field is read by machines (`ActionItems`): the date alone, when nothing else is said there.
                if let due = raw.range(of: #"^\s*[-*] \[[ xX]\] .*\bdue:\s*"#, options: .regularExpression), due.upperBound <= all.lowerBound,
                   raw[due.upperBound..<all.lowerBound].range(of: #"^(?:(?:by|before|on|until|latest) )*$"#, options: [.regularExpression, .caseInsensitive]) != nil,
                   raw[all.upperBound...].allSatisfy({ $0 == " " || $0 == "." }) {
                    return String(raw[..<due.upperBound]) + SpokenDue.iso(date, cal)
                }
                out.replaceSubrange(all, with: which != nil ? RelativeDates.full(date, cal) + part
                    : "\(raw[word])\(part) (\(RelativeDates.full(date, cal)))")
            }
            return out
        }

        let lines = note.components(separatedBy: "\n")
        let ledger = lines.firstIndex(where: LedgerVerifier.isLedgerHeading).map { $0..<(FactsAtEnd.end(of: $0, in: lines) ?? lines.count) }
        var inFence = false, inTasks = false
        return lines.enumerated().map { i, raw in
            if raw.trimmingCharacters(in: .whitespaces).hasPrefix("```") { inFence.toggle(); return raw }
            if inFence { return raw }
            if RelativeDates.isHeading(raw) {
                inTasks = RelativeDates.isTaskHeading(raw.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces).lowercased())
            }
            let task = inTasks || isTask(raw)
            // A ledger row is fact | who | quote | ...: the quote is what was said, so the bracket goes and no date comes.
            var fields = raw.components(separatedBy: "|")
            let quote = raw.trimmingCharacters(in: .whitespaces).hasPrefix("|") ? 3 : 2
            guard ledger?.contains(i) == true, fields.count > quote else { return resolved(raw, task: task) }
            for i in fields.indices { fields[i] = i == quote ? withoutSide(fields[i]) : resolved(fields[i], task: false) }
            return fields.joined(separator: "|")
        }.joined(separator: "\n")
            // The model now and then writes a date after all; the bracket behind it says nothing more.
            .replacingOccurrences(of: #"(\b\d{1,2}(?:st|nd|rd|th)? \p{L}{3,}(?: \d{4})?|\b\d{4}-\d{2}-\d{2}) \((?:before|after) the meeting\)"#,
                                  with: "$1", options: .regularExpression)
    }

    private static func isTask(_ line: String) -> Bool {
        line.range(of: #"^\s*[-*] \[[ xX]\] "#, options: .regularExpression) != nil
    }

    private static func date(_ day: Day, before: Bool, today: Date, cal: Calendar) -> Date? {
        switch day {
        case .offset(let n):
            // "tomorrow (before the meeting)" contradicts itself.
            return (n < 0) == before ? cal.date(byAdding: .day, value: n, to: today) : nil
        case .weekday(let target):
            let now = cal.component(.weekday, from: today)
            let away = before ? (now - target + 7) % 7 : (target - now + 7) % 7
            return cal.date(byAdding: .day, value: (before ? -1 : 1) * (away == 0 ? 7 : away), to: today)
        }
    }

    /// Lower-case names from the system's locale data, as in `SpokenDue`.
    private static func dayNames(_ languages: [String], _ cal: Calendar) -> [String: Day] {
        var names: [String: Day] = [:]
        for (n, said) in twoDays { for name in said { names[name] = .offset(n); names[name.replacingOccurrences(of: "'", with: "’")] = .offset(n) } }
        for language in languages {
            let f = DateFormatter()
            f.calendar = cal
            f.locale = Locale(identifier: language)
            for symbols in [f.weekdaySymbols, f.standaloneWeekdaySymbols] {
                for (i, name) in (symbols ?? []).enumerated() { names[name.lowercased()] = names[name.lowercased()] ?? .weekday(i + 1) }
            }
            let r = RelativeDateTimeFormatter()
            r.locale = f.locale
            r.dateTimeStyle = .named
            for n in [-1, 1] {
                let said = r.localizedString(from: DateComponents(day: n)).lowercased()
                if said.rangeOfCharacter(from: .decimalDigits) == nil { names[said] = names[said] ?? .offset(n) }
            }
        }
        return names
    }
}
