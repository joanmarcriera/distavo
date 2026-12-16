import XCTest
import DistavoCore
@testable import DistavoEmbedded

/// Faster-than-real-time replay of the live path, to find why the 8 h soak counted skipped audio while decodes
/// were never behind (`docs/live-transcript-spike.md`, "Long runs"). It drives the same pieces the engine uses
/// (`LiveSampleBuffer`, `LiveWindowPlanner`, `ParakeetLiveDecoder`, `LiveTranscriptStitcher`, the engine's settings)
/// in 100 ms steps on a simulated clock, without sleeping, and writes one JSON line per window to
/// `<out>/skip-replay.jsonl` (synthetic text only). Skipped unless `DISTAVO_SKIP_REPLAY` names a JSON file:
///
///   { "audio": "<stereo wav>", "models": "<parakeet model folder>", "seconds": 1400, "split": true,
///     "out": "<scratch folder>" }
final class LiveSkipReplayLiveTests: XCTestCase {

    struct Plan: Decodable {
        var audio: String
        var models: String
        var seconds: Double
        var split: Bool?
        var out: String
    }

    func testReplay() async throws {
        guard let path = ProcessInfo.processInfo.environment["DISTAVO_SKIP_REPLAY"] else {
            throw XCTSkip("set DISTAVO_SKIP_REPLAY to a plan JSON to replay the live path faster than real time")
        }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let sides = try LiveTranscriptSpikeLiveTests.loadSides(url: URL(fileURLWithPath: plan.audio), from: 0,
                                                               seconds: 1e9, split: plan.split ?? true)
        let fileSeconds = Double(sides.map(\.samples.count).max() ?? 0) / 16_000
        let decoder = try await ParakeetLiveDecoder.load(directory: URL(fileURLWithPath: plan.models), languageHint: nil)
        let settings = LiveTranscriber.Settings()
        try FileManager.default.createDirectory(atPath: plan.out, withIntermediateDirectories: true)
        let logURL = URL(fileURLWithPath: plan.out).appendingPathComponent("skip-replay.jsonl")
        try? FileManager.default.removeItem(at: logURL)

        struct SideState {
            var buffer: LiveSampleBuffer
            var planner: LiveWindowPlanner
            var stitcher: LiveTranscriptStitcher
            let samples: [Float]
        }
        var state: [LiveAudioSide: SideState] = [:]
        for s in sides {
            state[s.side] = SideState(buffer: LiveSampleBuffer(capacitySeconds: settings.bufferSeconds),
                                      planner: LiveWindowPlanner(settings: settings.planner),
                                      stitcher: LiveTranscriptStitcher(side: s.side, settings: settings.stitcher),
                                      samples: s.samples)
        }
        let block = 1_600
        let totalSamples = Int(plan.seconds * 16_000)
        var at = 0
        var skippedTotal = 0.0
        var committedWords = 0
        var windows = 0
        var finalDelays: [Double] = []      // window end minus line end, for every line that became final
        while at < totalSamples {
            for s in sides {
                state[s.side]!.buffer.append(LiveSoakLiveTests.loopedBlock(state[s.side]!.samples, at: at, count: block))
            }
            at += block
            for s in sides {
                var w = state[s.side]!
                guard let window = w.planner.nextWindow(available: w.buffer.endTime,
                                                        committedUntil: w.stitcher.committedUntil) else { continue }
                let before = w.stitcher.committedUntil
                let slice = w.buffer.slice(from: window.start, to: window.end)
                let t0 = Date()
                let raw = slice.count >= 4_800 ? try await decoder.decode(slice) : []
                w.planner.recordDecode(seconds: Date().timeIntervalSince(t0))
                let words = raw.map { LiveWord(text: $0.text, start: $0.start + window.start, end: $0.end + window.start) }
                let update = w.stitcher.ingest(LiveWindowDecode(windowStart: window.start, windowEnd: window.end, words: words))
                finalDelays += update.lines.filter(\.isFinal).map { window.end - $0.end }
                windows += 1
                skippedTotal += window.skippedSeconds
                committedWords += w.stitcher.newlyCommitted.count
                let fileTime = window.end.truncatingRemainder(dividingBy: fileSeconds)
                var line: [String: Any] = [
                    "side": "\(s.side)", "n": windows, "t_end": r2(window.end), "file_t_end": r2(fileTime),
                    "start": r2(window.start), "committed_before": r2(before),
                    "committed_after": r2(w.stitcher.committedUntil), "skipped": r2(window.skippedSeconds),
                    "words": words.map { [$0.text, r2($0.start), r2($0.end)] as [Any] },
                    "tentative": w.stitcher.tentative.map { [$0.text, r2($0.start), r2($0.end)] as [Any] },
                    "newly_committed": w.stitcher.newlyCommitted.count,
                ]
                if window.skippedSeconds > 0 { line["SKIP"] = true }
                LiveSoakLiveTests.append(logURL, line)
                state[s.side] = w
            }
        }
        await decoder.release()
        LiveSoakLiveTests.append(logURL, ["event": "summary", "audio_s": plan.seconds, "file_s": r2(fileSeconds),
                                          "windows": windows, "skipped_s": r2(skippedTotal),
                                          "committed_words": committedWords,
                                          "final_lines": finalDelays.count,
                                          "final_delay_median_s": r2(Self.quantile(finalDelays, 0.5)),
                                          "final_delay_p95_s": r2(Self.quantile(finalDelays, 0.95)),
                                          "final_delay_max_s": r2(finalDelays.max() ?? 0)])
    }

    private static func quantile(_ values: [Double], _ q: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * q).rounded(.down)))]
    }

    private func r2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
}
