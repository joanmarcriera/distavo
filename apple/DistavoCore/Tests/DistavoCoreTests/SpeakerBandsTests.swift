import XCTest
@testable import DistavoCore

/// `SpeakerBands`: who spoke when, as lanes of bars. Invented data only.
final class SpeakerBandsTests: XCTestCase {
    typealias Seg = TranscriptSegments.Segment

    private func seg(_ start: Double, _ end: Double, _ speaker: String?) -> Seg {
        Seg(start: start, end: end, text: "words", speaker: speaker)
    }

    // MARK: Bars

    func testSegmentsCloserThanTheJoinGapAreOneBar() throws {
        // Gaps: 0.5 s (joined), 1.0 s (exactly the gap: not "closer", stays two), 5 s (two).
        let bands = SpeakerBands.build(segments: [
            seg(0, 10, "Anna"), seg(10.5, 20, "Anna"), seg(21, 30, "Anna"), seg(35, 60, "Anna"),
        ], duration: 60)
        XCTAssertEqual(bands.lanes.count, 1)
        XCTAssertEqual(bands.lanes[0].bars, [0...20, 21...30, 35...60])
    }

    func testOverlappingBarsOfOneSpeakerAreMerged() {
        let bands = SpeakerBands.build(segments: [seg(0, 30, "Anna"), seg(10, 40, "Anna"), seg(12, 14, "Anna")],
                                       duration: 40)
        XCTAssertEqual(bands.lanes[0].bars, [0...40])
        XCTAssertEqual(bands.lanes[0].talkSeconds, 40, accuracy: 0.0001, "talk is the union, not the sum")
    }

    func testTalkSecondsDoNotCountTheGapsJoinedIntoABar() {
        let bands = SpeakerBands.build(segments: [seg(0, 10, "Anna"), seg(10.8, 20, "Anna")], duration: 20)
        XCTAssertEqual(bands.lanes[0].bars, [0...20])
        XCTAssertEqual(bands.lanes[0].talkSeconds, 19.2, accuracy: 0.0001)
    }

    func testSegmentsOutOfOrderGiveTheSameBars() {
        let a = SpeakerBands.build(segments: [seg(40, 60, "Anna"), seg(0, 20, "Anna"), seg(0, 30, "Ben")], duration: 60)
        let b = SpeakerBands.build(segments: [seg(0, 30, "Ben"), seg(0, 20, "Anna"), seg(40, 60, "Anna")], duration: 60)
        XCTAssertEqual(a, b)
    }

    // MARK: Dropped input

    func testSegmentsWithoutASpeakerAreIgnored() {
        let bands = SpeakerBands.build(segments: [
            seg(0, 20, nil), seg(0, 20, ""), seg(0, 20, "  "), seg(0, 20, "SPEAKER_UNKNOWN"), seg(30, 60, "Anna"),
        ], duration: 60)
        XCTAssertEqual(bands.lanes.map(\.label), ["Anna"])
        XCTAssertEqual(bands.lanes[0].share, 1, accuracy: 0.0001)
    }

    func testBadTimesAreDropped() {
        let bands = SpeakerBands.build(segments: [
            seg(10, 10, "Anna"), seg(20, 15, "Anna"), seg(.nan, 5, "Anna"), seg(0, .infinity, "Anna"),
            seg(-5, 3, "Anna"), seg(30, 50, "Anna"),
        ], duration: 60)
        XCTAssertEqual(bands.lanes[0].bars, [30...50])
    }

    func testNoUsableSegmentsGiveNoLanes() {
        XCTAssertTrue(SpeakerBands.build(segments: [], duration: 100).lanes.isEmpty)
        XCTAssertEqual(SpeakerBands.build(segments: [], duration: 100).duration, 100)
        XCTAssertEqual(SpeakerBands.build(segments: [], duration: nil).duration, 0)
        XCTAssertTrue(SpeakerBands.build(segments: [seg(0, 5, nil)], duration: nil).lanes.isEmpty)
    }

    // MARK: Duration

    func testDurationDefaultsToTheEndOfTheLastSegment() {
        let segs = [seg(0, 30, "Anna"), seg(30, 95, "Ben"), seg(100, 100, "Ben"), seg(90, 120, nil)]
        XCTAssertEqual(SpeakerBands.build(segments: segs, duration: nil).duration, 120,
                       "a segment without a speaker still says how long the recording was")
        XCTAssertEqual(SpeakerBands.build(segments: segs, duration: 200).duration, 200)
        XCTAssertEqual(SpeakerBands.build(segments: segs, duration: 50).duration, 120,
                       "never shorter than the talk, or bars would run off the drawing")
        XCTAssertEqual(SpeakerBands.build(segments: segs, duration: .nan).duration, 120)
        XCTAssertEqual(SpeakerBands.build(segments: segs, duration: 0).duration, 120)
    }

    // MARK: Order and share

    func testLanesAreOrderedByTalkTimeTiesByFirstAppearance() {
        let bands = SpeakerBands.build(segments: [
            seg(0, 20, "Zoe"), seg(20, 40, "Ann"), seg(40, 100, "Bo"), seg(100, 120, "Cy"),
        ], duration: 120)
        // Bo 60 s; Zoe, Ann, Cy 20 s each: tie broken by who spoke first.
        XCTAssertEqual(bands.lanes.map(\.label), ["Bo", "Zoe", "Ann", "Cy"])
    }

    func testShareIsOfTheSumOfEverySpeakersTalk() {
        // Anna 30 s and Ben 30 s talk over each other: shares are of talk, not of the clock.
        let bands = SpeakerBands.build(segments: [seg(0, 30, "Anna"), seg(0, 30, "Ben"), seg(30, 60, "Anna")],
                                       duration: 60)
        XCTAssertEqual(bands.lanes[0].label, "Anna")
        XCTAssertEqual(bands.lanes[0].talkSeconds, 60, accuracy: 0.0001)
        XCTAssertEqual(bands.lanes[0].share, 60.0 / 90.0, accuracy: 0.0001)
        XCTAssertEqual(bands.lanes[1].share, 30.0 / 90.0, accuracy: 0.0001)
    }

    // MARK: Others

    func testQuietSpeakersAreFoldedIntoOthers() {
        let bands = SpeakerBands.build(segments: [
            seg(0, 100, "Anna"), seg(100, 160, "Ben"),
            seg(160, 165, "Cy"), seg(170, 174, "Di"), seg(172, 176, "Cy"),   // Cy 5 + 4, Di 4: both under 10 s
        ], duration: 180)
        XCTAssertEqual(bands.lanes.map(\.label), ["Anna", "Ben", "Others"])
        let others = bands.lanes[2]
        XCTAssertTrue(others.isOthers)
        XCTAssertFalse(bands.lanes[0].isOthers)
        XCTAssertEqual(others.talkSeconds, 13, accuracy: 0.0001, "the folded speakers' talk added up")
        XCTAssertEqual(others.bars, [160...165, 170...176])
        XCTAssertEqual(others.colourIndex, SpeakerBands.othersColourIndex)
        XCTAssertEqual(bands.lanes.reduce(0) { $0 + $1.share }, 1, accuracy: 0.0001)
    }

    func testMoreSpeakersThanLanesFoldTheRestIntoTheLastLane() {
        var segs: [Seg] = []
        for i in 0..<9 { segs.append(seg(Double(i) * 100, Double(i) * 100 + 90 - Double(i), "P\(i)")) }
        let bands = SpeakerBands.build(segments: segs, duration: 900, maxLanes: 4)
        XCTAssertEqual(bands.lanes.map(\.label), ["P0", "P1", "P2", "Others"])
        XCTAssertEqual(bands.lanes[3].bars.count, 6)
        let six = SpeakerBands.build(segments: segs, duration: 900)     // default 6 lanes: 5 named + Others
        XCTAssertEqual(six.lanes.count, 6)
        XCTAssertEqual(six.lanes.last?.label, "Others")
        XCTAssertEqual(six.lanes.last?.bars.count, 4)
    }

    func testExactlyMaxLanesSpeakersAreNotFolded() {
        var segs: [Seg] = []
        for i in 0..<6 { segs.append(seg(Double(i) * 100, Double(i) * 100 + 50, "P\(i)")) }
        let bands = SpeakerBands.build(segments: segs, duration: 600)
        XCTAssertEqual(bands.lanes.count, 6)
        XCTAssertFalse(bands.lanes.contains { $0.isOthers })
    }

    func testNobodyIsFoldedWhenEveryoneIsUnderTheMinimum() {
        // Folding would leave one "Others" lane and nothing else.
        let bands = SpeakerBands.build(segments: [seg(0, 4, "Anna"), seg(5, 8, "Ben")], duration: 10)
        XCTAssertEqual(bands.lanes.map(\.label), ["Anna", "Ben"])
        XCTAssertFalse(bands.lanes.contains { $0.isOthers })
    }

    func testTooManyQuietSpeakersStillFoldPastTheLaneLimit() {
        var segs: [Seg] = []
        for i in 0..<5 { segs.append(seg(Double(i) * 10, Double(i) * 10 + 4, "Q\(i)")) }
        let bands = SpeakerBands.build(segments: segs, duration: 50, maxLanes: 3)
        XCTAssertEqual(bands.lanes.map(\.label), ["Q0", "Q1", "Others"])
    }

    func testTheLaneLimitIsAtLeastTwo() {
        let bands = SpeakerBands.build(segments: [seg(0, 50, "Anna"), seg(50, 90, "Ben"), seg(90, 120, "Cy")],
                                       duration: 120, maxLanes: 1)
        XCTAssertEqual(bands.lanes.map(\.label), ["Anna", "Others"])
    }

    // MARK: Palette

    func testThePaletteIsOkabeItoWithBlackLast() {
        XCTAssertEqual(SpeakerBands.palette.count, 8)
        XCTAssertEqual(SpeakerBands.palette.map(\.hex),
                       ["E69F00", "56B4E9", "009E73", "F0E442", "0072B2", "D55E00", "CC79A7", "000000"])
        XCTAssertEqual(SpeakerBands.palette.last?.name, "black")
        XCTAssertEqual(SpeakerBands.colour(at: SpeakerBands.othersColourIndex).name, "grey")
        XCTAssertGreaterThanOrEqual(SpeakerBands.othersColourIndex, SpeakerBands.palette.count)
        XCTAssertEqual(SpeakerBands.colour(at: 2).hex, "009E73")
        XCTAssertEqual(SpeakerBands.colour(at: 99).name, "grey", "anything outside the palette draws as the fixed grey")
    }

    /// Pinned values: a stored colour must never move because somebody touched the hash. Computed once
    /// with an independent FNV-1a 64 (offset 0xcbf29ce484222325, prime 0x100000001b3) over the UTF-8 bytes.
    func testStableColourIndexIsPinned() {
        let expected: [(String, Int)] = [("anna", 3), ("ben", 2), ("marc", 0), ("pere", 3), ("maria", 5),
                                         ("joan", 1), ("marta", 4), ("éva", 4), ("a", 4), ("", 5)]
        for (name, index) in expected {
            XCTAssertEqual(SpeakerBands.stableColourIndex(name), index, "colour of \(name)")
        }
    }

    func testStableColourIgnoresCaseSurroundingSpacesAndAccentComposition() {
        let anna = SpeakerBands.stableColourIndex("Anna")
        XCTAssertEqual(anna, 3)
        XCTAssertEqual(SpeakerBands.stableColourIndex("ANNA"), anna)
        XCTAssertEqual(SpeakerBands.stableColourIndex("  anna \n"), anna)
        XCTAssertEqual(SpeakerBands.stableColourIndex("E\u{0301}va"), SpeakerBands.stableColourIndex("Éva"))
        XCTAssertEqual(SpeakerBands.stableColourIndex("Éva"), 4)
        XCTAssertEqual(SpeakerBands.stableColourIndex("Anna (me)"), anna, "the owner's \"(me)\" is not a different person")
    }

    // MARK: Colour assignment

    func testANamedSpeakerKeepsTheSameColourInEveryConversation() {
        let one = SpeakerBands.build(segments: [seg(0, 50, "Anna"), seg(50, 80, "Ben")], duration: 80)
        let two = SpeakerBands.build(segments: [seg(0, 20, "Cy"), seg(20, 90, "Ben"), seg(90, 140, "Anna")], duration: 140)
        func index(_ b: SpeakerBands.Bands, _ n: String) -> Int? { b.lanes.first { $0.label == n }?.colourIndex }
        XCTAssertEqual(index(one, "Anna"), 3)
        XCTAssertEqual(index(two, "Anna"), 3)
        XCTAssertEqual(index(one, "Ben"), 2)
        XCTAssertEqual(index(two, "Ben"), 2)
    }

    func testUnnamedSpeakersTakeTheLowestFreeColoursInLaneOrder() {
        // Anna (named) holds 3, Ben holds 2. SPEAKER_01 talks most, then SPEAKER_00.
        let bands = SpeakerBands.build(segments: [
            seg(0, 100, "SPEAKER_01"), seg(100, 150, "SPEAKER_00"), seg(150, 190, "Anna"), seg(190, 220, "Ben"),
        ], duration: 220)
        XCTAssertEqual(bands.lanes.map(\.label), ["SPEAKER_01", "SPEAKER_00", "Anna", "Ben"])
        XCTAssertEqual(bands.lanes.map(\.colourIndex), [0, 1, 3, 2])
    }

    func testTwoNamedPeopleOnOneColourTheOneWithMoreTalkKeepsIt() {
        // "Anna" and "Pere" both hash to 3.
        XCTAssertEqual(SpeakerBands.stableColourIndex("Pere"), SpeakerBands.stableColourIndex("Anna"))
        let bands = SpeakerBands.build(segments: [seg(0, 60, "Pere"), seg(60, 90, "Anna")], duration: 90)
        XCTAssertEqual(bands.lanes.map(\.label), ["Pere", "Anna"])
        XCTAssertEqual(bands.lanes[0].colourIndex, 3)
        XCTAssertEqual(bands.lanes[1].colourIndex, 4, "the next free index after 3")
        // Less talk the other way round: Anna keeps 3.
        let flipped = SpeakerBands.build(segments: [seg(0, 30, "Pere"), seg(30, 90, "Anna")], duration: 90)
        XCTAssertEqual(flipped.lanes.map(\.colourIndex), [3, 4])
        XCTAssertEqual(flipped.lanes.map(\.label), ["Anna", "Pere"])
    }

    func testABumpedColourNeverTakesAnotherPersonsOwnColour() {
        // Pere loses 3 to Anna and would step to 4: that is Marta's own colour, so he goes to 5 (5 is Maria's,
        // who is not here).
        XCTAssertEqual(SpeakerBands.stableColourIndex("Marta"), 4)
        let bands = SpeakerBands.build(segments: [
            seg(0, 100, "Anna"), seg(100, 180, "Marta"), seg(180, 240, "Pere"),
        ], duration: 240)
        func index(_ n: String) -> Int? { bands.lanes.first { $0.label == n }?.colourIndex }
        XCTAssertEqual(index("Anna"), 3)
        XCTAssertEqual(index("Marta"), 4)
        XCTAssertEqual(index("Pere"), 5)
    }

    func testEveryLaneInOneConversationHasADifferentColour() {
        var segs: [Seg] = []
        let names = ["Anna", "Pere", "Marta", "Maria", "Joan", "Ben"]
        for (i, n) in names.enumerated() { segs.append(seg(Double(i) * 100, Double(i) * 100 + 90, n)) }
        let bands = SpeakerBands.build(segments: segs, duration: 600)
        XCTAssertEqual(Set(bands.lanes.map(\.colourIndex)).count, bands.lanes.count)
    }

    func testNamedPeopleInOthersDoNotTakeAColour() {
        let bands = SpeakerBands.build(segments: [
            seg(0, 100, "SPEAKER_00"), seg(100, 150, "SPEAKER_01"), seg(150, 154, "Anna"),
        ], duration: 154)
        XCTAssertEqual(bands.lanes.map(\.label), ["SPEAKER_00", "SPEAKER_01", "Others"])
        XCTAssertEqual(bands.lanes.map(\.colourIndex), [0, 1, SpeakerBands.othersColourIndex])
    }

    // MARK: Bins

    func testBinsAreTheShareOfEachBinTheLaneCovers() {
        let bands = SpeakerBands.build(segments: [seg(0, 15, "Anna"), seg(30, 45, "Anna"), seg(50, 100, "Ben")],
                                       duration: 100)
        XCTAssertEqual(bands.lanes.map(\.label), ["Ben", "Anna"], "Ben talks 50 s, Anna 30 s")
        XCTAssertEqual(bands.bins(lane: 0, count: 10), [0, 0, 0, 0, 0, 1, 1, 1, 1, 1])
        // Ten bins of 10 s; Anna covers 0-15 and 30-45.
        let anna = bands.bins(lane: 1, count: 10)
        let expected: [Double] = [1, 0.5, 0, 1, 0.5, 0, 0, 0, 0, 0]
        XCTAssertEqual(anna.count, 10)
        for (x, y) in zip(anna, expected) { XCTAssertEqual(x, y, accuracy: 0.0001) }
    }

    func testBinsWithABarInsideOneBin() {
        let bands = SpeakerBands.build(segments: [seg(2, 4, "Anna"), seg(95, 100, "Anna")], duration: 100)
        let bins = bands.bins(lane: 0, count: 4)           // 25 s bins
        XCTAssertEqual(bins[0], 2.0 / 25.0, accuracy: 0.0001)
        XCTAssertEqual(bins[1], 0, accuracy: 0.0001)
        XCTAssertEqual(bins[3], 5.0 / 25.0, accuracy: 0.0001)
    }

    func testBinsOfALongBarSpanManyBins() {
        let bands = SpeakerBands.build(segments: [seg(10, 70, "Anna")], duration: 80)
        let bins = bands.bins(lane: 0, count: 8)           // 10 s bins
        XCTAssertEqual(bins, [0, 1, 1, 1, 1, 1, 1, 0])
    }

    func testBinsRefuseWhatCannotBeDrawn() {
        let bands = SpeakerBands.build(segments: [seg(0, 50, "Anna")], duration: 50)
        XCTAssertTrue(bands.bins(lane: 0, count: 0).isEmpty)
        XCTAssertTrue(bands.bins(lane: 0, count: -3).isEmpty)
        XCTAssertTrue(bands.bins(lane: 5, count: 10).isEmpty)
        XCTAssertTrue(bands.bins(lane: -1, count: 10).isEmpty)
        let empty = SpeakerBands.build(segments: [], duration: nil)
        XCTAssertTrue(empty.bins(lane: 0, count: 10).isEmpty)
    }

    func testAnEightHourTakeDrawnInFewBins() {
        // 8 h, Anna talks the first 30 minutes of every hour.
        var segs: [Seg] = []
        for h in 0..<8 { segs.append(seg(Double(h) * 3600, Double(h) * 3600 + 1800, "Anna")) }
        let bands = SpeakerBands.build(segments: segs, duration: 8 * 3600)
        let bins = bands.bins(lane: 0, count: 16)          // half-hour bins
        XCTAssertEqual(bins, [1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0])
    }
}
