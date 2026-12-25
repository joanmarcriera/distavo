// LiveTranscriptSearchTests - "find" in the Live Assist panel: what matches, in which order, what is highlighted,
// how next/previous move, and which rows a jump to an older line shows.
import XCTest
@testable import DistavoCore

final class LiveTranscriptSearchTests: XCTestCase {
    private func line(_ start: Double, _ text: String, _ side: LiveSide = .them, end: Double? = nil) -> LiveTranscriptLine {
        LiveTranscriptLine(start: start, end: end ?? start + 1, text: text, side: side)
    }

    private func find(_ q: String, _ lines: [LiveTranscriptLine], named: Bool = true) -> LiveSearchResults {
        LiveTranscriptSearch.search(q, lines: lines, named: { _ in named })
    }

    private func starts(_ r: LiveSearchResults) -> [Double] { r.hits.map(\.start) }

    /// The highlighted pieces of one line's text.
    private func marked(_ r: LiveSearchResults, _ l: LiveTranscriptLine) -> [String] {
        LiveTranscriptSearch.segments(l.text, words: r.marks[l.rowID]?.words ?? []).filter(\.isMatch).map(\.text)
    }

    // MARK: matching

    func testCaseAndDiacriticsAreFolded() {
        let lines = [line(1, "La Reunió és demà"), line(2, "PRESUPUESTO próximo")]
        XCTAssertEqual(starts(find("reunio", lines)), [1])
        XCTAssertEqual(starts(find("DEMÀ", lines)), [1])
        XCTAssertEqual(starts(find("próximo", lines)), [2])
        XCTAssertEqual(starts(find("proximo", lines)), [2])
    }

    func testTheLastWordIsAPrefixAndTheOthersAreWholeWords() {
        let lines = [line(1, "the pricing model"), line(2, "there is a price list")]
        XCTAssertEqual(starts(find("pric", lines)), [2, 1])
        XCTAssertEqual(starts(find("price li", lines)), [2])
        XCTAssertEqual(starts(find("pric list", lines)), [], "an earlier word is not a prefix")
        XCTAssertEqual(starts(find("list price", lines)), [], "order matters")
        XCTAssertEqual(starts(find("price a", lines)), [], "words must be consecutive")
        XCTAssertEqual(starts(find("ricing", lines)), [], "a prefix, not a substring")
    }

    func testAnEmptyOrPunctuationOnlyQueryFindsNothing() {
        let lines = [line(1, "hello there")]
        for q in ["", "   ", "...", "-"] {
            XCTAssertTrue(find(q, lines).hits.isEmpty, q)
            XCTAssertTrue(find(q, lines).marks.isEmpty, q)
        }
    }

    func testPunctuationAndApostrophesSeparateWords() {
        let lines = [line(1, "We don\u{2019}t charge l'IVA, right?")]
        XCTAssertEqual(starts(find("don't", lines)), [1])
        XCTAssertEqual(starts(find("l'iva right", lines)), [1])
    }

    func testResultsAreNewestFirstAndOnePerLine() {
        let lines = [line(10, "price price price"), line(20, "no"), line(30, "the price")]
        XCTAssertEqual(starts(find("price", lines)), [30, 10])
        XCTAssertEqual(find("price", lines).hits.map(\.id), [lines[2].rowID, lines[0].rowID])
    }

    func testEveryOccurrenceInALineIsHighlighted() {
        let l = line(1, "price, then the Price again")
        XCTAssertEqual(marked(find("price", [l]), l), ["price", "Price"])
    }

    func testAPhraseIsHighlightedAsOnePieceWithItsPunctuation() {
        let l = line(1, "so, the price, list is out")
        XCTAssertEqual(marked(find("price li", [l]), l), ["price, list"])
    }

    func testAPrefixHighlightsTheWholeWord() {
        let l = line(1, "Our pricing is fixed")
        XCTAssertEqual(marked(find("pric", [l]), l), ["pricing"])
    }

    func testSegmentsAlwaysRebuildTheText() {
        for text in ["hello", "  spaced  out  ", "a-b c\u{2019}d", "no words: ...", "e\u{301}clair"] {
            let pieces = LiveTranscriptSearch.segments(text, words: [0, 1])
            XCTAssertEqual(pieces.map(\.text).joined(), text)
        }
    }

    // MARK: speaker word

    func testTheShownSpeakerWordIsSearchedAsAWholeWord() {
        let lines = [line(1, "hello", .me), line(2, "the theory", .them), line(3, "nothing here", .them)]
        XCTAssertEqual(starts(find("them", lines)), [3, 2])
        XCTAssertEqual(starts(find("me", lines)), [1])
        XCTAssertEqual(starts(find("them nothing", lines)), [3])
        // "the" must not hit every line of the other side just because their word starts with it.
        XCTAssertEqual(starts(find("the", lines)), [2])
        XCTAssertEqual(starts(find("th", lines)), [2])
    }

    func testAMatchOnTheSpeakerWordSaysSo() {
        let l = line(1, "hello", .them)
        XCTAssertEqual(find("them", [l]).marks[l.rowID], LiveSearchMark(who: true, words: []))
        XCTAssertEqual(find("them hel", [l]).marks[l.rowID], LiveSearchMark(who: true, words: [0]))
        XCTAssertEqual(find("hello", [l]).marks[l.rowID], LiveSearchMark(who: false, words: [0]))
    }

    func testALineWithoutAShownNameHasNoSpeakerWord() {
        let lines = [line(1, "hello", .me), line(2, "hi", .them)]
        XCTAssertTrue(find("me", lines, named: false).hits.isEmpty)
        XCTAssertTrue(find("them", lines, named: false).hits.isEmpty)
    }

    func testTheShownWordsAreThePanelsWords() {
        XCTAssertEqual(LiveSpeakerWord.word(.me, named: true), "me")
        XCTAssertEqual(LiveSpeakerWord.word(.them, named: true), "them")
        XCTAssertEqual(LiveSpeakerWord.word(.unknown, named: true), "?")
        XCTAssertEqual(LiveSpeakerWord.word(.them, named: false), "")
    }

    // MARK: across lines

    func testAPhraseRunsOnIntoTheNextLineOfTheSameSide() {
        let lines = [line(10, "we will send the price", .them, end: 14),
                     line(12, "mm hm", .me, end: 12.5),
                     line(15, "list on Friday", .them, end: 17)]
        let r = find("price list", lines)
        XCTAssertEqual(r.hits.map(\.id), [lines[0].rowID], "reported where it starts")
        XCTAssertEqual(marked(r, lines[0]), ["price"])
        XCTAssertEqual(marked(r, lines[2]), ["list"])
        XCTAssertNil(r.marks[lines[1].rowID])
    }

    func testAPhraseDoesNotRunAcrossAPause() {
        let lines = [line(10, "the price", end: 11), line(60, "list on Friday")]
        XCTAssertTrue(find("price list", lines).hits.isEmpty)
    }

    func testAPhraseDoesNotRunIntoTheOtherSide() {
        let lines = [line(10, "the price", .them, end: 11), line(11, "list on Friday", .me)]
        XCTAssertTrue(find("price list", lines).hits.isEmpty)
    }

    // MARK: next / previous

    func testSteppingGoesNewestFirstAndWraps() {
        let r = find("x", [line(1, "x"), line(2, "x"), line(3, "x")])
        let newest = LiveTranscriptSearch.step(r.hits, from: nil, by: 1)
        XCTAssertEqual(newest?.start, 3)
        XCTAssertEqual(LiveTranscriptSearch.step(r.hits, from: nil, by: -1)?.start, 3)
        let older = LiveTranscriptSearch.step(r.hits, from: newest, by: 1)
        XCTAssertEqual(older?.start, 2)
        XCTAssertEqual(LiveTranscriptSearch.step(r.hits, from: older, by: -1)?.start, 3)
        XCTAssertEqual(LiveTranscriptSearch.step(r.hits, from: newest, by: -1)?.start, 1, "wraps")
        XCTAssertNil(LiveTranscriptSearch.step([], from: newest, by: 1))
    }

    func testSteppingFromAHitThatIsGoneUsesTheNearestOne() {
        let gone = find("x", [line(8, "x")]).hits[0]
        let r = find("x", [line(1, "x"), line(9, "x"), line(30, "x")])
        XCTAssertEqual(LiveTranscriptSearch.step(r.hits, from: gone, by: 1)?.start, 9)
    }

    func testTheCounterKeepsItsHitWhenNewOnesArrive() {
        let old = [line(1, "x"), line(2, "x")]
        let current = find("x", old).hits[1]   // the line at 1: "2 of 2"
        XCTAssertEqual(LiveTranscriptSearch.counter(find("x", old).hits, current: current), "2 of 2 \u{00B7} 00:01")
        let more = find("x", old + [line(70, "x")]).hits
        XCTAssertEqual(LiveTranscriptSearch.counter(more, current: current), "3 of 3 \u{00B7} 00:01")
        XCTAssertEqual(LiveTranscriptSearch.counter(more, current: nil), "3 found")
        XCTAssertEqual(LiveTranscriptSearch.counter([], current: nil), "No matches")
        XCTAssertEqual(LiveTranscriptSearch.counter([], current: current), "No matches")
    }

    // MARK: the rows around a jump

    private func lines(_ n: Int) -> [LiveTranscriptLine] { (0..<n).map { line(Double($0 * 10), "line \($0)") } }

    private func texts(_ items: [LiveRoomMode.Item]) -> [String] {
        items.map {
            switch $0 {
            case .line(let l, _): return l.text
            case .meeting: return "meeting"
            case .mode: return "mode"
            }
        }
    }

    func testAJumpShowsTheLineWithItsNeighbours() {
        let all = lines(1_000)
        let items = LiveTranscriptSearch.excerpt(around: all[100].rowID, at: all[100].start, lines: all,
                                                 room: LiveRoomMode(), day: nil, radius: 3)
        XCTAssertEqual(texts(items), (97...103).map { "line \($0)" })
    }

    func testAJumpNearTheEndsIsClipped() {
        let all = lines(10)
        func around(_ i: Int) -> [String] {
            texts(LiveTranscriptSearch.excerpt(around: all[i].rowID, at: all[i].start, lines: all,
                                               room: LiveRoomMode(), day: nil, radius: 3))
        }
        XCTAssertEqual(around(1), (0...4).map { "line \($0)" })
        XCTAssertEqual(around(9), (6...9).map { "line \($0)" })
    }

    func testAJumpToALineThatIsGoneShowsItsNeighbourhood() {
        let all = lines(20)
        let items = LiveTranscriptSearch.excerpt(around: "them-101.0", at: 101, lines: all,
                                                 room: LiveRoomMode(), day: nil, radius: 1)
        XCTAssertEqual(texts(items), ["line 9", "line 10", "line 11"])
        XCTAssertTrue(LiveTranscriptSearch.excerpt(around: "them-1.0", at: 1, lines: [], room: LiveRoomMode(),
                                                   day: nil, radius: 1).isEmpty)
    }

    /// `LiveDayTimeline.rows` puts the last divider at the bottom when it has no text after it in what it was
    /// given; for a window in the middle of the log that would be a false "New meeting".
    func testAWindowInTheMiddleOfTheDayHasNoFalseTrailingMeetingDivider() {
        let all = lines(40)
        var day = LiveDayTimeline(startedAt: Date(timeIntervalSince1970: 0))
        day.meetingChanged(at: 305, source: .mark)   // between line 30 and 31
        func around(_ i: Int) -> [String] {
            texts(LiveTranscriptSearch.excerpt(around: all[i].rowID, at: all[i].start, lines: all,
                                               room: LiveRoomMode(), day: day, radius: 1))
        }
        XCTAssertEqual(around(10), ["line 9", "line 10", "line 11"])
        XCTAssertEqual(around(31), ["line 30", "meeting", "line 31", "line 32"])
    }

    /// The same for the one-room divider of `LiveRoomMode.items`.
    func testAWindowInTheMiddleHasNoFalseTrailingModeDivider() {
        var all: [LiveTranscriptLine] = []
        var room = LiveRoomMode()
        for i in 0..<10 { all.append(line(Double(i * 10), "line \(i)", .me)) }
        let call = line(100, "the other side speaks", .them, end: 102)
        room.observe([call], now: 102, shownStart: 90, shownEnd: 91, lines: all + [call])
        all.append(call)
        XCTAssertFalse(room.isRoom)
        let middle = LiveTranscriptSearch.excerpt(around: all[3].rowID, at: all[3].start, lines: all,
                                                  room: room, day: nil, radius: 1)
        XCTAssertEqual(texts(middle), ["line 2", "line 3", "line 4"])
        XCTAssertEqual(middle.map { if case .line(_, let named) = $0 { return named } else { return true } },
                       [false, false, false], "room lines stay unnamed in a jump")
        // Where the window reaches the change, the divider stands between the two stretches as in the panel.
        let edge = LiveTranscriptSearch.excerpt(around: all[9].rowID, at: all[9].start, lines: all,
                                                room: room, day: nil, radius: 1)
        XCTAssertEqual(texts(edge), ["line 8", "line 9", "mode", "the other side speaks"])
    }

    // MARK: size

    /// The log's own ceiling: a search reruns on every update while a query is typed.
    func testAFullLogIsSearchedQuickly() {
        let all = (0..<50_000).map {
            line(Double($0 * 2), "we agreed the delivery date and the reuni\u{F3} about pricing number \($0)",
                 $0 % 2 == 0 ? .me : .them)
        }
        let started = Date()
        let r = find("pricing number 4999", all)
        XCTAssertEqual(r.hits.count, 11)
        let seconds = Date().timeIntervalSince(started)
        print("LiveTranscriptSearch over 50 000 lines: \(seconds) s")
        XCTAssertLessThan(seconds, 5)
    }
}
