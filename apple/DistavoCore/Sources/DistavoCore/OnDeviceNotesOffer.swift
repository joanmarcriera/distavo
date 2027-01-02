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

    /// The model Distavo downloads by itself, where this edition offers one and this Mac can run it.
    public static func downloadable(from models: [EmbeddedSummaryModel], isAppleSilicon: Bool) -> EmbeddedSummaryModel? {
        isAppleSilicon ? models.first { $0.downloadMB > 0 } : nil
    }

    /// `installed`: it was downloaded before, and another way to write notes was chosen since.
    public static func downloadText(_ model: EmbeddedSummaryModel, installed: Bool = false) -> String {
        // Tried on 2 Jan 2027 with one meeting in English, Spanish, French and Catalan (docs/first-note.md).
        let change = " It makes more mistakes in Catalan, so check those notes. You can change this in Settings > Summaries."
        if installed { return "Distavo can write the notes on this Mac with its own model, which is already downloaded." + change }
        return "Distavo can write the notes on this Mac with its own model. " + sizeText(model)
            + " There is nothing else to install. The waiting notes are written when the download ends." + change
    }

    public static func sizeText(_ model: EmbeddedSummaryModel) -> String {
        "It downloads about \(gigabytes(model.downloadMB)) GB once from huggingface.co, and needs "
            + "\(gigabytes(model.downloadMB * SummaryModelReadiness.diskFactor)) GB free while it does."
    }

    private static func gigabytes(_ mb: Int) -> Int { Int((Double(mb) / 1000).rounded()) }

    /// The chosen model is still on its way while transcripts wait: the queue shows how far it is.
    public static func awaitsDownload(config: Config, transcriptsWaiting: Int) -> EmbeddedSummaryModel? {
        guard transcriptsWaiting > 0, config.summarise.backend == "embedded", config.summarise.embeddedEnabled else { return nil }
        let model = EmbeddedSummaryModelCatalog.model(id: config.summarise.embeddedModel)
        return model.downloadMB > 0 ? model : nil
    }

    /// - `ready`: Apple's model can run on this Mac now, or Distavo can download one that does.
    /// - `declined`: the owner pressed "No Thanks" before.
    public static func shows(config: Config, transcriptsWaiting: Int, ready: Bool, declined: Bool) -> Bool {
        guard transcriptsWaiting > 0, ready, !declined else { return false }
        return !(config.summarise.backend == "embedded" && config.summarise.embeddedEnabled)
    }

    public static func switchedOn(_ config: Config, model: String = EmbeddedSummaryModelCatalog.appleID) -> Config {
        var on = config
        on.summarise.embeddedEnabled = true
        on.summarise.backend = "embedded"
        on.summarise.embeddedModel = model
        return on
    }
}
