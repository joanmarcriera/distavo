import Foundation

/// "Harbor Street started on Thursday": which Thursday? Measured with gemma4:12b (2 Jan 2027, docs/spoken-days.md): the model
/// tells what already happened from what is still to come, but picks the wrong week when it writes the date itself, with
/// a calendar in the prompt as well. So the prompt asks only for that distinction, in fixed words (`promptRule`), and
/// this pass writes the date:
///   "last Thursday (before the meeting)" -> "Thu 14 Jan 2027"; "viernes (after the meeting)" -> "viernes (Fri 22 Jan 2027)".
/// Nothing but a day followed by that bracket is touched. Pure: no I/O, no clock.
enum SpokenDays {
    static let promptRule = """

    - Spoken days: never turn a weekday, "yesterday" or "tomorrow" into a date yourself; the app does it afterwards. Decide only whether the thing had already happened at the meeting or was still to come, and write the day in English, in every section and whatever language was spoken, in one of these forms:
      - already happened: "last Thursday (before the meeting)", "yesterday (before the meeting)"
      - a plan, a promise or a deadline: "coming Thursday (after the meeting)", "tomorrow (after the meeting)"
    """

    private enum Day { case weekday(Int), offset(Int) }

    /// `languages`: the meeting's and the note's; the model sometimes keeps the spoken name of the day. English always counts.
    static func resolve(note: String, recordingDate: Date, timeZone: TimeZone, languages: [String]) -> String {
        guard note.range(of: " the meeting)", options: .caseInsensitive) != nil else { return note }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let today = cal.startOfDay(for: recordingDate)
        let names = dayNames(languages.filter { !$0.isEmpty && $0 != "auto" } + ["en"], cal)
        let any = names.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        // "next Monday" can mean two days: left as it is.
        guard let phrase = try? NSRegularExpression(
            pattern: #"(?<!next )\b((?:the )?(?:last|coming) )?("# + any + #") \((before|after) the meeting\)"#,
            options: [.caseInsensitive]) else { return note }
        return note.components(separatedBy: "\n").map { raw in
            var out = raw
            for m in phrase.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)).reversed() {
                guard let all = Range(m.range, in: raw), let word = Range(m.range(at: 2), in: raw),
                      let side = Range(m.range(at: 3), in: raw), let day = names[raw[word].lowercased()],
                      let date = date(day, before: raw[side].lowercased() == "before", today: today, cal: cal) else { continue }
                let isDue = raw[..<all.lowerBound].range(of: #"^\s*[-*] \[[ xX]\] .*\bdue:\s*$"#, options: .regularExpression) != nil
                let text = isDue ? SpokenDue.iso(date, cal)
                    : m.range(at: 1).location != NSNotFound ? RelativeDates.full(date, cal)
                    : "\(raw[word]) (\(RelativeDates.full(date, cal)))"
                out.replaceSubrange(all, with: text)
            }
            return out
        }.joined(separator: "\n")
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
