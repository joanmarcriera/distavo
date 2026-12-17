import XCTest
@testable import DistavoCore

/// One sample from many stretches, the stretches themselves, and cancelled titles (2026-12-16).
final class VoiceConsensusTests: XCTestCase {
    private func v(_ i: Int, tilt: Float = 0) -> [Float] {
        var out = [Float](repeating: 0, count: 8); out[i] = 1; out[(i + 1) % 8] = tilt; return out
    }
    private func seg(_ start: Double, _ end: Double, words: Int, _ speaker: String = "SPEAKER_00") -> TranscriptSegments.Segment {
        .init(start: start, end: end, text: Array(repeating: "word", count: words).joined(separator: " "), speaker: speaker)
    }

    func testNoiseStretchesAreLeftOutOfTheSample() throws {
        guard case .voice(let s) = VoiceConsensus.combine([v(1), v(1, tilt: 0.2), v(1), v(1, tilt: 0.1), v(5)]) else {
            return XCTFail("four of five agree: one voice")
        }
        XCTAssertGreaterThan(VoiceProfileStore.cosine(s, v(1)), 0.98)
        XCTAssertEqual(s[5], 0)
    }

    func testALabelOfSeveralPeopleHasNoSample() {
        XCTAssertEqual(VoiceConsensus.combine([v(0), v(0), v(3), v(3), v(5), v(6)]), .severalVoices)
        XCTAssertEqual(VoiceConsensus.combine([]), .none)
        XCTAssertEqual(VoiceConsensus.combine([[0, 0], [.nan, 1]]), .none)
        if case .voice = VoiceConsensus.combine([v(0), v(4)]) {} else { XCTFail("two stretches are too few to refuse") }
    }

    func testSilenceStretchedOverAFewWordsIsNotSampled() {
        // The fault of 2026-12-16: the longest "turn" was 126 s with 9 words in it.
        let speech = (0..<4).map { seg(Double($0) * 20, Double($0) * 20 + 8, words: 20) }
        let r = VoiceSampler.ranges(for: speech + [seg(100, 226, words: 9)])["SPEAKER_00"]!
        XCTAssertEqual(r.count, 4)
        XCTAssertTrue(r.allSatisfy { $0.upperBound < 100 })
        XCTAssertNil(VoiceSampler.ranges(for: [seg(0, 126, words: 9)])["SPEAKER_00"])
    }

    func testStretchesAreShortAndSpreadOverTheRecording() {
        let r = VoiceSampler.ranges(for: (0..<60).map { seg(Double($0) * 60, Double($0) * 60 + 40, words: 100) })["SPEAKER_00"]!
        XCTAssertEqual(r.count, VoiceSampler.maxStretches)
        XCTAssertTrue(r.allSatisfy { $0.upperBound - $0.lowerBound <= VoiceSampler.stretchSeconds + 1e-9 })
        XCTAssertGreaterThan(r.last!.lowerBound, 3000)
        // One monologue still fills the sample.
        XCTAssertEqual(VoiceSampler.ranges(for: [seg(0, 300, words: 700)])["SPEAKER_00"]?.count, VoiceSampler.maxStretches)
    }

    func testARefusedLabelIsReportedAndNeverNamedOrRemembered() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        var store = VoiceProfileStore(model: "m")
        XCTAssertTrue(store.enrol(name: "Anna", sample: v(1)))
        XCTAssertFalse(store.enrol(name: "Anna", sample: []))
        try store.save(supportDir: dir)
        let segments: [[String: Any]] = (0..<4).flatMap { i in ["SPEAKER_00", "SPEAKER_01"].enumerated().map { j, who in
            ["start": Double(i * 20 + j * 10), "end": Double(i * 20 + j * 10 + 8), "speaker": who,
             "text": "these are a few ordinary words for the turn"] } }
        let out = await VoiceRecognition.relabel(result: ["segments": segments], audio: dir, supportDir: dir, model: "m") { _, _ in
            ["SPEAKER_00": [], "SPEAKER_01": self.v(1)]
        }
        XCTAssertEqual(out.names.mapValues(\.name), ["SPEAKER_01": "Anna"])
        XCTAssertEqual(out.result[VoiceRecognition.severalVoicesKey] as? [String], ["SPEAKER_00"])
        XCTAssertNil(VoiceConsensus.footerNote(labels: []))
        XCTAssertTrue(VoiceConsensus.footerNote(labels: ["SPEAKER_00"])!.hasPrefix("SPEAKER_00 sounds like more than one person"))
    }

    func testWordsAreCountedInScriptsWithoutSpaces() {
        XCTAssertEqual("these are four words".spokenWordCount, 4)
        XCTAssertEqual("".spokenWordCount, 0)
        XCTAssertGreaterThan("วันนี้เราจะพูดคุยเกี่ยวกับโครงการใหม่ของบริษัท".spokenWordCount, 5)
        XCTAssertGreaterThan("今日は新しいプロジェクトについて話します".spokenWordCount, 5)
    }

    func testACancelledTitleIsRecognised() {
        for t in ["Canceled: Weekly", "Cancelled: Weekly", "[EXTERNAL] Canceled event with note: Weekly @ Wed", "CANCELLED",
                  "[EXTERNAL] Canceled event: Review", "Cancel·lat: Reunió", "Cancelado: Reunión"] {
            XCTAssertTrue(MeetingSchedule.isCancelledTitle(t), t)
        }
        for t in ["Cancelled orders review", "Review: cancelled orders", "Weekly", "", "Cancellation policy: draft"] {
            XCTAssertFalse(MeetingSchedule.isCancelledTitle(t), t)
        }
    }
}
