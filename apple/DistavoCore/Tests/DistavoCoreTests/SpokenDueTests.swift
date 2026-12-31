import XCTest
@testable import DistavoCore

final class SpokenDueTests: XCTestCase {
    private let tz = TimeZone(identifier: "Europe/Madrid")!

    /// What `words` become for a recording on Wednesday 14 October 2026.
    private func due(_ words: String, _ language: String = "en", year: Int = 2026, month: Int = 10, day: Int = 14) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let date = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 23, minute: 30))!
        let head = "- [ ] Do it — owner: Ana; due: "
        let out = SpokenDue.resolve(note: head + words, recordingDate: date, timeZone: tz, languages: [language])
        XCTAssertTrue(out.hasPrefix(head))
        return String(out.dropFirst(head.count))
    }

    /// The very words gemma4:12b copied from the seven test meetings.
    func testDaysAsSpokenInSevenLanguages() {
        for (language, tomorrow, tuesday, friday) in [
            ("en", "tomorrow", "Tuesday", "by Friday"), ("ca", "demà", "dimarts", "abans de divendres"),
            ("es", "mañana", "el martes", "antes del viernes"), ("fr", "demain", "mardi", "avant vendredi"),
            ("de", "morgen", "Dienstag", "bis Freitag"), ("nl", "morgen", "dinsdag", "voor vrijdag"),
            ("nb", "i morgen", "på tirsdag", "innen fredag"), ("it", "domani", "martedì", "entro venerdì"),
            ("pt", "amanhã", "terça-feira", "até sexta-feira"),
        ] {
            XCTAssertEqual(due(tomorrow, language), "2026-10-15", "\(language) \(tomorrow)")
            XCTAssertEqual(due(tuesday, language), "2026-10-20", "\(language) \(tuesday)")
            XCTAssertEqual(due(friday, language), "2026-10-16", "\(language) \(friday)")
        }
    }

    func testClockTimesDoNotGetInTheWay() {
        XCTAssertEqual(due("jeudi à 10h", "fr"), "2026-10-15")
        XCTAssertEqual(due("donderdag om tien uur", "nl"), "2026-10-15")
        XCTAssertEqual(due("Mittwoch um 10 Uhr", "de"), "2026-10-21")
        XCTAssertEqual(due("torsdag klokken ti", "nb"), "2026-10-15")
        XCTAssertEqual(due("Friday at 14:30"), "2026-10-16")
    }

    func testDayAndMonthTakeTheNextYearWhenNeeded() {
        XCTAssertEqual(due("mardi 19 janvier", "fr", month: 12, day: 31), "2027-01-19")
        XCTAssertEqual(due("mandag 18.1.", "nb", month: 12, day: 31), "2027-01-18")
        XCTAssertEqual(due("19 de gener", "ca", month: 12, day: 31), "2027-01-19")
        XCTAssertEqual(due("November 3rd"), "2026-11-03")
        XCTAssertEqual(due("tomorrow", month: 12, day: 31), "2027-01-01")
    }

    /// In doubt the words stay: a false date is worse than none.
    func testDoubtLeavesTheWords() {
        for (words, language) in [
            ("next Friday", "en"), ("Friday week", "en"), ("Monday or Tuesday", "en"), ("not Friday", "en"), ("Friday 23", "en"),
            ("end of the quarter", "en"), ("in two weeks", "en"), ("every Friday", "en"), ("the day after tomorrow", "en"),
            ("volgende vrijdag", "nl"), ("overmorgen", "nl"), ("Freitag morgen", "de"), ("übermorgen", "de"),
            ("vendredi prochain", "fr"), ("lundi 19 janvier", "fr"), ("31 February", "en"), ("none", "en"), ("2026-11-02", "en"),
        ] { XCTAssertEqual(due(words, language), words) }
    }

    func testOnlyTaskLinesChangeAndASecondRunIsANoOp() {
        let (note, date) = ("""
        ## Timeline
        - due: Friday
        ## Tasks
        - [ ] Call the plumber tomorrow — owner: Sam; due: tomorrow
        ```
        - [ ] Sample — owner: X; due: Friday
        ```
        """, ISO8601DateFormatter().date(from: "2026-10-14T13:00:00Z")!)
        let once = SpokenDue.resolve(note: note, recordingDate: date, timeZone: tz, languages: [])
        XCTAssertEqual(once, note.replacingOccurrences(of: "due: tomorrow", with: "due: 2026-10-15"))
        XCTAssertEqual(SpokenDue.resolve(note: once, recordingDate: date, timeZone: tz, languages: []), once)
    }

    func testThePromptAsksForTheWordsOnlyWhenTheOptionIsOn() {
        func prompt(_ on: Bool, _ style: Prompt.Style, date: Date? = Date(timeIntervalSince1970: 1_790_000_000)) -> String {
            Prompt.build(transcript: "t", noteOwner: "M", userSpeaker: "u", style: style, meetingDate: date,
                         template: ActionItemsPrompt.effectiveTemplate(nil, style: style, enabled: true), spokenDays: on)
        }
        for style in [Prompt.Style.classic, .factsFirst] {
            XCTAssertTrue(prompt(true, style).contains(ActionItemsPrompt.spokenDueRule))
            XCTAssertFalse(prompt(true, style).contains("YYYY-MM-DD or none"))
            XCTAssertTrue(prompt(false, style).contains("due: <YYYY-MM-DD or none>"))
            XCTAssertFalse(prompt(false, style).contains(ActionItemsPrompt.spokenDueRule))
            XCTAssertFalse(prompt(true, style, date: nil).contains(ActionItemsPrompt.spokenDueRule), "no date to count from")
        }
    }

    func testRefinementsWriteTheDateFromTheMeetingsLanguage() {
        var config = Config()
        config.summarise.resolveRelativeDates = true
        let context = NoteContext(noteOwner: "M", userSpeaker: "u", meetingDate: ISO8601DateFormatter().date(from: "2026-10-14T13:00:00Z")!,
                                  promptStyle: .factsFirst)
        let transcript = "[SPEAKER_00]\nPrima, en ik stuur de foto's dinsdag naar de huisbaas. Dan bestel ik de onderdelen."
        let note = "## Tasks\n- [ ] Send the photos — owner: Bram; due: dinsdag"
        XCTAssertTrue(NoteRefinements.apply(summary: note, transcript: transcript, context: context, config: config, timeZone: tz)
            .text.hasSuffix("due: 2026-10-20"))
        config.summarise.resolveRelativeDates = false
        XCTAssertEqual(NoteRefinements.apply(summary: note, transcript: transcript, context: context, config: config, timeZone: tz).text, note)
    }
}
