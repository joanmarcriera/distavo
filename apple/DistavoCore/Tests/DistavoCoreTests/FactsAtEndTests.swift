import XCTest
@testable import DistavoCore

final class FactsAtEndTests: XCTestCase {

    private let note = """
    # Meeting notes

    ## Speakers
    **SPEAKER_00**: Nora

    ## Facts ledger
    - £900 | SPEAKER_01 | It was about £900 | interpreted
    - three shops | SPEAKER_00 | three shops | interpreted

    ## Executive summary
    The shops waste stock.

    ## Tasks
    - [ ] Send the order sheet

    """

    func testTheSummaryComesFirstAndNothingIsLost() {
        let moved = FactsAtEnd.move(in: note)
        XCTAssertEqual(moved, """
        # Meeting notes

        ## Speakers
        **SPEAKER_00**: Nora

        ## Executive summary
        The shops waste stock.

        ## Tasks
        - [ ] Send the order sheet

        ## Facts ledger
        - £900 | SPEAKER_01 | It was about £900 | interpreted
        - three shops | SPEAKER_00 | three shops | interpreted

        """)
        XCTAssertEqual(FactsAtEnd.move(in: moved), moved, "a second pass changes nothing")
    }

    func testANoteWithoutALedgerIsUntouched() {
        let classic = "# Notes\n\n## Summary\nShort.\n\n## Facts\nA section the meeting was about.\n"
        XCTAssertEqual(FactsAtEnd.move(in: classic), classic)
        XCTAssertEqual(FactsAtEnd.move(in: "## Facts ledger\n- a | b | c\n"), "## Facts ledger\n- a | b | c\n")
    }

    func testOnlyNewInstallsGetIt() throws {
        XCTAssertFalse(try JSONDecoder().decode(NotesConfig.self, from: Data("{}".utf8)).factsAtEnd)
        XCTAssertTrue(Config.recommendedForThisMac().notes.factsAtEnd)
    }
}
