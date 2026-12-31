import Foundation

// Notes that have to wait. The app may set `PipelineDeps.noteGate`; the pipeline then asks, once per recording that has
// no note yet, whether its note may be written. When it may not, the recording is still transcribed and everything of its
// transcript is saved; only the summary is left out, the recording gets a `.noteheld` marker (`Store.markHeld`) and the
// result is `.held`. Once the gate lets it through, the next scan writes the note from the SAVED transcript: nothing is
// transcribed twice and corrections made meanwhile are kept. Without a gate nothing is held back for that reason, and a
// note held by an earlier build is written.
//
// The same marker serves a recording whose summariser is away (Ollama not set up yet or not reachable, an on-device model
// still downloading): it is transcribed, the note waits, and the result is `.deferredNeedLocal`, looked at once a minute.

public struct NoteGate {
    /// Why the first note of this recording has to wait, or nil. The base is the recording's own, never a variant's.
    public var holdReason: (_ base: String) async -> String?
    /// The first note of this recording was written with its summary. Not called for a regenerated note, a failure, or
    /// a transcript-only note.
    public var noteWritten: (_ base: String) async -> Void

    public init(holdReason: @escaping (String) async -> String?, noteWritten: @escaping (String) async -> Void) {
        self.holdReason = holdReason; self.noteWritten = noteWritten
    }
}

/// What the note needs later and the saved transcript does not say.
public struct HeldNote: Codable, Equatable, Sendable {
    public var fileSize: Int?
    /// The "Transcribed on this Mac with …" footer.
    public var footer: String
    /// Footer sentences about the transcription ("transcribed in 3 parts").
    public var notes: [String]

    public init(fileSize: Int? = nil, footer: String = "", notes: [String] = []) {
        self.fileSize = fileSize; self.footer = footer; self.notes = notes
    }
}

extension Pipeline {

    /// How long a transcribed recording waits before Distavo looks for its summariser again.
    static let summariserRecheckSeconds: TimeInterval = 60

    static func hasSavedTranscript(workDir: URL, base: String) -> Bool {
        let text = try? String(contentsOf: cachedTranscriptURL(workDir: workDir, base: base), encoding: .utf8)
        return !(text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Write a held note from its saved transcript, if the gate lets it through now. `sourcePath` nil = the recording is
    /// gone; the note is written all the same.
    public static func writeHeldNote(base: String, sourcePath: URL?, config: Config, deps: PipelineDeps) async -> ProcessResult {
        let workDir = Config.resolvePath(config.workDir)
        guard let state = try? DistavoState.Store(stateDir: workDir.appendingPathComponent(".state"),
                                                  notesDir: Config.resolvePath(config.notesDir)),
              let held = state.held(base) else {
            return ProcessResult(status: .skipped, base: base, message: "no note is waiting")
        }
        if state.isDone(base) || state.isProcessing(base) {
            return ProcessResult(status: .skipped, base: base, message: "already processed or being processed")
        }
        let transcriptPath = cachedTranscriptURL(workDir: workDir, base: base)
        if let gate = deps.noteGate, let why = await gate.holdReason(base) {
            return ProcessResult(status: .held, base: base, message: why, transcriptPath: transcriptPath)
        }
        state.markProcessing(base)
        var result = await regenerate(base: base, options: .init(), config: config, deps: deps, sourcePath: sourcePath, held: held)
        if result.transcriptPath == nil { result.transcriptPath = transcriptPath }   // the transcript is there either way
        // `regenerate` speaks of a note that exists; there is none yet.
        let message = result.message.replacingOccurrences(of: " — the note was left as it is; try again later", with: "")
            .replacingOccurrences(of: " — the note was left as it is", with: "")
        switch result.status {
        case .done:   // `regenerate` marked it done, which also ends the hold
            await deps.noteGate?.noteWritten(base)
            result = result.saying("note written")
            // As after an ordinary note, and under the same conditions.
            if config.compactRecordingsAfterNote, !config.transcribe.channelSpeakers, let sourcePath {
                let wav = workDir.appendingPathComponent("\(base).wav")
                if wavIsFresh(wavPath: wav, sourcePath: sourcePath), let compacted = compactRecording(source: sourcePath, compactWav: wav) {
                    result = result.saying("note written; recording compacted \(compacted)")
                }
            }
        case .failed:
            state.markFailed(base, message)   // the hold stays, so Retry starts from the transcript
            result = result.saying(message)
        case .deferredNeedLocal:
            // No summariser yet: one cheap question a minute, so the note follows soon after one is there.
            state.clearProcessing(base)
            state.markDeferred(base, retryAfter: summariserRecheckSeconds)
            result = result.saying(message)
        case .deferred:
            state.clearProcessing(base)
            state.markDeferred(base, retryAfter: min(1800, 60 * pow(2, Double(state.deferredAttempt(base)))))
            result = result.saying(message)
        case .skipped, .tooShort, .held:
            state.clearProcessing(base)
        }
        return result
    }
}

private extension ProcessResult {
    func saying(_ message: String) -> ProcessResult {
        var copy = ProcessResult(status: status, base: base, message: message, notePath: notePath, transcriptPath: transcriptPath,
                                 detectedLanguages: detectedLanguages, dominantLanguageCode: dominantLanguageCode)
        copy.templateLine = templateLine
        return copy
    }
}
