import Foundation

/// How the built-in recorder stores its stereo WAV on disk (Vikunja #6670).
///
/// The recorder wrote Float32 stereo at the tap's rate (48 kHz): 48 000 x 2 x 4 = 384 000 B/s = 1.38 GB per
/// hour. Findings, in the order of safety:
///
/// * **`int16`** (default since 1.24, owner's decision of 2026-12-06, also for configs that never chose
///   a format, see `RecordingOptions.storageFormatChosen`): 16-bit signed PCM at the same rate and channel
///   count: half the size (0.69 GB/h). The recorder still hands Float32 buffers to `AVAudioFile`, which
///   converts to the file's 16-bit settings itself (round to nearest, saturating at full scale, no dither:
///   `RecordingInt16DownstreamTests`), so there is no conversion code on the recorder queue. Every later
///   stage reads the file as Float32 through `AVAudioFile(forReading:commonFormat:)` (`StereoBalancer`,
///   `TrailingSilence`, `AudioConverter`) and writes back with the file's own settings, so a 16-bit file stays
///   16-bit end to end. The cost is 16-bit quantisation (about -96 dBFS), inaudible for speech and far below
///   the ASR noise floor. The container is CAF (64-bit chunk sizes, so a take over 4 GB works), named `.wav`.
/// * **`full`**: Float32, byte-identical to the recorder before 1.24. Kept in Settings for whoever wants it.
/// * Not offered: 16 kHz. `AVAudioFile` does not resample between its processing format and its file format,
///   so it needs an `AVAudioConverter` inside the real-time IO callback (risk of dropouts, not testable
///   headless). 16 kHz stereo Int16 would be 0.23 GB/h; `compact_recordings_after_note` already reduces the
///   file to 16 kHz mono once the note exists (the pipeline only ever transcribes 16 kHz). Mono-only for the
///   mic track is not safe: channel L = mic / R = system is what `ChannelSpeakerLabeller` uses to tell the
///   speakers apart.
public enum RecordingStorageFormat: String, Codable, CaseIterable, Equatable, Sendable {
    case full
    case int16

    /// `AVAudioFile(forWriting:settings:)` settings for a stereo recording at `sampleRate`
    /// (keys are the AVFoundation constants' string values, so this file needs no AVFoundation import).
    public func fileSettings(sampleRate: Double, channels: Int = 2) -> [String: Any] {
        [
            "AVFormatIDKey": Int(0x6C70636D),            // kAudioFormatLinearPCM, 'lpcm'
            "AVSampleRateKey": sampleRate,
            "AVNumberOfChannelsKey": channels,
            "AVLinearPCMBitDepthKey": bitDepth,
            "AVLinearPCMIsFloatKey": self == .full,
            "AVLinearPCMIsBigEndianKey": false,
        ]
    }

    public var bitDepth: Int { self == .full ? 32 : 16 }

    /// Bytes written per hour of audio (header ignored).
    public func bytesPerHour(sampleRate: Double, channels: Int = 2) -> Int {
        Int(sampleRate) * channels * (bitDepth / 8) * 3600
    }

    /// Decimal GB per hour at the recorder's 48 kHz stereo, one decimal ("1.4", "0.7"). The one place the
    /// figures in Settings come from, so a change to the format changes every label with it.
    public var gbPerHourLabel: String {
        String(format: "%.1f", Double(bytesPerHour(sampleRate: 48_000)) / 1e9)
    }

    /// Label for Settings.
    public var displayName: String {
        switch self {
        case .full: return "Full quality (32-bit, about \(gbPerHourLabel) GB per hour)"
        case .int16: return "Compact (16-bit, about \(gbPerHourLabel) GB per hour)"
        }
    }
}
