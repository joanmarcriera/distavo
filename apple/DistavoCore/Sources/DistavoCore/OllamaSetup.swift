import Foundation

/// What a person without Ollama has to do before the first note can be written: which model fits this Mac, and the
/// steps the queue shows while a transcript waits and Apple's on-device model is not going to write the note.
public enum OllamaSetup {

    public static let downloadPage = "https://ollama.com/download"

    /// The same table as distavo.com/setup/ (16, 24 and 32 GB). A new install used to ask for `gemma4:26b` on every
    /// Mac: 17 GB, which a Mac with 16 GB of memory cannot run.
    public static func recommendedModel(memoryBytes: UInt64 = HardwareProbe.physicalMemoryBytes) -> String {
        let gb = memoryBytes >> 30
        if gb >= 32 { return "gemma4:26b" }
        return gb >= 24 ? "gemma4:12b" : "gemma4:e4b"
    }

    public static func pullCommand(model: String) -> String { "ollama pull \(model)" }

    /// The command for the model this configuration asks for, or nil when Ollama is not expected on this Mac.
    public static func pullCommand(for config: Config) -> String? {
        let target = config.summarise.server
        guard NetworkScope.isLoopbackHost(target.url), !target.model.isEmpty else { return nil }
        return pullCommand(model: target.model)
    }

    /// - `onDeviceOffered`: the queue is already offering Apple's model (`OnDeviceNotesOffer`); one offer at a time.
    public static func showsSteps(config: Config, transcriptsWaiting: Int, onDeviceOffered: Bool) -> Bool {
        transcriptsWaiting > 0 && !onDeviceOffered && config.summarise.backend == "server" && pullCommand(for: config) != nil
    }

    /// The queue opens by itself once, for a person who has no note yet: a notification is easy to miss, and without
    /// one of the two offers no note is ever written.
    public static func opensQueue(hasANote: Bool, openedBefore: Bool, isRecording: Bool) -> Bool {
        !hasANote && !openedBefore && !isRecording
    }

    public static let stepsText = "The transcript is ready. To write the note, Distavo needs Ollama, a free program that "
        + "runs on this Mac. Download it and open it, then run this command in Terminal. Distavo writes the waiting notes "
        + "by itself when the download ends."
}
