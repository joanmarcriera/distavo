import XCTest
import AVFoundation
@testable import DistavoCore

/// The DEBUG tape a test-home day run records from. The audio is invented (two constant levels).
final class TestTapeTests: XCTestCase {
    private var url: URL!

    override func setUpWithError() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("tape-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 1_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 500)!
        buffer.frameLength = 500
        for i in 0..<500 { buffer.floatChannelData![0][i] = 0.25; buffer.floatChannelData![1][i] = 0.5 }
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: url) }

    private func tape(_ extra: [String: String] = [:], testHome: Bool = true) -> TestTape? {
        TestTape(environment: [TestTape.audioKey: url.path].merging(extra) { $1 }, isTestHome: testHome)
    }

    func testThereIsNoTapeOutsideATestHome() {
        XCTAssertNil(tape(testHome: false))
        XCTAssertNil(TestTape(environment: [:], isTestHome: true))
    }

    func testBothSidesAreReadAndTheEndIsSilence() throws {
        let tape = try XCTUnwrap(tape())
        let out = try XCTUnwrap(tape.stereo(from: 400, frames: 200))
        XCTAssertEqual(out.frameLength, 200)
        XCTAssertEqual(out.floatChannelData![0][0], 0.25, accuracy: 0.001)
        XCTAssertEqual(out.floatChannelData![1][99], 0.5, accuracy: 0.001)
        XCTAssertEqual(out.floatChannelData![0][150], 0)
        let past = try XCTUnwrap(tape.stereo(from: 900, frames: 10))   // held: its samples die with it
        XCTAssertEqual(past.floatChannelData![1][0], 0)
        withExtendedLifetime((out, past)) {}
    }

    func testTheCallIsOffUntilTheTapeRunsAndWithoutAScript() throws {
        XCTAssertFalse(try XCTUnwrap(tape()).callActive)
        XCTAssertFalse(try XCTUnwrap(tape([TestTape.callKey: "40-115"])).callActive)
        XCTAssertTrue(try XCTUnwrap(tape([TestTape.callKey: "0-115"])).callActive)
    }
}
