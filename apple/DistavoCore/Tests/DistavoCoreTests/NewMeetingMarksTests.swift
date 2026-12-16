import XCTest
@testable import DistavoCore

/// "Mark New Meeting" while recording (`NewMeetingMarks`, `SplitPlan`): the marks list, which marks survive
/// at Stop, where each cut falls and what the parts are called. Every number here is invented.
final class NewMeetingMarksTests: XCTestCase {

    private func marks(_ t: [Double]) -> NewMeetingMarks {
        var m = NewMeetingMarks()
        for x in t { XCTAssertTrue(m.add(at: x)) }
        return m
    }

    // MARK: The list

    func testAddRemoveAndCount() {
        var m = NewMeetingMarks()
        XCTAssertEqual(m.count, 0)
        XCTAssertTrue(m.add(at: 100))
        XCTAssertTrue(m.add(at: 700.5))
        XCTAssertEqual(m.times, [100, 700.5])
        XCTAssertEqual(m.removeLast(), 700.5)
        XCTAssertEqual(m.times, [100])
        XCTAssertEqual(m.removeLast(), 100)
        XCTAssertNil(m.removeLast(), "nothing left to remove")
    }

    func testADoublePressIsOneMark() {
        var m = NewMeetingMarks()
        XCTAssertTrue(m.add(at: 100))
        XCTAssertFalse(m.add(at: 101.5), "within two seconds of the previous mark")
        XCTAssertTrue(m.add(at: 102))
        XCTAssertEqual(m.times, [100, 102])
    }

    func testRefusesNonsenseTimes() {
        var m = marks([100])
        XCTAssertFalse(m.add(at: .nan))
        XCTAssertFalse(m.add(at: .infinity))
        XCTAssertFalse(m.add(at: -3))
        XCTAssertFalse(m.add(at: 50), "earlier than the last mark: the clock only runs forward")
        XCTAssertEqual(m.times, [100])
    }

    func testAtMostMaxMarks() {
        var m = NewMeetingMarks()
        for i in 0..<(NewMeetingMarks.maxMarks + 5) { m.add(at: Double(i) * 60) }
        XCTAssertEqual(m.count, NewMeetingMarks.maxMarks)
    }

    // MARK: Which marks survive at Stop

    func testKeepsAMarkInTheMiddle() {
        let p = marks([1800]).plan(duration: 3600)
        XCTAssertEqual(p.cuts, [1800])
        XCTAssertEqual(p.partCount, 2)
        XCTAssertTrue(p.dropped.isEmpty)
    }

    func testSeveralMarksGiveSeveralParts() {
        let p = marks([600, 1500, 2400]).plan(duration: 3000)
        XCTAssertEqual(p.cuts, [600, 1500, 2400])
        XCTAssertEqual(p.partCount, 4)
        XCTAssertEqual((0..<4).map(p.partStart), [0, 600, 1500, 2400])
    }

    func testDropsAMarkThatLeavesAShortFirstPart() {
        let p = marks([29]).plan(duration: 3600)
        XCTAssertEqual(p.cuts, [])
        XCTAssertEqual(p.dropped, [.init(time: 29)])
        XCTAssertEqual(marks([30]).plan(duration: 3600).cuts, [30], "30 s exactly is long enough")
    }

    func testDropsAMarkThatLeavesAShortLastPart() {
        let p = marks([3571]).plan(duration: 3600)
        XCTAssertEqual(p.cuts, [])
        XCTAssertEqual(p.dropped, [.init(time: 3571)])
    }

    func testDropsTheSecondOfTwoMarksCloseTogether() {
        let p = marks([1000, 1020, 2000]).plan(duration: 3000)
        XCTAssertEqual(p.cuts, [1000, 2000], "the mark that would make a 20 s part is dropped, the earlier stays")
        XCTAssertEqual(p.dropped, [.init(time: 1020)])
    }

    func testAMarkWithAShortTailIsDroppedAndTheEarlierMarkStays() {
        // 140 leaves 20 s at the end: dropped; 100 leaves 60 s and a 100 s first part: kept.
        let p = marks([100, 140]).plan(duration: 160)
        XCTAssertEqual(p.cuts, [100])
        XCTAssertEqual(p.dropped.map(\.time), [140])
    }

    func testAMarkPastTheEndOfTheRecordingIsDropped() {
        let p = marks([100, 5000]).plan(duration: 3600)
        XCTAssertEqual(p.cuts, [100])
        XCTAssertEqual(p.dropped, [.init(time: 5000)])
    }

    func testNoMarksIsNoPlan() {
        let p = NewMeetingMarks().plan(duration: 3600)
        XCTAssertEqual(p.cuts, [])
        XCTAssertEqual(p.partCount, 1)
    }

    // MARK: Where the cut falls

    /// One sample per second; the level of second `i` (covering i to i+1 seconds) from `level`.
    private func samples(_ n: Int, _ level: (Int) -> Float) -> [TwoMeetingsSplit.Sample] {
        (0..<n).map { .init(seconds: 1, mic: level($0), system: 0) }
    }

    func testTheCutMovesToAClearlyQuietSecondNearTheMark() {
        // Talk at 0.04 everywhere except second 1003 (0.001): the owner pressed at 1000.
        let s = samples(2000) { $0 == 1003 ? 0.001 : 0.04 }
        let p = marks([1000]).plan(duration: 2000, samples: s)
        XCTAssertEqual(p.cuts, [1003.5], "the middle of the quiet second")
    }

    func testTheCutStaysWhereTheOwnerPressedWhenNothingIsQuiet() {
        let s = samples(2000) { _ in 0.04 }
        XCTAssertEqual(marks([1000]).plan(duration: 2000, samples: s).cuts, [1000])
    }

    func testAQuietSecondMoreThanTenSecondsAwayIsIgnored() {
        let s = samples(2000) { $0 == 1015 ? 0.001 : 0.04 }
        XCTAssertEqual(marks([1000]).plan(duration: 2000, samples: s).cuts, [1000])
    }

    func testOfTwoEquallyQuietSecondsTheNearerWins() {
        let s = samples(2000) { ($0 == 996 || $0 == 1002) ? 0.001 : 0.04 }
        XCTAssertEqual(marks([1000]).plan(duration: 2000, samples: s).cuts, [1002.5])
    }

    func testUnmeasuredSecondsAreNeverTheQuietOne() {
        var s = samples(2000) { _ in 0.04 }
        s[1003] = .init(seconds: 1, mic: 0, system: 0, measured: false)
        XCTAssertEqual(marks([1000]).plan(duration: 2000, samples: s).cuts, [1000])
    }

    func testSnappingIsClampedSoTheFirstPartKeepsItsThirtySeconds() {
        // The mark at 35 s is valid. The quiet second at 28 (28.5) is within 10 s but would leave a 28.5 s part:
        // the cut is clamped to 30 s, the mark is not dropped.
        let s = samples(2000) { $0 == 28 ? 0.001 : 0.04 }
        let p = marks([35]).plan(duration: 2000, samples: s)
        XCTAssertEqual(p.cuts, [30])
        XCTAssertTrue(p.dropped.isEmpty)
    }

    func testSnappingIsClampedSoTheLastPartKeepsItsThirtySeconds() {
        // Mark at 1970 (30 s left); the quiet second at 1976 would leave 23.5 s: the cut stays at 1970.
        let s = samples(2000) { $0 == 1976 ? 0.001 : 0.04 }
        XCTAssertEqual(marks([1970]).plan(duration: 2000, samples: s).cuts, [1970])
    }

    func testSnappingNeverPushesACutWithin30SecondsOfThePreviousOne() {
        // Marks 100 and 135 (35 s apart). The first would snap to 106.5 and the second to 128.5, which would
        // leave 22 s between them: the first is held to 105 (30 s before the next mark), the second cannot go
        // earlier than that + 30 and stays at 135. Both marks survive, every part is at least 30 s.
        let s = samples(2000) { ($0 == 106 || $0 == 128) ? 0.001 : 0.04 }
        let p = marks([100, 135]).plan(duration: 2000, samples: s)
        XCTAssertEqual(p.cuts, [105, 135])
        XCTAssertTrue(p.dropped.isEmpty)
        XCTAssertEqual(zip([0] + p.cuts, p.cuts + [2000]).map { $1 - $0 }.min()!, 30, accuracy: 0.001)
    }

    func testTheMinimumPartLengthIsAppliedToTheMarksAsPressed() {
        // A mark at 22 s is too early however quiet the second at 28 is: dropped, not rescued by snapping.
        let s = samples(2000) { $0 == 28 ? 0.001 : 0.04 }
        let p = marks([22]).plan(duration: 2000, samples: s)
        XCTAssertEqual(p.cuts, [])
        XCTAssertEqual(p.dropped, [.init(time: 22)])
    }

    // MARK: The plan

    func testCutRangesMeetAtTheCutPoint() {
        let p = marks([600, 1500]).plan(duration: 3000)
        XCTAssertEqual(p.cut(at: 0), RecordingSplit.Cut(first: 0...600, second: 600...1500))
        XCTAssertEqual(p.cut(at: 1), RecordingSplit.Cut(first: 0...1500, second: 1500...3000))
    }

    func testKeepingTheLastCutsDropsTheEarlierOnes() {
        let p = marks([600, 1500, 2400]).plan(duration: 3000)
        XCTAssertEqual(p.keepingLast(2).cuts, [1500, 2400])
        XCTAssertEqual(p.keepingLast(0).cuts, [])
        XCTAssertEqual(p.keepingLast(9).cuts, p.cuts)
    }

    func testHeadingsNameEachMeeting() {
        let p = marks([600, 3700]).plan(duration: 5000)
        XCTAssertEqual(p.headings, ["Who was in meeting 1 of 3? (until 10:00)",
                                    "Who was in meeting 2 of 3? (from 10:00 until 1:01:40)",
                                    "Who was in meeting 3 of 3? (from 1:01:40)"])
        // A failed cut leaves meetings 1 and 2 together in the first part: it must not claim to be meeting 1.
        XCTAssertEqual(p.keepingLast(1).headings, ["Who was in meetings 1-2 of 3 (not cut)? (until 1:01:40)",
                                                   "Who was in meeting 3 of 3? (from 1:01:40)"])
        XCTAssertEqual(p.keepingLast(1).firstPartHolds, 2)
        XCTAssertEqual(p.keepingLast(1).keepingLast(0).firstPartHolds, 3)
    }

    func testHeadingsThatDoNotMatchThePartsAreReplacedNotIndexedPast() {
        let p = SplitPlan(cuts: [600], duration: 1200, headings: ["only one"])
        XCTAssertEqual(p.headings.count, 2)
        XCTAssertEqual(SplitPlan(cuts: [600], duration: 1200, headings: ["a", "b", "c"]).headings.count, 2)
        XCTAssertEqual(SplitPlan(cuts: [600], duration: 1200, headings: ["a", "b"]).headings, ["a", "b"])
    }

    // MARK: Room to cut

    func testCuttingNeedsAboutTheTakesSizeAgain() {
        let gb: Int64 = 1_000_000_000
        XCTAssertTrue(SplitPlan.hasRoomToCut(partBytes: gb, freeBytes: 2 * gb))
        XCTAssertFalse(SplitPlan.hasRoomToCut(partBytes: gb, freeBytes: gb), "the take's own size is not enough: margin")
        XCTAssertFalse(SplitPlan.hasRoomToCut(partBytes: gb, freeBytes: 0))
        XCTAssertTrue(SplitPlan.hasRoomToCut(partBytes: gb, freeBytes: SplitPlan.roomNeeded(partBytes: gb)), "exactly enough")
    }

    func testUnknownFreeSpaceTriesTheCut() {
        XCTAssertTrue(SplitPlan.hasRoomToCut(partBytes: 5_000_000_000, freeBytes: nil))
        XCTAssertTrue(SplitPlan.hasRoomToCut(partBytes: 5_000_000_000, freeBytes: -1), "a nonsense reading is unknown")
    }

    func testTheQuietGapSuggestionIsAPlanWithTheOriginalHeadings() {
        let gap = RecordingSplit.Silence(start: 3000, end: 3100)
        let s = TwoMeetingsSplit.Suggestion(gap: gap, duration: 7000)
        let p = s.plan
        XCTAssertEqual(p.cuts, [s.cut.second.lowerBound])
        XCTAssertEqual(p.cut(at: 0), s.cut)
        let h = TwoMeetingsSplit.speakersHeadings(for: s)
        XCTAssertEqual(p.headings, [h.first, h.second])
        XCTAssertEqual(p.keepingLast(1).headings, [h.first, h.second], "a complete plan keeps its own wording")
    }

    func testTheLogLineHoldsNumbersOnly() {
        let p = marks([29, 1000, 5000]).plan(duration: 3600)
        XCTAssertEqual(p.logLine(marksSet: 3),
                       "3 new-meeting marks set, 1 used, 2 dropped (a part would be under 30 s), 2 parts")
    }

    func testNoticeTitle() {
        XCTAssertEqual(SplitPlan.noticeTitle(parts: 2), "Recording split into two meetings")
        XCTAssertEqual(SplitPlan.noticeTitle(parts: 4), "Recording split into 4 meetings")
    }

    // MARK: Menu wording

    func testMenuTitles() {
        XCTAssertEqual(NewMeetingMarks.markTitle, "Mark New Meeting")
        XCTAssertNil(NewMeetingMarks.removeTitle(count: 0))
        XCTAssertEqual(NewMeetingMarks.removeTitle(count: 1), "Remove Last New-Meeting Mark (1 set)")
        XCTAssertEqual(NewMeetingMarks.removeTitle(count: 3), "Remove Last New-Meeting Mark (3 set)")
    }
}
