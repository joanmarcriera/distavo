import XCTest
import CoreML
@testable import DistavoEmbedded
@testable import DistavoCore

/// Measures `SpeechDetector` + `SpeechGate` on recordings already on this Mac, to choose the gate's limits.
///
///   DISTAVO_SPEECH_GATE_LIVE=1 \
///   DISTAVO_SPEECH_GATE_LIST=/abs/list.tsv     # one line per take: <recording path>\t<segments.json or empty>\t<tag> \
///   DISTAVO_SPEECH_GATE_TMP=/abs/folder        # work WAVs are made here and removed after each take \
///   swift test --filter SpeechGateMeasureLiveTests
///
/// Read-only on the recordings. **Privacy:** prints numbers and the tag only: no path, no name, no text.
final class SpeechGateMeasureLiveTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testMeasureTakes() async throws {
        try XCTSkipUnless(env["DISTAVO_SPEECH_GATE_LIVE"] == "1", "set DISTAVO_SPEECH_GATE_LIVE=1")
        let list = try String(contentsOfFile: XCTUnwrap(env["DISTAVO_SPEECH_GATE_LIST"]), encoding: .utf8)
        let tmp = URL(fileURLWithPath: try XCTUnwrap(env["DISTAVO_SPEECH_GATE_TMP"]))
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let huge = Double.greatestFiniteMagnitude
        for (index, line) in list.split(separator: "\n").enumerated() {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let wav = tmp.appendingPathComponent("take-\(index).wav")
            defer { try? FileManager.default.removeItem(at: wav) }
            do { try await AudioConverter.convertToWav(source: URL(fileURLWithPath: parts[0]), dest: wav) } catch {
                print("MEASURE\t\(index)\t\(parts[2])\tconvert-failed"); continue
            }
            var words = -1
            if !parts[1].isEmpty, let data = FileManager.default.contents(atPath: parts[1]),
               let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
               let segments = json["segments"] as? [[String: Any]] {
                words = segments.reduce(0) { $0 + (($1["text"] as? String)?.spokenWordCount ?? 0) }
            }
            let seconds = AudioConverter.durationSeconds(of: wav) ?? -1
            let started = Date()
            let activity = await SpeechDetector.activity(wav: wav)
            let elapsed = Date().timeIntervalSince(started)
            guard let activity else { print("MEASURE\t\(index)\t\(parts[2])\tno-answer"); continue }
            for on in [0.5, 0.8, 0.9, 0.95] {
                for minRun in [0.25, 0.5, 1.0] {
                    let limits = SpeechGate.Limits(onThreshold: on, offThreshold: on - 0.15, minRunSeconds: minRun,
                                                   maxSpeechSeconds: huge, maxRunSeconds: huge)
                    guard case .noSpeech(let m) = SpeechGate.assess(activity, takeSeconds: seconds, limits: limits) else {
                        print("MEASURE\t\(index)\t\(parts[2])\tunknown"); continue
                    }
                    print(String(format: "MEASURE\t%d\t%@\t%.1f\t%d\t%.2f\t%.2f\t%.2f\t%.2f\t%.2f",
                                 index, parts[2], seconds, words, on, minRun,
                                 m.speechSeconds, m.longestRunSeconds, elapsed))
                }
            }
        }
    }
}
