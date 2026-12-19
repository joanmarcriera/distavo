import Foundation

/// Small versioned sidecar `<base>.transcript.meta.json` written beside the
/// cached cleaned transcript (Vikunja #2947), so "Regenerate Note…" can resolve
/// the note language exactly as `Pipeline.processOne` did: under
/// `note_language = "auto"` the meeting's dominant DETECTED language is not
/// recoverable from the transcript text. Also carries `ownerSpeaker` (drive d,
/// #1793): the label the note owner has in the cached transcript when it is not
/// the configured `user_speaker` (channel-labelled speakers, #6353), so a
/// regenerate names the right side. Written only when there is something to
/// keep; removed on reprocessing otherwise, so a stale one never survives.
/// Notes processed before this existed have none (regenerate then falls back to
/// the configured/sidecar spoken language).
public struct TranscriptMeta: Codable, Equatable {
    public var version: Int
    public var dominantLanguage: String?
    /// nil = the configured `user_speaker` stands.
    public var ownerSpeaker: String?
    /// The summary template of the last run (Vikunja #6667), additive: `TemplateRecord`.
    public var templateRequested: String?
    public var templateResolved: String?
    public var templateSource: String?
    /// When `processOne` wrote the record (seconds since 1970): the recording's own time as far as the hint
    /// cares, kept by a regenerate so re-running an old note does not make it look recent.
    public var templateAt: Double?
    enum CodingKeys: String, CodingKey {
        case version, dominantLanguage = "dominant_language", ownerSpeaker = "owner_speaker"
        case templateRequested = "template_requested", templateResolved = "template_resolved"
        case templateSource = "template_source", templateAt = "template_at"
    }

    public init(version: Int, dominantLanguage: String? = nil, ownerSpeaker: String? = nil,
                templateRequested: String? = nil, templateResolved: String? = nil, templateSource: String? = nil,
                templateAt: Double? = nil) {
        self.templateAt = templateAt
        self.version = version; self.dominantLanguage = dominantLanguage; self.ownerSpeaker = ownerSpeaker
        self.templateRequested = templateRequested; self.templateResolved = templateResolved
        self.templateSource = templateSource
    }

    public static func url(workDir: URL, base: String) -> URL {
        workDir.appendingPathComponent("\(base).transcript.meta.json")
    }

    /// The file as written (version 1), whatever it holds; nil for a missing, corrupt or unknown-version one.
    static func loadRaw(workDir: URL, base: String) -> TranscriptMeta? {
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)),
              let meta = try? JSONDecoder().decode(TranscriptMeta.self, from: data),
              meta.version == 1 else { return nil }
        return TranscriptMeta(
            version: 1,
            dominantLanguage: meta.dominantLanguage.flatMap { $0.isEmpty ? nil : $0 },
            ownerSpeaker: meta.ownerSpeaker.flatMap { $0.isEmpty ? nil : $0 },
            templateRequested: meta.templateRequested.flatMap { $0.isEmpty ? nil : $0 },
            templateResolved: meta.templateResolved.flatMap { $0.isEmpty ? nil : $0 },
            templateSource: meta.templateSource.flatMap { $0.isEmpty ? nil : $0 },
            templateAt: meta.templateAt)
    }

    /// nil for a missing, corrupt, unknown-version or empty file (no language and no owner). The template
    /// record is not part of this answer (`TemplateRecord.load`): its callers want the language and the owner.
    public static func load(workDir: URL, base: String) -> TranscriptMeta? {
        guard let meta = loadRaw(workDir: workDir, base: base),
              meta.dominantLanguage != nil || meta.ownerSpeaker != nil else { return nil }
        return TranscriptMeta(version: 1, dominantLanguage: meta.dominantLanguage, ownerSpeaker: meta.ownerSpeaker)
    }

    /// The stored dominant language as a note should use it now (Regenerate): a meta written before the owner's
    /// "Languages I speak" rule, or before the list was set, may name a language outside the list ("nn" for
    /// accented English); the transcript was made in one of the listed ones, so English stands in. An empty list
    /// or a stored code inside the list is returned unchanged.
    public static func effectiveLanguage(_ stored: String?, spokenLanguages: [String]) -> String? {
        guard let stored, !stored.isEmpty else { return stored }
        let spoken = EngineRouter.normalisedSpokenLanguages(spokenLanguages)
        return spoken.isEmpty || spoken.contains(stored.lowercased()) ? stored : "en"
    }

    /// Overwrite with `dominant` / `ownerSpeaker`, or remove the file when both are nil/empty. The template
    /// record starts over (a new run writes its own through `storeTemplate`). Never throws: a failure is
    /// printed and must not fail the recording.
    public static func store(dominant: String?, ownerSpeaker: String? = nil, workDir: URL, base: String) {
        write(TranscriptMeta(version: 1, dominantLanguage: dominant.flatMap { $0.isEmpty ? nil : $0 },
                             ownerSpeaker: ownerSpeaker.flatMap { $0.isEmpty ? nil : $0 }),
              workDir: workDir, base: base)
    }

    /// Set (or, with nil, clear) the template record and keep everything else in the file. The file is
    /// removed when nothing is left in it. `at` stamps a new run (`processOne`); without it the earlier stamp
    /// stays. `onlyIfPresent` (a regenerate) never creates the file: a variant, or a note whose work files
    /// were cleared, gets no record of its own.
    public static func storeTemplate(_ record: TemplateRecord?, workDir: URL, base: String,
                                     at: Date? = nil, onlyIfPresent: Bool = false) {
        let existing = loadRaw(workDir: workDir, base: base)
        if onlyIfPresent, existing == nil { return }
        var meta = existing ?? TranscriptMeta(version: 1)
        meta.templateRequested = record?.requested
        meta.templateResolved = record?.resolved
        meta.templateSource = record?.source
        if record == nil { meta.templateAt = nil } else if let at { meta.templateAt = at.timeIntervalSince1970 }
        write(meta, workDir: workDir, base: base)
    }

    private static func write(_ meta: TranscriptMeta, workDir: URL, base: String) {
        let url = url(workDir: workDir, base: base)
        guard meta.dominantLanguage != nil || meta.ownerSpeaker != nil || meta.templateRequested != nil
                || meta.templateResolved != nil || meta.templateSource != nil || meta.templateAt != nil else {
            try? FileManager.default.removeItem(at: url); return
        }
        do {
            try JSONEncoder().encode(meta).write(to: url, options: .atomic)
        } catch {
            print("[Distavo] could not save transcript metadata for \(base): \(error.localizedDescription)")
        }
    }
}

/// Which summary template a recording's note used (Vikunja #6667), kept in the `.transcript.meta.json`
/// sidecar so no new per-recording file exists: `requested` is the id that was asked for ("auto", a bundled
/// id, "none"; nil when nothing named one), `resolved` the template that was applied (after Auto picked one;
/// nil = no template) and `source` the level that named it (recording, folder, settings). Ids only, no text.
public struct TemplateRecord: Equatable, Sendable {
    public let requested: String?
    public let resolved: String?
    public let source: String?

    public init(requested: String?, resolved: String?, source: String?) {
        self.requested = requested; self.resolved = resolved; self.source = source
    }

    /// nil when no template was named by anything (the neutral layout of a config with nothing chosen is not a
    /// choice): such a run leaves no record, so with nothing named no file is written.
    public init?(_ r: SummaryTemplateCatalog.Resolution) {
        guard r.requestedID != nil else { return nil }
        self.init(requested: r.requestedID, resolved: r.template?.id, source: r.source.rawValue)
    }

    /// The newest `limit` recordings that have a record, newest first, as the Settings hint reads them. Work is
    /// bounded: the files are stat-sorted by modification time, only the newest `max(3 x limit, 60)` are read,
    /// and those are ordered by the time `processOne` stamped (`template_at`; the file's own time when there is
    /// none), so a regenerate does not promote an old note. Variant runs (`<base>@...`) are not recordings.
    /// Reads small JSON files only: call it off the main actor.
    public static func recentUses(workDir: URL, limit: Int = 20) -> [StopSheetTemplate.UsedRecording] {
        let suffix = ".transcript.meta.json"
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: workDir.path)) ?? [])
            .filter { $0.hasSuffix(suffix) && !$0.contains("@") }
        let statted: [(base: String, date: Date)] = names.map { name in
            let date = (try? fm.attributesOfItem(atPath: workDir.appendingPathComponent(name).path)[.modificationDate]) as? Date
            return (String(name.dropLast(suffix.count)), date ?? .distantPast)
        }.sorted { $0.date > $1.date }
        var found: [(date: Date, base: String, record: TemplateRecord)] = []
        for item in statted.prefix(max(limit * 3, 60)) {
            guard let meta = TranscriptMeta.loadRaw(workDir: workDir, base: item.base),
                  meta.templateResolved != nil else { continue }
            let record = TemplateRecord(requested: meta.templateRequested, resolved: meta.templateResolved,
                                        source: meta.templateSource)
            found.append((meta.templateAt.map { Date(timeIntervalSince1970: $0) } ?? item.date, item.base, record))
        }
        return found.sorted { $0.date > $1.date }.prefix(max(limit, 0)).map { f in
            let who = SpeakerHints.load(workDir: workDir, base: f.base)?.participants ?? ""
            return .init(templateID: f.record.resolved ?? "", participants: who,
                         requestedID: f.record.requested, source: f.record.source ?? "settings")
        }
    }

    public static func load(workDir: URL, base: String) -> TemplateRecord? {
        guard let m = TranscriptMeta.loadRaw(workDir: workDir, base: base),
              m.templateRequested != nil || m.templateResolved != nil else { return nil }
        return TemplateRecord(requested: m.templateRequested, resolved: m.templateResolved, source: m.templateSource)
    }
}

extension Pipeline {
    /// The note language for one run — shared by `processOne` and `regenerate`
    /// so they cannot drift. A per-recording sidecar beats
    /// `summarise.note_language`; "auto" uses the dominant detected language,
    /// falling back to the fixed spoken language (the sidecar's code only counts
    /// when the configured transcribe language is automatic).
    static func resolveNoteLanguage(config: Config, workDir: URL, base: String,
                                    dominantCode: String?) -> String? {
        let sidecar = LanguageOverride.load(workDir: workDir, base: LanguageOverride.sourceBase(from: base))
        let spoken = EmbeddedModelCatalog.isAutomatic(config.transcribe.language)
            ? (sidecar.flatMap { $0.code.isEmpty ? nil : $0.code } ?? config.transcribe.language)
            : config.transcribe.language
        return NoteLanguage.resolve(setting: config.summarise.noteLanguage,
                                    perRecording: sidecar?.noteLanguage,
                                    detected: dominantCode ?? spoken)
    }
}
