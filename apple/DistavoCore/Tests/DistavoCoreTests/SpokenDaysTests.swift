import XCTest
@testable import DistavoCore

final class SpokenDaysTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/London")!

    /// Recorded on Tuesday 19 January 2027 unless said otherwise.
    private func resolve(_ note: String, _ languages: [String] = [], y: Int = 2027, m: Int = 1, d: Int = 19, h: Int = 10) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!
        return SpokenDays.resolve(note: note, recordingDate: date, timeZone: tz, languages: languages)
    }

    func testPastAndComingWeekdays() {
        XCTAssertEqual(resolve("- **Last Thursday (before the meeting)**: Harbor Street started."), "- **Thu 14 Jan 2027**: Harbor Street started.")
        XCTAssertEqual(resolve("before the coming Monday (after the meeting)"), "before Mon 25 Jan 2027")
        XCTAssertEqual(resolve("last Tuesday (before the meeting), coming Tuesday (after the meeting)"), "Tue 12 Jan 2027, Tue 26 Jan 2027")
        XCTAssertEqual(resolve("yesterday (before the meeting); tomorrow (after the meeting)"),
                       "yesterday (Mon 18 Jan 2027); tomorrow (Wed 20 Jan 2027)")
    }

    func testTheSpokenNameOfTheDay() {
        XCTAssertEqual(resolve("- **ayer (before the meeting)**, viernes (after the meeting)", ["es"]),
                       "- **ayer (Mon 18 Jan 2027)**, viernes (Fri 22 Jan 2027)")
        XCTAssertEqual(resolve("zaterdag (before the meeting)", ["nl"]), "zaterdag (Sat 16 Jan 2027)")
        XCTAssertEqual(resolve("zaterdag (before the meeting)"), "zaterdag (before the meeting)", "not a language of this meeting")
    }

    func testATaskGetsTheDateAlone() {
        XCTAssertEqual(resolve("- [ ] Send the invoice — owner: Nora; due: coming Friday (after the meeting)"),
                       "- [ ] Send the invoice — owner: Nora; due: 2027-01-22")
    }

    func testWhatIsInDoubtStays() {
        for line in ["next Monday (after the meeting)", "tomorrow (before the meeting)", "on Thursday", "a call (before the meeting)"] { XCTAssertEqual(resolve(line), line) }
    }

    func testAcrossTheYearAndTheClockChange() {
        XCTAssertEqual(resolve("last Friday (before the meeting)", y: 2027, m: 1, d: 1), "Fri 25 Dec 2026")
        XCTAssertEqual(resolve("coming Monday (after the meeting)", y: 2026, m: 10, d: 24, h: 23), "Mon 26 Oct 2026")
    }

    func testARefinedNoteHasOneDatePerDay() {
        var config = Config(); config.summarise.resolveRelativeDates = true
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let context = NoteContext(noteOwner: "M", userSpeaker: "u", meetingDate: cal.date(from: DateComponents(year: 2027, month: 1, day: 19, hour: 10))!,
                                  promptStyle: .factsFirst)
        let note = "## Action items\n| Action | Deadline |\n|---|---|\n| Send it | coming Friday (after the meeting) |\n\n## Tasks\n- [ ] Send it — owner: M; due: tomorrow (after the meeting)"
        XCTAssertEqual(NoteRefinements.apply(summary: note, transcript: "I'll send it on Friday.", context: context, config: config, timeZone: tz).text,
                       "## Action items\n| Action | Deadline |\n|---|---|\n| Send it | Fri 22 Jan 2027 |\n\n## Tasks\n- [ ] Send it — owner: M; due: 2027-01-20")
    }

    func testAPartOfTheDayAndTwoDays() {
        XCTAssertEqual(resolve("last Thursday morning (before the meeting)"), "Thu 14 Jan 2027 morning")
        XCTAssertEqual(resolve("the day after tomorrow (after the meeting), the day before yesterday (before the meeting)"),
                       "the day after tomorrow (Thu 21 Jan 2027), the day before yesterday (Sun 17 Jan 2027)")
        for (said, language) in [("pasado mañana", "es"), ("demà passat", "ca"), ("après-demain", "fr"), ("übermorgen", "de"), ("depois de amanhã", "pt")] {
            XCTAssertEqual(resolve("\(said) (after the meeting)", [language]), "\(said) (Thu 21 Jan 2027)")
        }
        for (said, language) in [("antes de ayer", "es"), ("abans d’ahir", "ca"), ("avant-hier", "fr"), ("l'altro ieri", "it")] {
            XCTAssertEqual(resolve("\(said) (before the meeting)", [language]), "\(said) (Sun 17 Jan 2027)")
        }
    }

    func testTheDueFieldIsADateAlone() {
        for said in ["by Friday (after the meeting)", "by coming Friday (after the meeting)", "Friday afternoon (after the meeting)"] {
            XCTAssertEqual(resolve("- [ ] Send it — owner: Nora; due: \(said)"), "- [ ] Send it — owner: Nora; due: 2027-01-22", said)
        }
        XCTAssertEqual(resolve("- [ ] Send it — owner: Nora; due: tomorrow morning (after the meeting)"), "- [ ] Send it — owner: Nora; due: 2027-01-20")
    }

    func testContradictionsAndOtherNextDaysStay() {
        for said in ["coming Thursday (before the meeting)", "last Thursday (after the meeting)", "a week on Friday (after the meeting)",
                     "- [ ] Send the agenda to the board on Thursday (before the meeting)"] { XCTAssertEqual(resolve(said), said) }
        XCTAssertEqual(resolve("el próximo viernes (after the meeting)", ["es"]), "el próximo viernes (after the meeting)")
        XCTAssertEqual(resolve("nächsten Freitag (after the meeting)", ["de"]), "nächsten Freitag (after the meeting)")
    }

    func testADateTheModelWroteLosesTheBracket() {
        XCTAssertEqual(resolve("due: 20 January (after the meeting), 2027-01-18 (before the meeting)"), "due: 20 January, 2027-01-18")
    }

    func testAQuoteInTheLedgerGetsNoDate() {
        let row = "- new fridge | Nora | yesterday (before the meeting) we delivered the new fridge | delivered yesterday (before the meeting)"
        XCTAssertEqual(resolve("## Facts ledger\n" + row),
                       "## Facts ledger\n- new fridge | Nora | yesterday we delivered the new fridge | delivered yesterday (Mon 18 Jan 2027)")
        let kept = LedgerVerifier.verify("## Facts ledger\n- order sheet | Nora | I'll send the order sheet by Friday (after the meeting) | stated",
                                         transcript: "[SPEAKER_00]\nI'll send the order sheet by Friday.")
        XCTAssertEqual(kept.removed, 0)
    }

    func testAPastDayInATaskIsNotTheComingOne() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: 2027, month: 1, day: 19, hour: 10))!
        func tasks(_ s: String) -> String { RelativeDates.resolve(note: s, recordingDate: date, timeZone: tz) }
        for line in ["- [ ] Chase the invoice sent last Thursday", "- [ ] Chase the invoice sent Thursday at noon (before the meeting)"] { XCTAssertEqual(tasks(line), line) }
        XCTAssertEqual(tasks("- [ ] Call the day after tomorrow"), "- [ ] Call the day after tomorrow (Thu 21 Jan 2027)")
    }

    private func applied(_ note: String, _ transcript: String = "Vale.") -> String {
        var config = Config(); config.summarise.resolveRelativeDates = true
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let context = NoteContext(noteOwner: "M", userSpeaker: "u", meetingDate: cal.date(from: DateComponents(year: 2027, month: 1, day: 19, hour: 10))!,
                                  promptStyle: .factsFirst)
        return NoteRefinements.apply(summary: note, transcript: transcript, context: context, config: config, timeZone: tz).text
    }

    func testAMorningBehindAWeekdayIsNotTomorrow() {
        XCTAssertEqual(resolve("el jueves por la mañana (after the meeting)", ["es"]), "el jueves por la mañana (Thu 21 Jan 2027)")
        XCTAssertEqual(resolve("Donnerstag Morgen (after the meeting)", ["de"]), "Donnerstag Morgen (Thu 21 Jan 2027)")
        XCTAssertEqual(resolve("donderdag morgen (after the meeting)", ["nl"]), "donderdag morgen (Thu 21 Jan 2027)")
        XCTAssertEqual(resolve("mañana (after the meeting), morgen (after the meeting)", ["es", "de"]), "mañana (Wed 20 Jan 2027), morgen (Wed 20 Jan 2027)")
        XCTAssertEqual(resolve("- [ ] Enviar — owner: M; due: el jueves por la mañana (after the meeting)", ["es"]).contains("21"), true)
    }

    func testAnotherWeekIsLeftAlone() {
        for (said, language) in [("next week, on Thursday", "en"), ("in two weeks, on Thursday", "en"), ("la semana que viene, el jueves", "es"),
                                 ("la setmana que ve, dijous", "ca"), ("nächste Woche Donnerstag", "de"), ("volgende week donderdag", "nl"),
                                 ("la semaine prochaine, jeudi", "fr"), ("la settimana prossima, giovedì", "it"), ("Stock count every Monday", "en")] {
            XCTAssertEqual(resolve("\(said) (after the meeting)", [language]), "\(said) (after the meeting)")
        }
        for same in ["two weeks ago on Thursday (before the meeting)", "Thursday (after the meeting) next week"] { XCTAssertEqual(resolve(same), same) }
        XCTAssertEqual(resolve("The weekly order closes. It goes out on Thursday (after the meeting)"), "The weekly order closes. It goes out on Thursday (Thu 21 Jan 2027)")
        XCTAssertFalse(applied("## Tasks\n- [ ] Send it — owner: M; due: next week, on Thursday (after the meeting)").contains("21"))
    }

    func testADeadlineBeforeTheMeetingInATaskListIsNotInThePast() {
        for line in ["| Send the agenda to the board | Nora | Thursday (before the meeting) | said | high |",
                     "- Nora: send the agenda Thursday (before the meeting)"] {
            XCTAssertFalse(applied("## Action items\n" + line).contains("14 Jan"), line)
        }
        XCTAssertTrue(applied("## Summary\nThe fridge came Thursday (before the meeting).").contains("14 Jan"))
    }

    func testAGroupInsideTheLedgerKeepsItsQuotes() {
        for group in ["### Dates", "**Dates**"] {
            let out = resolve("## Facts ledger\n\(group)\n- fridge | Nora | \"I'll bring it Friday (after the meeting)\" | stated\n\n## Summary\nComing.")
            XCTAssertTrue(out.contains("\"I'll bring it Friday\""), out)
        }
    }

    func testADayWrittenInEnglishIsNotMissingFromASpanishQuote() {
        let talk = "[SPEAKER_00]\n" + String(repeating: "Hablamos de la tienda y de los pedidos del mes. ", count: 4) + "El jueves entregamos la nevera. I said Friday."
        func flagged(_ row: String) -> Int { LedgerVerifier.verify("## Facts ledger\n" + row, transcript: talk).flagged }
        XCTAssertEqual(flagged("- entrega last Thursday (before the meeting) | Nora | \"el jueves entregamos la nevera\" | stated"), 0)
        XCTAssertEqual(flagged("- delivery last Thursday (before the meeting) | Nora | \"I said Friday\" | stated"), 1)
    }
}
