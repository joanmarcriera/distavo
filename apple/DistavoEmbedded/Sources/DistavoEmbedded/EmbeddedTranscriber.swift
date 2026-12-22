import Foundation
import CoreML
import WhisperKit
import SpeakerKit
// Both SpeakerKit and FluidAudio declare a `DiarizationResult` type; this
// specific-symbol import resolves the unqualified name to SpeakerKit's (the
// one `SpeakerKit.diarize(...)` actually returns) without needing
// `SpeakerKit.DiarizationResult`, which the compiler reads as a member of the
// `SpeakerKit` class rather than the module.
import struct SpeakerKit.DiarizationResult
import FluidAudio
import DistavoCore

public enum EmbeddedTranscriberError: LocalizedError {
    case unsupportedHardware
    case emptyResult
    /// A model could not be loaded. `offline` is carried separately because
    /// WhisperKit's own message leads with "Model not found. Please check the
    /// model or repo name" even when the real cause was no internet connection,
    /// which sends the user to re-pick a model that was never the problem.
    case modelUnavailable(model: String, offline: Bool, underlying: String)
    /// The router chose a model this engine cannot run (a Parakeet entry reached
    /// the WhisperKit transcriber). Permanent: the dispatch is wrong, not the network.
    case wrongEngine(model: String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedHardware:
            return "Built-in transcription needs an Apple Silicon Mac — switch the "
                + "transcription engine to a WhisperX server in Settings."
        case .emptyResult:
            return "Built-in transcription produced no text."
        case let .modelUnavailable(model, offline, underlying):
            if offline {
                return "No internet connection, so the \(model) model could not be "
                    + "downloaded. Distavo only needs the network for this one-time "
                    + "download — reconnect and it will retry automatically. "
                    + "(\(underlying))"
            }
            return "Could not load the \(model) model: \(underlying)"
        case let .wrongEngine(model):
            return "\(model) is not a Whisper model — choose a Whisper model in Settings, or Automatic."
        }
    }
}

/// Where downloaded models live and how to clean them up. Everything the
/// embedded engine stores on disk is under this one folder — "Remove downloaded
/// models" in Settings deletes it and nothing else remains anywhere.
public enum EmbeddedModelStore {
    public static var modelsDirectory: URL {
        if let test = TestTape.modelsDirectory { return test }   // DEBUG + test home only
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Distavo/models", isDirectory: true)
    }

    public static func hasDownloadedModels() -> Bool { diskUsageBytes() > 0 }

    public static func diskUsageBytes() -> Int64 {
        guard let files = FileManager.default.enumerator(
            at: modelsDirectory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
            options: [], errorHandler: nil) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in files {
            total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey])
                .totalFileAllocatedSize) ?? 0)
        }
        return total
    }

    public static func diskUsageLabel() -> String {
        ByteCountFormatter.string(fromByteCount: diskUsageBytes(), countStyle: .file)
    }

    public static func removeAll() throws {
        let dir = modelsDirectory
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    /// FluidAudio's Parakeet model folder, inside the same root as everything
    /// else. FluidAudio's `download(to:)` / `downloadAndLoad(to:)` take the MODEL
    /// directory itself (its default is `…/FluidAudio/Models/parakeet-tdt-0.6b-v3`),
    /// so this path ends in the model name.
    public static var parakeetDirectory: URL {
        modelsDirectory.appendingPathComponent("parakeet", isDirectory: true)
            .appendingPathComponent("parakeet-tdt-0.6b-v3", isDirectory: true)
    }

    /// Where WhisperKit stores `variant` when `downloadBase` is `modelsDirectory`
    /// (verified on disk 2026-09-10): `<base>/models/<org>/<repo>/<variant>`,
    /// e.g. `models/argmaxinc/whisperkit-coreml/openai_whisper-small`.
    public static func whisperKitDirectory(repo: String?, variant: String) -> URL {
        var url = modelsDirectory.appendingPathComponent("models", isDirectory: true)
        for part in (repo ?? "argmaxinc/whisperkit-coreml").split(separator: "/") {
            url.appendPathComponent(String(part), isDirectory: true)
        }
        return url.appendingPathComponent(variant, isDirectory: true)
    }

    /// The Fast (Parakeet) model is on disk: live assist starts only then and never downloads it.
    public static var isParakeetOnDisk: Bool { AsrModels.modelsExist(at: parakeetDirectory) }

    public static func isDownloaded(_ model: EmbeddedModel) -> Bool {
        switch model.engine {
        case .parakeet:
            // Same check FluidAudio runs before deciding to download (public API).
            return AsrModels.modelsExist(at: parakeetDirectory)
        case .whisperKit:
            // A complete variant folder holds config.json plus the compiled models
            // (AudioEncoder.mlmodelc, TextDecoder.mlmodelc, MelSpectrogram.mlmodelc).
            let dir = whisperKitDirectory(repo: model.whisperKitRepo, variant: model.whisperKitName)
            let filesPresent = ["config.json", "AudioEncoder.mlmodelc", "TextDecoder.mlmodelc"].allSatisfy {
                FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path)
            }
            // I3: for a custom (BSC) repo, the four expected files existing is
            // not enough — an interrupted download can leave exactly that
            // shape without ever having been checked against its manifest.
            // Require the `.distavo-verified` sentinel too, so a partial
            // folder counts as not downloaded and `firstRun`/verification run
            // again. Argmax's own repo has no manifest to verify, so it never
            // needs a sentinel.
            guard filesPresent, model.whisperKitRepo != nil else { return filesPresent }
            return ModelManifestCheck.hasSentinel(folder: dir)
        }
    }

    /// Whether a custom-repo model's `.distavo-verified` sentinel is present
    /// (I3). Argmax's own repo (`whisperKitRepo == nil`) has no manifest to
    /// verify, so it is always considered verified.
    static func hasVerifiedSentinel(_ model: EmbeddedModel) -> Bool {
        guard model.whisperKitRepo != nil else { return true }
        let dir = whisperKitDirectory(repo: model.whisperKitRepo, variant: model.whisperKitName)
        return ModelManifestCheck.hasSentinel(folder: dir)
    }

    public static func isDetectorDownloaded() -> Bool {
        let dir = whisperKitDirectory(repo: nil, variant: EmbeddedModelCatalog.languageDetectorName)
        return FileManager.default.fileExists(atPath: dir.appendingPathComponent("config.json").path)
    }

    public static func freeSpaceBytes() -> Int64 { freeSpaceBytes(at: modelsDirectory) }

    /// Free space on the volume holding `url`, walking up to the nearest
    /// existing ancestor first — `resourceValues` throws (Cocoa error 260) on a
    /// path that doesn't exist yet, e.g. before Distavo has ever downloaded a
    /// model, which would otherwise collapse "not created yet" into "0 bytes
    /// free" and make `ensureFreeSpace` reject downloads on a fresh install.
    public static func freeSpaceBytes(at url: URL) -> Int64 {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path) && probe.path != "/" {
            probe.deleteLastPathComponent()
        }
        let values = try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}

/// On-device implementation of the pipeline's `transcribe` dependency:
/// WhisperKit (CoreML Whisper) + SpeakerKit (pyannote diarization), returning
/// the same `[String: Any]` WhisperX shape as `WhisperXClient.transcribe`.
///
/// Engines are created per call and released afterwards on purpose: Distavo is
/// a background menu-bar app and must not hold ~1–2 GB of model RAM between
/// meetings. Model *files* persist in `EmbeddedModelStore.modelsDirectory`, so
/// only the first call downloads; later calls just reload from disk (seconds).
public actor EmbeddedTranscriber {
    public static let shared = EmbeddedTranscriber()

    private var progressHandler: (@Sendable (String) -> Void)?

    public init() {}

    /// Where Whisper's text decoder runs: the CPU.
    ///
    /// Not the GPU (crash of 2026-11-26, measured 2026-11-27 on macOS 27.2.1 with tiny and large-v3
    /// turbo): with `.cpuAndGPU` every decode of a 16 s clip leaves about 3 800 `MPSNDArray` and 70
    /// `IOSurface` objects that are never freed, not by `unloadModels()` either. A menu-bar app that
    /// stays open runs out after some hours of audio: WhisperKit then throws
    /// `MLMultiArrayCreationError` and the next CoreML model aborts the process. CPU and Neural Engine
    /// leave nothing behind.
    ///
    /// Not the Neural Engine (Vikunja #2158): on the 2026-07-23 Catalan bake-off excerpt the ANE
    /// decoder truncated a 24 s segment to 7-10 words in two runs out of two.
    ///
    /// Cost: the turbo decoder takes 2.3 s instead of 1.2 s for that 16 s clip (same 56 words). The
    /// encoder stays on the Neural Engine.
    static let textDecoderCompute: MLComputeUnits = .cpuOnly

    /// Status line sink (menu-bar status + activity log in the app).
    public func setProgressHandler(_ handler: (@Sendable (String) -> Void)?) {
        progressHandler = handler
    }

    private func report(_ message: String) { progressHandler?(message) }

    public func transcribe(wavURL: URL, config: TranscribeConfig) async throws -> [String: Any] {
        let model = EmbeddedModelCatalog.model(id: config.embeddedModel)
        let hint = (config.language.isEmpty || EmbeddedModelCatalog.isAutomatic(config.language)) ? nil : config.language
        return try await transcribe(wavURL: wavURL, model: model, languageHint: hint, config: config)
    }

    /// Transcribe with an explicit catalog model (the router's choice) and a
    /// real language code or nil — never "auto".
    public func transcribe(wavURL: URL, model: EmbeddedModel, languageHint: String?,
                           config: TranscribeConfig) async throws -> [String: Any] {
        guard HardwareProbe.supportsEmbeddedTranscription else {
            throw EmbeddedTranscriberError.unsupportedHardware
        }
        guard model.engine == .whisperKit else {
            throw EmbeddedTranscriberError.wrongEngine(model: model.displayName)
        }
        let coordinator = ModelCoordinator.shared
        return try await coordinator.withExclusiveAccess {
            let firstRun = !EmbeddedModelStore.isDownloaded(model)
            if firstRun {
                try coordinator.ensureFreeSpace(forMB: model.downloadMB)
                await coordinator.beginDownload(id: model.id)
                await self.report("Downloading \(model.displayName) — \(model.downloadLabel), one-time…")
            } else {
                await self.report("Loading \(model.displayName)…")
            }

            let whisperConfig = WhisperKitConfig(
                model: model.whisperKitName,
                downloadBase: EmbeddedModelStore.modelsDirectory,
                modelRepo: model.whisperKitRepo,
                computeOptions: ModelComputeOptions(textDecoderCompute: Self.textDecoderCompute),
                verbose: false,
                load: true,
                download: true)
            var results: [TranscriptionResult]
            var recoveryNotes: [String] = []    // footer sentences from the second pass over dropped speech (#3579)
            // #4019: unload explicitly on every exit; CoreML keeps compiled-model buffers alive past ARC.
            var loadedWhisper: WhisperKit?
            do {
                let whisper = try await WhisperKit(whisperConfig)
                loadedWhisper = whisper
                // I3: verify whenever this is a custom-repo model that has
                // never been verified — not only on `firstRun`. A download
                // interrupted right after the model files land (but before
                // the sentinel is written) would otherwise look "downloaded"
                // forever and never get checked. Once verified, a later
                // on-disk corruption is caught by WhisperKit's own load
                // failure — the cost stays one hash pass per download.
                if model.whisperKitRepo != nil, !EmbeddedModelStore.hasVerifiedSentinel(model) {
                    try await Self.verifyManifest(model: model)
                }
                await self.report("Transcribing on this Mac…")
                var options = Self.decodingOptions(languageHint: languageHint)
                // Custom vocabulary (Vikunja #2939): condition the decoder on the
                // glossary. Prompts are known to occasionally blank or echo the
                // output on some models, so a failed prompted pass is retried
                // once without it (below) rather than costing the transcript.
                var promptTokens: [Int] = []
                if !Vocabulary.normalisedTerms(config.vocabulary).isEmpty, let tokenizer = whisper.tokenizer {
                    // Leading space = how Whisper tokenises text that follows <|startofprev|>.
                    // WhisperKit keeps the LAST 223 prompt tokens, so fit the prompt
                    // here by dropping trailing terms: the user's first terms survive.
                    let prompt = Vocabulary.transcriberPrompt(
                        config.vocabulary, maxTokens: 223,
                        tokenCount: { tokenizer.encode(text: $0).count })
                    if !prompt.isEmpty {
                        promptTokens = tokenizer.encode(text: " " + prompt)
                        options.promptTokens = promptTokens
                    }
                }
                var transcribed = try await whisper.transcribe(audioPath: wavURL.path, decodeOptions: options)
                if !promptTokens.isEmpty {
                    let text = transcribed.map(\.text).joined(separator: " ")
                    if Vocabulary.promptBackfired(
                        transcript: text, terms: config.vocabulary,
                        audioSeconds: AudioConverter.durationSeconds(of: wavURL)) {
                        await self.report("Vocabulary prompt degraded the transcript — retrying without it…")
                        options.promptTokens = nil
                        transcribed = try await whisper.transcribe(audioPath: wavURL.path, decodeOptions: options)
                    }
                }
                // Dropped speech (#3579): the vocabulary prompt can make a VAD chunk decode to
                // about one word. `HoleRecovery` re-decodes those stretches without the prompt
                // (plain and gain-normalised). Best effort: any failure keeps the first pass.
                let progress = await self.progressHandler
                do {
                    let audio = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavURL.path)
                    let outcome = await HoleRecovery.recover(
                        whisper: whisper, audio: audio, results: transcribed, options: options,
                        report: { progress?($0) })
                    transcribed = outcome.results
                    recoveryNotes = outcome.footerNotes
                } catch {
                    await self.report("Could not check for dropped speech (\(type(of: error))) — keeping the transcript as is.")
                }
                results = transcribed
                await whisper.unloadModels()
                loadedWhisper = nil
                // `whisper` goes out of scope here: the 1–4 GB model is released
                // before SpeakerKit loads (spec §6 peak-memory rule).
                await coordinator.noteDownload(id: model.id, fraction: nil)
            } catch let retry as RetryableDependencyError {
                await loadedWhisper?.unloadModels()
                // A manifest mismatch (see `verifyManifest` above) is already
                // the right shape for the pipeline — don't let `pipelineError`
                // reclassify it as a permanent failure below.
                await coordinator.noteDownload(id: model.id, fraction: nil)
                throw retry
            } catch let manifestPermanent as EmbeddedTranscriberError {
                await loadedWhisper?.unloadModels()
                // A second consecutive manifest failure (I2, spec §7) is
                // already the typed, permanent error the pipeline should see
                // — passing it through `pipelineError` would re-wrap its own
                // `errorDescription` inside a fresh `.modelUnavailable`,
                // doubling the message and (worse) re-deriving `offline` from
                // text that was never a network error in the first place.
                await coordinator.noteDownload(id: model.id, fraction: nil)
                throw manifestPermanent
            } catch {
                await loadedWhisper?.unloadModels()
                await coordinator.noteDownload(id: model.id, fraction: nil)
                throw Self.pipelineError(error, model: model.displayName)
            }

            // The pipeline puts `footer_notes` into the note's provenance footer; absent when nothing happened.
            func finish(_ result: [String: Any]) -> [String: Any] {
                guard !recoveryNotes.isEmpty else { return result }
                var r = result
                r["footer_notes"] = recoveryNotes
                return r
            }
            guard config.diarize else {
                return finish(EmbeddedResultMapper.whisperXDictionary(segments: results.flatMap(\.segments)))
            }
            await self.report("Identifying speakers…")
            // Zero-length word timings would put one sentence on both sides of a speaker turn (#3583).
            SpeakerAlignmentRepair.repair(results)
            let groups = try await Self.diarize(wavURL: wavURL, results: results, numSpeakers: config.numSpeakers)
            // Mid-sentence speaker flips that survive the alignment repair: a lowercase continuation of an
            // unfinished sentence goes back to its speaker (#3583, `TurnRepair`).
            return finish(TurnRepair.smoothTurns(result: EmbeddedResultMapper.whisperXDictionary(speakerGroups: groups)))
        }
    }

    /// Loads SpeakerKit and runs diarisation — the shared setup for both
    /// `diarize` (WhisperKit result alignment) and `speakerTurns` (Parakeet).
    private static func loadDiarization(wavURL: URL, numSpeakers: Int) async throws -> DiarizationResult {
        let speakerConfig = PyannoteConfig(
            downloadBase: EmbeddedModelStore.modelsDirectory.path,
            download: true, load: true, verbose: false)
        let speakerKit: SpeakerKit
        do { speakerKit = try await SpeakerKit(speakerConfig) }
        catch { throw pipelineError(error, model: "speaker identification") }
        // #4019: release the segmenter/embedder on every exit.
        do {
            let audio = try AudioProcessor.loadAudioAsFloatArray(fromPath: wavURL.path)
            let result = try await speakerKit.diarize(
                audioArray: audio, options: PyannoteDiarizationOptions(numberOfSpeakers: numSpeakers > 0 ? numSpeakers : nil))   // 0 = auto (#3580)
            await speakerKit.unloadModels()
            return result
        } catch {
            await speakerKit.unloadModels()
            throw error
        }
    }

    /// SpeakerKit diarisation of a WhisperKit result (shared with the detector-free path).
    static func diarize(wavURL: URL, results: [TranscriptionResult], numSpeakers: Int) async throws -> [[SpeakerSegment]] {
        let diarization = try await loadDiarization(wavURL: wavURL, numSpeakers: numSpeakers)
        return diarization.addSpeakerInfo(to: results, strategy: .subsegment)
    }

    /// SpeakerKit turns for an engine that brings its own words (Parakeet).
    static func speakerTurns(wavURL: URL, numSpeakers: Int) async throws -> [SpeakerTurn] {
        let diarization = try await loadDiarization(wavURL: wavURL, numSpeakers: numSpeakers)
        return diarization.segments.compactMap { seg in
            guard let id = seg.speaker.speakerId else { return nil }
            return SpeakerTurn(speaker: id, start: Double(seg.startTime), end: Double(seg.endTime))
        }
    }

    /// Verifies a just-loaded custom-repo model's folder against its
    /// `manifest.json` (spec §5.6, §7). Called only when `model.whisperKitRepo
    /// != nil` — Argmax's own repo has no manifest, so this never runs for the
    /// built-in Whisper models.
    ///
    /// On success, writes the `.distavo-verified` sentinel (I3) and resets the
    /// model's manifest-failure count. On a mismatch, removes the *one*
    /// variant folder (never anything above it) so the next attempt
    /// re-downloads from scratch. The first consecutive failure is retryable
    /// — a genuinely interrupted download usually succeeds on a retry — but a
    /// *second* consecutive failure for the same model id (I2, spec §7) is
    /// permanent: a download that fails its manifest twice in a row is
    /// corrupt at the source, not merely unlucky, and must stop re-downloading
    /// the same ~3 GB forever.
    static func verifyManifest(model: EmbeddedModel) async throws {
        let dir = EmbeddedModelStore.whisperKitDirectory(repo: model.whisperKitRepo, variant: model.whisperKitName)
        let coordinator = ModelCoordinator.shared
        do {
            try ModelManifestCheck.verify(folder: dir, expectManifest: true)
            try ModelManifestCheck.writeSentinel(folder: dir)
            await coordinator.resetManifestFailures(id: model.id)
        } catch {
            let failureCount = await coordinator.recordManifestFailure(id: model.id)
            do {
                try FileManager.default.removeItem(at: dir)
            } catch let removeError {
                // Swallowing this would leave the same corrupt folder in
                // place to be re-verified (and fail again) on every future
                // load — surface it instead so the user can clear it by hand.
                throw RetryableDependencyError(
                    "The \(model.displayName) download was incomplete and Distavo could not "
                        + "remove it (\(removeError.localizedDescription)) — remove downloaded "
                        + "models in Settings and it will download again.")
            }
            if failureCount >= 2 {
                throw EmbeddedTranscriberError.modelUnavailable(
                    model: model.displayName, offline: false,
                    underlying: "download did not match its manifest twice")
            }
            throw RetryableDependencyError(
                "The \(model.displayName) download was incomplete — Distavo will download it again.")
        }
    }

    /// Classify a model load/download failure so the surfaced message names the
    /// real cause rather than repeating the SDK's misleading primary message.
    static func modelError(_ error: Error, model: String) -> EmbeddedTranscriberError {
        .modelUnavailable(model: model,
                          offline: NetworkScope.describesOfflineFailure(error),
                          underlying: (error as? LocalizedError)?.errorDescription
                              ?? error.localizedDescription)
    }

    /// WhisperKit options for a router hint (Vikunja #2667). `usePrefillPrompt`
    /// stays on (WhisperKit's default) which makes `detectLanguage` false
    /// unless set explicitly, and prefill uses `options.language ?? "en"` — so
    /// with no hint the model would translate to English. `whisperLanguagePlan`
    /// guarantees a fixed language or explicit in-model detection, never neither.
    static func decodingOptions(languageHint: String?) -> DecodingOptions {
        let plan = EngineRouter.whisperLanguagePlan(hint: languageHint)
        var options = DecodingOptions()
        options.language = plan.language
        options.detectLanguage = plan.detectLanguage
        options.usePrefillPrompt = true
        options.wordTimestamps = true
        options.chunkingStrategy = .vad
        return options
    }

    /// The error the pipeline should see: an offline download is a
    /// `RetryableDependencyError` (the recording stays pending), everything
    /// else keeps the typed, permanent `EmbeddedTranscriberError`.
    static func pipelineError(_ error: Error, model: String) -> Error {
        let typed = modelError(error, model: model)
        if case let .modelUnavailable(_, offline, _) = typed, offline {
            return RetryableDependencyError(typed.errorDescription ?? "No internet connection")
        }
        return typed
    }
}

/// #5284: lets `TranscribeFallback` tell "heard nothing" from a real failure.
extension EmbeddedTranscriberError: EmptyTranscriptSignal {
    public var isEmptyTranscript: Bool {
        if case .emptyResult = self { return true }
        return false
    }
}
