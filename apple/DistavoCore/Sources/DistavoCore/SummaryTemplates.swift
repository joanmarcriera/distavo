import Foundation

// Summary templates per meeting type (Vikunja #2940).
//
// A template swaps the SECTION LIST of the prompt (the part that starts at
// "Return the output in Markdown using exactly these sections:") and nothing
// else: the owner/speaker rules, the participants block, the note-language rule
// (#2956), the facts ledger of the facts-first style and the recording metadata
// all keep coming from `Prompt`'s existing templates. With no template chosen
// `Prompt.build` is byte-identical to before (`PromptTests`/`SummaryTemplateTests`).
//
// Templates are written as a small Markdown outline - the same text format the
// user types into Settings for their own template:
//
//     Optional guidance for the model (everything before the first "## ").
//
//     ## Section heading
//     What the section should contain; may include a table.
//
//     ## Next section
//
// Headings are kept EXACTLY as written (English, whatever the note language),
// because `SummaryPostProcess` / `EndOfTurnBlock` key on them.
//
// Resolution order for a recording (`SummaryTemplateCatalog.resolve`):
//   per-recording sidecar  >  folder map (longest subfolder prefix)  >  global setting  >  none.
// The first level that names a template wins; an unknown id there means "none"
// (never an error - a recording is never failed over a template).

/// One note layout: a name, optional guidance and an ordered list of sections.
public struct SummaryTemplate: Equatable, Sendable, Identifiable {

    public struct Section: Equatable, Sendable {
        /// The full heading line, e.g. "## Blockers".
        public var heading: String
        /// What the section should contain (may be multi-line, may hold a table); "" = none.
        public var instruction: String
        public init(heading: String, instruction: String = "") {
            self.heading = heading; self.instruction = instruction
        }
    }

    public var id: String
    public var name: String
    /// One line for pickers and help text.
    public var summary: String
    /// Sentence(s) telling the model what kind of meeting this is; "" = none.
    public var guidance: String
    public var sections: [Section]
    /// Set only by `ActionItemsPrompt` on the synthesised stock layout: keep every stock
    /// rule verbatim (the facts-first ledger rule included) - only the swapped sections differ.
    var keepsStockRules = false
    /// Set by `ActionItemsPrompt` on every layout with the strict Tasks section: the two
    /// classic rules that contradict the Tasks format are reworded (`reconcileRules`).
    var strictTasks = false
    /// Extra facts-ledger rules and extra note rules a domain template brings with it
    /// (facts-first only; one rule per line, each starting "- "). The default prompt carries
    /// no domain examples (Vikunja #3578): an 8B model copies any example it is shown into
    /// the ledger. Empty for every template except the opt-in "UK contracting" one.
    var ledgerRules = ""
    var notesRules = ""

    public init(id: String, name: String, summary: String = "", guidance: String = "",
                sections: [Section]) {
        self.id = id; self.name = name; self.summary = summary
        self.guidance = guidance; self.sections = sections
    }

    /// The `## ` heading lines, in order.
    public var headings: [String] { sections.map(\.heading) }

    // MARK: Parsing the outline format

    /// Longest custom template text accepted (characters); longer input is cut so
    /// a pasted document cannot eat the on-device model's 4096-token window.
    public static let maxCustomCharacters = 4000
    /// Most sections accepted from one outline.
    public static let maxSections = 30

    /// Parse the outline format. Returns nil when there is no `## ` heading at
    /// all (nothing to ask the model for). A leading `# Title` line is ignored.
    public static func parse(id: String, name: String, summary: String = "",
                             outline: String) -> SummaryTemplate? {
        var text = String(outline.prefix(maxCustomCharacters))
        // `Prompt.build` substitutes {transcript_text}, {note_owner}, ... AFTER the
        // template is spliced in. Removing every brace (not just the known tokens:
        // one pass can reassemble "{transc{x}ript_text}") means user text can never
        // pull the transcript in twice.
        text = text.replacingOccurrences(of: "{", with: "").replacingOccurrences(of: "}", with: "")

        var guidance: [String] = []
        var sections: [Section] = []
        var heading: String?
        var body: [String] = []

        func flush() {
            if let h = heading {
                sections.append(Section(heading: h, instruction: trimmedJoin(body)))
            }
            body = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            if line.hasPrefix("## ") {
                flush()
                let title = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                heading = title.isEmpty ? nil : "## " + title
            } else if line.hasPrefix("# ") && !line.hasPrefix("## ") && heading == nil {
                continue                                   // the note title is fixed: "# Meeting notes"
            } else if heading == nil {
                guidance.append(line)
            } else {
                body.append(line)
            }
        }
        flush()
        // A heading listed twice (any case) would be requested twice: keep the first.
        var seen = Set<String>()
        sections = sections.filter { seen.insert($0.heading.lowercased()).inserted }
        guard !sections.isEmpty else { return nil }
        return SummaryTemplate(
            id: id, name: name, summary: summary, guidance: trimmedJoin(guidance),
            sections: Array(sections.prefix(maxSections)))
    }

    private static func trimmedJoin(_ lines: [String]) -> String {
        var l = lines
        while let f = l.first, f.isEmpty { l.removeFirst() }
        while let b = l.last, b.isEmpty { l.removeLast() }
        return l.joined(separator: "\n")
    }

    /// The template written back as the outline text `parse` reads (used by
    /// Settings' "start from a bundled template" for the custom editor).
    public var outline: String {
        var out = guidance.isEmpty ? "" : guidance + "\n\n"
        for s in sections {
            out += s.heading + "\n"
            if !s.instruction.isEmpty { out += s.instruction + "\n" }
            out += "\n"
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    // MARK: Splicing into a prompt

    /// Headings facts-first always opens the note with; a template that lists one
    /// of them must not repeat it.
    static let factsWorkingHeadings = ["## speakers", "## facts ledger"]

    /// The sections actually asked for under `style`: for facts-first, those that
    /// are not already one of its two working sections (case-insensitive).
    func effectiveSections(for style: Prompt.Style) -> [Section] {
        style == .factsFirst
            ? sections.filter { !Self.factsWorkingHeadings.contains($0.heading.lowercased()) }
            : sections
    }

    /// The sections block that replaces the style's own section list.
    func sectionsBlock(for style: Prompt.Style) -> String {
        var out = ""
        for s in effectiveSections(for: style) {
            out += s.heading + "\n\n"
            if !s.instruction.isEmpty { out += s.instruction + "\n\n" }
        }
        return out
    }

    /// Rewrites `base` (a style's raw template text, placeholders still in it)
    /// so that it asks for this template's sections. If the markers are not
    /// found the text is returned unchanged (guarded by tests, so a future prompt
    /// edit that breaks the splice fails loudly in CI rather than silently
    /// dropping the template).
    func apply(to base: String, style: Prompt.Style) -> String {
        let facts = style == .factsFirst
        let startMarker = facts
            ? "Return Markdown using exactly these sections:"
            : "Return the output in Markdown using exactly these sections:"
        guard let start = base.range(of: startMarker),
              let end = base.range(of: "Transcript:\n\n{transcript_text}", range: start.upperBound..<base.endIndex)
        else { return base }

        var text = base
        // Rules that talk about sections only the stock layout has.
        let have = Set(headings.map { $0.dropFirst(3).lowercased() })
        func dropRule(startingWith prefix: String, unless heading: String...) {
            if heading.contains(where: { have.contains($0) }) { return }
            text = text.components(separatedBy: "\n")
                .filter { !$0.hasPrefix(prefix) }.joined(separator: "\n")
        }
        dropRule(startingWith: "- The \"Possible transcription corrections\" section",
                 unless: "possible transcription corrections")
        dropRule(startingWith: "- The \"Highest-ROI follow-up\" and",
                 unless: "highest-roi follow-up", "30-minute post-meeting plan")
        dropRule(startingWith: "- The suggested email is written BY",
                 unless: "suggested follow-up email")
        if strictTasks { text = ActionItemsPrompt.reconcileRules(text) }
        if facts && !keepsStockRules {
            text = text.replacingOccurrences(
                of: "if the ledger has a rate, the commercial section states it; if it has a start date or an availability date, the timeline states it with who said it.",
                with: "every ledger fact that belongs in one of the sections below is stated there, with who said it.")
        }

        if facts {
            // Anchors are lines of `Prompt.factsFirstTemplate`; a missing anchor leaves the text as is
            // (the opt-in template test then fails loudly).
            if !ledgerRules.isEmpty {
                text = text.replacingOccurrences(
                    of: "\n- An organisation that is named once",
                    with: "\n" + ledgerRules + "\n- An organisation that is named once")
            }
            if !notesRules.isEmpty {
                text = text.replacingOccurrences(
                    of: "\n- Use British English.",
                    with: "\n" + notesRules + "\n- Use British English.")
            }
        }
        guard let s = text.range(of: startMarker),
              let e = text.range(of: "Transcript:\n\n{transcript_text}", range: s.upperBound..<text.endIndex)
        else { return base }
        var head = ""
        let g = guidance.trimmingCharacters(in: .whitespacesAndNewlines)
        if !g.isEmpty { head = "Meeting type - \(name): \(g)\n\n" }
        let working = facts ? "## Speakers\n\n## Facts ledger\n\n" : ""
        let replacement = head + startMarker + "\n\n# Meeting notes\n\n" + working + sectionsBlock(for: style)
        text.replaceSubrange(s.lowerBound..<e.lowerBound, with: replacement)
        return text
    }
}

// MARK: - Catalog

/// The bundled templates plus the user's own, and the resolution rules.
/// Public surface used by Settings, the recorder and "regenerate with template" (#2947).
public enum SummaryTemplateCatalog {

    /// Id of the user-editable template (its text lives in `summarise.custom_template`).
    public static let customID = "custom"
    /// Stored in a sidecar / folder map to mean "no template, whatever the defaults say".
    public static let noneID = "none"

    private static func bundled(_ id: String, _ name: String, _ summary: String, _ outline: String) -> SummaryTemplate {
        // The bundled outlines are constants; a parse failure is a programming error caught by tests.
        SummaryTemplate.parse(id: id, name: name, summary: summary, outline: outline)!
    }

    /// Id of the sales-call log template (who, firm, their work, objections, next step and date, promises).
    public static let salesCallLogID = "sales_call_log"
    /// Id of the interview-debrief template: the owner's OWN interview, as the candidate. Chosen by hand only:
    /// `TemplateAutoPick` never returns it (a recruiter or interviewer in the participants line still picks "interview").
    public static let interviewDebriefID = "interview_debrief"
    /// Id of the played-back course / video template.
    public static let playbackID = "playback"

    /// A recorded course, video or demonstration played back: lecture notes, no counterpart, no follow-up or email.
    /// Used by `MeetingShapeGate` when a transcript looks like one, and pickable per recording.
    static let playback: SummaryTemplate = bundled(playbackID, "Training playback", "A recorded course or video played back.", """
        This is a recorded course, video or demonstration being played back, NOT a live meeting. There is no \
        counterpart and nothing to follow up with anyone: do not write an opportunity, a follow-up plan or an \
        email, do not thank anyone, do not invent attendees, and do not treat the narrator as a participant or the \
        note owner as a speaker. Say only what the narrator said.

        ## Topic
        One sentence on what the material is about.

        ## Key points
        A list in the narrator's own terms, in order.

        ## Steps, terms and tools
        Any procedure, product, acronym or tool named, one line each. Write "none stated" if there are none.
        """)

    /// Id of the day-log template (`DayMap`): the owner working alone and talking to tools, not a meeting.
    public static let dayLogID = "day_log"

    /// The solo stretches of a day joined into one recording (docs/superpowers/specs/2026-12-09-day-map-design.md).
    /// Chosen for a recording that has a `.daylog.json`, and pickable by hand; Auto never picks it (no rules).
    static let dayLog: SummaryTemplate = bundled(dayLogID, "Day log", "Working alone and talking to tools, not a meeting.", """
        This is one person working alone through a day and speaking aloud: dictating to software assistants, \
        thinking aloud, short remarks. It is NOT a meeting. There is no counterpart: do not invent attendees, an \
        opportunity, a follow-up with anyone or an email, and do not treat an assistant's read-aloud answers as a \
        participant. Keep the order of the day. Leave out false starts and repeated dictation.

        ## What I worked on
        One bullet per piece of work, in order, in the speaker's own terms.

        ## Decisions and instructions I gave
        What was decided or asked for, one line each. Write "none stated" if there are none.

        ## Ideas and things to come back to
        Thoughts said aloud that were not acted on. Write "none stated" if there are none.

        ## Action items
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|
        """)

    /// Footer line when a note was written with the playback template (chosen by hand or by the gate), so the
    /// reader knows why it has no attendees or follow-up. nil for any other template.
    public static func playbackNote(for template: SummaryTemplate?) -> String? {
        template?.id == playbackID ? "Written as notes of a played-back course or video: no attendees or follow-up were invented" : nil
    }

    /// Stand-up, 1:1, interview, sales call, lecture - in picker order.
    public static let bundledTemplates: [SummaryTemplate] = [
        bundled("standup", "Stand-up", "Per-person updates, plans and blockers.", """
        This is a stand-up or daily sync. Keep it brief: one or two lines per person, no narrative.

        ## Updates by person
        One bullet per person: what they did since the last stand-up.

        ## Plans for today
        One bullet per person: what they said they will do next.

        ## Blockers
        Anything blocking progress, who is blocked and who can unblock it. Write "none stated" if there are none.

        ## Action items
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Open questions
        """),
        bundled("one_on_one", "1:1", "Topics, feedback, goals and commitments.", """
        This is a one-to-one conversation between two people (manager and report, mentor and mentee, or peers). Be discreet and factual; do not editorialise about either person.

        ## Topics discussed
        One bullet per topic, with the outcome.

        ## Feedback given and received
        Who said what, kept short and specific.

        ## Goals and progress
        Goals, projects or career themes that came up and how they are going.

        ## Commitments
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Concerns to follow up

        ## Topics for the next 1:1
        """),
        bundled("interview", "Interview", "Candidate, assessment, concerns and next steps.", """
        This is a job interview. Record what was actually said about the candidate and the role; never invent qualifications and never state a hiring decision the transcript does not contain.

        ## Candidate and role
        Who the candidate is and which role the interview was for, as stated.

        ## Experience and background

        ## Technical assessment
        Questions asked and how each was answered, with a short excerpt as evidence.

        ## Communication and behavioural signals

        ## Strengths

        ## Concerns

        ## Questions the candidate asked

        ## Next steps and timeline
        Use this table:

        | Step | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|
        """),
        bundled(interviewDebriefID, "Interview debrief", "For your own interview: the role as stated, the questions you were asked and how you answered, what you asked, what you promised, what to prepare, next steps.", """
        This is a job interview in which the note owner was the candidate. Write it from the candidate's side, as preparation for what follows. Use only what was said: never invent a company, a role, a question, a figure, a date or a promise, and write "not stated" for anything the transcript does not give. Do not judge how the interview went and do not state a hiring decision.

        ## Role and company as stated
        The role, the company or team and who the interviewers were, exactly as they were given.

        ## Questions I was asked
        One bullet per question put to the note owner, in the order asked, each followed by a one-line gist of how the note owner answered. Add no answer that was not given.

        ## What I asked them
        One bullet per question the note owner put to the interviewers, with a one-line gist of what they said back.

        ## What I promised to send or do
        One bullet per thing the note owner said they would send, check or do, with the date if one was given.

        ## What to prepare for the next round
        Topics the interviewers raised, doubts they voiced or things they said would come next, which the note owner should be ready for. Only what was said.

        ## Next steps and dates as stated
        The agreed next step, who owns it and any date or time, exactly as stated. Write "not stated" if none was given.
        """),
        bundled("sales_call", "Sales call", "Needs, budget, objections and next steps.", """
        This is a sales or discovery call. Separate what the prospect said from what the seller said. Do not invent prices, quantities or commitments.

        ## Prospect and context
        Who the prospect is, their role and why they took the call.

        ## Needs and pain points

        ## Current solution and alternatives

        ## Budget, authority and timeline

        ## Objections and concerns

        ## Pricing and terms discussed

        ## Next steps
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Deal risks

        ## Suggested follow-up email
        Written by the seller to the prospect, in a professional but natural tone. Do not make it long.
        """),
        bundled(salesCallLogID, "Sales call (call log)", "Who, firm, their work, objections, next step and date, what we promised.", """
        This is a sales call we made to a prospect. Fill the sections from what was said and nothing else. Do not invent names, firms, prices, dates or promises: write "none stated" for anything the transcript does not give. Separate what the prospect said from what we said.

        ## Who
        Name and role of each person from the prospect side, as they gave them.

        ## Firm
        The prospect's organisation, on one line with nothing else.

        ## What they said about their work
        What they do, where and at what scale, how they handle it today, their own words where short.

        ## Objections raised
        One bullet per objection or doubt, with the reason given.

        ## Next step and date
        The agreed next step and its date or time, exactly as stated. "none stated" if no step was agreed.

        ## What we promised
        One bullet per thing the seller promised to send, check or do.

        ## Possible transcription corrections
        """),
        playback,
        dayLog,
        bundled("lecture", "Lecture", "Key concepts, examples, terms and questions.", """
        This is a lecture, talk or seminar. Capture what was taught, in the speaker's own terms, for someone revising later. Do not add material the speaker did not cover.

        ## Topic and speaker

        ## Key concepts
        One bullet per concept, with the speaker's definition or explanation.

        ## Examples and demonstrations

        ## Terms and definitions

        ## Questions raised
        Questions from the audience and the answers given.

        ## References and further reading mentioned
        """),
        bundled("consultancy", "Consultancy / client meeting", "Context, findings, recommendations, decisions, actions, risks.", """
        This is a consultancy or client meeting: an adviser or consultant talking with a client or prospective client (discovery, review or advice). Separate what the client said from what the consultant said or recommended. Never write candidate, interview or hiring sections, and do not invent figures, names or commitments.

        ## Context
        Who the client is, who attended and why the meeting took place, as stated.

        ## Findings
        What was learned about the client's situation, needs, constraints and current state, one bullet each.

        ## Recommendations
        What the consultant advised or proposed, with the reason given.

        ## Decisions
        Only what was explicitly decided. Write "none stated" if nothing was.

        ## Actions
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Risks and open questions
        """),
        bundled(adviceCallID, "Advice call", "Accountant, lawyer or financial adviser: the advice, the figures, who does what.", """
        This is a call where a professional (accountant, lawyer, financial adviser) advises the note owner. The advice and numbers are the point, not only the tasks: keep every rule, rate, amount and condition exactly as said. Never credit the note owner with a figure the adviser gave. Do not invent figures.

        ## Advice given
        One bullet per piece of advice: the rule, the number, the condition, who said it and the timestamp. Include tips and warnings.

        ## Figures and thresholds
        Every rate, limit, amount and date stated:

        | Figure | What it applies to | Condition | Said by | Evidence |
        |---|---|---|---|---|

        ## Actions by party
        Group by who has to act (the note owner, the adviser, a third party such as a tax authority or bank). Use this table:

        | Action | Party | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Questions to take back
        Points the note owner must check, decide or ask someone else before acting on the advice.

        ## Next meeting
        The agreed follow-up call or meeting: when, who and the topic. Write "none stated" if nothing was agreed.
        """),
        bundled(projectMeetingID, "Project meeting", "Context, decisions, actions, risks, open questions, next meeting.", """
        This is a project, delivery or team meeting (a deployment, a rollout, a runbook review, a workstream sync). Capture what the team decided and who does what. It is not a sales, recruitment or interview conversation: never write opportunity, role, candidate, compensation or follow-up-email sections, and do not invent names, dates or commitments.

        ## Context
        What the project or topic is, who attended and why the meeting took place, as stated.

        ## Decisions
        Only what was explicitly decided, with who decided it. Write "none stated" if nothing was.

        ## Actions
        Use this table (owner as a person, deadline as spoken or "none stated"):

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Risks and issues
        Problems, blockers and risks raised, one bullet each, with who raised them.

        ## Open questions
        Questions left unanswered, and who was asked.

        ## Next meeting
        When, who and the topic of the agreed follow-up. Write "none stated" if nothing was agreed.
        """),
    ] + [ukContracting]

    /// Id of the project-meeting template (Vikunja #6666).
    public static let projectMeetingID = "project_meeting"

    /// Id of the neutral fallback layout (Vikunja #6666). Not in the picker and not a valid sidecar id:
    /// only `resolveWithReason` returns it, when no template applies and `summarise.neutral_default` is on.
    public static let neutralID = "neutral"

    /// The stock layout without the job-search sections (Opportunity, Role expectations, Compensation,
    /// Highest-ROI follow-up, follow-up email): what a meeting gets when no template applies.
    static let neutralDefault: SummaryTemplate = bundled(neutralID, "Standard notes", "Neutral meeting notes.", """
        ## Executive summary

        ## Context

        ## Key people and organisations

        ## Technical scope

        ## Timeline

        ## Decisions made

        ## Action items
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Open questions

        ## Risks and concerns

        ## Possible transcription corrections
        """)

    /// Id of the advice-call template (accountant, lawyer, financial adviser; Vikunja #6355).
    public static let adviceCallID = "advice_call"

    /// Id of the opt-in UK contracting template (the rules the default prompt used to carry, #3578).
    public static let ukContractingID = "uk_contracting"

    /// The facts-first stock layout plus UK contracting / HPC rules (day rates, IR35 status,
    /// ASR confusions seen on one call). Never a default: the user picks it per recording,
    /// per folder or in Settings.
    static let ukContracting: SummaryTemplate = {
        var t = bundled(ukContractingID, "UK contracting call",
                        "Recruiter or client call about a UK contract: rates, IR35, structure, timeline.", """
        This is a call about a UK contracting opportunity.

        ## Executive summary

        ## Context

        ## Key people and organisations

        ## Opportunity or purpose

        ## Technical scope

        ## Role expectations

        ## Commercial and compensation discussion

        ## Timeline

        ## Decisions made

        ## Action items
        Use this table:

        | Action | Owner | Deadline | Evidence | Confidence |
        |---|---|---|---|---|

        ## Highest-ROI follow-up
        Rank the 3-5 follow-up moves most likely to convert the meeting into value for the note owner.

        | Priority | Next move | Why it matters | Timebox | Evidence | Confidence |
        |---|---|---|---|---|---|

        ## 30-minute post-meeting plan

        ## Open questions for next call

        ## Risks and concerns

        ## Possible transcription corrections

        ## Suggested follow-up email
        """)
        t.ledgerRules = """
        - UK contracting numbers: "8.50 per day", "850 a day" or "eight fifty" is a day rate of £850 per day; "I-35", "IR-35" or "1935" is IR35 - but only when the transcript is clearly about contracting. IR35 is binary: when the transcript qualifies it ("outside IR35", "inside IR35"), the ledger fact and every section that mentions it repeat that qualifier verbatim - never reduce it to the bare word "IR35".
        - Known transcription confusions, corrected only when the context makes them obvious: HTC -> HPC; slum, slums, slurp -> Slurm; HDX -> HGX; D300, B300 -> GB300 when NVIDIA is discussed; Luster -> Lustre.
        """
        t.notesRules = """
        - If the transcript states a required contracting structure (the note owner must work through their own limited company, an umbrella company or PAYE) and does not say it is already in place, the action items include setting it up, owned by the note owner, with the transcript's own timing cue as the deadline.
        """
        return t
    }()

    /// Id that means "pick from the participants and the start of the transcript" (Vikunja #3582).
    public static let autoID = "auto"

    /// The user's template, parsed from `summarise.custom_template`; nil when empty
    /// or without a single "## " heading.
    public static func customTemplate(config: Config) -> SummaryTemplate? {
        SummaryTemplate.parse(id: customID, name: "Custom", summary: "Your own sections.",
                              outline: config.summarise.customTemplate)
    }

    /// Every template that can be applied right now: the bundled ones, then the
    /// custom one when its text is usable.
    public static func all(config: Config) -> [SummaryTemplate] {
        bundledTemplates + [customTemplate(config: config)].compactMap { $0 }
    }

    /// The template with this id, or nil for "", "none", an unknown id, or a
    /// "custom" whose text is empty/unusable.
    public static func template(id: String, config: Config) -> SummaryTemplate? {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if key == customID { return customTemplate(config: config) }
        return bundledTemplates.first { $0.id == key }
    }

    // MARK: Folders

    /// The subfolder of `recordingsDir` that holds `path`, as a "/"-joined relative
    /// path ("" for the recordings root or a file outside it).
    public static func folder(of path: URL, in recordingsDir: URL) -> String {
        let root = recordingsDir.standardizedFileURL.path
        let full = path.deletingLastPathComponent().standardizedFileURL.path
        guard full.hasPrefix(root + "/") else { return "" }
        return String(full.dropFirst(root.count + 1))
    }

    private static func components(_ folder: String) -> [String] {
        folder.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// Longest-prefix match of `folder` against the map's keys (case-insensitive,
    /// matching macOS volumes). nil when no key matches.
    public static func folderTemplateID(folder: String, map: [String: String]) -> String? {
        let target = components(folder)
        var best: (length: Int, key: String, id: String)?
        for (key, id) in map {
            let k = components(key)
            guard !k.isEmpty, k.count <= target.count, Array(target.prefix(k.count)) == k else { continue }
            // Ties (two keys differing only in case) resolve alphabetically so the choice is stable.
            if best == nil || k.count > best!.length
                || (k.count == best!.length && key < best!.key) { best = (k.count, key, id) }
        }
        return best?.id
    }

    /// The template for a recording: sidecar id, else folder map, else global.
    /// The first level that names an id wins; if that id is "none" or unknown the
    /// result is nil (a recording is never failed over a template). "auto" picks from
    /// `participants` and the start of `transcript` (`TemplateAutoPick`); with nothing to go
    /// on it is nil too.
    public static func resolve(config: Config, folder: String = "", sidecarID: String? = nil,
                               participants: String? = nil, transcript: String = "") -> SummaryTemplate? {
        resolveWithReason(config: config, folder: folder, sidecarID: sidecarID,
                          participants: participants, transcript: transcript).template
    }

    /// `resolve`, plus the footer sentence for an automatic choice ("Template: Interview (auto,
    /// matched recruiter)"); `note` is nil when the template was named, not picked.
    public static func resolveWithReason(config: Config, folder: String = "", sidecarID: String? = nil,
                                         participants: String? = nil, transcript: String = "")
        -> (template: SummaryTemplate?, note: String?) {
        let r = resolution(config: config, folder: folder, sidecarID: sidecarID,
                           participants: participants, transcript: transcript)
        return (r.template, r.note)
    }

    /// Which level of the resolution order named the template.
    public enum Source: String, Sendable { case recording, folder, settings, settingsPick = "settings_pick", none }

    /// `resolveWithReason` plus what was asked for: `requestedID` is the id the winning level named (after
    /// `untouched_sheet_auto`: "auto" for a recording with no pick; nil when nothing named one) and `source`
    /// the level (Vikunja #6667). The template may differ from the request: "auto" resolves to a bundled one.
    public struct Resolution: Sendable {
        public let template: SummaryTemplate?
        public let note: String?
        public let requestedID: String?
        public let source: Source
    }

    /// `settingsRowPicked`: the owner chose "Default from Settings" on the stop sheet for this recording (a
    /// deliberate choice, never replaced by Auto, and not counted as unpicked by the Settings hint).
    public static func resolution(config: Config, folder: String = "", sidecarID: String? = nil,
                                  participants: String? = nil, transcript: String = "",
                                  settingsRowPicked: Bool = false) -> Resolution {
        let r = resolveNamed(config: config, folder: folder, sidecarID: sidecarID,
                             participants: participants, transcript: transcript, settingsRowPicked: settingsRowPicked)
        // No template applies ("none", unset, unknown id, auto with nothing to go on): the opt-in neutral
        // layout instead of the stock job-search one (#6666).
        if r.template == nil, config.summarise.neutralDefault {
            return Resolution(template: neutralDefault, note: nil, requestedID: r.requestedID, source: r.source)
        }
        return r
    }

    /// True for a bundled template id (not none, auto, custom, empty or unknown).
    public static func isFixedBundled(_ id: String) -> Bool {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bundledTemplates.contains { $0.id == key }
    }

    /// The Settings values `untouched_sheet_auto` replaces by Auto for a recording nobody picked a template for:
    /// a bundled template that Auto has words for. One Auto can never pick (UK contracting, playback, interview
    /// debrief, sales call log...) is a deliberate choice and stays.
    public static func autoReplaces(_ id: String) -> Bool {
        isFixedBundled(id) && TemplateAutoPick.hasRules(for: id)
    }

    private static func resolveNamed(config: Config, folder: String, sidecarID: String?,
                                     participants: String?, transcript: String,
                                     settingsRowPicked: Bool) -> Resolution {
        func named(_ s: String?) -> String? {
            let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return t.isEmpty ? nil : t
        }
        var source = Source.none
        var chosen: String?
        if let id = named(sidecarID) { chosen = id; source = .recording }
        else if let id = named(folderTemplateID(folder: folder, map: config.summarise.folderTemplates)) { chosen = id; source = .folder }
        else if let id = named(config.summarise.template) {
            chosen = id; source = settingsRowPicked ? .settingsPick : .settings
            // #6667: nobody picked a template for this recording, so a fixed Settings one (the stale-default
            // trap) gives way to Auto when the owner asked for that, with the result Auto gives an untouched
            // sheet: when it finds nothing the note is a standard one (Auto knows this template's words, so a
            // meeting without them is not that kind of meeting). A template Auto cannot pick stays.
            if config.summarise.untouchedSheetAuto, !settingsRowPicked, autoReplaces(id) { chosen = autoID }
        }
        guard let id = chosen else { return Resolution(template: nil, note: nil, requestedID: nil, source: .none) }
        if id.lowercased() == autoID {
            guard let pick = TemplateAutoPick.pick(participants: participants, transcript: transcript),
                  let t = template(id: pick.id, config: config) else {
                return Resolution(template: nil, note: nil, requestedID: autoID, source: source)
            }
            return Resolution(template: t, note: "Template: \(t.name) (auto, matched \(pick.reason))",
                              requestedID: autoID, source: source)
        }
        return Resolution(template: template(id: id, config: config), note: nil, requestedID: id.lowercased(), source: source)
    }
}

/// Picks a bundled template from what the owner said about the meeting (Vikunja #3582): a stale
/// global "interview" used to turn a consultancy discovery call into "Candidate and role". A small
/// keyword scorer over the participants text (weight 3 for a word that names the meeting type,
/// 2 for a role word) and the first characters of the transcript (weight 1 per hit, at most 3).
/// A tie or a score below 2 picks nothing, so an unclear meeting keeps the standard note.
public enum TemplateAutoPick {
    public struct Pick: Equatable, Sendable { public let id: String; public let reason: String }

    /// The part of the transcript that is looked at (about the first two minutes).
    public static let transcriptPrefix = 2000

    private static let rules: [(id: String, strong: [String], weak: [String])] = [
        ("interview",
         ["recruiter", "recruitment", "headhunter", "head-hunter", "head hunter", "candidate", "interviewer",
          "interview", "hiring manager", "entrevista", "reclutador", "reclutadora", "candidat", "candidato",
          "cazatalentos"],
         ["hiring", "selecció", "selección", "cv"]),
        ("consultancy",
         ["consultant", "consultor", "consultora", "consultancy", "consultoria", "consultoría", "fractional",
          "advisor", "adviser", "assessor", "asesor", "discovery"],
         ["ceo", "cto", "cio", "cfo", "client", "cliente", "founder", "director"]),
        // Professions that advise: stronger than the bare "adviser" of consultancy, so "tax adviser and
        // accountant" is an advice call (Vikunja #6355).
        ("advice_call",
         ["accountant", "accountants", "solicitor", "solicitors", "lawyer", "lawyers", "attorney", "barrister", "ifa",
          "financial adviser", "financial advisor", "tax adviser", "tax advisor", "mortgage adviser",
          "contable", "contables", "advocat", "abogado", "abogada", "abogados", "gestor fiscal", "gestoria",
          "gestoría", "comptable"],
         // No bare "financial"/"tax": a "Head of Financial Planning" or a tax-themed sales call must not score.
         ["hmrc", "dividend", "legal advice", "tax return"]),
        // Delivery talk (Vikunja #6666). Suppressed below when any interview/recruiter word is present.
        ("project_meeting",
         ["project", "deployment", "rollout", "roll-out", "runbook", "runbooks", "cutover", "go-live", "kickoff",
          "kick-off", "proyecto", "projecte", "despliegue", "desplegament"],
         ["team", "workstream", "milestone", "programme", "equipo", "equip"]),
        ("standup", ["stand-up", "standup", "stand up", "scrum", "daily sync"], ["sprint", "blocker"]),
        ("one_on_one", ["1:1", "one-to-one", "one to one", "one on one"], ["mentor", "mentee"]),
        ("sales_call", ["sales call", "demo", "prospect"], ["pricing", "quote", "proposal"]),
        ("lecture", ["lecture", "seminar", "webinar", "classe", "conferència", "conferencia"], ["professor", "speaker"]),
    ]

    private static func contains(_ text: String, _ word: String) -> Bool {
        // Whole-word match (so "cv" does not match "cvs-like" and "ceo" not "oceon").
        text.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: word) + "(?![\\p{L}\\p{N}])",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Whether Auto has words for this template at all. A template without any (a custom one, UK contracting,
    /// playback) cannot be judged against a participants text.
    public static func hasRules(for id: String) -> Bool {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rules.contains { $0.id == key }
    }

    /// Whether `text` contains any of the words that name or hint at this template (whole words, any case).
    /// A presence test: unlike `pick` it is not affected by another template scoring as high.
    public static func mentions(id: String, in text: String) -> Bool {
        let key = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let rule = rules.first(where: { $0.id == key }) else { return false }
        return (rule.strong + rule.weak).contains { contains(text, $0) }
    }

    public static func pick(participants: String?, transcript: String) -> Pick? {
        let who = participants ?? ""
        let start = String(transcript.prefix(transcriptPrefix))
        var best: (score: Int, id: String, hits: [String])?
        var tied = false
        for rule in rules {
            var score = 0
            var hits: [String] = []
            for w in rule.strong where contains(who, w) { score += 3; hits.append(w) }
            // A profession named in the participants is more specific than consultancy's bare "adviser", so
            // "mortgage adviser" alone must not tie with it.
            if rule.id == SummaryTemplateCatalog.adviceCallID, !hits.isEmpty { score += 1 }
            for w in rule.weak where contains(who, w) { score += 2; hits.append(w) }
            var transcriptScore = 0
            for w in rule.strong + rule.weak where contains(start, w) { transcriptScore += 1 }
            score += min(transcriptScore, 3)
            guard score > 0 else { continue }
            if let b = best {
                if score > b.score { best = (score, rule.id, hits); tied = false }
                else if score == b.score { tied = true }
            } else { best = (score, rule.id, hits) }
        }
        guard let b = best, b.score >= 2, !tied else { return nil }
        // A recruiter or candidate in the room means the talk of a "project" is the role, not a delivery meeting.
        if b.id == SummaryTemplateCatalog.projectMeetingID {
            if let interview = rules.first(where: { $0.id == "interview" }),
               (interview.strong + interview.weak).contains(where: { contains(who, $0) || contains(start, $0) }) { return nil }
            // "project" and "team" are everyday words: with nothing from the participants, the start of the
            // transcript must use at least three different project words before this is a project meeting.
            if b.hits.isEmpty, b.score < 3 { return nil }
        }
        return Pick(id: b.id, reason: b.hits.isEmpty ? "words in the transcript" : b.hits.prefix(3).joined(separator: ", "))
    }
}
