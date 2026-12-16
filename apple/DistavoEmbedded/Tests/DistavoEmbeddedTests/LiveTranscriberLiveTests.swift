import XCTest
@testable import DistavoEmbedded
import DistavoCore

/// `LiveTranscriber` + `ParakeetLiveDecoder` on a real file pushed at real-time pace (or faster), asserting the
/// delay and memory bounds from `docs/live-transcript-spike.md`. Skipped unless `DISTAVO_LIVE_TRANSCRIPT=1`.
///
///   DISTAVO_LIVE_TRANSCRIPT=1 DISTAVO_LIVE_TRANSCRIPT_AUDIO=<wav> swift test --filter LiveTranscriberLiveTests
///
/// Optional: `DISTAVO_LIVE_TRANSCRIPT_SECONDS` (default 120), `DISTAVO_LIVE_TRANSCRIPT_FROM` (default 0),
/// `DISTAVO_LIVE_TRANSCRIPT_SPEED` (default 1 = real time; the delay bound is checked at 1 only),
/// `DISTAVO_LIVE_TRANSCRIPT_MODELS` (a Parakeet model folder; default the app's). A stereo file is pushed as
/// two sides (left = microphone, right = system), as the recorder would. Prints numbers only.
final class LiveTranscriberLiveTests: XCTestCase {

    final class Arrivals: @unchecked Sendable {
        let lock = NSLock()
        var delays: [Double] = []           // final lines: audio clock at arrival minus line end
        var lags: [Double] = []             // each time the shown text moves forward: clock minus its new end
        var shownEnd: [LiveAudioSide: Double] = [:]
        var finalLines = 0
        func add(_ u: LiveTextUpdate, clock: Double) {
            lock.withLock {
                for line in u.lines where line.isFinal {
                    finalLines += 1
                    delays.append(clock - line.end)
                }
                if let end = u.lines.map(\.end).max(), end > shownEnd[u.side] ?? -1 {
                    shownEnd[u.side] = end
                    lags.append(clock - end)
                }
            }
        }
    }

    func testLiveTranscriptStaysCloseBehindAndBounded() throws {
        let env = ProcessInfo.processInfo.environment
        guard env["DISTAVO_LIVE_TRANSCRIPT"] == "1" else {
            throw XCTSkip("set DISTAVO_LIVE_TRANSCRIPT=1 (and DISTAVO_LIVE_TRANSCRIPT_AUDIO) to run")
        }
        guard let path = env["DISTAVO_LIVE_TRANSCRIPT_AUDIO"], FileManager.default.fileExists(atPath: path) else {
            return XCTFail("DISTAVO_LIVE_TRANSCRIPT_AUDIO must name a WAV")
        }
        let seconds = Double(env["DISTAVO_LIVE_TRANSCRIPT_SECONDS"] ?? "") ?? 120
        let from = Double(env["DISTAVO_LIVE_TRANSCRIPT_FROM"] ?? "") ?? 0
        let speed = max(1, Double(env["DISTAVO_LIVE_TRANSCRIPT_SPEED"] ?? "") ?? 1)
        let modelDir = env["DISTAVO_LIVE_TRANSCRIPT_MODELS"].map { URL(fileURLWithPath: $0) }
            ?? EmbeddedModelStore.parakeetDirectory
        let sides = try LiveTranscriptSpikeLiveTests.loadSides(url: URL(fileURLWithPath: path), from: from,
                                                               seconds: seconds, split: true)
        let done = expectation(description: "live")
        var failure: Error?
        let arrivals = Arrivals()
        var footprints: [Double] = []
        var stats = LiveTranscriber.Stats()
        var loadSeconds = 0.0
        Task {
            do {
                let t0 = Date()
                let decoder = try await ParakeetLiveDecoder.load(directory: modelDir, languageHint: nil)
                loadSeconds = Date().timeIntervalSince(t0)
                let live = LiveTranscriber(decoder: decoder, sides: sides.map(\.side))
                let started = Date()
                let clock = { Date().timeIntervalSince(started) * speed }
                let reader = Task { for await u in live.updates { arrivals.add(u, clock: clock()) } }
                let block = 1_600                       // 100 ms
                let total = sides.map(\.samples.count).max() ?? 0
                var at = 0
                var nextSample = 60.0
                while at < total {
                    for s in sides where at < s.samples.count {
                        live.push(Array(s.samples[at..<min(at + block, s.samples.count)]), side: s.side)
                    }
                    at += block
                    let due = Double(at) / 16_000
                    let wait = due - clock()
                    if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait / speed * 1e9)) }
                    if due >= nextSample { footprints.append(ModelUnloadSoakTests.footprintMB()); nextSample += 60 }
                }
                await live.finish()
                await reader.value
                stats = live.stats
                footprints.append(ModelUnloadSoakTests.footprintMB())
            } catch { failure = error }
            done.fulfill()
        }
        wait(for: [done], timeout: seconds / speed + 600)
        if let failure { throw failure }

        let delays = arrivals.delays.sorted(), lags = arrivals.lags.sorted()
        func pct(_ xs: [Double], _ p: Double) -> Double {
            xs.isEmpty ? 0 : xs[min(xs.count - 1, Int(Double(xs.count - 1) * p))]
        }
        let growth = footprints.count >= 3 ? footprints.last! - footprints[1] : 0
        print(String(format: "LIVE audio_s=%.0f sides=%d speed=%.0f load_s=%.2f decodes=%d failures=%d skipped_s=%.1f "
                     + "decode_mean_s=%.3f decode_max_s=%.3f final_lines=%d final_line_delay_med_s=%.2f p95_s=%.2f "
                     + "shown_lag_med_s=%.2f p95_s=%.2f max_s=%.2f "
                     + "mb_first=%.1f mb_last=%.1f mb_growth_after_first_minute=%.1f",
                     seconds, sides.count, speed, loadSeconds, stats.decodes, stats.failures, stats.skippedSeconds,
                     stats.decodeSeconds / Double(max(1, stats.decodes)), stats.maxDecodeSeconds, arrivals.finalLines,
                     pct(delays, 0.5), pct(delays, 0.95), pct(lags, 0.5), pct(lags, 0.95), lags.last ?? 0,
                     footprints.first ?? 0, footprints.last ?? 0, growth))

        XCTAssertGreaterThan(arrivals.finalLines, 0, "no live text at all")
        XCTAssertEqual(stats.failures, 0)
        XCTAssertLessThan(growth, 100, "footprint grew by \(growth) MB after the first minute")
        if speed == 1 {
            // How far the shown text trails the audio each time it moves on (spike: median 1.4 s, p95 3 s).
            XCTAssertLessThan(pct(lags, 0.5), 5, "median lag of the shown text")
            XCTAssertLessThan(pct(lags, 0.95), 8, "p95 lag of the shown text")
            XCTAssertEqual(stats.skippedSeconds, 0, accuracy: 0.01)
        }
    }
}
