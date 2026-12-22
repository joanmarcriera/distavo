// TestTape.swift — a test hook for a whole recording without a microphone. Spec: docs/day-mode.md, "Testing".
//
// In a DEBUG build on a test home (`DISTAVO_TEST_HOME`):
//   DISTAVO_TEST_CAPTURE_AUDIO=<wav>   the recorder reads this file in real time instead of the microphone (left)
//                                      and the call audio (right); no tap is made and no permission is asked. The
//                                      tape runs on the wall clock from the first take, so a later take carries on
//                                      where the one before stopped; past its end it is silence.
//   DISTAVO_TEST_CALL=<from>-<to>      seconds of the tape during which a call app "holds the microphone"
//   DISTAVO_TEST_MODELS_DIR=<folder>   where the speech models are, instead of the real Application Support
//
// Release builds: `shared` and `modelsDirectory` are always nil (the code that reads the variables is compiled
// only under DEBUG).

import Foundation
import AVFoundation

public final class TestTape: @unchecked Sendable {
    public static let audioKey = "DISTAVO_TEST_CAPTURE_AUDIO"
    public static let callKey = "DISTAVO_TEST_CALL"
    public static let modelsKey = "DISTAVO_TEST_MODELS_DIR"

    public static let shared: TestTape? = TestTape(environment: ProcessInfo.processInfo.environment,
                                                   isTestHome: LiveTestAudio.isTestHome)

    public static var modelsDirectory: URL? {
        #if DEBUG
        guard LiveTestAudio.isTestHome, let p = ProcessInfo.processInfo.environment[modelsKey], !p.isEmpty
        else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
        #else
        return nil
        #endif
    }

    public let sampleRate: Double
    private let file: AVAudioFile
    private let call: ClosedRange<Double>?
    private let lock = NSLock()
    private var first: Date?

    public init?(environment: [String: String], isTestHome: Bool) {
        #if DEBUG
        guard isTestHome, let path = environment[Self.audioKey], !path.isEmpty,
              let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        self.file = file
        self.sampleRate = file.processingFormat.sampleRate
        let range = (environment[Self.callKey] ?? "").split(separator: "-").compactMap { Double($0) }
        self.call = range.count == 2 && range[0] <= range[1] ? range[0]...range[1] : nil
        #else
        return nil
        #endif
    }

    /// Seconds since the first take started reading.
    public var elapsed: Double {
        lock.lock(); defer { lock.unlock() }
        return first.map { -$0.timeIntervalSinceNow } ?? 0
    }

    /// The scripted call signal (the real one is never read while a tape plays).
    public var callActive: Bool { call?.contains(elapsed) ?? false }

    /// Hands `block` the tape's next stretch as stereo float buffers, on `queue`, ten times a second, until the
    /// returned timer is cancelled.
    public func play(on queue: DispatchQueue, _ block: @escaping (AVAudioPCMBuffer) -> Void) -> DispatchSourceTimer {
        lock.lock()
        if first == nil { first = Date() }
        lock.unlock()
        var cursor = Int64(elapsed * sampleRate)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [self] in
            let target = Int64(elapsed * sampleRate)
            while cursor < target {
                let frames = AVAudioFrameCount(min(target - cursor, Int64(sampleRate / 10)))
                guard frames > 0, let buffer = stereo(from: cursor, frames: frames) else { return }
                block(buffer)
                cursor += Int64(frames)
            }
        }
        timer.resume()
        return timer
    }

    /// `frames` from `position`, both channels; silence past the end. A mono tape is copied to both sides.
    func stereo(from position: Int64, frames: AVAudioFrameCount) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let into = out.floatChannelData else { return nil }
        out.frameLength = frames
        for c in 0..<2 { into[c].initialize(repeating: 0, count: Int(frames)) }
        lock.lock(); defer { lock.unlock() }
        guard position < file.length,
              let read = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return out }
        file.framePosition = position
        guard (try? file.read(into: read, frameCount: frames)) != nil, let from = read.floatChannelData else { return out }
        for c in 0..<2 {
            let source = file.processingFormat.channelCount > 1 ? from[c] : from[0]
            into[c].update(from: source, count: Int(read.frameLength))
        }
        return out
    }
}
