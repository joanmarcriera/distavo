import DistavoCore
import DistavoEmbedded
import Foundation

// The queue's offer to write waiting notes with Apple's on-device model (`OnDeviceNotesOffer`).
extension WatcherController {
    private static let declinedKey = "distavo.onDeviceNotesDeclined"

    var offersOnDeviceNotes: Bool {
        guard !transcriptsWaiting.isEmpty else { return false }   // the model is asked only when it matters
        return offersOnDeviceNotes(waiting: transcriptsWaiting.count)
    }

    /// The end of the "note is waiting" notification: where the other way is, on a Mac that has one.
    var onDeviceNotesHint: String {
        offersOnDeviceNotes(waiting: 1) ? " This Mac can also write it: open Processing Queue in the Distavo menu." : ""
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
