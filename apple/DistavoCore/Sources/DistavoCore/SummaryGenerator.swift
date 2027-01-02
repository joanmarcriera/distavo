import Foundation

// Engine-agnostic summarisation driver (Vikunja #2198, slice S3).
//
// The plan -> map -> reduceToFit -> final flow used to live inside
// `EmbeddedSummariser` behind `#if canImport(FoundationModels)`, so none of it
// could be unit-tested. It now lives here, driving any `SummaryGenerator`:
// Apple's Foundation Models is one adapter (DistavoEmbedded), the MLX Gemma
// generator (S4) and a later macOS 27 `LanguageModel` adapter are others.
// DistavoCore stays dependency-free: only a protocol crosses the boundary.
//
// Parity contract: with the default request (classic style, no date, no
// language, no end-of-turn block) the prompts, their order and their
// `maxOutputTokens` are byte-for-byte what `EmbeddedSummariser` produced before
// this refactor (pinned by SummaryDriverTests).

/// One model behind the driver. Implementations hold no state between calls
/// beyond what they need (the menu-bar app keeps no model resident).
public protocol SummaryGenerator: Sendable {
    /// Distavo's usable window in tokens (input + output), which may be smaller
    /// than the model's own: for Gemma it is the catalogue's `contextCap`.
    var contextSize: Int { get }
    /// The model's real token count for `text`, or nil to rely on the
    /// character heuristic (`EmbeddedSummaryTokens`).
    func tokenCount(_ text: String) async -> Int?
    /// One generation on a fresh session. Throws the engine's own errors.
    func generate(_ prompt: String, maxOutputTokens: Int) async throws -> String
}

/// Failures the driver itself can diagnose. Engine errors from
/// `SummaryGenerator.generate` propagate untouched.
public enum SummaryDriverError: Error, Equatable {
    /// The window cannot hold the map instructions plus an answer.
    case contextTooSmall
    /// A generation (or the plan) produced no text.
    case emptyResult
    /// A prompt measured with the real tokenizer leaves no room for an answer
    /// (`measured` tokens against a `contextSize`-token window).
    case promptTooLong(measured: Int, contextSize: Int)
    /// The measured prompt leaves less than half the reserved output (`available`
    /// vs `wanted` tokens): a note generated into that space would be silently
    /// truncated, so it is refused instead.
    case outputBudgetTooSmall(available: Int, wanted: Int)

    /// The real tokenizer found a prompt the heuristic thought would fit.
    var isMeasuredOverflow: Bool {
        switch self {
        case .promptTooLong, .outputBudgetTooSmall: return true
        default: return false
        }
    }
}

/// Everything the driver needs besides the generator.
public struct SummaryRequest: Sendable {
    public var transcript: String
    public var noteOwner: String
    public var userSpeaker: String
    public var participants: String?
    public var style: Prompt.Style
    public var meetingDate: Date?
    public var noteLanguage: String?
    /// Appended to the FINAL prompt only (after the transcript), where long-
    /// context models weigh it most — see `EndOfTurnBlock`. nil = nothing.
    public var endOfTurnBlock: String?
    /// "Regenerate Note…" instruction (Vikunja #2947): part of the final prompt
    /// (`Prompt.build`) and counted in its budget; nil = nothing.
    public var customInstruction: String?
    /// Custom vocabulary (Vikunja #2939); counted in the budget. Default empty.
    public var glossary: [String]
    /// Calendar attendee names NOT confirmed by the owner (#2946): third-party data,
    /// framed as such by `Prompt.build`; counted in the budget. Default empty.
    public var calendarAttendees: [String]
    /// Summary template (#2940) replacing the stock section list; nil = stock.
    public var template: SummaryTemplate?
    /// Typed scratchpad notes (#2949); part of the final prompt and its budget.
    public var scratchpad: ScratchpadNotes?
    /// The same rules as on the Ollama path (`NoteContext`): who is who from the greetings of the whole meeting, and the days
    /// people name. Apple's model keeps them off: its window is too small. false = prompt byte-identical.
    public var pinOwnerName = false
    public var spokenDays = false

    /// What the final prompt says besides the template and the transcript, for the budget.
    var extraInstructions: String? {
        guard pinOwnerName || spokenDays else { return endOfTurnBlock }
        return (pinOwnerName ? OwnerName.promptBlock(noteOwner) + Greetings.promptBlock(
            transcript, owner: noteOwner.trimmingCharacters(in: .whitespacesAndNewlines), ownerSpeaker: userSpeaker) : "")
            + (spokenDays && meetingDate != nil ? SpokenDays.promptRule : "") + (endOfTurnBlock ?? "")
    }

    public init(transcript: String, noteOwner: String, userSpeaker: String,
                participants: String? = nil, style: Prompt.Style = .classic,
                meetingDate: Date? = nil, noteLanguage: String? = nil,
                endOfTurnBlock: String? = nil, customInstruction: String? = nil, glossary: [String] = [], calendarAttendees: [String] = [],
                template: SummaryTemplate? = nil, scratchpad: ScratchpadNotes? = nil) {
        self.scratchpad = scratchpad
        self.customInstruction = customInstruction
        self.transcript = transcript; self.noteOwner = noteOwner
        self.userSpeaker = userSpeaker; self.participants = participants
        self.style = style; self.meetingDate = meetingDate
        self.noteLanguage = noteLanguage; self.endOfTurnBlock = endOfTurnBlock
        self.glossary = glossary
        self.calendarAttendees = calendarAttendees
        self.template = template
    }
}

public enum SummaryDriver {

    /// Bounded number of "condense the notes again" rounds in `reduceToFit`.
    public static let maxFoldRounds = 3

    /// A template is honoured only while the transcript budget of the final prompt
    /// stays at least this share of the untemplated one (#2940). The bundled
    /// templates are shorter than the stock section list, so they always pass; a
    /// very long custom template does not, and then the run uses no template.
    public static let templateBudgetFloor = 0.75

    /// Whether `template` leaves a sane transcript budget at `contextSize`.
    static func templateFits(_ template: SummaryTemplate, request: SummaryRequest, contextSize: Int) -> Bool {
        func budget(_ t: SummaryTemplate?) -> Int {
            EmbeddedSummaryBudget.final(
                contextSize: contextSize, noteOwner: request.noteOwner,
                userSpeaker: request.userSpeaker, style: request.style,
                extraInstructions: request.extraInstructions, noteLanguage: request.noteLanguage,
                customInstruction: request.customInstruction, glossary: request.glossary, calendarAttendees: request.calendarAttendees,
                template: t, scratchpad: request.scratchpad).transcriptTokens
        }
        let templated = budget(template)
        return templated > 0 && Double(templated) >= templateBudgetFloor * Double(budget(nil))
    }

    /// The smallest final-prompt transcript budget `reduceToFit` will work with;
    /// below it the notes would be cut to nothing and the model would invent a note.
    static let minimumReduceTokens = 100

    /// Produce meeting notes from a cleaned transcript with `generator`.
    ///
    /// A transcript that fits is summarised in one pass with the normal prompt.
    /// A longer one is map-reduced: each chunk becomes compact bullets, which
    /// are then fed through the *same* normal prompt, so the note keeps the
    /// shape `SummaryValidator` expects either way. `participants` and the
    /// end-of-turn block reach the final prompt only.
    public static func run(
        _ original: SummaryRequest, generator: some SummaryGenerator,
        onProgress: @Sendable (String) -> Void = { _ in }
    ) async throws -> String {
        let contextSize = generator.contextSize
        var request = original
        // A summary template that would squeeze the transcript out of a small
        // window (Apple's 4096 tokens) is dropped for this run - never failed.
        if let template = request.template, !templateFits(template, request: request, contextSize: contextSize) {
            request.template = nil
            // The caller built the end-of-turn block for the template's headings.
            if request.endOfTurnBlock != nil {
                request.endOfTurnBlock = EndOfTurnBlock.build(
                    noteLanguage: request.noteLanguage, style: request.style,
                    noteOwner: request.noteOwner, ownerSpeaker: request.userSpeaker,
                    withHighlights: request.scratchpad?.isEmpty == false)
            }
            onProgress("The note template is too long for this model's window - writing a standard note.")
        }
        let finalBudget = EmbeddedSummaryBudget.final(
            contextSize: contextSize, noteOwner: request.noteOwner,
            userSpeaker: request.userSpeaker, style: request.style,
            extraInstructions: request.extraInstructions, noteLanguage: request.noteLanguage,
            customInstruction: request.customInstruction,
            glossary: request.glossary, calendarAttendees: request.calendarAttendees, template: request.template, scratchpad: request.scratchpad)
        let mapBudget = EmbeddedSummaryBudget.map(contextSize: contextSize)

        let plan = EmbeddedSummaryPlanner.plan(
            transcript: request.transcript, contextSize: contextSize,
            noteOwner: request.noteOwner, userSpeaker: request.userSpeaker,
            style: request.style, extraInstructions: request.extraInstructions, noteLanguage: request.noteLanguage,
            customInstruction: request.customInstruction,
            glossary: request.glossary, calendarAttendees: request.calendarAttendees, template: request.template, scratchpad: request.scratchpad)

        switch plan {
        case .single:
            onProgress("Summarising on this Mac…")
            let prompt = finalPrompt(request, transcript: request.transcript)
            do {
                return try await generate(prompt, maxOutputTokens: finalBudget.reservedForOutput, generator)
            } catch let error as SummaryDriverError where error.isMeasuredOverflow {
                // The heuristic under-counted this transcript (#5284): summarise it in
                // parts sized by the real tokenizer instead of failing the recording.
                guard let chunks = await measuredChunks(request, prompt: prompt, generator: generator) else {
                    throw error
                }
                onProgress("This transcript is denser than expected - summarising it in parts…")
                return try await mapReduce(chunks: chunks, request: request, generator: generator,
                                           mapBudget: mapBudget, finalBudget: finalBudget, onProgress: onProgress)
            }

        case .contextTooSmall:
            throw SummaryDriverError.contextTooSmall

        case .mapReduce(let chunks):
            return try await mapReduce(chunks: chunks, request: request, generator: generator,
                                       mapBudget: mapBudget, finalBudget: finalBudget, onProgress: onProgress)
        }
    }

    /// Map each chunk to bullets, fold them to fit, then write the note with the normal prompt.
    static func mapReduce(
        chunks: [String], request: SummaryRequest, generator: some SummaryGenerator,
        mapBudget: EmbeddedSummaryBudget, finalBudget: EmbeddedSummaryBudget,
        onProgress: @Sendable (String) -> Void
    ) async throws -> String {
            guard !chunks.isEmpty else { throw SummaryDriverError.emptyResult }
            var partials: [String] = []
            partials.reserveCapacity(chunks.count)
            for (i, chunk) in chunks.enumerated() {
                onProgress("Summarising part \(i + 1) of \(chunks.count) on this Mac…")
                partials.append(contentsOf: try await mapChunk(
                    chunk, index: i + 1, total: chunks.count, mapBudget: mapBudget, generator: generator))
            }
            onProgress("Writing the note…")
            // The merged bullets stand in for the transcript in the normal
            // prompt. They are far shorter than the original, but a very long
            // meeting can still overflow, so fold them down until they fit.
            let merged = try await reduceToFit(
                partials: partials, request: request, generator: generator,
                onProgress: onProgress)
            return try await generate(
                finalPrompt(request, transcript: merged),
                maxOutputTokens: finalBudget.reservedForOutput, generator)
    }

    /// One map step. A chunk the real tokenizer says overflows (dense text the heuristic sized, #5284) is
    /// split in two and each half mapped ONCE more; a half that still overflows throws the original error.
    static func mapChunk(
        _ chunk: String, index: Int, total: Int, mapBudget: EmbeddedSummaryBudget,
        generator: some SummaryGenerator, mayRetry: Bool = true
    ) async throws -> [String] {
        do {
            return [try await generate(EmbeddedSummaryPrompt.map(chunk: chunk, index: index, total: total),
                                       maxOutputTokens: mapBudget.reservedForOutput, generator)]
        } catch let error as SummaryDriverError where error.isMeasuredOverflow && mayRetry {
            let half = max(1, EmbeddedSummaryTokens.estimate(chunk) / 2)
            let pieces = EmbeddedSummaryPlanner.chunks(transcript: chunk, budgetTokens: half)
            guard pieces.count >= 2 else { throw error }
            var out: [String] = []
            for piece in pieces {
                out += try await mapChunk(piece, index: index, total: total, mapBudget: mapBudget,
                                          generator: generator, mayRetry: false)
            }
            return out
        }
    }

    /// Chunks sized with the generator's REAL token counts, for a transcript the
    /// character heuristic planned as one pass but the tokenizer says overflows
    /// (#5284: digits, names and Catalan run well under 3 characters a token).
    /// nil when chunking cannot help: no tokenizer, or the final prompt's
    /// instructions alone already leave too little room for the note (the
    /// window, not the transcript, is the problem - the original error stands).
    static func measuredChunks(
        _ request: SummaryRequest, prompt: String, generator: some SummaryGenerator
    ) async -> [String]? {
        let size = generator.contextSize
        let margin = EmbeddedSummaryBudget.defaultSafetyMargin
        let reserve = EmbeddedSummaryBudget.finalOutputTokens(style: request.style)
        guard let measured = await generator.tokenCount(prompt), measured > 0,
              let instructions = await generator.tokenCount(finalPrompt(request, transcript: "")),
              let mapInstructions = await generator.tokenCount(
                EmbeddedSummaryPrompt.map(chunk: "", index: 1, total: 1))
        else { return nil }
        // The merged notes need room too: refuse when the empty final prompt fails the
        // same "at least half the reserved answer" rule `generate` applies, plus room
        // for a minimal set of notes.
        guard (size - instructions - margin - minimumReduceTokens) * 2 >= reserve else { return nil }
        // Heuristic tokens per real token for THIS text, applied to the map step's room.
        let ratio = Double(EmbeddedSummaryTokens.estimate(prompt)) / Double(measured)
        let room = size - EmbeddedSummaryBudget.map(contextSize: size).reservedForOutput - margin - mapInstructions
        let budget = Int(Double(room) * min(1.0, ratio))
        guard budget > 0 else { return nil }
        let chunks = EmbeddedSummaryPlanner.chunks(transcript: request.transcript, budgetTokens: budget)
        return chunks.isEmpty ? nil : chunks
    }

    /// The final prompt for `transcript` (the real one, or merged notes).
    static func finalPrompt(_ request: SummaryRequest, transcript: String) -> String {
        let prompt = Prompt.build(
            transcript: transcript, noteOwner: request.noteOwner,
            userSpeaker: request.userSpeaker, participants: request.participants,
            style: request.style, meetingDate: request.meetingDate,
            noteLanguage: request.noteLanguage, customInstruction: request.customInstruction,
            glossary: request.glossary, calendarAttendees: request.calendarAttendees, template: request.template, scratchpad: request.scratchpad,
            pinOwnerName: request.pinOwnerName, spokenDays: request.spokenDays, wholeTranscript: request.transcript)
        guard let block = request.endOfTurnBlock?.trimmingCharacters(in: .whitespacesAndNewlines),
              !block.isEmpty else { return prompt }
        return prompt + "\n" + block + "\n"
    }

    /// Collapse partial notes until they fit the final prompt's budget.
    ///
    /// A meeting long enough to produce more bullet notes than the window can
    /// hold gets another map pass over the notes themselves. Bounded to
    /// `maxFoldRounds` so a pathological transcript cannot loop forever, and a
    /// round that stops shrinking ends the folding (further rounds would only
    /// waste model calls); the result is then truncated on a line boundary so
    /// the final pass still produces a note instead of throwing.
    static func reduceToFit(
        partials: [String], request: SummaryRequest, generator: some SummaryGenerator,
        onProgress: @Sendable (String) -> Void
    ) async throws -> String {
        let contextSize = generator.contextSize
        let budget = EmbeddedSummaryBudget.final(
            contextSize: contextSize, noteOwner: request.noteOwner,
            userSpeaker: request.userSpeaker, style: request.style,
            extraInstructions: request.extraInstructions, noteLanguage: request.noteLanguage,
            customInstruction: request.customInstruction,
            glossary: request.glossary, calendarAttendees: request.calendarAttendees, template: request.template, scratchpad: request.scratchpad)
        // No room for the notes at all: stop rather than prompt with an empty transcript.
        guard budget.transcriptTokens >= minimumReduceTokens else { throw SummaryDriverError.contextTooSmall }
        let mapBudget = EmbeddedSummaryBudget.map(contextSize: contextSize)
        let room = budget.transcriptTokens
        var merged = EmbeddedSummaryPrompt.merge(partials: partials)

        for round in 1...maxFoldRounds {
            if EmbeddedSummaryTokens.estimate(merged) <= room { return merged }
            onProgress("Condensing notes (pass \(round))…")
            let chunks = EmbeddedSummaryPlanner.chunks(
                transcript: merged, budgetTokens: mapBudget.transcriptTokens)
            guard !chunks.isEmpty else { break }
            var condensed: [String] = []
            for (i, chunk) in chunks.enumerated() {
                condensed.append(try await generate(
                    EmbeddedSummaryPrompt.map(chunk: chunk, index: i + 1, total: chunks.count),
                    maxOutputTokens: mapBudget.reservedForOutput, generator))
            }
            let folded = EmbeddedSummaryPrompt.merge(partials: condensed)
            // Keep the SMALLER of the two: adopting a folded result that grew
            // would hand the truncation below a longer string and discard more
            // real content than necessary.
            guard folded.count < merged.count else { break }
            merged = folded
        }

        let maxChars = Int(Double(room) * EmbeddedSummaryTokens.charsPerToken)
        guard merged.count > maxChars else { return merged }
        let cut = String(merged.prefix(maxChars))
        return cut.contains("\n") ? String(cut[..<cut.lastIndex(of: "\n")!]) : cut
    }

    /// One call, with the answer clamped against the REAL token count of the
    /// prompt when the generator can measure it. The character heuristic is
    /// deliberately pessimistic but still an estimate; asking for more output
    /// than the window can hold is what makes a model raise a context error, so
    /// a heuristic miss should cost a shorter answer, not a failed recording.
    static func generate(
        _ prompt: String, maxOutputTokens: Int, _ generator: some SummaryGenerator
    ) async throws -> String {
        var outputTokens = maxOutputTokens
        if let measured = await generator.tokenCount(prompt) {
            let available = generator.contextSize - measured - EmbeddedSummaryBudget.defaultSafetyMargin
            guard available > 0 else {
                throw SummaryDriverError.promptTooLong(
                    measured: measured, contextSize: generator.contextSize)
            }
            guard available * 2 >= maxOutputTokens else {
                throw SummaryDriverError.outputBudgetTooSmall(available: available, wanted: maxOutputTokens)
            }
            outputTokens = min(maxOutputTokens, available)
        }
        let text = try await generator.generate(prompt, maxOutputTokens: outputTokens)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw SummaryDriverError.emptyResult }
        return text
    }
}
