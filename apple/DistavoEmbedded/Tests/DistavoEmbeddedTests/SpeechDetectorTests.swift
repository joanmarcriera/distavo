import XCTest
@testable import DistavoEmbedded
import DistavoCore

/// The parts of `SpeechDetector` that need no model: how a window's scores become speech probabilities, how many
/// frames of a window are real audio, and that a missing model means "no answer" (never a download).
final class SpeechDetectorTests: XCTestCase {
    func testSpeechProbabilityIsEverythingButTheSilenceClass() {
        // Log-probabilities as the model gives them: class 0 is "nobody speaks".
        let silent: [Float] = [log(0.94), log(0.01), log(0.01), log(0.01), log(0.01), log(0.01), log(0.01)]
        XCTAssertEqual(SpeechDetector.speechProbability(scores: silent), 0.06, accuracy: 1e-5)
        let speech: [Float] = [log(0.10), log(0.60), log(0.10), log(0.05), log(0.05), log(0.05), log(0.05)]
        XCTAssertEqual(SpeechDetector.speechProbability(scores: speech), 0.90, accuracy: 1e-5)
        // Raw scores give the same answer as their log-softmax.
        XCTAssertEqual(SpeechDetector.speechProbability(scores: silent.map { $0 + 7 }), 0.06, accuracy: 1e-5)
    }

    func testAScoreThatIsNotANumberStaysNotANumber() {
        XCTAssertTrue(SpeechDetector.speechProbability(scores: [.nan, 0, 0, 0, 0, 0, 0]).isNaN)
        XCTAssertTrue(SpeechDetector.speechProbability(scores: []).isNaN)
    }

    /// The last window is zero-padded: its frames past the end of the audio are not the take.
    func testOnlyTheFramesWithAudioAreKept() {
        XCTAssertEqual(SpeechDetector.frameCount(samples: 160_000), 589)
        XCTAssertEqual(SpeechDetector.frameCount(samples: 80_000), 295)
        XCTAssertEqual(SpeechDetector.frameCount(samples: 1), 1)
        XCTAssertEqual(SpeechDetector.frameCount(samples: 0), 0)
        // What is kept always covers the audio.
        for samples in [1, 271, 4_000, 159_999, 160_000] {
            XCTAssertGreaterThanOrEqual(Double(SpeechDetector.frameCount(samples: samples)) * SpeechDetector.frameSeconds,
                                        Double(samples) / 16_000 - 1e-9, "\(samples)")
        }
    }

    func testWithoutTheModelThereIsNoAnswer() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("pyannote_segmentation.mlmodelc")
        let answer = await SpeechDetector.activity(wav: folder.appendingPathComponent("take.wav"), model: missing)
        XCTAssertNil(answer)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "it must not fetch or create anything")
    }
}
