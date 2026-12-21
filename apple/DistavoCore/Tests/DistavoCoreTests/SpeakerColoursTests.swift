import XCTest
@testable import DistavoCore

/// `SpeakerColours`: one colour per person in one transcript. Invented names only.
/// Pinned stable indexes (see SpeakerBandsTests): anna 3, ben 2, marc 0, pere 3, maria 5, joan 1, marta 4.
final class SpeakerColoursTests: XCTestCase {

    func testANamedSpeakerGetsTheSameColourWhateverTheOtherSpeakersAre() {
        let one = SpeakerColours.indexes(labels: ["Anna", "Ben"])
        let two = SpeakerColours.indexes(labels: ["SPEAKER_00", "Ben", "Cy", "Anna"])
        XCTAssertEqual(one["Anna"], 3)
        XCTAssertEqual(two["Anna"], 3)
        XCTAssertEqual(one["Ben"], 2)
        XCTAssertEqual(two["Ben"], 2)
    }

    func testUnnamedSpeakersTakeTheLowestFreeIndexesInOrderOfAppearance() {
        // Anna holds 3, Ben holds 2: the free ones are 0, 1, 4...
        let map = SpeakerColours.indexes(labels: ["SPEAKER_01", "Anna", "SPEAKER_00", "Ben", "SPEAKER_02"])
        XCTAssertEqual(map["SPEAKER_01"], 0)
        XCTAssertEqual(map["SPEAKER_00"], 1)
        XCTAssertEqual(map["SPEAKER_02"], 4)
    }

    func testNamedSpeakersArePlacedBeforeUnnamedOnesSoANameKeepsItsColour() {
        // SPEAKER_00 appears first but must not sit on Marc's colour (0).
        let map = SpeakerColours.indexes(labels: ["SPEAKER_00", "Marc"])
        XCTAssertEqual(map["Marc"], 0)
        XCTAssertEqual(map["SPEAKER_00"], 1)
    }

    func testTwoNamesOnOneIndexBothKeepItBecauseAPersonHasOneColourEverywhere() {
        XCTAssertEqual(SpeakerBands.stableColourIndex("Pere"), SpeakerBands.stableColourIndex("Anna"))
        for labels in [["Pere", "Anna"], ["Anna", "Pere"]] {
            let map = SpeakerColours.indexes(labels: labels)
            XCTAssertEqual(map["Pere"], SpeakerBands.stableColourIndex("Pere"))
            XCTAssertEqual(map["Anna"], SpeakerBands.stableColourIndex("Anna"))
        }
    }

    func testANamedSpeakerNeverMovesForANamedNeighbour() {
        let map = SpeakerColours.indexes(labels: ["Anna", "Pere", "Marta"])
        XCTAssertEqual(map["Anna"], 3)
        XCTAssertEqual(map["Pere"], 3)
        XCTAssertEqual(map["Marta"], 4)
    }

    func testMarcAndMarcMeKeepOnePersonsColour() {
        let map = SpeakerColours.indexes(labels: ["Marc", "Marc (me)"])
        XCTAssertEqual(map["Marc"], 0)
        XCTAssertEqual(map["Marc (me)"], 0)
        XCTAssertEqual(SpeakerColours.indexes(labels: ["Marc (me)"])["Marc (me)"], 0)
    }

    func testAnUnnamedSpeakerNeverSitsOnANamedPersonsColourWhileAFreeOneExists() {
        // Anna and Pere hold one index (3); the six unnamed speakers take six of the seven others, in order.
        let labels = ["SPEAKER_00", "Anna", "SPEAKER_01", "Pere"] + (2..<6).map { "SPEAKER_0\($0)" }
        let map = SpeakerColours.indexes(labels: labels)
        let unnamed = labels.filter { $0.hasPrefix("SPEAKER_") }.map { map[$0]! }
        XCTAssertFalse(unnamed.contains(3))
        XCTAssertEqual(unnamed, [0, 1, 2, 4, 5, 6])
    }

    /// A name's index is `stableColourIndex(name)` whoever else is in the meeting (seeded random companions);
    /// an unnamed label never takes a named speaker's index unless all eight are named.
    func testPropertyANamesIndexIsItsStableIndexForAnyCompanySet() {
        var rng = SplitMix(seed: 20261219)
        let names = ["Anna", "Pere", "Ben", "Marc", "Marc (me)", "Maria", "Joan", "Marta", "Cy", "Dolors", "Eva", "Ferran", "Gina", "Hugo"]
        for _ in 0..<400 {
            var labels: [String] = []
            for _ in 0..<(1 + Int(rng.next() % 9)) {
                labels.append(rng.next() % 3 == 0 ? String(format: "SPEAKER_%02d", Int(rng.next() % 10)) : names[Int(rng.next() % UInt64(names.count))])
            }
            let map = SpeakerColours.indexes(labels: labels)
            let named = Set(labels.filter { !VoiceRecognition.isLabel($0) })
            let held = Set(named.map { SpeakerBands.stableColourIndex($0) })
            for n in named { XCTAssertEqual(map[n], SpeakerBands.stableColourIndex(n), "\(labels)") }
            if held.count < SpeakerBands.palette.count {
                for l in labels where VoiceRecognition.isLabel(l) { XCTAssertFalse(held.contains(map[l]!), "\(labels)") }
            }
            XCTAssertEqual(map, SpeakerColours.indexes(labels: labels))
        }
    }

    func testNoTwoSpeakersShareAnIndexWhileThereAreEightOrFewer() {
        var labels = ["Anna", "Ben", "Marc", "Maria", "Joan", "Marta"]
        for count in 1...labels.count + 1 {
            let used = Array(labels.prefix(count)) + (count > labels.count ? ["SPEAKER_00"] : [])
            let map = SpeakerColours.indexes(labels: used)
            XCTAssertEqual(Set(map.values).count, used.count, "labels \(used)")
            XCTAssertTrue(map.values.allSatisfy { (0..<SpeakerBands.palette.count).contains($0) })
        }
        labels = (0..<8).map { "SPEAKER_0\($0)" }
        XCTAssertEqual(Set(SpeakerColours.indexes(labels: labels).values).count, 8)
    }

    func testMoreThanEightSpeakersReuseIndexesAndStayInRange() {
        let labels = (0..<11).map { "SPEAKER_\(String(format: "%02d", $0))" }
        let map = SpeakerColours.indexes(labels: labels)
        XCTAssertEqual(map.count, 11)
        XCTAssertTrue(map.values.allSatisfy { (0..<8).contains($0) })
        XCTAssertEqual(map["SPEAKER_08"], map["SPEAKER_00"], "the ninth starts the palette again")
    }

    func testTheResultIsTheSameEveryTimeAndForTheSameOrder() {
        let labels = ["SPEAKER_02", "Anna", "SPEAKER_00", "Pere", "Cy"]
        XCTAssertEqual(SpeakerColours.indexes(labels: labels), SpeakerColours.indexes(labels: labels))
    }

    func testDuplicatesBlanksAndUnknownAreIgnored() {
        let map = SpeakerColours.indexes(labels: ["Anna", " ", "", "SPEAKER_UNKNOWN", "Anna", "Unlabelled"])
        XCTAssertEqual(map["Anna"], 3)
        XCTAssertNil(map[""])
        XCTAssertNil(map[" "])
        XCTAssertNil(map["SPEAKER_UNKNOWN"])
        XCTAssertNil(map["Unlabelled"], "the viewer's word for a segment with no speaker is not a person")
        XCTAssertEqual(map.count, 1)
    }

    func testAnUnlabelledSpeakerIsDrawnInTheGreyOfOthers() {
        let map = SpeakerColours.indexes(labels: ["Anna"])
        XCTAssertEqual(SpeakerColours.index(of: nil, in: map), SpeakerBands.othersColourIndex)
        XCTAssertEqual(SpeakerColours.index(of: "SPEAKER_UNKNOWN", in: map), SpeakerBands.othersColourIndex)
        XCTAssertEqual(SpeakerColours.index(of: "Anna", in: map), 3)
        XCTAssertEqual(SpeakerColours.index(of: "Nobody", in: map), SpeakerBands.othersColourIndex)
    }

    func testTheLiveAssistSidesHaveTwoDistinctFixedColoursNeitherYellowNorBlack() {
        XCTAssertNotEqual(SpeakerColours.liveMe, SpeakerColours.liveOther)
        for i in [SpeakerColours.liveMe, SpeakerColours.liveOther] {
            XCTAssertTrue((0..<7).contains(i))
            XCTAssertNotEqual(SpeakerBands.palette[i].name, "yellow")
        }
    }

    func testBlackIsTheLastChoiceForAnUnnamedSpeaker() {
        let map = SpeakerColours.indexes(labels: (0..<7).map { "SPEAKER_0\($0)" })
        XCTAssertFalse(map.values.contains(7), "seven unnamed speakers fit in the seven colours before black")
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
