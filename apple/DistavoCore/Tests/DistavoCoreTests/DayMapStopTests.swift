import XCTest
@testable import DistavoCore

/// What the app asks of the day map at Stop and shows in its window (`DayMapStop`). Pure; the window, the recorder
/// and the files are the app target's. Times are invented; the time zone is injected (never the machine's).
final class DayMapStopTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-08 10:00:00 UTC.
    private let takeStart = Date(timeIntervalSince1970: 1_796_724_000)

    /// A day: conversation 0-23 min, solo to 169 min (with 21 min of silence in it), conversation to 215 min.
    private var map: DayMap.Map {
        DayMap.Map(duration: 215 * 60, blocks: [],
                   parts: [.init(kind: .conversation, start: 0, end: 23 * 60),
                           .init(kind: .solo, start: 23 * 60, end: 169 * 60, silence: 21 * 60),
                           .init(kind: .conversation, start: 169 * 60, end: 215 * 60)])
    }

    // MARK: Whether to offer the map

    func testOfferedWhenSomebodyEndedTheRecordingAndTheMapHasAChoice() {
        for stop in [AskLaterPolicy.StopKind.manual, .callEnded] {
            XCTAssertTrue(DayMapStop.offers(dayMapOn: true, stop: stop, hasMarksPlan: false, map: map), "\(stop)")
        }
    }

    func testNotOfferedWithTheOptionOff() {
        XCTAssertFalse(DayMapStop.offers(dayMapOn: false, stop: .manual, hasMarksPlan: false, map: map))
    }

    func testNotOfferedWhenNobodyEndedTheRecording() {
        for stop in [AskLaterPolicy.StopKind.silence, .durationCap, .quitting, .daySession] {
            XCTAssertFalse(DayMapStop.offers(dayMapOn: true, stop: stop, hasMarksPlan: false, map: map), "\(stop)")
        }
    }

    func testTheOwnersMarksWin() {
        XCTAssertFalse(DayMapStop.offers(dayMapOn: true, stop: .manual, hasMarksPlan: true, map: map))
    }

    func testNotOfferedWithoutAMapOrWithoutAChoice() {
        XCTAssertFalse(DayMapStop.offers(dayMapOn: true, stop: .manual, hasMarksPlan: false, map: nil))
        let one = DayMap.Map(duration: 7200, blocks: [], parts: [.init(kind: .conversation, start: 0, end: 7200)])
        XCTAssertFalse(DayMapStop.offers(dayMapOn: true, stop: .manual, hasMarksPlan: false, map: one))
    }

    // MARK: Names

    func testEachOutputIsNamedByItsOwnStart() {
        let starts = DayMapStop.starts(takeStart: takeStart, outputs: map.outputs)
        // Conversations at 0 and 169 min, then the day log at 23 min, in the order of time.
        XCTAssertEqual(starts, [takeStart, takeStart.addingTimeInterval(23 * 60), takeStart.addingTimeInterval(169 * 60)])
    }

    // MARK: Rows of the window

    func testRowsShowClockRangeKindAndLength() {
        let rows = DayMapStop.rows(map: map, takeStart: takeStart, timeZone: utc)
        XCTAssertEqual(rows.map(\.clock), ["10:00-10:23", "10:23-12:49", "12:49-13:35"])
        XCTAssertEqual(rows.map(\.minutes), ["23 min", "2 h 26 min", "46 min"])
        XCTAssertEqual(rows.map(\.kind), [.conversation, .solo, .conversation])
        XCTAssertEqual(rows.map(\.index), [0, 1, 2])
        XCTAssertEqual(rows.map(\.kindTitle), ["Conversation", "Day log", "Conversation"])
    }

    func testASilenceOfAMinuteOrMoreIsSaidAndAShorterOneIsNot() {
        let rows = DayMapStop.rows(map: map, takeStart: takeStart, timeZone: utc)
        XCTAssertNil(rows[0].silenceNote)
        XCTAssertEqual(rows[1].silenceNote, "includes 21 min of silence")
        var short = map
        short.parts[1].silence = 59
        XCTAssertNil(DayMapStop.rows(map: short, takeStart: takeStart, timeZone: utc)[1].silenceNote)
    }

    func testTheOwnersCorrectionsReachTheRows() {
        let relabelled = map.relabelling(0, as: .solo).mergingWithPrevious(2)
        let rows = DayMapStop.rows(map: relabelled, takeStart: takeStart, timeZone: utc)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].kind, .solo)
        XCTAssertEqual(rows[1].clock, "10:23-13:35")
        XCTAssertEqual(rows[1].silenceNote, "includes 21 min of silence")
    }

    func testCuttingNeedsAtLeastTwoFiles() {
        XCTAssertTrue(DayMapStop.canCut(map))
        // Everything a day log: one file, which is the whole take. Nothing to cut.
        let allSolo = map.relabelling(0, as: .solo).relabelling(2, as: .solo)
        XCTAssertFalse(DayMapStop.canCut(allSolo))
        let one = DayMap.Map(duration: 7200, blocks: [], parts: [.init(kind: .conversation, start: 0, end: 7200)])
        XCTAssertFalse(DayMapStop.canCut(one))
    }

    func testTheSummaryTellsWhatCuttingWouldMake() {
        XCTAssertEqual(DayMapStop.summary(map), "2 conversations and a day log")
        XCTAssertEqual(DayMapStop.summary(map.relabelling(2, as: .solo)), "1 conversation and a day log")
        XCTAssertEqual(DayMapStop.summary(map.relabelling(0, as: .solo).relabelling(2, as: .solo)), "a day log")
    }

    // MARK: The timeline

    private var mapWithBlocks: DayMap.Map {
        DayMap.Map(duration: 12_900,
                   blocks: [.init(kind: .conversation, start: 0, end: 1380), .init(kind: .solo, start: 1380, end: 3000),
                            .init(kind: .silence, start: 3000, end: 4000), .init(kind: .solo, start: 4000, end: 9000),
                            .init(kind: .conversation, start: 9000, end: 12_900)],
                   parts: [.init(kind: .conversation, start: 0, end: 1380),
                           .init(kind: .solo, start: 1380, end: 9000, silence: 1000),
                           .init(kind: .conversation, start: 9000, end: 12_900)])
    }

    func testTheTimelineHasABandForEveryBlockAndCoversTheTake() {
        let bands = DayMapStop.bands(map: mapWithBlocks)
        XCTAssertEqual(bands.map(\.kind), [.conversation, .solo, .silence, .solo, .conversation])
        XCTAssertEqual(bands.first?.start, 0)
        XCTAssertEqual(bands.last?.end, 12_900)
    }

    func testTheTimelineFollowsTheOwnersCorrectionsButSilenceStaysSilence() {
        let bands = DayMapStop.bands(map: mapWithBlocks.relabelling(0, as: .solo).relabelling(2, as: .solo))
        XCTAssertEqual(bands.map(\.kind), [.solo, .solo, .silence, .solo, .solo])
    }

    // MARK: What a cut part says about itself

    func testStatusFollowsTheFilesOnDisk() {
        XCTAssertEqual(DayMapStop.status(noteExists: false, processing: false, failed: false), .waiting)
        XCTAssertEqual(DayMapStop.status(noteExists: false, processing: true, failed: false), .transcribing)
        XCTAssertEqual(DayMapStop.status(noteExists: true, processing: false, failed: false), .noteWritten)
        XCTAssertEqual(DayMapStop.status(noteExists: false, processing: false, failed: true), .failed)
        // A note that exists wins over a stale marker; a failure wins over a running one.
        XCTAssertEqual(DayMapStop.status(noteExists: true, processing: true, failed: true), .noteWritten)
        XCTAssertEqual(DayMapStop.status(noteExists: false, processing: true, failed: true), .failed)
    }

    func testStatusLines() {
        XCTAssertEqual(DayMapStop.statusLine(.waiting), "Waiting")
        XCTAssertEqual(DayMapStop.statusLine(.transcribing), "Transcribing")
        XCTAssertEqual(DayMapStop.statusLine(.noteWritten), "Note written")
        XCTAssertEqual(DayMapStop.statusLine(.failed), "Failed")
    }

    // MARK: Words

    func testTheNoticeAdaptsToHowManyFilesWereMade() {
        XCTAssertEqual(DayMapStop.savedNotice(conversations: 3, dayLog: true).title, "Saved as 3 conversations and a day log")
        XCTAssertEqual(DayMapStop.savedNotice(conversations: 1, dayLog: true).title, "Saved as 1 conversation and a day log")
        XCTAssertEqual(DayMapStop.savedNotice(conversations: 2, dayLog: false).title, "Saved as 2 conversations")
        XCTAssertEqual(DayMapStop.savedNotice(conversations: 0, dayLog: true).title, "Saved as a day log")
        XCTAssertEqual(DayMapStop.savedNotice(conversations: 1, dayLog: false).title, "Saved as 1 conversation")
        XCTAssertFalse(DayMapStop.savedNotice(conversations: 2, dayLog: true).body.isEmpty)
    }

    func testTheFailureLineNamesTheReasonAndNeverAFile() {
        XCTAssertEqual(DayMapStop.failureReason(DayMapCut.CutError.clockMismatch), "the file and the clock differ")
        XCTAssertEqual(DayMapStop.failureReason(DayMapCut.CutError.nameTaken), "a file name was taken")
        XCTAssertEqual(DayMapStop.failureReason(CancellationError()), "cancelled")
        // A system error carries a path in its text: it is never copied into the log.
        let system = NSError(domain: NSCocoaErrorDomain, code: 4, userInfo: [NSLocalizedDescriptionKey: "/Users/x/secret.wav"])
        XCTAssertEqual(DayMapStop.failureReason(system), "a write failed")
        XCTAssertFalse(DayMapStop.failureLine(duration: 7 * 3600 + 12 * 60, reason: "a write failed").contains("/"))
        XCTAssertEqual(DayMapStop.failureLine(duration: 7 * 3600 + 12 * 60, reason: "no room"),
                       "Day map of a recording of 7:12:00: not cut (no room); saved as one")
    }

    // MARK: Who was there

    func testNamesAreAddedToTheOtherParticipants() {
        XCTAssertEqual(DayMapStop.participantsLine(existing: nil, names: "Anna, Pere"), "Other participants: Anna, Pere")
        XCTAssertNil(DayMapStop.participantsLine(existing: nil, names: "   "))
    }

    func testTheOwnersRoleAndTheInPersonLineStay() {
        let existing = "Marc (Marc, me): consultant. In-person meeting recorded with one microphone. Other participants: Edward"
        XCTAssertEqual(DayMapStop.participantsLine(existing: existing, names: "Anna, Pere"),
                       "Marc (Marc, me): consultant. In-person meeting recorded with one microphone. Other participants: Anna, Pere")
        XCTAssertEqual(DayMapStop.participantsLine(existing: "Marc (me): consultant", names: "Anna"),
                       "Marc (me): consultant. Other participants: Anna")
    }

    func testTheFieldStartsFromWhatIsSaved() {
        XCTAssertEqual(DayMapStop.namesField(from: "Marc (me): consultant. Other participants: Anna, Pere"), "Anna, Pere")
        XCTAssertEqual(DayMapStop.namesField(from: nil), "")
    }

    func testTypedNamesAreOneTidyLine() {
        XCTAssertEqual(DayMapStop.cleanNames("  Anna,\nPere \u{202E}x\u{0007} "), "Anna, Pere x")
        XCTAssertEqual(DayMapStop.cleanNames(String(repeating: "a", count: 900)).count, DayMapStop.namesLimit)
    }

    // MARK: A day rebuilt from its records

    private func record(take: String, start: Date?, kind: DayMap.Kind, _ ranges: [(Double, Double)], siblings: [String]) -> DayMapRecord {
        DayMapRecord(take: take, takeStart: start, kind: kind, ranges: ranges.map { .init(start: $0.0, end: $0.1) },
                     siblings: siblings, unattended: false)
    }

    func testTheNewestTakeIsRebuiltInTimeOrder() throws {
        let old = takeStart.addingTimeInterval(-86_400)
        let items: [DayMapStop.StoredRecord] = [
            .init(base: "B", record: record(take: "T2", start: takeStart, kind: .solo, [(1380, 1500), (4000, 4100)], siblings: ["A", "B", "C"]), modified: takeStart),
            .init(base: "C", record: record(take: "T2", start: takeStart, kind: .conversation, [(10_140, 12_900)], siblings: ["A", "B", "C"]), modified: takeStart),
            .init(base: "A", record: record(take: "T2", start: takeStart, kind: .conversation, [(0, 1380)], siblings: ["A", "B", "C"]), modified: takeStart),
            .init(base: "Z", record: record(take: "T1", start: old, kind: .conversation, [(0, 600)], siblings: ["Z"]), modified: old),
        ]
        let day = try XCTUnwrap(DayMapStop.day(from: items, timeZone: utc))
        XCTAssertEqual(day.take, "T2")
        XCTAssertEqual(day.parts.map(\.base), ["A", "B", "C"])
        XCTAssertEqual(day.parts.map(\.kind), [.conversation, .solo, .conversation])
        XCTAssertEqual(day.parts.map(\.clock), ["10:00-10:23", "10:23-11:08", "12:49-13:35"])
        XCTAssertEqual(day.parts.map(\.minutes), ["23 min", "4 min", "46 min"])   // a day log counts its stretches only
    }

    func testWithoutTheTakesStartTheRowsSayHowFarIntoTheTake() throws {
        let items: [DayMapStop.StoredRecord] = [
            .init(base: "A", record: record(take: "T", start: nil, kind: .conversation, [(0, 1380)], siblings: ["A"]), modified: takeStart)]
        let day = try XCTUnwrap(DayMapStop.day(from: items, timeZone: utc))
        XCTAssertEqual(day.parts[0].clock, "0:00-23:00")
    }

    func testNoRecordsNoDay() {
        XCTAssertNil(DayMapStop.day(from: [], timeZone: utc))
    }

    func testStageTwoRowOfAConversationAsksWhoWasThereAndTheDayLogDoesNot() throws {
        let items: [DayMapStop.StoredRecord] = [
            .init(base: "A", record: record(take: "T", start: takeStart, kind: .conversation, [(0, 1380)], siblings: ["A", "B"]), modified: takeStart),
            .init(base: "B", record: record(take: "T", start: takeStart, kind: .solo, [(1380, 2000)], siblings: ["A", "B"]), modified: takeStart)]
        let day = try XCTUnwrap(DayMapStop.day(from: items, timeZone: utc))
        XCTAssertEqual(day.parts.map(\.asksWhoWasThere), [true, false])
    }

    func testLengthsAndHourTicks() {
        XCTAssertEqual(DayMapStop.length(26 * 60), "26 min")
        XCTAssertEqual(DayMapStop.length(144 * 60), "2 h 24 min")
        XCTAssertEqual(DayMapStop.length(7200), "2 h")
        XCTAssertEqual(DayMapStop.length(5), "1 min")
        let utc = TimeZone(identifier: "UTC")!
        let start = Date(timeIntervalSince1970: 1_796_724_000 + 313)   // 10:05:13 UTC
        let ticks = DayMapStop.hourTicks(takeStart: start, duration: 14_295, timeZone: utc)
        XCTAssertEqual(ticks.map(\.label), ["11:00", "12:00", "13:00", "14:00"])
        XCTAssertEqual(ticks.first?.offset ?? 0, 3287, accuracy: 0.5)
        XCTAssertTrue(DayMapStop.hourTicks(takeStart: start, duration: 0, timeZone: utc).isEmpty)
    }
}
