import Foundation
import DistavoCore
import DistavoEmbedded

extension PipelineDeps {
    /// The app's live dependencies: `PipelineDeps.live()` with the transcribe
    /// and summarise steps routed per config — the built-in WhisperKit engine
    /// when `transcribe.backend == "embedded"`, and Apple Foundation Models
    /// when the pipeline picks `.embedded` as the summarise target; otherwise
    /// the WhisperX / Ollama server clients. Routing lives here (not in
    /// DistavoCore) so the core package stays dependency-free.
    static func appLive() -> PipelineDeps {
        var deps = PipelineDeps.live()
        // Calendar-aware titling (#2946): inert unless `calendar.enabled`; returns [] without access
        // (never prompts from the background pipeline).
        deps.calendarLookup = { start, end in EventKitCalendarProvider.shared.candidates(from: start, to: end) }
        // Voice profiles (#2944): consulted when `transcribe.voice_profiles` is on and a voice is stored, and to
        // give the speakers of a recording transcribed in parts one set of labels (nothing stored).
        // Not in the App Store edition until its privacy answers declare the voiceprint.
        #if !EDITION_APPSTORE
        deps.voiceEmbeddings = { audio, ranges in await VoiceEmbedder.embeddings(audio: audio, ranges: ranges) }
        // Joining the speakers of a recording transcribed in parts never downloads the voice model by itself.
        deps.voiceModelReady = { VoiceEmbedder.isDownloaded }
        #endif

        // Day mode (docs/day-mode.md): Direct edition only, and only on a Mac its owner allowed it on. Without
        // this the pipeline treats a day session as an ordinary recording and deletes nothing.
        #if EDITION_DIRECT
        deps.dayModeAllowed = { DayModeConsent.isAllowed($0.dayMode, hardwareID: MachineIdentity.hardwareID) }
        // `day_mode.skip_silent_takes`: no answer (so: transcribe) until the voice model is on this Mac; the
        // detector never downloads it.
        deps.speechActivity = { wav in await SpeechDetector.activity(wav: wav) }
        #endif

        let serverTranscribe = deps.transcribe
        deps.transcribe = { wavURL, rawTranscribeConfig in
            // Vikunja #2202: an explicit language the owner confirmed after
            // Stop overrides auto-detection — read before anything else, for
            // both backends (a fixed language is meaningful to the WhisperX
            // server too). `LanguageOverride.applying` only touches an
            // Automatic `language`, so a variant that already fixed its own
            // language (e.g. the #2205 retry-bigger action) is left alone,
            // and it strips a variant's `@<suffix>` itself to find the
            // plain recording's sidecar — pure DistavoCore logic, unit
            // tested in LanguageOverrideTests.
            let workDir = wavURL.deletingLastPathComponent()
            let wavBase = wavURL.deletingPathExtension().lastPathComponent
            let transcribeConfig = LanguageOverride.applying(to: rawTranscribeConfig, workDir: workDir, wavBase: wavBase)
            guard transcribeConfig.backend == "embedded" else {
                return try await serverTranscribe(wavURL, transcribeConfig)
            }
            // Spec §5.2/§5.9: detect whenever the language is automatic (also
            // with a pinned model, #2667), route in DistavoCore, then dispatch
            // on the engine. The "Using …" line is always shown, so the user
            // sees the engine and language the router picked. Retryable conditions surface
            // as RetryableDependencyError and defer.
            // I4: the detector is not the router — losing it must not fail the
            // whole recording. A RetryableDependencyError (offline detector
            // download, busy folder) still propagates and defers like any
            // other dependency failure; anything else (a corrupt detector
            // model, an unreadable WAV) is reported and swallowed so routing
            // falls through with no detections (rule 6: turbo/small), rather
            // than the recording ending up permanently failed over a detector
            // that was never load-bearing for correctness. No unit test here —
            // this closure only exists in the app target, which has no
            // DistavoEmbedded-free seam to fake the detector through; the
            // behaviour is exercised by EngineRouterTests (empty detections ->
            // rule 6) and EmbeddedTranscriberErrorTests (offline -> retryable).
            let needsDetection = EngineRouter.needsDetection(transcribeConfig)
            var detections: [LanguageDetection] = []
            if needsDetection {
                do {
                    detections = try await LanguageDetector.shared.detect(wavURL: wavURL)
                } catch let retry as RetryableDependencyError where EngineRouter.deferOnDetectorOutage(transcribeConfig) {
                    // Automatic model: no detection means no routing, so defer.
                    throw retry
                } catch {
                    // With a pinned model the detector is advisory (#2667): even an
                    // offline detector must not defer; the model detects itself.
                    let message = (error as? LocalizedError)?.errorDescription ?? "\(error)"
                    let fallbackText = EngineRouter.deferOnDetectorOutage(transcribeConfig)
                        ? "using the default engine"
                        : "\(EmbeddedModelCatalog.model(id: transcribeConfig.embeddedModel).displayName) will detect the language itself"
                    await ModelCoordinator.shared.report(
                        "Language detection failed (\(message)) — \(fallbackText)")
                }
            }
            let decision = EngineRouter.choose(
                detections: detections, config: transcribeConfig,
                memoryBytes: HardwareProbe.physicalMemoryBytes)
            if let note = decision.note { await ModelCoordinator.shared.report(note) }
            // "Languages I speak" (D085): one line per recording when a detection was dropped.
            if let restricted = decision.restrictionNote { await ModelCoordinator.shared.report(restricted) }
            // Always report the engine + language line (also for a pinned model),
            // plus the recommendation when the router has one (#2667).
            await ModelCoordinator.shared.report(decision.logLine)
            await ModelCoordinator.shared.report(
                EngineRouter.traceLine(config: transcribeConfig, detections: detections, decision: decision))
            if let recommendation = decision.recommendation {
                await ModelCoordinator.shared.report(recommendation)
            }
            var result: [String: Any]
            switch decision.model.engine {
            case .parakeet:
                // #5284: Parakeet heard nothing on two mic-only recordings (14 Oct): try WhisperKit once.
                let whisper = EmbeddedModelCatalog.model(id: EmbeddedModelCatalog.defaultModelID)
                let attempt = try await TranscribeFallback.run(
                    primary: {
                        try await ParakeetTranscriber.shared.transcribe(
                            wavURL: wavURL, languageHint: decision.languageHint, config: transcribeConfig)
                    },
                    fallback: {
                        await ModelCoordinator.shared.report("Parakeet produced no text - trying \(whisper.displayName).")
                        return try await EmbeddedTranscriber.shared.transcribe(
                            wavURL: wavURL, model: whisper,
                            languageHint: decision.languageHint, config: transcribeConfig)
                    })
                result = attempt.result
            case .whisperKit:
                result = try await EmbeddedTranscriber.shared.transcribe(
                    wavURL: wavURL, model: decision.model,
                    languageHint: decision.languageHint, config: transcribeConfig)
            }
            // Provenance footer (Vikunja): tell the note which engine
            // transcribed it and, when the router ran the detector, what
            // language(s) it found. The server (WhisperX) path never sets
            // these, so it never gets a footer.
            result["engine"] = decision.model.displayName
            result["language_used"] = NoteProvenance.languageUsed(decision)
            // The language code the transcription really used: the note language follows it when the detector's
            // top language is not one of "Languages I speak" (`Pipeline.dominantLanguageCode`).
            if let hint = decision.languageHint, !hint.isEmpty { result["language_code"] = hint }
            if let recommendation = decision.recommendation { result["recommendation"] = recommendation }
            if needsDetection {
                result["detections"] = detections.map { ["code": $0.code, "probability": Double($0.probability)] }
            }
            return result
        }

        // The target is chosen by Pipeline.chooseSummariser, which only returns
        // .embedded when summarise.embeddedEnabled is on (Vikunja #336).
        let ollamaSummarise = deps.summarise
        deps.summarise = { transcript, target, options, context in
            if case .embedded(let model) = target {
                // A downloaded model (local Gemma, Vikunja #2198) runs through the
                // MLX route (routing trace + generator); unlike Apple's it follows
                // the configured prompt style and note language. The route lives in
                // DistavoEmbedded so headless tests exercise the same code.
                if model != EmbeddedSummaryModelCatalog.appleID {
                    return try await GemmaPipelineRoute.summarise(
                        transcript: transcript, modelID: model, context: context)
                }
                // Note language (Vikunja #2956): Apple's model writes it only when
                // SystemLanguageModel supports that language on this Mac; anything
                // else (Catalan, Welsh, ...) stays English rather than risking
                // garbled output.
                let noteLanguage = EmbeddedSummariser.supportedNoteLanguage(context.noteLanguage)
                // Activity-log trace for Apple's model: always the classic prompt.
                await ModelCoordinator.shared.report(SummaryRouting.traceLine(
                    model: EmbeddedSummaryModelCatalog.model(id: model), transcript: transcript,
                    noteOwner: context.noteOwner, userSpeaker: context.userSpeaker,
                    style: .classic, noteLanguage: noteLanguage, template: context.template))
                // Always the classic prompt on-device: the 4096-token window
                // cannot afford the facts-first template (Vikunja #2063).
                return try await EmbeddedSummariser.summarise(
                    transcript: transcript, noteOwner: context.noteOwner,
                    userSpeaker: context.userSpeaker, participants: context.participants,
                    noteLanguage: noteLanguage, customInstruction: context.customInstruction,
                    glossary: context.glossary, calendarAttendees: context.calendarAttendees, template: context.template,
                    scratchpad: context.scratchpad)
            }
            return try await ollamaSummarise(transcript, target, options, context)
        }

        // Readiness of the on-device summariser, so chooseSummariser can DEFER a
        // recording (rather than fail it permanently) when Apple Intelligence is
        // merely still downloading or switched off — the on-device analogue of
        // "Ollama server offline". Conditions that can never resolve on this Mac
        // stay failures, pointing the user back at Ollama.
        deps.embeddedReadiness = { model in
            guard model == EmbeddedSummaryModelCatalog.appleID else {
                // Edition gate: Direct only for now (see SummaryModelEdition).
                // Setapp shares Direct's config path, so a config naming Gemma
                // must not silently start a download or run the engine there.
                guard SummaryModelEdition.offersDownloadedModels else {
                    return .unsupported("The local Gemma summary model is not available in this edition — choose Apple Intelligence or Ollama in Settings.")
                }
                // A downloaded model: "download pending / in progress / failed
                // its integrity check once" defer (never fail); RAM below the
                // floor, an Intel Mac, or a download corrupt twice are the only
                // failures. The manager also starts a missing download.
                return await SummaryModelManager.shared.readiness(modelID: model)
            }
            guard let reason = EmbeddedSummariser.unavailableReason() else { return .ready }
            let why = reason.errorDescription ?? "On-device summarisation is unavailable."
            switch reason {
            case .modelNotReady, .appleIntelligenceNotEnabled:
                return .temporarilyUnavailable(why)
            default:
                return .unsupported(why)
            }
        }

        return deps
    }
}
