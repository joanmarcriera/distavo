import Foundation
import AVFoundation
import CoreML
import FluidAudio
import DistavoCore

/// The engine behind `DistavoCore/SpeechGate.swift` (`day_mode.skip_silent_takes`): the speech probability of
/// every 17 ms of a take.
///
/// It is the pyannote segmentation model that `VoiceEmbedder` already downloads for the voice check (FluidAudio,
/// about 6 MB): neural speech activity, so room noise is not speech however loud it is, and no speech-to-text
/// model is loaded. Only that file is loaded, straight with Core ML: this never downloads, repairs or deletes
/// anything. Without the file (voices never used on this Mac) there is no answer and the take is transcribed
/// as usual.
///
/// The model takes 10 s of 16 kHz mono and gives 589 frames of 7 scores, the first being "nobody speaks".
/// Per-call lifetime under the model lock, on the CPU / Neural Engine (never the GPU). Any failure is "no
/// answer" (nil), never an error.
public enum SpeechDetector {
    static let sampleRate = 16_000.0
    static let windowSamples = 160_000
    static let framesPerWindow = 589
    static let frameSeconds = 10.0 / Double(framesPerWindow)

    public static var modelURL: URL {
        VoiceEmbedder.modelsDirectory.appendingPathComponent(ModelNames.Diarizer.segmentationFile, isDirectory: true)
    }

    /// `wav`: 16 kHz audio (the pipeline's work file). nil = no answer.
    public static func activity(wav: URL, model: URL = SpeechDetector.modelURL) async -> SpeechActivity? {
        guard HardwareProbe.supportsEmbeddedTranscription,
              FileManager.default.fileExists(atPath: model.path) else { return nil }
        let result = try? await ModelCoordinator.shared.withExclusiveAccess { () -> SpeechActivity? in
            try run(wav: wav, model: model)
        }
        return result ?? nil
    }

    private static func run(wav: URL, model: URL) throws -> SpeechActivity? {
        let file = try AVAudioFile(forReading: wav)
        let format = file.processingFormat
        guard format.sampleRate == sampleRate, file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(windowSamples))
        else { return nil }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        let segmentation = try MLModel(contentsOf: model, configuration: configuration)
        let input = try MLMultiArray(shape: [1, 1, NSNumber(value: windowSamples)], dataType: .float32)
        let samples = input.dataPointer.assumingMemoryBound(to: Float.self)

        var probabilities: [Double] = []
        probabilities.reserveCapacity((Int(file.length) / windowSamples + 1) * framesPerWindow)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            samples.initialize(repeating: 0, count: windowSamples)
            var filled = 0
            // `AVAudioFile.read` may return fewer frames than asked: fill the window before using it.
            while filled < windowSamples, file.framePosition < file.length {
                try file.read(into: buffer, frameCount: AVAudioFrameCount(windowSamples - filled))
                let n = Int(buffer.frameLength), channels = Int(format.channelCount)
                guard n > 0, let data = buffer.floatChannelData else { return nil }
                for c in 0..<channels {
                    for i in 0..<n { samples[filled + i] += data[c][i] / Float(channels) }
                }
                filled += n
            }
            let provider = try MLDictionaryFeatureProvider(dictionary: ["audio": MLFeatureValue(multiArray: input)])
            let scores: [Float]? = try autoreleasepool {
                let output = try segmentation.prediction(from: provider)
                guard let array = output.featureValue(for: "segments")?.multiArrayValue,
                      array.shape.map(\.intValue) == [1, framesPerWindow, 7] else { return nil }
                return MLShapedArray<Float>(converting: array).scalars
            }
            guard let scores, scores.count == framesPerWindow * 7 else { return nil }
            for frame in 0..<frameCount(samples: filled) {
                probabilities.append(speechProbability(scores: Array(scores[(frame * 7)..<(frame * 7 + 7)])))
            }
        }
        return SpeechActivity(probabilities: probabilities, chunkSeconds: frameSeconds)
    }

    /// How many of a window's frames lie on its first `samples` samples (a partly covered frame counts).
    static func frameCount(samples: Int) -> Int {
        guard samples > 0 else { return 0 }
        return min(framesPerWindow, (samples * framesPerWindow + windowSamples - 1) / windowSamples)
    }

    /// 1 minus the probability of class 0 ("nobody speaks"), from the model's scores (log-probabilities).
    static func speechProbability(scores: [Float]) -> Double {
        guard let top = scores.max(), scores.allSatisfy({ !$0.isNaN }) else { return .nan }
        let exps = scores.map { exp(Double($0 - top)) }
        let sum = exps.reduce(0, +)
        return min(1, max(0, 1 - exps[0] / sum))
    }
}
