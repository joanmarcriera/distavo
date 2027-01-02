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

    func testSubHeadingsBoldHeadingsAndFences() {
        XCTAssertEqual(FactsAtEnd.move(in: "## Facts ledger\n### Money\n- a\n### Dates\n- b\n\n## Summary\nText"),
                       "## Summary\nText\n\n## Facts ledger\n### Money\n- a\n### Dates\n- b")
        XCTAssertEqual(FactsAtEnd.move(in: "## Facts ledger\n- a\n\n**Executive summary**\nText"), "**Executive summary**\nText\n\n## Facts ledger\n- a")
        for same in ["```\n## Facts ledger\n- a\n\n## Summary\n```", "## Facts ledger\n- a\n## Summary\nText\n## Facts ledger\n- b\n## Tasks"] {
            XCTAssertEqual(FactsAtEnd.move(in: same), same)
        }
    }

    func testBoldGroupsOfFactsMoveWithTheList() {
        let facts = "## Facts ledger\n**Money**\n- £900 | Nora | nine hundred | stated\n\n**Dates**\n- Friday | Nora | on Friday | stated"
        XCTAssertEqual(FactsAtEnd.move(in: facts + "\n\n## Executive summary\nText"), "## Executive summary\nText\n\n" + facts)
        let table = "**Action items**\n| Action | Owner | Deadline |\n|---|---|---|\n| Send | Nora | Friday |"
        XCTAssertEqual(FactsAtEnd.move(in: facts + "\n\n" + table), table + "\n\n" + facts)
    }
}
