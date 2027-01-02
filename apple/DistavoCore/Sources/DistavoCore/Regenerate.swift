import Foundation

// "Regenerate a note with a different template, model or instruction"
// (Vikunja #2947).
//
// Re-runs ONLY the summarise step against the cleaned transcript the pipeline
// cached in the work dir (`<workDir>/<base>.transcript.clean.txt`, written by
// `Pipeline.processOne`). It never converts audio or transcribes
// (`deps.convertToWav` / `deps.transcribe` are not called, and only the
// `.summarising` phase is reported), and it is non-destructive:
//   * a missing transcript, an unreachable/unavailable summariser, or a summary
//     that fails validation leaves the existing note and every state marker
//     untouched and returns a clear message — never a `.failed` marker, which
//     `iterPending` would skip forever;
//   * on success the previous note is renamed to `<note>.prev-<yyyyMMdd-HHmmss>.md`
//     in the same folder (never overwriting an earlier backup) and the new note
//     takes its place. The recording stays `.done`.
//
// Not the same as the older "Re-summarise with a bigger model" when-done action
// (`ProcessVariant.summariseOverride`): that goes through `processOne` and so
// re-converts and re-transcribes, then writes a sibling `<base>@…md`.

/// What the user chose in the "Regenerate Note…" sheet. Every field nil = "as
/// configured in Settings".
public struct RegenerateOptions: Equatable, Sendable {
    /// Prompt template: `classic` or `facts_first`.
    public var promptStyle: Prompt.Style?
    /// Model for the chosen (or configured) backend: an Ollama model name for
    /// "server"/"local", an `EmbeddedSummaryModelCatalog` id for "embedded".
    public var model: String?
    /// "server" / "local" (Ollama) or "embedded" (on-device).
    public var backend: String?
    /// Free-text instruction appended to the prompt (capped, see
    /// `Prompt.maxCustomInstructionChars`).
    public var customInstruction: String?
    /// Summary template id (Vikunja #2940): a bundled id, "custom", or "none" for
    /// standard notes; nil/unknown = what the normal resolution picks.
    public var templateID: String?

    public init(promptStyle: Prompt.Style? = nil, model: String? = nil, backend: String? = nil,
                customInstruction: String? = nil, templateID: String? = nil) {
        self.promptStyle = promptStyle; self.model = model; self.backend = backend
        self.customInstruction = customInstruction; self.templateID = templateID
    }
}

/// Backup versions of a note, kept beside it as `<note>.prev-<stamp>.md`.
public enum NoteVersions {
    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    /// True for a regenerate backup file name (`demo.prev-20261005-143000.md`,
    /// optionally `…-2.md` when two land in the same second). Scanners that
    /// list the notes folder skip these so a backup never reads as a note or
    /// as a `@variant` run.
    public static func isBackupName(_ fileName: String) -> Bool {
        fileName.range(of: #"\.prev-\d{8}-\d{6}(-\d+)?\.md$"#, options: .regularExpression) != nil
    }

    /// Rename `note` to a fresh backup name beside it and return the new URL.
    /// `moveItem` fails rather than overwrites, so an existing backup is never
    /// clobbered; a counter is appended on a same-second collision.
    static func keepPrevious(note: URL, now: Date) throws -> URL {
        let fm = FileManager.default
        let stem = note.deletingPathExtension().lastPathComponent
        let dir = note.deletingLastPathComponent()
        let stamp = formatter.string(from: now)
        var attempt = 1
        while true {
            let suffix = attempt == 1 ? "" : "-\(attempt)"
            let candidate = dir.appendingPathComponent("\(stem).prev-\(stamp)\(suffix).md")
            if !fm.fileExists(atPath: candidate.path) {
                do { try fm.moveItem(at: note, to: candidate); return candidate }
                catch let e as CocoaError where e.code == .fileWriteFileExists { /* raced: try the next name */ }
            }
            attempt += 1
            if attempt > 99 { throw CocoaError(.fileWriteFileExists) }
        }
    }
}

extension Pipeline {

    /// Where `processOne` caches the cleaned transcript for `base`.
    public static func cachedTranscriptURL(workDir: URL, base: String) -> URL {
        workDir.appendingPathComponent("\(base).transcript.clean.txt")
    }

    /// The config a regenerate run summarises with: `config` with the user's
    /// backend / model / style choices applied. Pure, so it is unit-tested.
    static func regenerateConfig(_ config: Config, options: RegenerateOptions) -> Config {
        var cfg = config
        // Kill switch (CLAUDE.md): "embedded" with on-device summaries off means
        // the Ollama server path, so a model override must land there.
        if cfg.summarise.backend == "embedded" && !cfg.summarise.embeddedEnabled { cfg.summarise.backend = "server" }
        if let backend = options.backend, !backend.isEmpty {
            cfg.summarise.backend = (backend == "embedded" && !cfg.summarise.embeddedEnabled) ? "server" : backend
        }
        if let model = options.model, !model.isEmpty {
            switch cfg.summarise.backend {
            case "embedded": cfg.summarise.embeddedModel = model
            case "local": cfg.summarise.local.model = model
            default: cfg.summarise.server.model = model
            }
        }
        if let style = options.promptStyle { cfg.summarise.promptStyle = style }
        return cfg
    }

    /// The summary template (#2940) a regenerate run uses: the explicit choice
    /// (`"none"` = standard notes), or, when nothing was chosen, the recording's own pick (its sidecar), or the
    /// template recorded for that note (`TemplateRecord.resolved`), so regenerating keeps the note's shape even
    /// after Settings or `untouched_sheet_auto` changed; only a note with no record (processed before the
    /// record existed, or with no template named) is resolved afresh (recording sidecar > recordings subfolder
    /// > Settings), as before. An explicit "auto" or an id that does not resolve is resolved afresh too.
    static func regenerateTemplate(
        options: RegenerateOptions, config: Config, workDir: URL, sourceBase: String, sourcePath: URL?,
        participants: String? = nil, transcript: String = ""
    ) -> SummaryTemplateCatalog.Resolution {
        let chosen = options.templateID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if chosen.lowercased() == SummaryTemplateCatalog.noneID {
            return .init(template: config.summarise.neutralDefault ? SummaryTemplateCatalog.neutralDefault : nil, note: nil,   // #6666
                         requestedID: SummaryTemplateCatalog.noneID, source: .recording)
        }
        if !chosen.isEmpty, chosen.lowercased() != SummaryTemplateCatalog.autoID,
           let t = SummaryTemplateCatalog.template(id: chosen, config: config) {
            return .init(template: t, note: nil, requestedID: chosen.lowercased(), source: .recording)
        }
        let sidecar = LanguageOverride.load(workDir: workDir, base: sourceBase)
        // No explicit choice and no pick of its own for this recording: keep what the note was written with.
        if chosen.isEmpty, sidecar?.template == nil, let record = TemplateRecord.load(workDir: workDir, base: sourceBase),
           let resolved = record.resolved, let t = SummaryTemplateCatalog.template(id: resolved, config: config) {
            return .init(template: t, note: nil, requestedID: record.requested,
                         source: SummaryTemplateCatalog.Source(rawValue: record.source ?? "") ?? .settings)
        }
        let folder = sourcePath.map {
            SummaryTemplateCatalog.folder(of: $0, in: Config.resolvePath(config.recordingsDir))
        } ?? ""
        // An explicit "auto" picks from the content whatever the settings say.
        return SummaryTemplateCatalog.resolution(
            config: config, folder: folder,
            sidecarID: chosen.lowercased() == SummaryTemplateCatalog.autoID
                ? chosen : sidecar?.template,
            participants: participants, transcript: transcript,
            settingsRowPicked: LanguageOverride.pickedSettingsRow(workDir: workDir, base: sourceBase))
    }

    /// Regenerate the note for `base` from its cached transcript.
    ///
    /// - Parameters:
    ///   - base: the recording's base (or `<base>@<suffix>` of a variant note).
    ///   - sourcePath: the recording file, only used for the meeting date in the
    ///     prompt; nil leaves it unknown.
    /// - Returns: `.done` with the new `notePath` (message names the kept
    ///   backup); otherwise a non-`.done` result that left the note and all
    ///   markers untouched — `.failed` here means "could not regenerate", NOT a
    ///   failed-recording marker. `.deferredNeedLocal` = summariser temporarily
    ///   unavailable.
    public static func regenerate(
        base: String, options: RegenerateOptions, config: Config, deps: PipelineDeps,
        sourcePath: URL? = nil, now: Date = Date(),
        // Set by `writeHeldNote` only: this is the first note of a recording that had to wait.
        held: HeldNote? = nil,
        // Test seam: lets a unit test fail the final write to prove the rollback.
        writeNote: (String, URL) throws -> Void = { try $0.write(to: $1, atomically: true, encoding: .utf8) }
    ) async -> ProcessResult {
        let notesDir = Config.resolvePath(config.notesDir)
        let workDir = Config.resolvePath(config.workDir)

        let state: DistavoState.Store
        do {
            state = try DistavoState.Store(
                stateDir: workDir.appendingPathComponent(".state"), notesDir: notesDir)
        } catch {
            return ProcessResult(status: .failed, base: base,
                                 message: "state init failed: \(error.localizedDescription)")
        }
        if held == nil, state.isProcessing(base) {
            return ProcessResult(status: .skipped, base: base, message: "already being processed")
        }
        // A recording whose note is waiting (`HeldNote.swift`): not written this way either while it has to wait.
        let isFirstNote = held == nil && state.isHeld(base) && !state.isDone(base)
        if isFirstNote, let gate = deps.noteGate, let why = await gate.holdReason(base) {
            return ProcessResult(status: .skipped, base: base, message: why)
        }

        // 1. The cached transcript. Absent for notes made before it was kept, or
        //    after the work folder was cleared: say so, change nothing.
        let transcriptPath = cachedTranscriptURL(workDir: workDir, base: base)
        // The #3951 guard again: a transcript cached before the guard existed must not reach the prompt
        // unmarked (idempotent on a guarded one). In memory only; the cached file is left as it is.
        let transcript = OffensiveWordGuard.apply((try? String(contentsOf: transcriptPath, encoding: .utf8)) ?? "").text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            return ProcessResult(
                status: .failed, base: base,
                message: "no saved transcript for \(base) (expected \(transcriptPath.lastPathComponent) in the work folder) — the note was left as it is")
        }

        // 2. The summariser, through the normal defer/unavailable rules.
        let cfg = regenerateConfig(config, options: options)
        let target: SummariseTarget
        switch await chooseSummariser(cfg, reachable: deps.ollamaReachable,
                                      embeddedReadiness: deps.embeddedReadiness) {
        case .use(let chosen): target = chosen
        case .deferred(let why):
            return ProcessResult(status: .deferredNeedLocal, base: base,
                                 message: "\(why) — the note was left as it is; try again later")
        case .unavailable(let why):
            return ProcessResult(status: .failed, base: base,
                                 message: "\(why) — the note was left as it is")
        }

        // 3. The prompt context, as `processOne` builds it (minus detections,
        //    which are not cached).
        let sourceBase = LanguageOverride.sourceBase(from: base)
        let hints = SpeakerHints.load(workDir: workDir, base: sourceBase)
        // Calendar match saved at processing time (#2946); regenerate never looks the calendar up.
        let calendarMatch = config.calendar.enabled ? CalendarMatchStore.load(workDir: workDir, base: sourceBase) : nil
        let participants = hints?.participants?.trimmingCharacters(in: .whitespacesAndNewlines)
        let calendarAttendees = CalendarLookup.promptAttendees(participants: participants, match: calendarMatch, config: cfg)
        // Same resolution as processOne; the detected language comes from the
        // meta sidecar (absent for notes processed before #2947).
        let noteLanguage = resolveNoteLanguage(
            config: cfg, workDir: workDir, base: base,
            dominantCode: TranscriptMeta.effectiveLanguage(
                TranscriptMeta.load(workDir: workDir, base: base)?.dominantLanguage, spokenLanguages: cfg.transcribe.spokenLanguages))
        // Speakers renamed after transcription (#2944): the transcript carries the
        // new names, so the owner's label and the participants hint follow them.
        let renamed = SpeakerNames.regenerateContext(
            userSpeaker: TranscriptMeta.load(workDir: workDir, base: base)?.ownerSpeaker ?? cfg.userSpeaker,   // channel-labelled: SPEAKER_00
            participants: participants, workDir: workDir, base: base)
        let resolvedTemplate = regenerateTemplate(
            options: options, config: cfg, workDir: workDir, sourceBase: sourceBase, sourcePath: sourcePath,
            participants: renamed.participants, transcript: transcript)
        var context = NoteContext(
            noteOwner: cfg.noteOwner, userSpeaker: OwnerSpeakerLabel.effective(configured: renamed.userSpeaker, transcript: transcript),   // #3857
            participants: cfg.summarise.knownPeople
                ? PeoplePages.participants(renamed.participants,
                                           alsoPresent: Array((SpeakerNames.load(workDir: workDir, base: base)?.names ?? [:]).values),
                                           notesDir: Config.resolvePath(cfg.notesDir))
                : renamed.participants,
            meetingDate: calendarMatch?.recordingStart ?? sourcePath.flatMap { meetingDate(for: $0) },
            promptStyle: cfg.summarise.promptStyle, noteLanguage: noteLanguage,
            // The user's instruction, plus the title/tags request when #2954 asks for it.
            customInstruction: OwnerIdentity.merged(options.customInstruction, noteOwner: cfg.noteOwner, notes: cfg.notes),   // #6772
            // The glossary reaches the prompt exactly as in `processOne`. The cached
            // transcript was already cleaned WITH the replacement map, so replacements
            // are deliberately not re-applied here (Vikunja #2939).
            glossary: Vocabulary.normalisedTerms((hints?.terms ?? []) + (hints?.participantTerms ?? [])
                + OwnerIdentity.terms(noteOwner: cfg.noteOwner) + cfg.transcribe.vocabulary
                + (cfg.summarise.nameCheck ? NameGlossary.load(supportDir: NameGlossary.defaultSupportDir).terms : []) + (hints?.roleTerms(
                configuredLanguage: cfg.transcribe.language,
                override: LanguageOverride.load(workDir: workDir, base: sourceBase)) ?? [])),   // this meeting's terms first (#3584)
            template: ActionItemsPrompt.effectiveTemplate(   // action items (#2941)
                resolvedTemplate.template,
                style: cfg.summarise.promptStyle, enabled: cfg.summarise.actionItems,
                namedOwnersOnly: cfg.summarise.nameCheck),
            scratchpad: ScratchpadNotes.load(workDir: workDir, base: sourceBase),   // #2949: keeps the highlights
            calendarAttendees: calendarAttendees)   // #2946
        if let note = resolvedTemplate.note { context.summaryNotes.append(note) }   // #3582
        if let note = SummaryTemplateCatalog.playbackNote(for: resolvedTemplate.template) { context.summaryNotes.append(note) }
        if let note = RecordingInput.load(workDir: workDir, base: sourceBase)?.footerNote() { context.summaryNotes.append(note) }   // #4039
        // Day map: a day log says which stretches of the day it holds; nothing without the sidecar.
        if let note = DayLogRecord.load(workDir: workDir, base: sourceBase)?.footerNote() { context.summaryNotes.append(note) }
        context.summaryNotes += DayMapNotes.secondLook(workDir: workDir, base: sourceBase,
                                                       segments: TranscriptSegments.load(workDir: workDir, base: base)?.segments ?? [])
        context.pinOwnerName = cfg.summarise.nameCheck
        context.wholeTranscript = transcript
        if case .ollama = target {
            context.verifySteps = cfg.summarise.verifySteps   // D059
            context.spokenDays = cfg.summarise.resolveRelativeDates
        }
        // #4013: recompute the "stops mid-conversation" flag as processOne does. It needs the
        // source audio length; without the source (moved, compacted away) nothing is judged.
        if let source = sourcePath, FileManager.default.fileExists(atPath: source.path),
           let timed = TranscriptSegments.load(workDir: workDir, base: base)
                ?? TranscriptSegments.load(workDir: workDir, base: sourceBase),
           let audio = await deps.audioDurationSeconds(source),
           TruncationCheck.isTruncated(segments: timed.segments, audioSeconds: audio) {
            context.recordingMayBeTruncated = true
            context.summaryNotes.append(TruncationCheck.banner)
        }

        // The old note's "Transcribed on this Mac with …" footer describes the
        // transcription, which did not change: carry it over.
        let notePath = state.notePath(base)
        let previousText = try? String(contentsOf: notePath, encoding: .utf8)
        // Only the provenance part: the summary line describes the old summary (1.19).
        let provenance = previousText.flatMap(provenanceFooter(in:)).map(NoteFooterLines.provenanceOnly) ?? held?.footer ?? ""
        context.summaryNotes += held?.notes ?? []

        let keyMoments = RecordingBookmarks.load(workDir: workDir, base: sourceBase)?.noteSection(
            segments: TranscriptSegments.load(workDir: workDir, base: base)
                ?? TranscriptSegments.load(workDir: workDir, base: sourceBase)) ?? ""   // #2950

        // 4. Summarise (one retry on a truncated answer, like `processOne`) and validate.
        deps.onPhase?(.summarising)
        do {
            var noteMeta: NoteMeta.Extracted?   // the model's title/tags (#2954)
            var noteBody = "", footer = provenance
            var languageRetried = false   // #3585
            // #6759: a transcript longer than the Ollama context is summarised in parts, as in `processOne`.
            var summariseInput = transcript
            if let long = try await Pipeline.longTranscriptInput(transcript, target: target, options: cfg.summarise.options,
                                                                 context: context, summarise: deps.summarise) {
                summariseInput = long.input
                context.summaryNotes.append(Pipeline.partedSummaryNote(parts: long.parts))
            }
            var summaryVerdict = SummaryCompleteness.Verdict.complete   // 2026-12-18: of the last attempt
            func attempt() async throws -> (text: String, failures: [String]) {
                context.outputProbe.reset()
                let raw = try await deps.summarise(summariseInput, target, cfg.summarise.options, context)
                let hitLimit = context.outputProbe.hitLimit
                var cleaned = SummaryCleaner.stripLeakedWorkingSteps(raw) { print("[Distavo] \($0)") }
                if cfg.notes.asksModelForMetadata {
                    noteMeta = NoteMeta.extract(from: cleaned)
                    cleaned = noteMeta?.body ?? cleaned
                }
                summaryVerdict = SummaryCompleteness.verdict(cleaned, context: context, hitLimit: hitLimit)
                if let pad = context.scratchpad { cleaned = pad.ensureHighlights(in: cleaned) }   // #2949
                // Same post-summary checks as processOne (1.19).
                var checked = SummaryChecks.apply(summary: cleaned, transcript: transcript, context: context,
                                                applyCorrections: cfg.summarise.applyCorrections,
                                                nameCheck: cfg.summarise.nameCheck,
                                                nameGlossary: cfg.summarise.nameCheck ? NameGlossary.load(supportDir: NameGlossary.defaultSupportDir) : NameGlossary())
                cleaned = checked.text
                let refined = NoteRefinements.apply(summary: cleaned, transcript: transcript, context: context, config: cfg)
                cleaned = refined.text
                checked.notes.append(contentsOf: refined.notes)
                if languageRetried, let requested = context.noteLanguage,
                   let note = NoteLanguageCheck.footerNote(requested: requested, text: cleaned) {
                    checked.notes.append(note)
                }
                checked.notes.append(contentsOf: SummaryCompleteness.notes(summaryVerdict, stage: SummaryCompleteness.stage(of: context)))
                footer = NoteFooterLines.footer(provenance: provenance, summaryNotes: checked.notes)
                // Key moments (#2950): re-appended after the model, outside validation.
                let withMoments = RecordingBookmarks.appending(keyMoments, to: cleaned)
                noteBody = withMoments   // body INCLUDING Key moments; see `NoteAssembly` for the order
                return (withMoments + footer, checked.failures + SummaryValidator.validate(cleaned + footer))
            }
            var (noteText, failures) = try await attempt()
            // 2026-12-18: a ledger that ate the whole answer gets one retry with a capped ledger, as in `processOne`.
            if SummaryCompleteness.worthALedgerRetry(summaryVerdict, failures: failures, alreadyCapped: context.ledgerRowCap != nil) {
                let keep = (noteText, failures, noteBody, footer, noteMeta, summaryVerdict)
                context.ledgerRowCap = SummaryCompleteness.retryLedgerRows
                var retried: (text: String, failures: [String])?
                do { retried = try await attempt() }
                catch is CancellationError { throw CancellationError() }
                catch { retried = nil }
                if let r = retried, SummaryCompleteness.retryIsBetter(failures: r.failures, verdict: summaryVerdict,
                                                                      than: keep.1, verdict: keep.5) {
                    (noteText, failures) = (r.text, r.failures)
                } else {
                    (noteText, failures, noteBody, footer, noteMeta, summaryVerdict) = keep
                    context.ledgerRowCap = nil
                }
            }
            // Still incomplete: one last attempt without a facts ledger, as in `processOne`.
            if SummaryCompleteness.worthALedgerlessRetry(summaryVerdict, failures: failures, context: context) {
                let keep = (noteText, failures, noteBody, footer, noteMeta, summaryVerdict)
                context.ledgerless = true
                var retried: (text: String, failures: [String])?
                do { retried = try await attempt() }
                catch is CancellationError { throw CancellationError() }
                catch { retried = nil }
                if let r = retried, SummaryCompleteness.retryIsBetter(failures: r.failures, verdict: summaryVerdict,
                                                                      than: keep.1, verdict: keep.5) {
                    (noteText, failures) = (r.text, r.failures)
                } else {
                    (noteText, failures, noteBody, footer, noteMeta, summaryVerdict) = keep
                    context.ledgerless = false
                }
            }
            if isRetryableTruncation(failures) { (noteText, failures) = try await attempt() }
            // One retry when the note came back in another language than requested (#3585).
            if failures.isEmpty, let requested = context.noteLanguage,
               NoteLanguageCheck.ignored(requested: requested, in: noteBody) {
                let keep = (noteText, noteBody, footer, noteMeta, context.customInstruction)
                languageRetried = true
                context.customInstruction = [context.customInstruction, NoteLanguageCheck.retryInstruction(requested: requested)]
                    .compactMap { $0 }.joined(separator: "\n")
                let (retryText, retryFailures) = try await attempt()
                context.customInstruction = keep.4
                if retryFailures.isEmpty { (noteText, failures) = (retryText, retryFailures) }
                else { (noteText, noteBody, footer, noteMeta) = (keep.0, keep.1, keep.2, keep.3) }
            }
            if !failures.isEmpty {
                // Keep the rejected text for inspection; the existing note and
                // the recording's markers are NOT touched.
                let rejected = workDir.appendingPathComponent("\(base).regenerate-rejected.md")
                try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
                try? noteText.write(to: rejected, atomically: true, encoding: .utf8)
                return ProcessResult(
                    status: .failed, base: base,
                    message: "regenerated summary rejected: \(failures.joined(separator: "; ")) (kept at \(rejected.path)) — the note was left as it is",
                    transcriptPath: transcriptPath)
            }

            // Frontmatter / tracked terms (#2954); unchanged text with default settings.
            // Unmanaged keys the user added to the old note's frontmatter are carried over.
            noteText = composeNote(
                body: noteBody, footer: footer, meta: noteMeta, config: cfg, context: context,
                sourceName: sourcePath?.lastPathComponent,
                timed: TranscriptSegments.load(workDir: workDir, base: base), cleanTranscript: transcript,
                dominantCode: TranscriptMeta.effectiveLanguage(
                    TranscriptMeta.load(workDir: workDir, base: base)?.dominantLanguage, spokenLanguages: cfg.transcribe.spokenLanguages),
                existingNote: previousText, calendar: calendarMatch,
                warnings: NoteWarnings.Signals(wordsRemoved: GuardReport.load(workDir: workDir, base: base),
                                               unsureLanguage: NoteWarnings.carriedUnsureLanguage(in: previousText),
                                               incompleteSummary: summaryVerdict.incomplete))

            // 5. Keep the old version, then write the new one.
            try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
            var backup: URL?
            if FileManager.default.fileExists(atPath: notePath.path) {
                backup = try NoteVersions.keepPrevious(note: notePath, now: now)
            }
            do {
                try writeNote(noteText, notePath)
            } catch {
                if let backup { try? FileManager.default.moveItem(at: backup, to: notePath) }
                throw error
            }
            rememberTitle(noteMeta, config: cfg, workDir: workDir, base: base, calendar: calendarMatch)   // #2954, #2946
            state.markDone(base)
            if isFirstNote { await deps.noteGate?.noteWritten(base) }
            WaitingTranscript.remove(workDir: workDir, base: base)
            // The template this note now has, in the log and in the record (read-modify-write: the language stays).
            if !base.contains("@") {
                TranscriptMeta.storeTemplate(TemplateRecord(resolvedTemplate), workDir: workDir, base: base, onlyIfPresent: true)
            }
            let kept = backup.map { "; previous version kept as \($0.lastPathComponent)" } ?? ""
            var done = ProcessResult(status: .done, base: base, message: "note regenerated\(kept)",
                                     notePath: notePath, transcriptPath: transcriptPath)
            done.templateLine = StopSheetTemplate.logLine(base: base, template: resolvedTemplate.template, autoNote: resolvedTemplate.note)
            return done
        } catch let retry as RetryableDependencyError {
            return ProcessResult(status: .deferredNeedLocal, base: base,
                                 message: "\(retry.message) — the note was left as it is; try again later")
        } catch is CancellationError {
            // A pause or quit while the model was working: not an error, and never the raw error text.
            return ProcessResult(status: .skipped, base: base, message: "Cancelled — the note was left as it is")
        } catch {
            return ProcessResult(status: .failed, base: base,
                                 message: "\(cleanMessage(error)) — the note was left as it is")
        }
    }

    /// The trailing "Transcribed on this Mac with …" block of a written note,
    /// or nil when the note has none (WhisperX path).
    static func provenanceFooter(in note: String) -> String? {
        guard let range = note.range(of: "\n\n---\n_Transcribed on this Mac with", options: .backwards)
        else { return nil }
        let tail = String(note[range.lowerBound...])
        return tail.contains("\n#") ? nil : tail   // a heading after it = not our footer
    }
}
