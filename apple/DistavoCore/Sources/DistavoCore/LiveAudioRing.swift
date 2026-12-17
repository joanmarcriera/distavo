// LiveAudioRing.swift — the hand-over between the recorder's audio queue and the live-assist consumer, and the
// resampler the consumer uses. Spec: docs/live-transcript-spike.md ("Where the tap goes") and docs/live-assist.md.
//
// `LiveAudioRing` is a preallocated single-producer, single-consumer ring of stereo float frames (left =
// microphone, right = system audio, as the recorder mixes them).
//  - The PRODUCER (`write`, the recorder's IOProc queue) never allocates and never waits: it takes the lock with
//    `try()`. When the consumer holds it, or the ring has no room for the whole block, the block is DROPPED for
//    the live side only (the recording file is written by the recorder whatever happens here).
//  - A dropped block is not forgotten: it becomes a gap marker at the exact place in the stream where the audio
//    was, and `read` stops at the marker and reports `gapAfter` frames. The consumer then pushes that much
//    silence, so every later live time still matches the recording's clock (cue cards, "last N minutes" and the
//    [mm:ss] citations depend on it). A drop while the lock is contended is remembered by the producer alone
//    and published at its next successful write.
//  - Gap markers are a fixed array (`maxGapMarkers`, default 16); beyond that a gap is added to the newest
//    marker, so the total silence is right and only its place moves (by at most what the ring holds).
// `LiveResampler` converts one side to 16 kHz mono with AVAudioConverter, keeping its filter state across
// blocks (the consumer feeds it 100 ms at a time); a 16 kHz input passes through.

import Foundation
import AVFoundation

public final class LiveAudioRing: @unchecked Sendable {
    public struct Chunk: Equatable, Sendable {
        /// Frames copied out.
        public let frames: Int
        /// Frames of dropped audio right after them (push silence).
        public let gapAfter: Int
    }

    public let capacityFrames: Int
    private let maxGapMarkers: Int
    private let left: UnsafeMutablePointer<Float>
    private let right: UnsafeMutablePointer<Float>
    private let gapAt: UnsafeMutablePointer<Int>
    private let gapFrames: UnsafeMutablePointer<Int>
    private let lock = NSLock()
    // Guarded by `lock`: total frames written and read since the start, the markers, the drop count.
    private var written = 0
    private var read = 0
    private var gapCount = 0
    private var dropped = 0
    // Producer only.
    private var unpublishedGap = 0

    public init(capacityFrames: Int, maxGapMarkers: Int = 16) {
        self.capacityFrames = max(1, capacityFrames)
        self.maxGapMarkers = max(1, maxGapMarkers)
        left = .allocate(capacity: self.capacityFrames)
        right = .allocate(capacity: self.capacityFrames)
        left.initialize(repeating: 0, count: self.capacityFrames)
        right.initialize(repeating: 0, count: self.capacityFrames)
        gapAt = .allocate(capacity: self.maxGapMarkers)
        gapFrames = .allocate(capacity: self.maxGapMarkers)
        gapAt.initialize(repeating: 0, count: self.maxGapMarkers)
        gapFrames.initialize(repeating: 0, count: self.maxGapMarkers)
    }

    deinit {
        left.deallocate(); right.deallocate(); gapAt.deallocate(); gapFrames.deallocate()
    }

    /// Frames of audio dropped so far (published gaps).
    public var droppedFrames: Int { lock.withLock { dropped } }

    /// Producer: copy `frames` frames in, or drop them. Never blocks, never allocates. True = copied.
    @discardableResult
    public func write(left l: UnsafePointer<Float>, right r: UnsafePointer<Float>, frames: Int) -> Bool {
        guard frames > 0 else { return true }
        guard lock.try() else { unpublishedGap += frames; return false }
        defer { lock.unlock() }
        if unpublishedGap > 0 { addGap(unpublishedGap); unpublishedGap = 0 }
        guard frames <= capacityFrames - (written - read) else { addGap(frames); return false }
        let start = written % capacityFrames
        let first = min(frames, capacityFrames - start)
        (left + start).update(from: l, count: first)
        (right + start).update(from: r, count: first)
        if first < frames {
            left.update(from: l + first, count: frames - first)
            right.update(from: r + first, count: frames - first)
        }
        written += frames
        return true
    }

    /// Consumer: copy up to `maxFrames` frames out, stopping at the next gap. `frames == 0 && gapAfter == 0` =
    /// nothing more right now.
    public func read(left l: UnsafeMutablePointer<Float>, right r: UnsafeMutablePointer<Float>, maxFrames: Int) -> Chunk {
        lock.withLock {
            let limit = gapCount > 0 ? gapAt[0] : written
            let n = max(0, min(maxFrames, limit - read))
            let start = read % capacityFrames
            let first = min(n, capacityFrames - start)
            l.update(from: left + start, count: first)
            r.update(from: right + start, count: first)
            if first < n {
                (l + first).update(from: left, count: n - first)
                (r + first).update(from: right, count: n - first)
            }
            read += n
            var gap = 0
            if gapCount > 0, gapAt[0] == read {
                gap = gapFrames[0]
                for i in 1..<max(1, gapCount) { gapAt[i - 1] = gapAt[i]; gapFrames[i - 1] = gapFrames[i] }
                gapCount -= 1
            }
            return Chunk(frames: n, gapAfter: gap)
        }
    }

    /// Test seam: run `body` while holding the consumer's lock (a contended producer must drop, not wait).
    func holdingLock(_ body: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        body()
    }

    private func addGap(_ frames: Int) {   // under `lock`
        dropped += frames
        if gapCount > 0, gapAt[gapCount - 1] == written {
            gapFrames[gapCount - 1] += frames
        } else if gapCount < maxGapMarkers {
            gapAt[gapCount] = written
            gapFrames[gapCount] = frames
            gapCount += 1
        } else {
            gapFrames[gapCount - 1] += frames
        }
    }
}

/// One side to 16 kHz mono (see the file header). Not thread-safe: one consumer.
public final class LiveResampler {
    public static let outputRate: Double = 16_000
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let ratio: Double

    public init?(inputRate: Double) {
        guard inputRate.isFinite, inputRate > 0,
              let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.outputRate, channels: 1, interleaved: false)
        else { return nil }
        inputFormat = input
        ratio = Self.outputRate / inputRate
        if inputRate == Self.outputRate {
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: input, to: output) else { return nil }
            converter = c
        }
    }

    public func process(_ samples: UnsafePointer<Float>, count: Int) -> [Float] {
        guard count > 0 else { return [] }
        guard let converter else { return Array(UnsafeBufferPointer(start: samples, count: count)) }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(count)),
              let outBuf = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                            frameCapacity: AVAudioFrameCount(Double(count) * ratio + 64)),
              let dst = inBuf.floatChannelData?[0] else { return [] }
        dst.update(from: samples, count: count)
        inBuf.frameLength = AVAudioFrameCount(count)
        var given = false
        var error: NSError?
        _ = converter.convert(to: outBuf, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return inBuf
        }
        guard error == nil, let out = outBuf.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: out, count: Int(outBuf.frameLength)))
    }
}
