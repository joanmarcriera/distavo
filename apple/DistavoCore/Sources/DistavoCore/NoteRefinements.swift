// NoteRefinements.swift — post-summary passes added by the 2026-11-23 ideas drive, in one place so
// `Pipeline.processOne` and `Pipeline.regenerate` run exactly the same thing after `SummaryChecks.apply`.
//
// Each pass is behind its own config key; with every key off (any config predating them) the text comes
// back byte-identical and no footer note is added.
//  - `summarise.resolve_relative_dates` -> `SpokenDue` for the due day of a task, then `RelativeDates` (D083)
//  - `summarise.verify_steps` -> `StepVerifier` (D059), read from `context.verifySteps`, which the pipeline
//    sets only for an Ollama target (the only prompt that asks for the quotes)
//  - `summarise.name_check` -> `Greetings.naming`: the names two people greeted each other with, instead of the labels

import Foundation

public enum NoteRefinements {
    public struct Result: Equatable {
        public var text: String
        public var notes: [String]
    }

    public static func apply(summary: String, transcript: String, context: NoteContext, config: Config,
                             timeZone: TimeZone = .current) -> Result {
        var text = summary
        var notes: [String] = []
        // Quotes first: a date added inside a quote ("by Friday (Fri 20 Nov 2026)") would no longer match.
        if context.verifySteps {
            let checked = StepVerifier.verify(text, transcript: transcript)
            text = checked.text
            if let note = StepVerifier.footerNote(checked) { notes.append(note) }
        }
        if config.summarise.resolveRelativeDates, let date = context.meetingDate {
            let languages = [Prompt.spokenLanguage(transcript), context.noteLanguage].compactMap { $0 }
            text = SpokenDays.resolve(note: text, recordingDate: date, timeZone: timeZone, languages: languages)
            // The task's due day first: once it is a date, `RelativeDates` leaves the line alone.
            text = SpokenDue.resolve(note: text, recordingDate: date, timeZone: timeZone, languages: languages)
            text = RelativeDates.resolve(note: text, recordingDate: date, timeZone: timeZone)
        }
        // Last: the passes above match the labels against the transcript.
        if context.pinOwnerName {
            text = Greetings.naming(text, Greetings.bothNames(in: context.wholeTranscript ?? transcript, owner: context.noteOwner,
                                                              ownerSpeaker: context.userSpeaker))
        }
        return Result(text: text, notes: notes)
    }
}
