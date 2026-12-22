import XCTest
@testable import DistavoCore

/// A day take cut at its new-meeting marks: every part is a day session of its own, so the voice check and the
/// too-short rule apply to each. Every time here is invented.
final class DaySessionPartsTests: XCTestCase {
    private var work: URL!
    private let dayStart = Date(timeIntervalSince1970: 1_800_000_000)
    private var takeStart: Date { dayStart.addingTimeInterval(3_600) }

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("parts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: work) }

    private func writeTake() throws {
        try DaySession(take: 3, dayStarted: dayStart).save(workDir: work, base: "take")
    }

    func testMarksOfADayTakeBecomePartsThatAreEachADaySessionWithTheirOwnStart() throws {
        try writeTake()
        var marks = NewMeetingMarks()
        XCTAssertTrue(marks.add(at: 600))
        XCTAssertTrue(marks.add(at: 1_500))
        let plan = marks.plan(duration: 2_400, samples: [])
        XCTAssertEqual(plan.cuts, [600, 1_500])
        let starts = [takeStart] + plan.cuts.map { takeStart.addingTimeInterval($0) }

        let written = try DaySessionParts.write(workDir: work, takeBase: "take", partBases: ["b", "c"],
                                                starts: Array(starts.dropFirst()), takeStarted: takeStart, takeSeconds: 600)

        XCTAssertTrue(written)
        let all = ["take", "b", "c"].map { DaySession.load(workDir: work, base: $0) }
        XCTAssertEqual(all.compactMap(\.?.take), [3, 3, 3])
        XCTAssertEqual(all.compactMap(\.?.dayStarted), [dayStart, dayStart, dayStart])
        XCTAssertEqual(all.compactMap(\.?.started), starts)
        XCTAssertEqual(all.compactMap(\.?.kept), [], "each part is still to be judged")
    }

    func testATakeThatWasNoDaySessionMakesNoneForItsParts() throws {
        let written = try DaySessionParts.write(workDir: work, takeBase: "take", partBases: ["b"],
                                                starts: [takeStart], takeStarted: takeStart, takeSeconds: 600)
        XCTAssertFalse(written)
        XCTAssertNil(DaySession.load(workDir: work, base: "b"))
    }

    func testPartsThatWereNeverCutLoseTheirSidecar() throws {
        try writeTake()
        _ = try DaySessionParts.write(workDir: work, takeBase: "take", partBases: ["b", "c"],
                                      starts: [takeStart, takeStart], takeStarted: takeStart, takeSeconds: 600)
        DaySessionParts.remove(workDir: work, bases: ["b"])
        XCTAssertNil(DaySession.load(workDir: work, base: "b"))
        XCTAssertNotNil(DaySession.load(workDir: work, base: "c"))
        XCTAssertNotNil(DaySession.load(workDir: work, base: "take"))
    }

    func testASidecarFromBeforeTheStartFieldStillLoads() throws {
        let old = #"{"dayStarted":"2026-12-04T09:00:00Z","take":1,"version":1}"#
        try Data(old.utf8).write(to: DaySession.url(workDir: work, base: "old"))
        let loaded = try XCTUnwrap(DaySession.load(workDir: work, base: "old"))
        XCTAssertNil(loaded.started)
    }
}

/// A day take is not cut into parts with nothing in them (`SplitPlan.withoutSilentParts`). Levels are invented.
final class DaySilentPartsTests: XCTestCase {
    /// One sample a second; `talk` are the stretches with speech on the microphone.
    private func samples(_ duration: Int, talk: [Range<Int>]) -> [TwoMeetingsSplit.Sample] {
        (0..<duration).map { s in
            TwoMeetingsSplit.Sample(seconds: 1, mic: talk.contains { $0.contains(s) } ? 0.05 : 0.0002, system: 0)
        }
    }

    private func cuts(_ marks: [Double], duration: Int, talk: [Range<Int>]) -> [Double] {
        SplitPlan(cuts: marks, duration: Double(duration)).withoutSilentParts(samples: samples(duration, talk: talk)).cuts
    }

    func testOneCallInAQuietTakeStaysOneRecording() {
        XCTAssertEqual(cuts([600, 900], duration: 1_140, talk: [600..<900]), [])
    }

    func testTwoCallsWithAQuietGapAreCutOnceAtTheSecondStart() {
        XCTAssertEqual(cuts([300, 420], duration: 700, talk: [0..<300, 420..<700]), [420])
    }

    func testTalkAroundACallKeepsBothCuts() {
        XCTAssertEqual(cuts([300, 600], duration: 900, talk: [0..<300, 300..<600, 600..<900]), [300, 600])
    }

    func testATakeWithNothingInItIsNotCut() {
        XCTAssertEqual(cuts([300, 600], duration: 900, talk: []), [])
    }

    func testAPartNeedsFiveSecondsOfSoundAsASessionDoes() {
        XCTAssertEqual(cuts([300], duration: 600, talk: [0..<300, 400..<404]), [])
        XCTAssertEqual(cuts([300], duration: 600, talk: [0..<300, 400..<408]), [300])
    }

    func testWithoutLevelsThePlanIsLeftAlone() {
        XCTAssertEqual(SplitPlan(cuts: [300], duration: 600).withoutSilentParts(samples: []).cuts, [300])
    }

    func testTheLogLineSaysWhyACutWasNotUsed() {
        let plan = SplitPlan(cuts: [600, 900], duration: 1_140, dropped: [.init(time: 5)])
            .withoutSilentParts(samples: samples(1_140, talk: [0..<900]))
        XCTAssertEqual(plan.logLine(marksSet: 3),
                       "3 new-meeting marks set, 1 used, 1 dropped (a part would be under 30 s), "
                       + "1 dropped (a part would have no sound), 2 parts")
        let onlySilent = SplitPlan(cuts: [600, 900], duration: 1_140).withoutSilentParts(samples: samples(1_140, talk: [0..<900]))
        XCTAssertEqual(onlySilent.logLine(marksSet: 2),
                       "2 new-meeting marks set, 1 used, 1 dropped (a part would have no sound), 2 parts")
    }

    func testAMergedCutIsCountedAsNotUsedAndTheHeadingsMatch() {
        let plan = SplitPlan(cuts: [600, 900], duration: 1_140)
            .withoutSilentParts(samples: samples(1_140, talk: [0..<900]))
        XCTAssertEqual(plan.cuts, [600])
        XCTAssertEqual(plan.droppedSilent, 1)
        XCTAssertEqual(plan.dropped.map(\.time), [])
        XCTAssertEqual(plan.headings.count, 2)
    }
}
