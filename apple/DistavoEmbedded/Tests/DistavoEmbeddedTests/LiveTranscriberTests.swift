import XCTest
@testable import DistavoEmbedded
import DistavoCore

/// `LiveTranscriber` with a fake window decoder (no model): scheduling, the end of a recording, failures.
final class LiveTranscriberTests: XCTestCase {

    /// One word per 0.5 s of non-silent audio, named by its absolute position so duplicates are visible.
    final class FakeDecoder: LiveWindowDecoder, @unchecked Sendable {
        let lock = NSLock()
        var calls = 0
        var releases = 0
        var failing = false
        var delay: Double = 0

        func decode(_ samples: [Float]) async throws -> [LiveWord] {
            lock.withLock { calls += 1 }
            if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
            if lock.withLock({ failing }) { throw NSError(domain: "fake", code: 1) }
            var words: [LiveWord] = []
            var t = 0.0
            while (t + 0.4) * 16_000 <= Double(samples.count) {
                let i = Int(t * 16_000)
                // the sample value carries the absolute time in tenths of a second
                if samples[i] > 0 { words.append(LiveWord(text: "w\(Int(samples[i]))", start: t, end: t + 0.4)) }
                t += 0.5
            }
            return words
        }

        func release() async { lock.withLock { releases += 1 } }
    }

    /// `seconds` of audio whose sample value is its absolute time in tenths of a second (+1 so it is never 0).
    private func audio(from: Double, seconds: Double) -> [Float] {
        (0..<Int(seconds * 16_000)).map { Float(Int((from + Double($0) / 16_000) * 10) + 1) }
    }

    private func settings() -> LiveTranscriber.Settings {
        var s = LiveTranscriber.Settings()
        s.idleTick = 0.01
        return s
    }

    private func collect(_ t: LiveTranscriber, into box: UpdateBox) -> Task<Void, Never> {
        Task { for await u in t.updates { box.add(u) } }
    }

    final class UpdateBox: @unchecked Sendable {
        let lock = NSLock()
        var updates: [LiveTextUpdate] = []
        func add(_ u: LiveTextUpdate) { lock.withLock { updates.append(u) } }
        /// The consumer's view: per side, replace from `replaceFrom`, then append.
        func finalLines() -> [LiveTextLine] {
            lock.withLock {
                var lines: [LiveTextLine] = []
                for u in updates {
                    lines.removeAll { $0.side == u.side && $0.start >= u.replaceFrom - 1e-9 }
                    lines += u.lines
                }
                return lines
            }
        }
    }

    func testFinishCommitsEverythingOnceAndReleasesTheModel() {
        let decoder = FakeDecoder()
        let t = LiveTranscriber(decoder: decoder, sides: [.microphone], settings: settings())
        let box = UpdateBox()
        let reader = collect(t, into: box)
        let done = expectation(description: "done")
        Task {
            for k in 0..<30 {                       // 15 s in 0.5 s pushes
                t.push(audio(from: Double(k) * 0.5, seconds: 0.5), side: .microphone)
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            await t.finish()
            await reader.value
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        let lines = box.finalLines()
        XCTAssertTrue(lines.allSatisfy(\.isFinal))
        let words = lines.flatMap { $0.text.split(separator: " ").map(String.init) }
        XCTAssertEqual(words.count, Set(words).count, "no word twice")
        XCTAssertTrue((27...31).contains(words.count), "\(words.count) words for 15 s")
        XCTAssertEqual(decoder.releases, 1)
        XCTAssertEqual(t.stats.skippedSeconds, 0)
    }

    func testRepeatedFailuresStopLiveDecodingAndReleaseTheModel() {
        let decoder = FakeDecoder()
        decoder.failing = true
        let t = LiveTranscriber(decoder: decoder, sides: [.mixed], settings: settings())
        let done = expectation(description: "done")
        Task {
            for k in 0..<40 where !t.stats.stoppedAfterFailures {   // 2 s at a time: one window each
                t.push(audio(from: Double(k) * 2, seconds: 2), side: .mixed)
                try? await Task.sleep(nanoseconds: 30_000_000)
            }
            for await _ in t.updates {}              // the stream ends by itself
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        XCTAssertTrue(t.stats.stoppedAfterFailures)
        XCTAssertEqual(decoder.calls, 5)
        XCTAssertEqual(decoder.releases, 1)
    }

    func testASlowDecoderWidensTheHopAndSkipsInsteadOfQueueing() {
        let decoder = FakeDecoder()
        decoder.delay = 0.05
        let t = LiveTranscriber(decoder: decoder, sides: [.system], settings: settings())
        let done = expectation(description: "done")
        Task {
            // 60 s of audio arrives at once: far more than one window behind.
            t.push(audio(from: 0, seconds: 60), side: .system)
            try? await Task.sleep(nanoseconds: 300_000_000)
            await t.finish()
            done.fulfill()
        }
        wait(for: [done], timeout: 30)
        XCTAssertLessThan(decoder.calls, 5, "decodes the newest window, not every hop of the backlog")
        XCTAssertGreaterThan(t.stats.skippedSeconds, 40)
    }

    func testCancelReleasesWithoutDecodingTheRest() {
        let decoder = FakeDecoder()
        let t = LiveTranscriber(decoder: decoder, sides: [.microphone, .system], settings: settings())
        let done = expectation(description: "done")
        Task {
            await t.cancel()
            t.push(audio(from: 0, seconds: 5), side: .microphone)   // ignored after a stop
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(decoder.calls, 0)
        XCTAssertEqual(decoder.releases, 1)
    }

    // MARK: review finding D

    private func waitUntil(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return condition()
    }

    func testDroppingTheLastReferenceStopsTheWorkerAndReleasesTheModel() async {
        let decoder = FakeDecoder()
        weak var weakTranscriber: LiveTranscriber?
        do {
            var t: LiveTranscriber? = LiveTranscriber(decoder: decoder, sides: [.microphone], settings: settings())
            weakTranscriber = t
            t?.push(audio(from: 0, seconds: 4), side: .microphone)
            let decoded = await waitUntil { decoder.lock.withLock { decoder.calls } >= 1 }
            XCTAssertTrue(decoded, "the worker decodes while the transcriber is alive")
            t = nil                      // neither finish() nor cancel() is ever called
        }
        XCTAssertNil(weakTranscriber, "the worker must not keep the transcriber alive")
        let released = await waitUntil { decoder.lock.withLock { decoder.releases } == 1 }
        XCTAssertTrue(released, "dropping the last reference releases the decoder")
        let callsAfter = decoder.lock.withLock { decoder.calls }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(decoder.lock.withLock { decoder.calls }, callsAfter, "no decode after the drop")
        XCTAssertEqual(decoder.lock.withLock { decoder.releases }, 1)
    }

    func testNoUpdateIsDroppedWhenNobodyReadsTheStream() async {
        let decoder = FakeDecoder()
        var s = LiveTranscriber.Settings()
        s.idleTick = 0.001
        s.planner = LiveWindowPlanner.Settings(hop: 0.1, minHop: 0.1, maxHop: 0.1, maxWindow: 14, leftContext: 6)
        let t = LiveTranscriber(decoder: decoder, sides: [.microphone], settings: s)
        var pushedFrom = 0.0
        for _ in 0..<1_300 {
            t.push(audio(from: pushedFrom, seconds: 0.1), side: .microphone)
            pushedFrom += 0.1
            let before = t.stats.decodes
            _ = await waitUntil(2) { t.stats.decodes > before }
        }
        await t.finish()
        var count = 0
        for await _ in t.updates { count += 1 }
        XCTAssertGreaterThanOrEqual(t.stats.decodes, 1_300)
        XCTAssertGreaterThan(count, 1_100, "an unread stream keeps every update (it was capped at 1024)")
    }
}
