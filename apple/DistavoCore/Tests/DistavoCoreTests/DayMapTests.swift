import XCTest
@testable import DistavoCore

/// The day map's pure rule (`DayMap`). Every number here is invented, shaped on what three real days looked
/// like (conversations 78-96% active, solo talk 3-35%); no test holds a level from a real recording.
final class DayMapTests: XCTestCase {

    private typealias Second = (mic: Float, system: Float)
    private static let noise: Float = 0.0005

    /// A conversation heard by the microphone alone (the call runs on another computer): 10 of 12 seconds active.
    private func talk(_ seconds: Int) -> [Second] {
        (0..<seconds).map { i in i % 12 < 10 ? (0.03, 0) : (Self.noise, 0) }
    }

    /// The owner dictating: a burst of `burst` seconds every `every` seconds.
    private func solo(_ seconds: Int, burst: Int = 20, every: Int = 180) -> [Second] {
        (0..<seconds).map { i in i % every < burst ? (0.03, 0) : (Self.noise, 0) }
    }

    private func quiet(_ seconds: Int) -> [Second] { Array(repeating: (Self.noise, 0), count: seconds) }

    private func samples(_ seconds: [Second]) -> [TwoMeetingsSplit.Sample] {
        seconds.map { .init(seconds: 1, mic: $0.mic, system: $0.system) }
    }

    private func map(_ seconds: [Second], policy: DayMap.Policy = .init()) -> DayMap.Map? {
        DayMap.map(samples: samples(seconds), policy: policy)
    }

    private func isQuiet(_ seconds: [Second], at time: Double) -> Bool {
        let i = Int(time.rounded(.down))
        return seconds.indices.contains(i) && seconds[i].mic < 0.003
    }

    /// The shape of 8 Dec 2026.
    private var day: [Second] {
        talk(24 * 60) + solo(146 * 60) + talk(46 * 60) + quiet(21 * 60) + solo(150 * 60) + talk(28 * 60) + solo(16 * 60)
    }

    // MARK: No map

    func testAShortTakeHasNoMap() {
        XCTAssertNil(map(talk(20 * 60) + quiet(600) + talk(20 * 60)))
    }

    func testATakeWithoutSpeechHasNoMap() {
        XCTAssertNil(map(quiet(2 * 3600)))
    }

    func testAWorkshopWithoutABreakIsOnePart() throws {
        let m = try XCTUnwrap(map(talk(2 * 3600)))
        XCTAssertEqual(m.parts.count, 1)
        XCTAssertEqual(m.parts[0].kind, .conversation)
        XCTAssertFalse(m.hasChoice)
        XCTAssertEqual(m.cuts, [])
    }

    // MARK: A day

    func testADayBecomesItsConversationsAndItsSoloStretches() throws {
        let m = try XCTUnwrap(map(day))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .solo, .conversation, .solo, .conversation, .solo])
        XCTAssertTrue(m.hasChoice)
        // Each conversation starts and ends within a minute of where it really did.
        let starts: [Double] = [0, 170 * 60, 387 * 60], ends: [Double] = [24 * 60, 216 * 60, 415 * 60]
        let blocks = m.blocks.filter { $0.kind == .conversation }
        XCTAssertEqual(blocks.count, 3)
        for (i, b) in blocks.enumerated() {
            XCTAssertEqual(b.start, starts[i], accuracy: 60, "start of conversation \(i)")
            XCTAssertEqual(b.end, ends[i], accuracy: 60, "end of conversation \(i)")
        }
        // Lunch is silence, and it stays with the conversation before it.
        XCTAssertTrue(m.blocks.contains { $0.kind == .silence && $0.length >= 20 * 60 })
        XCTAssertGreaterThanOrEqual(m.parts[2].silence, 20 * 60)
    }

    func testThePartsCoverTheTakeWithoutHoleOrOverlap() throws {
        let m = try XCTUnwrap(map(day))
        XCTAssertEqual(m.parts.first?.start, 0)
        XCTAssertEqual(m.parts.last?.end, m.duration)
        for (a, b) in zip(m.parts, m.parts.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        XCTAssertEqual(m.blocks.first?.start, 0)
        XCTAssertEqual(m.blocks.last?.end, m.duration)
        for (a, b) in zip(m.blocks, m.blocks.dropFirst()) { XCTAssertEqual(a.end, b.start) }
        for p in m.parts { XCTAssertGreaterThanOrEqual(p.length, 30) }
    }

    func testEveryCutIsInAQuietSecondAndOutsideAConversation() throws {
        let signal = day
        let m = try XCTUnwrap(map(signal))
        XCTAssertEqual(m.cuts.count, 5)
        for cut in m.cuts {
            XCTAssertTrue(isQuiet(signal, at: cut), "cut at \(cut) is in sound")
            XCTAssertFalse(m.blocks.contains { $0.kind == .conversation && cut > $0.start && cut < $0.end },
                           "cut at \(cut) is inside a conversation")
        }
    }

    func testOutputsAreEachConversationAndOneDayLog() throws {
        let m = try XCTUnwrap(map(day))
        let outputs = m.outputs
        XCTAssertEqual(outputs.filter { $0.kind == .conversation }.count, 3)
        let log = try XCTUnwrap(outputs.first { $0.kind == .solo })
        XCTAssertEqual(log.ranges.count, 3)
        XCTAssertEqual(outputs.reduce(0) { $0 + $1.seconds }, m.duration, accuracy: 0.001)
    }

    // MARK: Edges of the rule

    func testDenseDictationIsProposedAsAConversation() throws {
        // Known limit (4 Dec 2026): 55% active with one voice looks like a conversation to the levels.
        let m = try XCTUnwrap(map(solo(60 * 60) + solo(15 * 60, burst: 11, every: 20) + solo(60 * 60)))
        XCTAssertEqual(m.parts.map(\.kind), [.solo, .conversation, .solo])
    }

    func testAShortSparseConversationIsMissed() throws {
        // Known limit (8 Dec 2026, 17:10): seven minutes at 25% stay solo; the second look finds them.
        let m = try XCTUnwrap(map(talk(40 * 60) + quiet(15 * 60) + solo(60 * 60) + solo(7 * 60, burst: 5, every: 20)))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .solo])
    }

    func testTwoConversationsWithFiveQuietMinutesBetweenAreTwoParts() throws {
        let m = try XCTUnwrap(map(talk(60 * 60) + quiet(5 * 60) + talk(80 * 60)))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .conversation])
        XCTAssertEqual(try XCTUnwrap(m.cuts.first), 65 * 60 - 10, accuracy: 3)   // 10 s before the talk resumes
    }

    func testALullOfAMinuteDoesNotEndAConversation() throws {
        let m = try XCTUnwrap(map(talk(40 * 60) + quiet(60) + talk(40 * 60)))
        XCTAssertEqual(m.parts.count, 1)
    }

    func testAMinuteOfSoloTalkBesideAConversationBelongsToIt() throws {
        let m = try XCTUnwrap(map(talk(40 * 60) + solo(90, burst: 30, every: 45) + quiet(20 * 60) + solo(60 * 60)))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .solo])
        XCTAssertFalse(m.blocks.contains { $0.kind == .solo && $0.length < 120 })
    }

    func testSilenceAtTheStartGoesWithTheFirstPart() throws {
        let m = try XCTUnwrap(map(quiet(30 * 60) + talk(40 * 60) + quiet(12 * 60) + solo(40 * 60)))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .solo])
        XCTAssertEqual(m.parts[0].start, 0)
        XCTAssertEqual(m.blocks.first?.kind, .silence)
    }

    func testUnmeasuredTimeIsNeverSilenceAndNeverACut() throws {
        var s = samples(talk(40 * 60))
        // A dialog held the tick for 20 minutes: one sample nobody measured.
        s.append(.init(seconds: 20 * 60, mic: 0, system: 0, measured: false))
        s += samples(talk(40 * 60))
        let m = try XCTUnwrap(DayMap.map(samples: s))
        XCTAssertFalse(m.blocks.contains { $0.kind == .silence && $0.length > 5 }, "\(m.blocks)")
        XCTAssertEqual(m.parts.count, 1)
    }

    func testNoQuietSecondAtABoundaryMeansNoCut() throws {
        // Talk runs straight into continuous noise: there is nowhere to cut, so it stays one part.
        let noise: [Second] = Array(repeating: (0.02, 0), count: 30)
        let sparse: [Second] = (0..<(60 * 60)).map { i in i < 30 ? (0.02, 0) : (i % 180 < 20 ? (0.03, 0) : (Self.noise, 0)) }
        let signal = (0..<(40 * 60)).map { _ in Second(0.03, 0) } + noise + sparse
        let m = try XCTUnwrap(map(signal))
        for cut in m.cuts { XCTAssertTrue(isQuiet(signal, at: cut)) }
    }

    func testTheSystemChannelCountsToo() throws {
        // A call on this Mac: the others are on the system channel only.
        let call: [Second] = (0..<(40 * 60)).map { i in i % 12 < 5 ? (0.03, 0) : (i % 12 < 10 ? (Self.noise, 0.05) : (Self.noise, 0)) }
        let m = try XCTUnwrap(map(call + quiet(15 * 60) + solo(60 * 60)))
        XCTAssertEqual(m.parts.map(\.kind), [.conversation, .solo])
    }

    // MARK: The owner's corrections

    func testRelabelAndMerge() throws {
        let m = try XCTUnwrap(map(day))
        let relabelled = m.relabelling(1, as: .conversation)
        XCTAssertEqual(relabelled.parts[1].kind, .conversation)
        XCTAssertEqual(relabelled.parts.count, m.parts.count)
        XCTAssertEqual(m.relabelling(1, as: .silence), m)
        XCTAssertEqual(m.relabelling(99, as: .solo), m)

        let merged = m.mergingWithPrevious(1)
        XCTAssertEqual(merged.parts.count, m.parts.count - 1)
        XCTAssertEqual(merged.parts[0].kind, .solo)   // the longer of the two
        XCTAssertEqual(merged.parts[0].start, 0)
        XCTAssertEqual(merged.parts[0].end, m.parts[1].end)
        XCTAssertEqual(m.mergingWithPrevious(0), m)
        XCTAssertEqual(merged.outputs.reduce(0) { $0 + $1.seconds }, m.duration, accuracy: 0.001)
    }

    func testLogLineHoldsNumbersOnly() throws {
        let m = try XCTUnwrap(map(day))
        XCTAssertEqual(m.logLine,
                       "Day map of a recording of 7:11:00: 3 conversation(s), 104 min; 3 solo stretch(es), 306 min; 5 cut(s)")
    }

    func testClockRangeUsesTheGivenZone() {
        let start = Date(timeIntervalSince1970: 1_796_724_000)   // 2026-12-08 10:00:00 UTC
        let part = DayMap.Part(kind: .conversation, start: 360, end: 1740)
        XCTAssertEqual(DayMap.clockRange(part, takeStart: start, timeZone: TimeZone(identifier: "UTC")!), "10:06-10:29")
    }
}

/// The options themselves.
final class DayMapOptionTests: XCTestCase {

    func testOffForAConfigThatPredatesThemAndForFreshInstalls() throws {
        let old = try JSONDecoder().decode(RecordingOptions.self, from: Data(#"{"ask_two_meetings": true}"#.utf8))
        for o in [old, RecordingOptions(), Config.recommendedForThisMac().recording] {
            XCTAssertFalse(o.dayMap)
            XCTAssertFalse(o.dayMapUnattended)
            XCTAssertFalse(o.endOnSleep)
        }
    }

    func testRoundTripWithTheirKeysAndAWrongTypeIsOff() throws {
        var on = RecordingOptions()
        on.dayMap = true; on.dayMapUnattended = true; on.endOnSleep = true
        let data = try JSONEncoder().encode(on)
        XCTAssertEqual(try JSONDecoder().decode(RecordingOptions.self, from: data), on)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["day_map", "day_map_unattended", "end_on_sleep"] { XCTAssertEqual(json[key] as? Bool, true, key) }
        let wrong = try JSONDecoder().decode(RecordingOptions.self,
                                             from: Data(#"{"day_map": "yes", "day_map_unattended": 1, "end_on_sleep": []}"#.utf8))
        XCTAssertFalse(wrong.dayMap)
        XCTAssertFalse(wrong.dayMapUnattended)
        XCTAssertFalse(wrong.endOnSleep)
    }

    func testTheDayLogTemplateIsBundledAndNeverPickedByAuto() throws {
        let t = try XCTUnwrap(SummaryTemplateCatalog.bundledTemplates.first { $0.id == SummaryTemplateCatalog.dayLogID })
        XCTAssertEqual(t.headings.first, "## What I worked on")
        XCTAssertFalse(TemplateAutoPick.hasRules(for: SummaryTemplateCatalog.dayLogID))
    }
}

/// Found in review (2026-12-09): a silence at the start of the take once opened the last minute of the
/// conversation after it to the cut.
final class DayMapLeadingSilenceTests: XCTestCase {
    func testALeadingSilenceNeverPutsACutInsideTheConversation() throws {
        var samples: [TwoMeetingsSplit.Sample] = []
        func add(_ seconds: Int, _ level: Float) { for _ in 0..<seconds { samples.append(.init(seconds: 1, mic: level, system: 0)) } }
        add(900, 0)                       // silence before the call
        add(2660, 0.05)                   // the conversation, 900-3560
        add(28, 0)                        // a lull in its last minute
        add(12, 0.05)                     // its closing words, 3588-3600
        add(20, 0)                        // a shorter quiet run after it
        for i in 0..<3000 { samples.append(.init(seconds: 1, mic: i % 25 < 5 ? 0.05 : 0, system: 0)) }   // dictation
        let map = try XCTUnwrap(DayMap.map(samples: samples))
        let conversations = map.blocks.filter { $0.kind == .conversation }
        XCTAssertFalse(conversations.isEmpty)
        for cut in map.cuts {
            for c in conversations { XCTAssertFalse(cut > c.start && cut < c.end, "cut \(cut) inside \(c.start)-\(c.end)") }
        }
    }
}
