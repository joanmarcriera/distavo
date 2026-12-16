import XCTest
@testable import DistavoCore

/// Whisper's stock phrases on silence (Vikunja #4025, 22 Oct calls): an 80-minute recording with the mic
/// in its case came back as "Thank you for watching" about 20 times and "you you you"; the summary then
/// invented a meeting from it. Only WHOLE segments that are one of those phrases are dropped.
final class SilenceHallucinationTests: XCTestCase {

    private func seg(_ text: String, _ speaker: String = "SPEAKER_00") -> Segment {
        Segment(speaker: speaker, text: text)
    }

    func testKnownSilencePhrasesAreDropped() {
        for phrase in ["Thank you for watching.", "Thanks for watching!", "THANK YOU FOR WATCHING",
                       "you you you", "You, you, you, you.", "Subtitles by the Amara.org community",
                       "Subtítulos realizados por la comunidad de Amara.org", "¡Gracias por ver el video!",
                       "Please subscribe."] {
            XCTAssertTrue(TranscriptCleaner.isSilenceHallucination(phrase), phrase)
        }
    }

    func testRealSpeechIsKept() {
        for phrase in ["Thank you.", "Thank you, Harry.", "you know what I mean", "you you",
                       "Thank you for watching the demo yesterday, it helped.", "Gràcies.", "Do you?"] {
            XCTAssertFalse(TranscriptCleaner.isSilenceHallucination(phrase), phrase)
        }
    }

    func testCleanSkipsHallucinatedSegmentsAndKeepsTheVoicemail() {
        var segments = Array(repeating: seg("Thank you for watching."), count: 20)
        segments.append(seg("Hi Jamie, it is Marc, the second offer is the one I want, call me back."))
        segments.append(seg("you you you"))
        let clean = TranscriptCleaner.clean(segments)
        XCTAssertFalse(clean.lowercased().contains("watching"))
        XCTAssertFalse(clean.contains("you you"))
        XCTAssertTrue(clean.contains("the second offer is the one I want"))
    }

    /// A recording that is nothing but those phrases has no transcript: the pipeline's
    /// "empty transcript" path, never a note invented from them.
    func testOnlyHallucinationsCleansToEmpty() {
        let clean = TranscriptCleaner.clean([seg("Thank you for watching."), seg("you you you", "SPEAKER_01")])
        XCTAssertTrue(clean.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: The timed twin (.segments.json) follows the clean transcript (#4025 follow-up)

    private func timed(_ text: String, _ start: Double, _ end: Double, _ speaker: String? = "SPEAKER_00",
                       words: [TranscriptSegments.Word]? = nil) -> TranscriptSegments.Segment {
        TranscriptSegments.Segment(start: start, end: end, text: text, speaker: speaker, words: words)
    }

    func testSegmentsDropWholeSilencePhrasesAndLeaveTheRestUntouched() {
        let w = [TranscriptSegments.Word(word: "Hi", start: 40, end: 40.4, speaker: "SPEAKER_01")]
        let kept1 = timed("Hi Jamie, it is Marc.", 40, 43, "SPEAKER_01", words: w)
        let kept2 = timed("Thank you.", 60.5, 61.25)
        let input = TranscriptSegments(segments: [
            timed("Thank you for watching.", 0, 5), timed("Thank you for watching.", 5, 10), kept1,
            timed("you you you", 50, 52), kept2,
            timed("Subtitles by the Amara.org community", 70, 75),
        ])
        let out = input.droppingSilenceHallucinations()
        XCTAssertEqual(out.segments, [kept1, kept2])   // order, timings, words and speakers untouched
        XCTAssertEqual(out.version, input.version)
    }

    /// The same rule as the clean transcript: a sound tag around the phrase does not hide it.
    func testSegmentRuleMatchesTheCleanTranscriptRule() {
        let input = TranscriptSegments(segments: [
            timed("[Music] Thank you for watching.", 0, 3), timed("Thank you for watching the demo.", 3, 6),
        ])
        XCTAssertEqual(input.droppingSilenceHallucinations().segments.map(\.text), ["Thank you for watching the demo."])
    }

    /// `clean` skips a segment that is only a sound tag; the timed twin holds the same turns.
    func testSegmentsEmptyAfterSoundTagsAreDroppedLikeClean() {
        let input = TranscriptSegments(segments: [
            timed("*music*", 0, 2), timed("[BLANK_AUDIO]", 2, 4), timed("(applause)", 4, 5),
            timed("Real words here.", 5, 7), timed("Thank you for watching.", 7, 9),
        ])
        XCTAssertEqual(input.droppingSilenceHallucinations().segments.map(\.text), ["Real words here."])
        let clean = TranscriptCleaner.clean(input.segments.map { Segment(speaker: $0.speaker ?? "SPEAKER_00", text: $0.text) })
        XCTAssertEqual(clean, "[SPEAKER_00]\nReal words here.")
    }

    func testNothingToDropReturnsTheSameValue() {
        let input = TranscriptSegments(segments: [timed("Real words here.", 0, 2)])
        XCTAssertEqual(input.droppingSilenceHallucinations(), input)
    }

    private func env() throws -> (Config, URL, URL) {
        let root = TestTemp.root.appendingPathComponent("distavo-silseg-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        return (cfg, input, root.appendingPathComponent("work"))
    }

    /// End to end: the saved `.segments.json` carries no silence phrase, the real segments keep their timings.
    func testPipelineSavesNoSilencePhrasesInSegmentsJSON() async throws {
        let (cfg, input, work) = try env()
        let result: [String: Any] = ["segments": [
            ["speaker": "SPEAKER_00", "text": "Thank you for watching.", "start": 0.0, "end": 5.0],
            ["speaker": "SPEAKER_00", "text": "Hi Jamie, the second offer is the one I want.", "start": 41.5, "end": 46.0],
            ["speaker": "SPEAKER_00", "text": "you you you", "start": 46.0, "end": 48.0],
        ]]
        let deps = PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in result },
            ollamaReachable: { _ in true },
            summarise: { _, _, _, _ in PipelineTests.validNote },
            audioDurationSeconds: { _ in nil })
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let saved = try XCTUnwrap(TranscriptSegments.load(workDir: work, base: r.base))
        XCTAssertEqual(saved.segments.count, 1)
        XCTAssertEqual(saved.segments[0].start, 41.5)
        XCTAssertEqual(saved.segments[0].end, 46.0)
        XCTAssertTrue(saved.segments[0].text.hasPrefix("Hi Jamie"))
    }
}
