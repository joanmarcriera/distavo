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
        for line in ["next Monday (after the meeting)", "tomorrow (before the meeting)", "on Thursday", "a call (before the meeting)",
                     "22 January (after the meeting)"] { XCTAssertEqual(resolve(line), line) }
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
}
