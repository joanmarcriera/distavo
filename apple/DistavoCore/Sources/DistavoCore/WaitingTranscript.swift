import CryptoKit
import Foundation

/// A recording that is transcribed and has no note yet, because its summariser is away (Ollama not set up or not
/// reachable, a model still downloading) or failed: `<base>.waiting-result.json` keeps what the speech engine answered and
/// `<base>.waiting.json` what it belongs to (small: it is read once a minute and for the menu). The next run of `Pipeline.processOne` starts from it instead of transcribing again, and is an ordinary run otherwise, so the
/// note is the one it would have been. Removed when the note is written. Never written for a variant.
struct WaitingTranscript {
    /// The recording inside the recordings folder, with its extension: "Interview.mp4" and "Interview.m4a" share a base.
    let recording: String
    let fileSize: Int?
    /// The transcription settings the result was made with.
    let settings: String
    /// Of the transcript as Distavo wrote it: a different one on disk is the owner's correction.
    let transcriptHash: String

    /// What a run can start from. `correctedText`: the transcript on disk, when the owner changed it.
    struct Start {
        let correctedText: String?
    }

    static func url(workDir: URL, base: String) -> URL { workDir.appendingPathComponent("\(base).waiting.json") }
    static func resultURL(workDir: URL, base: String) -> URL { workDir.appendingPathComponent("\(base).waiting-result.json") }

    static func remove(workDir: URL, base: String) {
        try? FileManager.default.removeItem(at: resultURL(workDir: workDir, base: base))
        try? FileManager.default.removeItem(at: url(workDir: workDir, base: base))
    }

    static func exists(workDir: URL, base: String) -> Bool {
        FileManager.default.fileExists(atPath: url(workDir: workDir, base: base).path)
    }

    /// False when it could not be kept (a full disk, a result that is not plain JSON).
    func save(result: [String: Any], workDir: URL, base: String) -> Bool {
        var about: [String: Any] = ["version": 1, "recording": recording, "settings": settings, "transcript_hash": transcriptHash]
        if let fileSize { about["file_size"] = fileSize }
        Self.remove(workDir: workDir, base: base)
        guard JSONSerialization.isValidJSONObject(result),
              let answer = try? JSONSerialization.data(withJSONObject: result),
              let data = try? JSONSerialization.data(withJSONObject: about) else { return false }
        do {
            try answer.write(to: Self.resultURL(workDir: workDir, base: base), options: .atomic)
            try data.write(to: Self.url(workDir: workDir, base: base), options: .atomic)
            return true
        } catch {
            Self.remove(workDir: workDir, base: base)
            return false
        }
    }

    static func load(workDir: URL, base: String) -> WaitingTranscript? {
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)),
              let env = try? JSONSerialization.jsonObject(with: data) as? [String: Any], (env["version"] as? Int) == 1,
              let recording = env["recording"] as? String, let settings = env["settings"] as? String,
              let hash = env["transcript_hash"] as? String,
              FileManager.default.fileExists(atPath: resultURL(workDir: workDir, base: base).path) else { return nil }
        return WaitingTranscript(recording: recording, fileSize: env["file_size"] as? Int, settings: settings, transcriptHash: hash)
    }

    static func result(workDir: URL, base: String) -> [String: Any]? {
        (try? Data(contentsOf: resultURL(workDir: workDir, base: base)))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    func isOf(_ path: URL, in recordingsDir: URL) -> Bool {
        recording == DistavoState.relativePath(recordingsDir: recordingsDir, path: path)
            && fileSize == DistavoState.fileSize(path)
    }

    /// Another file with the same base owns this transcript, and it is still there.
    func isOfAnother(than path: URL, in recordingsDir: URL) -> Bool {
        recording != DistavoState.relativePath(recordingsDir: recordingsDir, path: path)
            && DistavoState.fileSize(recordingsDir.appendingPathComponent(recording)) == fileSize
    }

    /// nil when the transcription settings changed since (a language or a number of speakers given late): then the
    /// recording is transcribed again. A corrected transcript is never thrown away for that.
    func start(settings now: String, workDir: URL, base: String) -> Start? {
        let text = try? String(contentsOf: Pipeline.cachedTranscriptURL(workDir: workDir, base: base), encoding: .utf8)
        if let text, Self.hash(text) != transcriptHash,
           case let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return Start(correctedText: trimmed)
        }
        return settings == now ? Start(correctedText: nil) : nil
    }

    static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// What changes the engine's answer for this recording. Left out: the steps applied to the answer in every run
    /// (replacements, spelling of terms, voices, channels), and the global vocabulary, which "Learn from this transcript"
    /// extends: that must not transcribe every other waiting recording again. This meeting's own terms count.
    static func settings(_ config: TranscribeConfig, meetingTerms: [String], workDir: URL, base: String) -> String {
        var config = LanguageOverride.applying(to: config, workDir: workDir, wavBase: base)
        config.replacements = []; config.replacementPacks = []; config.fuzzyVocabulary = false
        config.voiceProfiles = false; config.channelSpeakers = false
        config.vocabulary = meetingTerms
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(config)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension Pipeline {
    /// How long a transcribed recording waits before Distavo looks for its summariser again.
    static let summariserRecheckSeconds: TimeInterval = 60

    /// Transcribed recordings whose note waits for a summariser, sorted; only those still in the recordings folder.
    public static func waitingTranscripts(config: Config, store: DistavoState.Store) -> [String] {
        let workDir = Config.resolvePath(config.workDir), recordings = Config.resolvePath(config.recordingsDir)
        return store.deferredBases().filter { base in
            guard !store.isDone(base), !store.isFailed(base), WaitingTranscript.exists(workDir: workDir, base: base),
                  let waiting = WaitingTranscript.load(workDir: workDir, base: base) else { return false }
            return FileManager.default.fileExists(atPath: recordings.appendingPathComponent(waiting.recording).path)
        }
    }
}
