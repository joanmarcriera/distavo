import XCTest
@testable import DistavoCore

/// Vikunja #4021: the loader that reads the sidecars of one recording for the late "who was there?" form.
/// Invented data only; a fixed time zone and fixed dates, nothing reads the clock.
final class RecallAidsLoaderTests: XCTestCase {
    let utc = TimeZone(identifier: "UTC")!
    let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("recall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: work) }

    func load(evidenceStart: Date? = nil, audioSeconds: Double? = nil, callApp: String? = nil) -> DeferredQuestionContext {
        RecallAidsLoader.load(workDir: work, base: "b", evidenceStart: evidenceStart, audioSeconds: audioSeconds,
                              callApp: callApp, timeZone: utc)
    }

    let said = "We are hiring for the London team and the budget is 85000 pounds."

    func testNothingOnDiskAndNothingKnownGivesAnEmptyContextWithoutALine() {
        let c = load()
        XCTAssertTrue(c.isEmpty)
        XCTAssertNil(c.contextLine)
        XCTAssertFalse(c.hasAnythingToShow)
    }

    func testAContextLineAloneIsWorthShowing() {
        XCTAssertTrue(load(evidenceStart: t0, audioSeconds: 60).hasAnythingToShow)
    }

    func testFileDateAndDurationGiveTheLineBeforeAnyTranscriptExists() {
        let c = load(evidenceStart: t0, audioSeconds: 900, callApp: "Teams")
        XCTAssertEqual(c.contextLine, SpeakerRecallAids.contextLine(callApp: "Teams", start: t0, durationSeconds: 900, timeZone: utc))
        XCTAssertTrue(c.speakers.isEmpty, "a queued recording has no transcript yet")
        XCTAssertTrue(c.hasAnythingToShow)
    }

    func testTheFileSystemDateIsNotAParameterAtAll() {
        // No evidence of the start (no ask-later entry, no recordingStart, no recorder name / media date):
        // no time line, only the length. The matched event's own start is not the recording's start either.
        let c = load(audioSeconds: 900, callApp: "Teams")
        XCTAssertEqual(c.contextLine, "Teams, 15 min")
    }

    func testTheEventsOwnStartIsNeverUsedAsTheRecordingStart() throws {
        try CalendarMatchStore.save(CalendarMatch(title: "Sync", start: t0, end: t0.addingTimeInterval(1800)), workDir: work, base: "b")
        XCTAssertEqual(load(audioSeconds: 600).contextLine, "10 min")
    }

    func testAnAskLaterEntrysMeetingStartWinsOverEverything() throws {
        let asked = t0.addingTimeInterval(300)
        try AskLaterPolicy.save(AskLaterEntry(base: "b", due: nil, meetingStart: asked), workDir: work)
        try CalendarMatchStore.save(CalendarMatch(title: "Sync", start: t0, end: t0.addingTimeInterval(1800),
                                                  recordingStart: t0), workDir: work, base: "b")
        let c = load(evidenceStart: t0.addingTimeInterval(9999), audioSeconds: 600)
        XCTAssertEqual(c.contextLine, SpeakerRecallAids.contextLine(callApp: nil, start: asked, durationSeconds: 600, timeZone: utc))
    }

    func testClipsStartingAfterTheEndOfTheAudioAreDropped() throws {
        try TranscriptSegments(version: 1, segments: [
            .init(start: 6, end: 12, text: said, speaker: "SPEAKER_00"),
            .init(start: 500, end: 512, text: said + " again", speaker: "SPEAKER_01")]).save(workDir: work, base: "b")
        let c = load(evidenceStart: t0, audioSeconds: 60)
        XCTAssertEqual(c.speakers.map(\.speaker), ["SPEAKER_00"])
    }

    func testAFileThatIsThereIsMaterialisedAndAMissingOneIsNot() throws {
        let f = work.appendingPathComponent("r.wav")
        try Data([0]).write(to: f)
        XCTAssertTrue(RecallAidsLoader.isMaterialised(f))
        XCTAssertFalse(RecallAidsLoader.isMaterialised(work.appendingPathComponent("gone.wav")))
    }

    func testTheMatchedEventWinsOverTheFileDateForTheStart() throws {
        let rec = t0.addingTimeInterval(120)
        try CalendarMatchStore.save(CalendarMatch(title: "Weekly sync", start: t0, end: t0.addingTimeInterval(1800),
                                             attendees: ["Dana Whitfield"], recordingStart: rec), workDir: work, base: "b")
        let c = load(evidenceStart: t0.addingTimeInterval(9999), audioSeconds: 600)
        XCTAssertEqual(c.contextLine, SpeakerRecallAids.contextLine(callApp: nil, start: rec, durationSeconds: 600, timeZone: utc))
        XCTAssertEqual(c.eventTitle, "Weekly sync")
        XCTAssertEqual(c.attendees, ["Dana Whitfield"])
    }

    func testDurationFallsBackToTheEndOfTheLastSegment() throws {
        try TranscriptSegments(version: 1, segments: [
            .init(start: 6, end: 12, text: said, speaker: "SPEAKER_00"),
            .init(start: 700, end: 840, text: "ok", speaker: "SPEAKER_01")]).save(workDir: work, base: "b")
        let c = load(evidenceStart: t0)
        XCTAssertEqual(c.contextLine, SpeakerRecallAids.contextLine(callApp: nil, start: t0, durationSeconds: 840, timeZone: utc))
        XCTAssertEqual(c.speakers.map(\.speaker), ["SPEAKER_00"])
    }

    func testUnknownDurationStillGivesTheStartTime() {
        let c = load(evidenceStart: t0)
        let line = c.contextLine ?? ""
        XCTAssertFalse(line.isEmpty)
        XCTAssertFalse(line.contains("min"), line)
    }

    func testTypedNotesAndKeyMomentsAreRead() throws {
        try ScratchpadNotes(lines: [.init(offsetSeconds: 5, text: "pricing question", flagged: true)]).save(workDir: work, base: "b")
        try RecordingBookmarks(marks: [.init(offsetSeconds: 30, label: "Decision")]).save(workDir: work, base: "b")
        let c = load(evidenceStart: t0, audioSeconds: 60)
        XCTAssertEqual(c.typedNotes, ["pricing question"])
        XCTAssertEqual(c.keyMoments, ["Decision"])
    }

    func testAnotherRecordingsSidecarsAreNotRead() throws {
        try CalendarMatchStore.save(CalendarMatch(title: "Other", start: t0, end: t0.addingTimeInterval(60)), workDir: work, base: "b2")
        XCTAssertNil(load(evidenceStart: t0, audioSeconds: 60).eventTitle)
    }

    func testClipsStayInsideTheAudio() throws {
        try TranscriptSegments(version: 1, segments: [.init(start: 55, end: 56, text: said, speaker: "SPEAKER_00")])
            .save(workDir: work, base: "b")
        let c = load(evidenceStart: t0, audioSeconds: 60)
        XCTAssertEqual(c.speakers.first?.lines.first?.clipEnd, 60)
    }
}
