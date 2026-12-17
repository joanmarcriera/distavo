import XCTest
@testable import DistavoCore

/// The bounded per-side audio buffer a live transcriber reads its windows from.
final class LiveSampleBufferTests: XCTestCase {

    private func ramp(_ from: Int, _ count: Int) -> [Float] { (from..<(from + count)).map(Float.init) }

    func testItKeepsOnlyTheNewestSecondsAndCountsTimeFromTheFirstSample() {
        var b = LiveSampleBuffer(sampleRate: 10, capacitySeconds: 2)
        b.append(ramp(0, 15))
        XCTAssertEqual(b.endTime, 1.5, accuracy: 1e-9)
        b.append(ramp(15, 15))
        XCTAssertEqual(b.endTime, 3.0, accuracy: 1e-9)
        XCTAssertEqual(b.startTime, 1.0, accuracy: 1e-9)   // 20 samples kept
        XCTAssertEqual(b.storedCount, 20)
    }

    func testASliceIsClippedToWhatIsStillHeld() {
        var b = LiveSampleBuffer(sampleRate: 10, capacitySeconds: 2)
        b.append(ramp(0, 30))
        XCTAssertEqual(b.slice(from: 2.0, to: 2.5), ramp(20, 5))
        XCTAssertEqual(b.slice(from: 0, to: 1.2), ramp(10, 2))   // the first second is gone
        XCTAssertEqual(b.slice(from: 2.8, to: 9), ramp(28, 2))
        XCTAssertEqual(b.slice(from: 5, to: 6), [])
    }

    func testMemoryIsBoundedHoweverMuchIsPushed() {
        var b = LiveSampleBuffer(sampleRate: 16_000, capacitySeconds: 30)
        let block = [Float](repeating: 0.1, count: 1_600)
        for _ in 0..<(10 * 3_600) { b.append(block) }      // one hour in 100 ms blocks
        XCTAssertLessThanOrEqual(b.storedCount, 30 * 16_000)
        XCTAssertEqual(b.endTime, 3_600, accuracy: 1e-6)
    }

    func testSliceOfNonFiniteTimesIsEmptyNotATrap() {
        var b = LiveSampleBuffer(sampleRate: 10, capacitySeconds: 5)
        b.append((0..<30).map { Float($0) })
        XCTAssertEqual(b.slice(from: .nan, to: 2), [])
        XCTAssertEqual(b.slice(from: 0, to: .nan), [])
        XCTAssertEqual(b.slice(from: 0, to: .infinity), [])
        XCTAssertEqual(b.slice(from: -.infinity, to: 1), [])
        XCTAssertEqual(b.slice(from: 1e300, to: 1e301), [])
    }

    func testSliceAcrossTheRingWrapIsCorrectInEveryPosition() {
        for pushed in [49, 50, 51, 77, 100, 123] {
            var b = LiveSampleBuffer(sampleRate: 10, capacitySeconds: 5)     // capacity 50
            b.append((0..<pushed).map { Float($0) })
            let from = b.startTime, to = b.endTime
            let all = b.slice(from: from, to: to)
            XCTAssertEqual(all, (Int(from * 10)..<pushed).map { Float($0) }, "pushed \(pushed)")
            XCTAssertEqual(b.slice(from: from + 1.3, to: to - 0.7),
                           (Int(((from + 1.3) * 10).rounded())..<Int(((to - 0.7) * 10).rounded())).map { Float($0) }, "pushed \(pushed)")
        }
    }
}
