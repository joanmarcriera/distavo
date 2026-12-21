import XCTest
@testable import DistavoCore

/// "Show Me" on the speaker-colours step opens a transcript (docs/app-tour.md): which note, decided from the rows the
/// Notes window already lists. Pure; nothing is read from disk here.
final class TourTranscriptTargetTests: XCTestCase {

    /// A row; `days` = how many days before a fixed day the meeting was (so a smaller number is newer).
    private func row(_ base: String, days: Int, clean: Bool = true, segments: Bool = true, speakers: Int = 2,
                     variant: Bool = false) -> NoteEntry {
        let d = Date(timeIntervalSince1970: 1_800_000_000 - Double(days) * 86_400)
        return NoteEntry(base: base, notePath: URL(fileURLWithPath: "/tmp/\(base).md"), title: base, date: d, modified: d,
                         wordCount: 100, durationSeconds: nil, hasCleanTranscript: clean, hasSegments: segments,
                         speakerCount: speakers, namedSpeakers: 0, calendarTitle: nil, versionCount: 1, keyMoments: 0,
                         isVariant: variant)
    }

    func testAnEmptyLibraryHasNoTarget() {
        XCTAssertNil(TourTranscriptTarget.pick(rows: []))
    }

    func testNotesWithoutAnyTranscriptHaveNoTarget() {
        let rows = [row("a", days: 0, clean: false, segments: false), row("b", days: 1, clean: false, segments: false)]
        XCTAssertNil(TourTranscriptTarget.pick(rows: rows))
    }

    func testTheNewestNoteWithoutATranscriptIsPassedOverForAnOlderOne() {
        let rows = [row("new", days: 0, clean: false, segments: false), row("old", days: 3)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "old")
    }

    func testVariantsAreSkipped() {
        let rows = [row("a@two", days: 0, variant: true), row("a", days: 1)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "a")
        XCTAssertNil(TourTranscriptTarget.pick(rows: [row("a@two", days: 0, variant: true)]))
    }

    func testTheNewestIsUsedWhenAllHaveTheSameNumberOfSpeakers() {
        let rows = [row("a", days: 0, speakers: 1), row("b", days: 1, speakers: 1)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "a")
    }

    func testAnOlderNoteWithTwoSpeakersBeatsANewerSoloOneWithinTheNewestTen() {
        let rows = [row("solo", days: 0, speakers: 1), row("talk", days: 1, speakers: 2), row("talk2", days: 2, speakers: 3)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "talk")
    }

    func testTheTwoSpeakerPreferenceLooksAtTheNewestTenOnly() {
        var rows = (0..<10).map { row("solo\($0)", days: $0, speakers: 1) }
        rows.append(row("far", days: 20, speakers: 2))
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "solo0")
    }

    func testTheTenCountOnlyCandidatesWithATranscript() {
        // Ten newer notes have no transcript: they do not use up the ten.
        var rows = (0..<10).map { row("none\($0)", days: $0, clean: false, segments: false) }
        rows.append(row("solo", days: 11, speakers: 1))
        rows.append(row("talk", days: 12, speakers: 2))
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "talk")
    }

    func testOnlyAnUntimedSavedTranscriptStillCounts() {
        // `openTranscript` is available with a clean transcript alone, as in the Notes window.
        let rows = [row("a", days: 0, clean: true, segments: false)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "a")
    }

    func testRowsAreTakenInTheOrderGivenBecauseScanSortsThemNewestFirst() {
        let rows = [row("newest", days: 0, speakers: 2), row("older", days: 5, speakers: 2)]
        XCTAssertEqual(TourTranscriptTarget.pick(rows: rows), "newest")
    }

    func testTheHintIsOneShortPlainSentence() {
        XCTAssertEqual(TourTranscriptTarget.hint, "Right-click a speaker's name to name them.")
        XCTAssertEqual(TourTranscriptTarget.hintSeconds, 8)
    }
}
