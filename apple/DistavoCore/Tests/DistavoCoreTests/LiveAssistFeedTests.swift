// LiveAssistFeedTests - live transcriber updates into the live-assist log (per side), the audio ring between the
// recorder and the consumer, the resampler, and the DEBUG test-audio hook.
import XCTest
import AVFoundation
@testable import DistavoCore

final class LiveAssistFeedTests: XCTestCase {
    private func line(_ s: Double, _ e: Double, _ t: String, _ side: LiveAudioSide, final: Bool) -> LiveTextLine {
        LiveTextLine(start: s, end: e, text: t, side: side, isFinal: final)
    }

    // MARK: Feed

    func testAnUpdateReplacesOnlyItsOwnSide() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(1, 2, "hello there", .microphone, final: false)]))
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(1.5, 3, "hi", .system, final: false)]))
        XCTAssertEqual(feed.log.lines.map(\.text), ["hello there", "hi"])
        // A revision of the system side from 0 must leave the microphone line alone.
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(1.5, 3, "hi Anna", .system, final: false)]))
        XCTAssertEqual(feed.log.lines.map(\.text), ["hello there", "hi Anna"])
        XCTAssertEqual(feed.log.lines.map(\.side), [.me, .them])
    }

    func testSidesMapToMeThemUnknown() {
        XCTAssertEqual(LiveAssistFeed.side(.microphone), .me)
        XCTAssertEqual(LiveAssistFeed.side(.system), .them)
        XCTAssertEqual(LiveAssistFeed.side(.mixed), .unknown)
    }

    func testFinalLinesAreReportedOnceAndTentativeOnesNever() {
        var feed = LiveAssistFeed()
        var reported = feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0,
                                                 lines: [line(0, 2, "what is the price", .system, final: false)]))
        XCTAssertTrue(reported.isEmpty)
        XCTAssertTrue(feed.isTentative(feed.log.lines[0]))
        reported = feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0,
                                             lines: [line(0, 2, "what is the price", .system, final: true),
                                                     line(3, 4, "and when", .system, final: false)]))
        XCTAssertEqual(reported.map(\.text), ["what is the price"])
        XCTAssertFalse(feed.isTentative(feed.log.lines[0]))
        XCTAssertTrue(feed.isTentative(feed.log.lines[1]))
        // The stitcher sends the final line again only by mistake: it is not reported twice.
        reported = feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0,
                                             lines: [line(0, 2, "what is the price", .system, final: true),
                                                     line(3, 4, "and when", .system, final: true)]))
        XCTAssertEqual(reported.map(\.text), ["and when"])
        XCTAssertFalse(feed.log.lines.contains { feed.isTentative($0) })
    }

    func testTentativeStateIsPerSide() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .microphone, replaceFrom: 0, lines: [line(5, 6, "mine", .microphone, final: false)]))
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: [line(6, 7, "theirs", .system, final: true)]))
        XCTAssertTrue(feed.isTentative(feed.log.lines[0]))
        XCTAssertFalse(feed.isTentative(feed.log.lines[1]))
    }

    func testTailGivesTheNewestLinesInOrder() {
        var feed = LiveAssistFeed()
        feed.apply(LiveTextUpdate(side: .system, replaceFrom: 0, lines: (0..<5).map {
            line(Double($0), Double($0) + 0.5, "l\($0)", .system, final: true)
        }))
        XCTAssertEqual(feed.tail(2).map(\.text), ["l3", "l4"])
        XCTAssertEqual(feed.tail(50).count, 5)
    }

    // MARK: Ring

    private func write(_ ring: LiveAudioRing, _ l: [Float], _ r: [Float]) -> Bool {
        l.withUnsafeBufferPointer { lp in r.withUnsafeBufferPointer { rp in
            ring.write(left: lp.baseAddress!, right: rp.baseAddress!, frames: l.count)
        } }
    }

    private func readAll(_ ring: LiveAudioRing, max: Int = 1_000) -> (left: [Float], right: [Float], gaps: [Int]) {
        var left: [Float] = [], right: [Float] = [], gaps: [Int] = []
        var lb = [Float](repeating: 0, count: max), rb = [Float](repeating: 0, count: max)
        while true {
            let chunk = lb.withUnsafeMutableBufferPointer { l in rb.withUnsafeMutableBufferPointer { r in
                ring.read(left: l.baseAddress!, right: r.baseAddress!, maxFrames: max)
            } }
            if chunk.frames == 0 && chunk.gapAfter == 0 { break }
            left += lb[0..<chunk.frames]; right += rb[0..<chunk.frames]
            if chunk.gapAfter > 0 { gaps.append(chunk.gapAfter); left += [Float](repeating: .nan, count: chunk.gapAfter) }
        }
        return (left, right, gaps)
    }

    func testRingKeepsOrderAcrossTheWrap() {
        let ring = LiveAudioRing(capacityFrames: 8)
        XCTAssertTrue(write(ring, [1, 2, 3, 4, 5], [10, 20, 30, 40, 50]))
        let first = readAll(ring, max: 3)
        XCTAssertEqual(first.left, [1, 2, 3, 4, 5])
        XCTAssertTrue(write(ring, [6, 7, 8, 9, 10, 11], [60, 70, 80, 90, 100, 110]))   // wraps
        let second = readAll(ring)
        XCTAssertEqual(second.left, [6, 7, 8, 9, 10, 11])
        XCTAssertEqual(second.right, [60, 70, 80, 90, 100, 110])
        XCTAssertTrue(second.gaps.isEmpty)
    }

    func testAFullRingDropsTheNewBlockAndReportsAGapInPlace() {
        let ring = LiveAudioRing(capacityFrames: 4)
        XCTAssertTrue(write(ring, [1, 2, 3], [1, 2, 3]))
        XCTAssertFalse(write(ring, [4, 5], [4, 5]))         // does not fit: dropped
        XCTAssertTrue(write(ring, [6], [6]))
        let out = readAll(ring)
        // The gap sits exactly where the dropped audio was, so later times stay right.
        XCTAssertEqual(out.gaps, [2])
        XCTAssertEqual(out.left.count, 6)
        XCTAssertEqual(Array(out.left[0..<3]), [1, 2, 3])
        XCTAssertTrue(out.left[3].isNaN && out.left[4].isNaN)
        XCTAssertEqual(out.left[5], 6)
        XCTAssertEqual(ring.droppedFrames, 2)
    }

    func testABlockLargerThanTheRingIsDroppedWithoutACrash() {
        let ring = LiveAudioRing(capacityFrames: 4)
        XCTAssertFalse(write(ring, [Float](repeating: 1, count: 100), [Float](repeating: 1, count: 100)))
        XCTAssertEqual(readAll(ring).gaps, [100])
    }

    func testAContendedLockDropsInsteadOfWaiting() {
        let ring = LiveAudioRing(capacityFrames: 16)
        XCTAssertTrue(write(ring, [1], [1]))
        var dropped = true
        ring.holdingLock { dropped = !self.write(ring, [2, 3], [2, 3]) }   // the consumer holds the lock
        XCTAssertTrue(dropped)
        XCTAssertTrue(write(ring, [4], [4]))
        let out = readAll(ring)
        XCTAssertEqual(out.gaps, [2])
        XCTAssertEqual(out.left.count, 4)
        XCTAssertEqual(out.left.first, 1)
        XCTAssertEqual(out.left.last, 4)
    }

    func testManyGapsBeyondTheMarkerLimitAreMergedNotLost() {
        let ring = LiveAudioRing(capacityFrames: 64, maxGapMarkers: 2)
        for _ in 0..<5 {
            XCTAssertTrue(write(ring, [1], [1]))
            ring.holdingLock { _ = self.write(ring, [9], [9]) }
        }
        XCTAssertTrue(write(ring, [1], [1]))   // publishes the last gap
        let out = readAll(ring)
        XCTAssertEqual(out.gaps.reduce(0, +), 5)
        XCTAssertEqual(out.left.count, 11)
    }

    // MARK: Resampler

    func testResamplerTurnsOneSecondAt48kIntoAboutOneSecondAt16k() throws {
        let resampler = try XCTUnwrap(LiveResampler(inputRate: 48_000))
        var total = 0
        var energy: Float = 0
        for block in 0..<10 {
            let samples = (0..<4_800).map { Float(sin(2 * Double.pi * 440 * Double(block * 4_800 + $0) / 48_000)) * 0.5 }
            let out = samples.withUnsafeBufferPointer { resampler.process($0.baseAddress!, count: $0.count) }
            total += out.count
            energy += out.reduce(0) { $0 + $1 * $1 }
        }
        XCTAssertGreaterThan(total, 15_700)
        XCTAssertLessThanOrEqual(total, 16_000)
        // A 440 Hz tone survives: RMS of 0.5 amplitude sine is about 0.354.
        XCTAssertEqual(sqrt(energy / Float(total)), 0.354, accuracy: 0.05)
    }

    func testResamplerPassesThrough16k() throws {
        let resampler = try XCTUnwrap(LiveResampler(inputRate: 16_000))
        let samples: [Float] = [0.1, 0.2, 0.3]
        XCTAssertEqual(samples.withUnsafeBufferPointer { resampler.process($0.baseAddress!, count: 3) }, samples)
    }

    // MARK: Test audio hook (DEBUG builds with a test home only)

    func testTestAudioIsOnlyForATestHome() {
        let env = ["DISTAVO_TEST_LIVE_AUDIO": "/tmp/x.wav"]
        XCTAssertNil(LiveTestAudio.path(environment: env, isTestHome: false))
        XCTAssertNil(LiveTestAudio.path(environment: [:], isTestHome: true))
        #if DEBUG
        XCTAssertEqual(LiveTestAudio.path(environment: env, isTestHome: true)?.path, "/tmp/x.wav")
        #endif
    }

    func testTestAudioFeedsTheWholeFileIntoTheRing() throws {
        #if DEBUG
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000)!
            buf.frameLength = 8_000
            for i in 0..<8_000 { buf.floatChannelData![0][i] = 0.25 }
            try file.write(from: buf)
        }
        let info = try XCTUnwrap(LiveTestAudio.format(of: url))
        XCTAssertEqual(info.sampleRate, 16_000)
        XCTAssertEqual(info.channels, 1)
        let ring = LiveAudioRing(capacityFrames: 16_000)
        try LiveTestAudio.feed(url, into: ring, realTime: false, shouldStop: { false })
        let out = readAll(ring, max: 4_000)
        XCTAssertEqual(out.left.count, 8_000)
        XCTAssertEqual(out.right.first, 0.25)   // a mono file goes to both channels
        #endif
    }
}
