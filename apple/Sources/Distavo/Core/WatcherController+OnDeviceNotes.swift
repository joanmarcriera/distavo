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
        OllamaSetup.showsSteps(config: config, transcriptsWaiting: transcriptsWaiting.count, onDeviceOffered: offersOnDeviceNotes)
            ? OllamaSetup.pullCommand(for: config) : nil
    }

    /// Apple Intelligence could write the notes here and is switched off, or its model is still downloading.
    var appleIntelligenceHint: String? {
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
        guard offersOnDeviceNotes || ollamaCommandNeeded != nil,
              OllamaSetup.opensQueue(hasANote: hasLastNote, openedBefore: UserDefaults.standard.bool(forKey: Self.queueOpenedKey),
                                     isRecording: capture.isRecording) else { return }
        UserDefaults.standard.set(true, forKey: Self.queueOpenedKey)
        showProcessingQueue()
    }

    private func offersOnDeviceNotes(waiting: Int) -> Bool {
        OnDeviceNotesOffer.shows(config: config, transcriptsWaiting: waiting, ready: EmbeddedSummariser.isAvailable,
                                 declined: UserDefaults.standard.bool(forKey: Self.declinedKey))
    }

    func writeNotesOnThisMac() {
        applyConfig(OnDeviceNotesOffer.switchedOn(config))
        log("Notes are now written on this Mac with Apple Intelligence (chosen in the queue)")
        if isPaused { processNow(includingNoSpeech: false) }   // the click asks for it; applyConfig waits while paused
    }

    func declineOnDeviceNotes() {
        objectWillChange.send()
        UserDefaults.standard.set(true, forKey: Self.declinedKey)
    }
}
