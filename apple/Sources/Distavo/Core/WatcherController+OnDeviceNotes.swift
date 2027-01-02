import DistavoCore
import DistavoEmbedded
import Foundation

// The queue's offer to write waiting notes with Apple's on-device model (`OnDeviceNotesOffer`).
extension WatcherController {
    private static let declinedKey = "distavo.onDeviceNotesDeclined"
    private static let queueOpenedKey = "distavo.queueOpenedForFirstNote"

    var offersOnDeviceNotes: Bool {
        guard !transcriptsWaiting.isEmpty else { return false }   // the model is asked only when it matters
        return offersOnDeviceNotes(waiting: transcriptsWaiting.count)
    }

    /// The end of the "note is waiting" notification: where the other way is, on a Mac that has one.
    var onDeviceNotesHint: String {
        if offersOnDeviceNotes(waiting: 1) { return " This Mac can also write it: open Processing Queue in the Distavo menu." }
        return OllamaSetup.showsSteps(config: config, transcriptsWaiting: 1, onDeviceOffered: false)
            ? " Processing Queue in the Distavo menu shows what to install." : ""
    }

    /// The command that gets the model, while a transcript waits and only Ollama can write its note. nil = no steps.
    var ollamaCommandNeeded: String? {
        guard !writesAWaitingNote else { return nil }
        return OllamaSetup.showsSteps(config: config, transcriptsWaiting: transcriptsWaiting.count, onDeviceOffered: offersOnDeviceNotes)
            ? OllamaSetup.pullCommand(for: config) : nil
    }

    /// Ollama answered and is at work on a waiting note: nothing to install any more. A look that finds no Ollama, or no model,
    /// ends within a few seconds, and must not make the steps blink once a minute.
    private var writesAWaitingNote: Bool {
        guard let store = store() else { return false }
        return transcriptsWaiting.contains { store.processingStartedAt($0).map { Date().timeIntervalSince($0) > 5 } ?? false }
    }

    /// The Ollama on another computer that the waiting notes need, while it does not answer.
    var remoteOllamaNeeded: String? {
        guard !transcriptsWaiting.isEmpty, !writesAWaitingNote, !offersOnDeviceNotes else { return nil }
        return OllamaSetup.remoteServer(for: config)
    }

    /// A note Distavo wrote. Not `hasLastNote`: a notes folder may hold other people's Markdown, such as an Obsidian vault.
    private var hasOwnNote: Bool { store()?.hasWrittenANote ?? false }

    /// Apple Intelligence could write the notes here and is switched off, or its model is still downloading.
    var appleIntelligenceHint: String? {
        guard !UserDefaults.standard.bool(forKey: Self.declinedKey) else { return nil }   // "No Thanks": no offer comes
        switch EmbeddedSummariser.unavailableReason() {
        case .appleIntelligenceNotEnabled:
            return "Or turn on Apple Intelligence in System Settings. This window then offers to write the notes with it."
        case .modelNotReady:
            return "Apple Intelligence is still downloading its model. When it is ready, this window offers to write the notes with it."
        default: return nil
        }
    }

    /// Once, for a person with no note yet: open the queue, where the way to get the note is (`OllamaSetup`).
    func openQueueForFirstNote() {
        guard offersOnDeviceNotes || ollamaCommandNeeded != nil || remoteOllamaNeeded != nil,
              OllamaSetup.opensQueue(hasANote: hasOwnNote, openedBefore: UserDefaults.standard.bool(forKey: Self.queueOpenedKey),
                                     isRecording: capture.isRecording) else { return }
        UserDefaults.standard.set(true, forKey: Self.queueOpenedKey)
        showProcessingQueue()
    }

    private func offersOnDeviceNotes(waiting: Int) -> Bool {
        OnDeviceNotesOffer.shows(config: config, transcriptsWaiting: waiting, ready: EmbeddedSummariser.isAvailable || downloadableNoteModel != nil,
                                 declined: UserDefaults.standard.bool(forKey: Self.declinedKey))
    }

    var appleCanWriteNotes: Bool { EmbeddedSummariser.isAvailable }

    /// The model Distavo would download for this Mac, or nil (memory, chip or edition).
    var downloadableNoteModel: EmbeddedSummaryModel? {
        OnDeviceNotesOffer.downloadable(from: SummaryModelEdition.selectable(), isAppleSilicon: HardwareProbe.isAppleSilicon)
    }

    /// The model is still downloading while transcripts wait.
    var awaitedNoteModel: EmbeddedSummaryModel? {
        guard SummaryModelEdition.offersDownloadedModels else { return nil }
        return OnDeviceNotesOffer.awaitsDownload(config: config, transcriptsWaiting: transcriptsWaiting.count)
    }

    func hasNoteModel(_ model: EmbeddedSummaryModel) -> Bool { SummaryModelStore.isVerified(model) }

    /// Also for a model removed earlier in Settings: it is fetched again only when the owner asks. Without this look at the
    /// end, a paused Distavo would leave the notes waiting although the model is there.
    func downloadNoteModel(_ model: EmbeddedSummaryModel) {
        Task {
            await SummaryModelManager.shared.startDownload(model)
            await SummaryModelManager.shared.finishDownload(model)
            if isPaused, hasNoteModel(model) { processNow(includingNoSpeech: false) }
        }
    }

    func writeNotesOnThisMac(model: String = EmbeddedSummaryModelCatalog.appleID) {
        applyConfig(OnDeviceNotesOffer.switchedOn(config, model: model))
        log("Notes are now written on this Mac with \(EmbeddedSummaryModelCatalog.model(id: model).displayName) (chosen in the queue)")
        let chosen = EmbeddedSummaryModelCatalog.model(id: model)
        if chosen.downloadMB > 0 { downloadNoteModel(chosen) } else if isPaused { processNow(includingNoSpeech: false) }   // the click asks for it; applyConfig waits while paused
    }

    func declineOnDeviceNotes() {
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: Self.declinedKey)
    }
}
