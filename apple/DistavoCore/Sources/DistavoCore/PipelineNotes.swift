import Foundation

// Glue between `Pipeline` / `Regenerate` and the Obsidian-friendly output (Vikunja #2954).
// Kept out of Pipeline.swift so its hunks stay tiny.

extension Pipeline {

    /// Remember the model's title beside the note (see `NoteMeta.storeTitle`), only while a
    /// title is wanted; a regenerate without one clears a stale title.
    static func rememberTitle(_ meta: NoteMeta.Extracted?, config: Config, workDir: URL, base: String,
                              calendar: CalendarMatch? = nil) {
        // A matched calendar event's (sanitised) title wins, so the vault copy and the
        // frontmatter are named after the meeting (#2946); `VaultExport` sanitises it again.
        if let title = calendar.flatMap({ CalendarTitle.displayTitle($0.title) }),
           config.notes.frontmatter || config.notes.hasVault {
            NoteMeta.storeTitle(title, workDir: workDir, base: base)
            return
        }
        guard config.notes.wantsTitle else { return }
        NoteMeta.storeTitle(meta?.title, workDir: workDir, base: base)
    }

    /// The text to write for a validated summary: the body (title/tags lines already
    /// extracted) + footer, with frontmatter, tracked terms and the conversation sections when configured. With the
    /// default `NotesConfig` this is exactly `body + footer`.
    static func composeNote(
        body: String, footer: String, meta: NoteMeta.Extracted?, config: Config,
        context: NoteContext, sourceName: String?,
        timed: TranscriptSegments?, cleanTranscript: String,
        dominantCode: String?, existingNote: String?, calendar: CalendarMatch? = nil,
        warnings: NoteWarnings.Signals = .init()
    ) -> String {
        let notes = config.notes
        // #2946: the event title replaces the first `# ` heading of the BODY (frontmatter is
        // added below, so it can never be mistaken for the heading); the section order is untouched.
        let titled = calendar.map { CalendarTitle.retitle(note: body, title: $0.title) } ?? body
        let body = notes.factsAtEnd ? FactsAtEnd.move(in: titled) : titled
        // An incomplete summary is the one warning shown with every notes setting (`NoteWarnings.Signals.incompleteSummary`).
        let incompleteOnly = warnings.incompleteSummary ? [SummaryCompleteness.warning] : []
        if notes == NotesConfig() { return incompleteOnly.isEmpty ? body + footer : NoteWarnings.insert(incompleteOnly, into: body + footer) }
        let assembled = assemble(body: body, footer: footer, meta: meta, config: config, context: context,
                                 sourceName: sourceName, timed: timed, cleanTranscript: cleanTranscript,
                                 dominantCode: dominantCode, existingNote: existingNote, calendar: calendar)
        // D082: the warnings under the title (after any frontmatter); the footer lines stay.
        guard notes.warningsOnTop else { return incompleteOnly.isEmpty ? assembled : NoteWarnings.insert(incompleteOnly, into: assembled) }
        var signals = warnings
        signals.truncated = signals.truncated || context.recordingMayBeTruncated
        // Name drift is a warning only where the footer reports it too (`summarise.name_check`).
        if config.summarise.nameCheck { signals.nameGroups = NameConsistency.suspectGroups(in: body) }
        return NoteWarnings.insert(NoteWarnings.bullets(signals), into: assembled)
    }

    private static func assemble(
        body: String, footer: String, meta: NoteMeta.Extracted?, config: Config,
        context: NoteContext, sourceName: String?,
        timed: TranscriptSegments?, cleanTranscript: String,
        dominantCode: String?, existingNote: String?, calendar: CalendarMatch?
    ) -> String {
        let notes = config.notes
        let spoken = EmbeddedModelCatalog.isAutomatic(config.transcribe.language)
            || config.transcribe.language.isEmpty ? nil : config.transcribe.language
        let turns = timed.map(TrackedTerms.turns(from:)) ?? TrackedTerms.turns(fromCleanTranscript: cleanTranscript)
        return NoteAssembly.assemble(
            NoteAssembly.Inputs(
                body: body, footer: footer,
                title: calendar.flatMap { CalendarTitle.displayTitle($0.title) } ?? (notes.wantsTitle ? meta?.title : nil),
                llmTags: notes.wantsTags ? (meta?.tags ?? []) : [],
                turns: turns, meetingDate: context.meetingDate, participants: context.participants,
                sourceName: sourceName, durationSeconds: NoteAssembly.durationSeconds(of: timed),
                templateID: context.template?.id, languageCode: dominantCode ?? spoken,
                existingNote: existingNote,
                calendarAttendees: config.calendar.attendeesAsParticipants ? (calendar?.attendees ?? []) : [],
                // Conversation sections (`notes.questions_asked`, `notes.conversation_stats`): timed segments only.
                segments: timed, noteOwner: config.noteOwner, ownerSpeaker: context.userSpeaker,
                // `notes.points_to_cover`: the owner's Quick Notes, already loaded for the prompt by processOne and Regenerate.
                scratchpad: notes.pointsToCover ? context.scratchpad : nil),
            notes: notes)
    }
}
