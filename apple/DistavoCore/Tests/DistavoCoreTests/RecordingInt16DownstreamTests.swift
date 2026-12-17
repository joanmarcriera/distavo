import XCTest
import AVFoundation
@testable import DistavoCore

/// Vikunja #6670, 16-bit takes as the default (2026-12-06). The recorder hands Float32 buffers to an
/// `AVAudioFile` opened with 16-bit file settings, so the float -> Int16 conversion happens inside AVFoundation
/// on the recorder queue and Distavo has no conversion code of its own. These tests pin what that conversion
/// does (clip, no wrap, no dither) and that the stages after the recorder keep a 16-bit take 16-bit. The frame-exact
/// cut of a 16-bit take is in `RecordingSplitTests` and `TwoMeetingsSplitFileTests`.
final class RecordingInt16DownstreamTests: XCTestCase {
    private let rate = 16_000.0
    private var dir: URL!

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("distavo-int16-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// Writes `seconds` of stereo with the recorder's own settings; `tone(channel, frame)` gives each sample.
    @discardableResult
    private func take(_ name: String, seconds: Int, format: RecordingStorageFormat = .int16,
                      tone: (Int, Int) -> Float) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let file = try AVAudioFile(forWriting: url, settings: format.fileSettings(sampleRate: rate),
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)))
        for s in 0..<seconds {
            buf.frameLength = AVAudioFrameCount(rate)
            for ch in 0..<2 { for i in 0..<Int(rate) { buf.floatChannelData![ch][i] = tone(ch, s * Int(rate) + i) } }
            try file.write(from: buf)
        }
        return url
    }

    private func samples(_ url: URL) throws -> [[Float]] {
        let f = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buf = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
        try f.read(into: buf)
        return (0..<Int(f.processingFormat.channelCount)).map { ch in
            Array(UnsafeBufferPointer(start: buf.floatChannelData![ch], count: Int(buf.frameLength)))
        }
    }

    private func bitDepth(_ url: URL) throws -> Int? {
        try AVAudioFile(forReading: url).fileFormat.settings[AVLinearPCMBitDepthKey] as? Int
    }

    func testOverflowClipsAndNeverWraps() throws {
        let url = try take("clip.wav", seconds: 1) { ch, i in ch == 0 ? (i % 2 == 0 ? 1.5 : -1.5) : 0.5 }
        let s = try samples(url)
        XCTAssertGreaterThan(s[0][0], 0.999, "+1.5 stays positive (a wrap would give a negative value)")
        XCTAssertLessThan(s[0][1], -0.999, "-1.5 stays negative")
        XCTAssertLessThanOrEqual(s[0][0], 1.0)
        XCTAssertEqual(s[1][100], 0.5, accuracy: 1.0 / 32_768)
    }

    func testNoDitherSilenceStaysExactlyZeroAndRoundingIsPlain() throws {
        let a = try take("a.wav", seconds: 1) { _, _ in 0 }
        XCTAssertTrue(try samples(a).allSatisfy { $0.allSatisfy { $0 == 0 } }, "dither would put noise into silence")
        let tone: (Int, Int) -> Float = { ch, i in 0.3 * sinf(Float(i) * 0.07 + Float(ch)) }
        let x = try samples(try take("x.wav", seconds: 1, tone: tone))
        let y = try samples(try take("y.wav", seconds: 1, tone: tone))
        XCTAssertEqual(x, y, "deterministic: the same input gives the same file")
        var worst: Float = 0
        for ch in 0..<2 { for i in 0..<x[ch].count { worst = max(worst, abs(x[ch][i] - tone(ch, i))) } }
        XCTAssertLessThanOrEqual(worst, 0.5 / 32_768 + 1e-6, "the error never exceeds half a step")
    }

    func testTrailingSilenceKeepsATrimmedTakeSixteenBit() throws {
        let url = try take("tail.wav", seconds: 70) { _, i in i < 10 * Int(self.rate) ? 0.1 * sinf(Float(i) * 0.05) : 0 }
        let removed = try TrailingSilence.trim(url, activityLog: ActivityLog(url: dir.appendingPathComponent("a.log")))
        XCTAssertGreaterThan(removed, 50)
        XCTAssertEqual(try bitDepth(url), 16)
        XCTAssertEqual(try AVAudioFile(forReading: url).processingFormat.channelCount, 2)
    }

    /// What `recoverOrphanedRecordings` and a normal stop do to a `.wav.part`: balance, then trim.
    func testFinalisingAPartKeepsItSixteenBitStereoAndMonoWhenTheCallSideIsSilent() throws {
        let quiet: (Int, Int) -> Float = { ch, i in (ch == 0 ? 0.4 : 0.02) * sinf(Float(i) * 0.05) }
        let part = try take("a.wav.part", seconds: 3, tone: quiet)
        let wav = dir.appendingPathComponent("a.wav")
        try StereoBalancer.balance(from: part, to: wav)
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
        XCTAssertEqual(try bitDepth(wav), 16)
        XCTAssertEqual(try AVAudioFile(forReading: wav).processingFormat.channelCount, 2)
        let boosted = try samples(wav)[1].map(abs).max() ?? 0
        XCTAssertGreaterThan(boosted, 0.03, "the quiet channel was brought up")

        let micOnly = try take("b.wav.part", seconds: 3) { ch, i in ch == 0 ? 0.3 * sinf(Float(i) * 0.05) : 0 }
        let wavB = dir.appendingPathComponent("b.wav")
        try StereoBalancer.balance(from: micOnly, to: wavB)
        XCTAssertEqual(try bitDepth(wavB), 16)
        XCTAssertEqual(try AVAudioFile(forReading: wavB).processingFormat.channelCount, 1)
    }

    /// The recorder's files are CAF, not RIFF (`AVAudioFile` picks the container from the `.part` extension and
    /// the final `.wav` keeps it). CAF's chunk sizes are 64-bit, so a take over 4 GB is fine; a RIFF header
    /// would stop at 4 GiB.
    func testTheContainerHasA64BitDataChunkSoTakesPastFourGigabytesWork() throws {
        let url = try take("c.wav.part", seconds: 2) { _, i in 0.1 * sinf(Float(i) * 0.03) }
        let d = try Data(contentsOf: url)
        XCTAssertEqual(String(decoding: d.prefix(4), as: UTF8.self), "caff")
        // chunk list: 8-byte file header, then (4-char type, big-endian SInt64 size) records
        var pos = 8, dataSize: Int64?
        while pos + 12 <= d.count {
            let type = String(decoding: d[pos..<pos + 4], as: UTF8.self)
            let size = d[pos + 4..<pos + 12].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            if type == "data" { dataSize = size; break }
            pos += 12 + Int(size)
        }
        let size = try XCTUnwrap(dataSize, "a data chunk with an 8-byte size field")
        XCTAssertTrue(size == -1 || size >= 2 * 16_000 * 2 * 2, "size \(size)")
        // 8 h of stereo 16-bit 48 kHz is more than a 32-bit size field holds; the 64-bit field holds it.
        let eightHours = Int64(RecordingStorageFormat.int16.bytesPerHour(sampleRate: 48_000)) * 8
        XCTAssertGreaterThan(eightHours, Int64(UInt32.max))
    }
}
