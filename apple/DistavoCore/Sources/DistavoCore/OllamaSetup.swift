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
        if gb >= 24 { return "gemma4:12b" }
        return gb >= 16 ? "gemma4:e4b" : "gemma4:e2b"
    }

    /// No note model was tried below 16 GB: say so before somebody downloads 5 GB.
    public static func memoryWarning(memoryBytes: UInt64 = HardwareProbe.physicalMemoryBytes) -> String? {
        memoryBytes >> 30 >= 16 ? nil : "Notes need a Mac with 16 GB of memory. This one has less, so writing them may be very slow or fail."
    }

    /// The line is made to be pasted into Terminal, and the name comes from a settings file: anything that is not a plain
    /// model name is replaced by the recommended one.
    public static func pullCommand(model: String) -> String {
        let plain = model.range(of: "^[A-Za-z0-9][A-Za-z0-9._:/@-]*$", options: .regularExpression) == model.startIndex..<model.endIndex
        return "ollama pull \(plain && !model.isEmpty ? model : recommendedModel())"
    }

    /// The Ollama that `Pipeline.chooseSummariser` would use while none answers; nil when the built-in model writes the notes.
    private static func target(_ config: Config) -> (url: String, model: String)? {
        let s = config.summarise
        if s.backend == "embedded" && s.embeddedEnabled { return nil }
        let local = s.backend == "local" || (s.allowLocalFallback && !NetworkScope.isLoopbackHost(s.server.url))
        return local ? (s.local.url, s.local.model) : (s.server.url, s.server.model)
    }

    /// The command for the model this configuration asks for, or nil when Ollama is not expected on this Mac.
    public static func pullCommand(for config: Config) -> String? {
        guard let target = target(config), NetworkScope.isLoopbackHost(target.url), !target.model.isEmpty else { return nil }
        return pullCommand(model: target.model)
    }

    /// The address of an Ollama on another computer that the waiting notes need, or nil.
    public static func remoteServer(for config: Config) -> String? {
        target(config).flatMap { NetworkScope.isLoopbackHost($0.url) ? nil : $0.url }
    }

    /// - `onDeviceOffered`: the queue is already offering Apple's model (`OnDeviceNotesOffer`); one offer at a time.
    public static func showsSteps(config: Config, transcriptsWaiting: Int, onDeviceOffered: Bool) -> Bool {
        transcriptsWaiting > 0 && !onDeviceOffered && pullCommand(for: config) != nil
    }

    /// The queue opens by itself once, for a person who has no note yet: a notification is easy to miss, and without
    /// one of the two offers no note is ever written.
    public static func opensQueue(hasANote: Bool, openedBefore: Bool, isRecording: Bool) -> Bool {
        !hasANote && !openedBefore && !isRecording
    }

    public static let stepsText = "The transcript is ready. To write the note, Distavo needs Ollama, a free program that "
        + "runs on this Mac. Download it if you do not have it, and open it. Then run this command in Terminal. Distavo writes "
        + "the waiting notes by itself, about a minute after the download ends."

    public static func remoteText(_ url: String) -> String {
        "The transcript is ready. The note waits for Ollama at \(url), which does not answer or does not have the model yet. "
            + "Check that computer, or choose another way to write notes in Settings > Summaries."
    }
}
