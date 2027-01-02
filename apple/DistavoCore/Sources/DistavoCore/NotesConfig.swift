import Foundation

// Obsidian-friendly output settings (Vikunja #2954): the `notes` section of the config.
//
// Every key decodes to OFF / empty for a config that predates it, and
// `Config.recommendedForThisMac()` leaves them off (`conversation_stats`, `questions_asked` and `points_to_cover` stay off there too; the exceptions are `link_duplicate_calls` and
// `warnings_on_top`, on for fresh installs only), so with the defaults a note is byte-identical to what earlier versions wrote and the
// prompt is untouched.
// Decoding is lenient (a wrong-typed value falls back to the default rather than
// failing the whole config load).

public struct NotesConfig: Codable, Equatable, Sendable {
    /// Prepend a YAML frontmatter block (date, title, attendees, tags, source, ...).
    public var frontmatter: Bool
    /// Ask the summariser for a short title (stored in the frontmatter / vault file name).
    public var autoTitle: Bool
    /// Ask the summariser for 3-6 topic tags (added to the frontmatter tags).
    public var autoTags: Bool
    /// Terms to flag: each occurrence in the transcript is listed with its timestamp
    /// and the term becomes a tag. One entry per term (commas also split).
    public var trackedTerms: [String]
    /// Folder (an Obsidian vault) that receives a second copy of every note; "" = none.
    public var vaultDir: String
    /// Optional sub-folder inside `vaultDir` (e.g. "Meetings"); "" = the vault root.
    public var vaultSubfolder: String
    /// Link the same call captured twice (Mac recorder + a dropped phone file, #4014): keep a small time record
    /// per recording, add an "Also captured as ..." footer line and reuse the twin's participants sheet. Review B,
    /// 2026-11-09: **false for any config predating the key** (no sidecars, no footer line, no sheet copy);
    /// true only for fresh installs via `Config.recommendedForThisMac()`.
    public var linkDuplicateCalls: Bool
    /// Put the warnings the pipeline knows (cut-off recording, words removed, one name spelled several ways,
    /// unsure language) in a "> [!warning] Check this note" block under the title (`NoteWarnings`, D082).
    /// **false for any config predating the key** (note byte-identical); true for fresh installs.
    public var warningsOnTop: Bool
    /// Refresh the people pages (`PeoplePages.update`) after every note, not only from the menu. Off by default
    /// and for any config predating the key: the people folder is the owner's and nothing writes there unasked.
    public var refreshPeoplePages: Bool
    /// Add a `## Conversation statistics` table (talk time, turns, questions, pace, fillers per speaker; `ConversationStats`).
    /// Off for any config predating the key and for fresh installs.
    public var conversationStats: Bool
    /// Add a `## Questions asked` list (who asked what, answered or not; `QuestionsAsked`).
    /// Off for any config predating the key and for fresh installs.
    public var questionsAsked: Bool
    /// Add a `## Points to cover` section: the "[ ]" lines of the owner's Quick Notes, each marked heard (first
    /// moment and speaker) or not heard, matched by keyword (`PointsToCover`). Plain lines, never checkboxes.
    /// Off for any config predating the key and for fresh installs.
    public var pointsToCover: Bool
    /// Offer the participants form (a notification that opens it) for a file that did not come from the built-in
    /// recorder (`DroppedFileSheet`, #4012). Never holds the file back; an answer that arrives later is applied
    /// like a late answer to the recorder's question. Off for any config predating the key and for fresh installs.
    public var askParticipantsForDroppedFiles: Bool
    /// Keep a page for each day in the vault (`VaultDailyPage`): after a note is copied there, the marked block of
    /// `Distavo <YYYY-MM-DD>.md` is rebuilt from that day's copies. Counts only with a vault (`wantsVaultDailyPage`).
    /// Off for any config predating the key, for a wrong type and for fresh installs.
    public var vaultDailyPage: Bool
    /// Write the facts ledger as the last section, so a note opens with its summary (`FactsAtEnd`).
    /// **false for any config predating the key** (note byte-identical); true for fresh installs.
    public var factsAtEnd: Bool

    enum CodingKeys: String, CodingKey {
        case frontmatter
        case autoTitle = "auto_title", autoTags = "auto_tags"
        case trackedTerms = "tracked_terms"
        case vaultDir = "vault_dir", vaultSubfolder = "vault_subfolder"
        case linkDuplicateCalls = "link_duplicate_calls"
        case warningsOnTop = "warnings_on_top"
        case refreshPeoplePages = "refresh_people_pages"
        case conversationStats = "conversation_stats", questionsAsked = "questions_asked"
        case pointsToCover = "points_to_cover"
        case askParticipantsForDroppedFiles = "ask_participants_for_dropped_files"
        case vaultDailyPage = "vault_daily_page"
        case factsAtEnd = "facts_at_end"
    }

    public init(frontmatter: Bool = false, autoTitle: Bool = false, autoTags: Bool = false,
                trackedTerms: [String] = [], vaultDir: String = "", vaultSubfolder: String = "",
                linkDuplicateCalls: Bool = false, warningsOnTop: Bool = false, refreshPeoplePages: Bool = false,
                conversationStats: Bool = false, questionsAsked: Bool = false,
                askParticipantsForDroppedFiles: Bool = false, pointsToCover: Bool = false,
                vaultDailyPage: Bool = false, factsAtEnd: Bool = false) {
        self.factsAtEnd = factsAtEnd
        self.vaultDailyPage = vaultDailyPage
        self.pointsToCover = pointsToCover
        self.askParticipantsForDroppedFiles = askParticipantsForDroppedFiles
        self.conversationStats = conversationStats
        self.questionsAsked = questionsAsked
        self.refreshPeoplePages = refreshPeoplePages
        self.linkDuplicateCalls = linkDuplicateCalls
        self.warningsOnTop = warningsOnTop
        self.frontmatter = frontmatter; self.autoTitle = autoTitle; self.autoTags = autoTags
        self.trackedTerms = trackedTerms
        self.vaultDir = vaultDir; self.vaultSubfolder = vaultSubfolder
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = NotesConfig()
        func flag(_ key: CodingKeys, _ fallback: Bool) -> Bool {
            (try? c.decodeIfPresent(Bool.self, forKey: key)).flatMap { $0 } ?? fallback
        }
        func text(_ key: CodingKeys, _ fallback: String) -> String {
            (try? c.decodeIfPresent(String.self, forKey: key)).flatMap { $0 } ?? fallback
        }
        frontmatter = flag(.frontmatter, d.frontmatter)
        autoTitle = flag(.autoTitle, d.autoTitle)
        autoTags = flag(.autoTags, d.autoTags)
        trackedTerms = (try? c.decodeIfPresent(LossyList<String>.self, forKey: .trackedTerms))?.elements ?? d.trackedTerms
        vaultDir = text(.vaultDir, d.vaultDir)
        vaultSubfolder = text(.vaultSubfolder, d.vaultSubfolder)
        linkDuplicateCalls = flag(.linkDuplicateCalls, d.linkDuplicateCalls)
        warningsOnTop = flag(.warningsOnTop, d.warningsOnTop)
        refreshPeoplePages = flag(.refreshPeoplePages, d.refreshPeoplePages)
        conversationStats = flag(.conversationStats, d.conversationStats)
        questionsAsked = flag(.questionsAsked, d.questionsAsked)
        pointsToCover = flag(.pointsToCover, d.pointsToCover)
        askParticipantsForDroppedFiles = flag(.askParticipantsForDroppedFiles, d.askParticipantsForDroppedFiles)
        vaultDailyPage = flag(.vaultDailyPage, d.vaultDailyPage)
        factsAtEnd = flag(.factsAtEnd, d.factsAtEnd)
    }

    /// The tracked terms, trimmed, de-duplicated, comma-split (same rules as the vocabulary).
    public var terms: [String] { Vocabulary.normalisedTerms(trackedTerms) }

    /// A title is asked for only when it will be used: in the frontmatter, or to name the vault copy.
    public var wantsTitle: Bool { autoTitle && (frontmatter || hasVault) }
    /// Tags only live in the frontmatter, so they are asked for only when it is on.
    public var wantsTags: Bool { autoTags && frontmatter }

    /// True when the summary prompt must carry the extra title/tags request.
    public var asksModelForMetadata: Bool { wantsTitle || wantsTags }

    /// A vault copy is wanted.
    public var hasVault: Bool { !vaultDir.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The per-day vault page is wanted: the key is on AND a vault is set.
    public var wantsVaultDailyPage: Bool { vaultDailyPage && hasVault }
}
