// LiveTestAudio.swift — a test hook for live assist without a microphone. Spec: docs/live-assist.md.
//
// In a DEBUG build running on a test home (`DISTAVO_TEST_HOME`, see `Config.homeDir`),
// `DISTAVO_TEST_LIVE_AUDIO=<path to a WAV>` makes the app feed that file into the live-assist ring at real-time
// pace instead of the recorder, through the same consumer, resampler and transcriber, with live assist treated
// as enabled. A mono file is written to both channels.
//
// Release builds: `path` is always nil and `format`/`feed` do nothing, because the code that reads the variable
// and the file is compiled only under DEBUG (the app target has no DEBUG condition of its own; this package does).

import Foundation
import AVFoundation

public enum LiveTestAudio {
    public static let environmentKey = "DISTAVO_TEST_LIVE_AUDIO"

    /// True when `Config.homeDir` is a test home (only a DEBUG build can have one).
    public static var isTestHome: Bool {
        Config.homeDir.standardizedFileURL.path
            != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    public static func path(environment: [String: String] = ProcessInfo.processInfo.environment,
                            isTestHome: Bool = LiveTestAudio.isTestHome) -> URL? {
        #if DEBUG
        guard isTestHome, let p = environment[environmentKey], !p.isEmpty else { return nil }
        return URL(fileURLWithPath: p)
        #else
        return nil
        #endif
    }

    public static func format(of url: URL) -> (sampleRate: Double, channels: Int)? {
        #if DEBUG
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        return (file.processingFormat.sampleRate, Int(file.processingFormat.channelCount))
        #else
        return nil
        #endif
    }

    /// Reads `url` in 100 ms blocks into `ring` (left = channel 0, right = channel 1 or channel 0 again), waiting
    /// out each block's duration when `realTime`, until the end or `shouldStop()`. A full ring drops like the
    /// recorder's (the ring counts it).
    public static func feed(_ url: URL, into ring: LiveAudioRing, realTime: Bool = true,
                            shouldStop: () -> Bool) throws {
        #if DEBUG
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let block = AVAudioFrameCount(max(1, format.sampleRate / 10))
        guard let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: block) else { return }
        let started = Date()
        var fed = 0.0
        while !shouldStop(), file.framePosition < file.length {   // reading at the end throws eofErr
            try file.read(into: buf, frameCount: block)
            let n = Int(buf.frameLength)
            guard n > 0, let data = buf.floatChannelData else { return }
            let l = data[0]
            let r = format.channelCount > 1 ? data[1] : data[0]
            ring.write(left: l, right: r, frames: n)
            fed += Double(n) / format.sampleRate
            if realTime {
                let ahead = fed - Date().timeIntervalSince(started)
                if ahead > 0 { Thread.sleep(forTimeInterval: ahead) }
            }
        }
        #endif
    }
}
