import AppKit
import DistavoCore

// "Open Transcript…" (Vikunja #2951): wiring for the audio-synced transcript
// viewer, opened for the note selected in the Notes window (1.18; it used to
// offer the newest 30 notes in a popup). Finds source audio lazily, re-indexes search
// after a save and re-summarises through the existing `regenerateNote` path
// (single-flight lock, previous note kept as `.prev-<stamp>.md`).
extension WatcherController {

    /// Open the viewer on one note (the selection in the Notes window).
    /// `fromTour`: the tour's Show Me opened it, so the window carries a short pointer (`TourTranscriptTarget.hint`).
    func showTranscriptViewer(base: String, fromTour: Bool = false) {
        // The window keeps a transcript with unsaved edits; say so rather than
        // silently showing that one when another note was asked for.
        if let unsaved = TranscriptWindowController.shared.unsavedBase, unsaved != base {
            postNotice(title: "Transcript not opened",
                       body: "Save or discard your edits to \(unsaved) first, then open \(base).")
        }
        let workDir = Config.resolvePath(config.workDir)
        let recordingsDir = Config.resolvePath(config.recordingsDir)
        let notes = [TranscriptNote(base: base)]

        let model = TranscriptViewerModel(
            workDir: workDir, notes: notes, initial: base,
            // A variant note's base is `<base>@<suffix>`; the recording is the plain base.
            findSource: { base in
                Self.recordingURL(forBase: LanguageOverride.sourceBase(from: base), in: recordingsDir)
            },
            didSave: { [weak self] base in self?.indexForSearch(base: base, note: nil) },
            resummarise: { [weak self] base in
                guard let self else { return (false, "Distavo is closing.") }
                // No note yet: the first one is written by an ordinary run, from the transcript as it is now.
                if self.transcriptsWaiting.contains(base), self.store()?.isProcessing(base) == false {
                    self.store()?.clearDeferred(base)
                    Task { await self.scanOnce() }
                    return (false, "The note is still to be written. Distavo writes it from this transcript when it can reach the summary model.")
                }
                let result = await self.regenerateNote(base: base, options: RegenerateOptions())
                return (result.status == .done,
                        result.status == .done ? "Note rewritten from the edited transcript. \(result.message)" : "Note not changed: \(result.message)")
            },
            knownRules: { [weak self] in self?.config.transcribe.replacements ?? [] },
            learn: { [weak self] rules in self?.learnCorrections(rules) },
            noteIsBeingRewritten: { [weak self] base in self?.queueModel.pendingRegenerate(base) == .running },
            naming: transcriptNamingHooks())
        TranscriptWindowController.shared.show(model: model, tourHint: fromTour)
    }

    /// "Learn from this transcript" (#3584): append the rules (not already present) and the name-like
    /// terms they write to the saved config.
    func learnCorrections(_ rules: [ReplacementRule]) {
        var c = config
        let fresh = CorrectionLearner.newRules(rules, existing: c.transcribe.replacements)
        c.transcribe.replacements += fresh
        c.transcribe.vocabulary += CorrectionLearner.vocabularyTerms(for: fresh, existing: c.transcribe.vocabulary)
        applyConfig(c)
    }
}
