import Foundation

/// "This Mac can write the notes itself": offered in the queue while a transcript waits for an Ollama that cannot be
/// reached and Apple's on-device model is ready. Only the owner's click switches it on; the default stays off
/// (docs/embedded-enabled-recommendation-1793.md).
public enum OnDeviceNotesOffer {

    /// Tried on 31 Dec 2026 with a Catalan and a Spanish meeting: both notes came out in English, and a task that a named
    /// person took was given to the note owner.
    public static let text = "This Mac can write the notes itself with Apple Intelligence (preview). There is nothing to "
        + "install and nothing leaves the Mac. The notes are simpler than with Ollama, often in English whatever the "
        + "meeting's language, so check who does what. From then on every note is written this way, "
        + "until you choose Ollama again in Settings > Summaries."

    /// - `ready`: Apple's model can run on this Mac now.
    /// - `declined`: the owner pressed "No Thanks" before.
    public static func shows(config: Config, transcriptsWaiting: Int, ready: Bool, declined: Bool) -> Bool {
        guard transcriptsWaiting > 0, ready, !declined else { return false }
        return !(config.summarise.backend == "embedded" && config.summarise.embeddedEnabled)
    }

    public static func switchedOn(_ config: Config) -> Config {
        var on = config
        on.summarise.embeddedEnabled = true
        on.summarise.backend = "embedded"
        on.summarise.embeddedModel = EmbeddedSummaryModelCatalog.appleID
        return on
    }
}
