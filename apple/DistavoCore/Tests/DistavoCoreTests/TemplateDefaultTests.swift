import XCTest
@testable import DistavoCore

/// Vikunja #6667, the rest (2026-12-06): `summarise.untouched_sheet_auto`, the per-recording template record
/// and the Settings hint. A recording with no per-recording pick (Skip, the question switched off, a dropped
/// file, "Ask Me Later") used the fixed global Settings template; with the key on it is picked by Auto instead.
final class TemplateDefaultTests: XCTestCase {

    private func config(_ edit: (inout Config) -> Void = { _ in }) -> Config { var c = Config(); edit(&c); return c }
    private let anna = "Anna (Acme), Bernat from the platform team; onboarding project kickoff"

    // MARK: the key

    func testTheKeyIsOffOnDecodeAndOnForFreshInstalls() throws {
        XCTAssertFalse(Config().summarise.untouchedSheetAuto)
        let old = try JSONDecoder().decode(Config.self, from: Data(#"{"summarise":{"template":"interview"}}"#.utf8))
        XCTAssertFalse(old.summarise.untouchedSheetAuto)
        XCTAssertTrue(Config.recommendedForThisMac().summarise.untouchedSheetAuto)
        let on = try JSONDecoder().decode(Config.self, from: Data(#"{"summarise":{"untouched_sheet_auto":true}}"#.utf8))
        XCTAssertTrue(on.summarise.untouchedSheetAuto)
        let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(on))
        XCTAssertTrue(again.summarise.untouchedSheetAuto)
        let wrongType = try JSONDecoder().decode(Config.self, from: Data(#"{"summarise":{"untouched_sheet_auto":"yes"}}"#.utf8))
        XCTAssertFalse(wrongType.summarise.untouchedSheetAuto)
    }

    // MARK: resolution

    func testKeyOffAFixedSettingsTemplateStillDecides() {
        let c = config { $0.summarise.template = "interview" }
        let r = SummaryTemplateCatalog.resolution(config: c, participants: anna, transcript: "")
        XCTAssertEqual(r.template?.id, "interview")
        XCTAssertEqual(r.requestedID, "interview")
        XCTAssertEqual(r.source, .settings)
        XCTAssertNil(r.note)
    }

    func testKeyOnAnUnpickedRecordingIsSummarisedWithAuto() {
        let c = config { $0.summarise.template = "interview"; $0.summarise.untouchedSheetAuto = true }
        let r = SummaryTemplateCatalog.resolution(config: c, participants: anna, transcript: "")
        XCTAssertEqual(r.template?.id, "project_meeting", "the onboarding call is no longer an interview")
        XCTAssertEqual(r.requestedID, "auto")
        XCTAssertEqual(r.source, .settings)
        XCTAssertNotNil(r.note)
        // Auto finds nothing: the same as an untouched stop sheet, which is plain `auto` with no match. Not the
        // stale Interview template: Auto knows interview words and there were none (#6667).
        let none = SummaryTemplateCatalog.resolution(config: c, participants: "Anna", transcript: "")
        let untouchedSheet = SummaryTemplateCatalog.resolution(config: config(), sidecarID: "auto", participants: "Anna", transcript: "")
        XCTAssertNil(none.template)
        XCTAssertEqual(none.template?.id, untouchedSheet.template?.id)
        XCTAssertEqual(none.note, untouchedSheet.note)
        XCTAssertEqual(none.requestedID, "auto")
        // With the neutral layout on, that is the neutral layout, exactly as for the sheet.
        var neutral = c
        neutral.summarise.neutralDefault = true
        XCTAssertEqual(SummaryTemplateCatalog.resolution(config: neutral, participants: "Anna").template?.id,
                       SummaryTemplateCatalog.resolution(config: neutral, sidecarID: "auto", participants: "Anna").template?.id)
    }

    func testKeyOnKeepsASettingsTemplateAutoCanNeverPick() {
        for id in ["uk_contracting", "interview_debrief", "sales_call_log", "playback"] {
            XCTAssertFalse(TemplateAutoPick.hasRules(for: id), id)
            let c = config { $0.summarise.template = id; $0.summarise.untouchedSheetAuto = true }
            let r = SummaryTemplateCatalog.resolution(config: c, participants: anna)
            XCTAssertEqual(r.template?.id, id, id)
            XCTAssertEqual(r.requestedID, id, id)
            // ...and the sheet's Settings row saves nothing for it, in step with the pipeline.
            XCTAssertNil(StopSheetTemplate.valueToSave(choices: StopSheetTemplate.choices(config: c), selectedIndex: 1, config: c), id)
        }
    }

    func testTheSheetRowAndThePipelineAgreeOnWhatTheKeyReplaces() {
        for t in SummaryTemplateCatalog.bundledTemplates.map(\.id) {
            let c = config { $0.summarise.template = t; $0.summarise.untouchedSheetAuto = true }
            let saved = StopSheetTemplate.valueToSave(choices: StopSheetTemplate.choices(config: c), selectedIndex: 1, config: c)
            XCTAssertEqual(saved != nil, SummaryTemplateCatalog.autoReplaces(t), t)
            XCTAssertEqual(SummaryTemplateCatalog.resolution(config: c, participants: "Anna").requestedID == "auto",
                           SummaryTemplateCatalog.autoReplaces(t), t)
        }
    }

    func testADeliberateSettingsRowPickIsNeverReplaced() {
        let c = config { $0.summarise.template = "interview"; $0.summarise.untouchedSheetAuto = true }
        let r = SummaryTemplateCatalog.resolution(config: c, participants: anna, settingsRowPicked: true)
        XCTAssertEqual(r.template?.id, "interview")
        XCTAssertEqual(r.source, .settingsPick)
    }

    func testTheSettingsRowFlagIsAdditiveInTheLanguageSidecar() throws {
        let work = TestTemp.root.appendingPathComponent("distavo-lang-\(UUID().uuidString)")
        // Nothing else clicked: the file holds the flag only, loads as "no sidecar", and is found by its own reader.
        try LanguageOverride(settingsRow: true).save(workDir: work, base: "a")
        XCTAssertNil(LanguageOverride.load(workDir: work, base: "a"))
        XCTAssertTrue(LanguageOverride.pickedSettingsRow(workDir: work, base: "a"))
        XCTAssertFalse(LanguageOverride.pickedSettingsRow(workDir: work, base: "missing"))
        // Without the flag the bytes are what they were before the key existed.
        try LanguageOverride(code: "ca", noteLanguage: "en", template: "standup").save(workDir: work, base: "b")
        let raw = try String(contentsOf: LanguageOverride.url(workDir: work, base: "b"), encoding: .utf8)
        XCTAssertFalse(raw.contains("settings_row"), raw)
        // A late answer keeps it.
        let merged = LateAnswer.merged(existing: LanguageOverride(code: "ca", settingsRow: true), answer: LanguageOverride(noteLanguage: "en"))
        XCTAssertEqual(merged.settingsRow, true)
    }

    func testTheSheetOnlyFlagsTheSettingsRow() {
        let c = config { $0.summarise.template = "interview" }
        let rows = StopSheetTemplate.choices(config: c)
        XCTAssertTrue(StopSheetTemplate.isSettingsRow(choices: rows, selectedIndex: 1))
        XCTAssertFalse(StopSheetTemplate.isSettingsRow(choices: rows, selectedIndex: 0))
        XCTAssertFalse(StopSheetTemplate.isSettingsRow(choices: rows, selectedIndex: 99))
    }

    func testHintIgnoresRecordsWithoutParticipantsAndSettingsRowPicks() {
        let c = config { $0.summarise.template = "interview" }
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, who: "  ")), "no participants text, no evidence")
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, source: "settings_pick")))
        XCTAssertNotNil(StopSheetTemplate.hint(config: c, recent: used(5) + used(9, who: "")))
    }

    func testRecentUsesOrdersByTheRunStampNotTheFileTime() throws {
        let work = TestTemp.root.appendingPathComponent("distavo-uses-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let rec = TemplateRecord(requested: "interview", resolved: "interview", source: "settings")
        func add(_ base: String, ranDaysAgo: Double, fileMinutesAgo: Double) throws {
            TranscriptMeta.storeTemplate(rec, workDir: work, base: base, at: Date(timeIntervalSinceNow: -ranDaysAgo * 86_400))
            try SpeakerHints(participants: base).save(workDir: work, base: base)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -fileMinutesAgo * 60)],
                                                  ofItemAtPath: TranscriptMeta.url(workDir: work, base: base).path)
        }
        try add("old-regenerated", ranDaysAgo: 30, fileMinutesAgo: 1)   // regenerated just now: its file is the newest
        try add("recent", ranDaysAgo: 1, fileMinutesAgo: 600)
        XCTAssertEqual(TemplateRecord.recentUses(workDir: work, limit: 1).map(\.participants), ["recent"])
        // The stamp survives a regenerate's rewrite (no `at`).
        TranscriptMeta.storeTemplate(rec, workDir: work, base: "old-regenerated")
        XCTAssertNotNil(TranscriptMeta.loadRaw(workDir: work, base: "old-regenerated")?.templateAt)
    }


    func testKeyOnAnExplicitPickAndAFolderRuleStillWin() {
        let c = config {
            $0.summarise.template = "interview"; $0.summarise.untouchedSheetAuto = true
            $0.summarise.folderTemplates = ["Clients": "consultancy"]
        }
        let picked = SummaryTemplateCatalog.resolution(config: c, sidecarID: "standup", participants: anna)
        XCTAssertEqual(picked.template?.id, "standup")
        XCTAssertEqual(picked.source, .recording)
        let folder = SummaryTemplateCatalog.resolution(config: c, folder: "Clients", participants: anna)
        XCTAssertEqual(folder.template?.id, "consultancy")
        XCTAssertEqual(folder.source, .folder)
        // The sheet's own Auto, written by an untouched sheet, is just a pick.
        XCTAssertEqual(SummaryTemplateCatalog.resolution(config: c, sidecarID: "auto", participants: anna).source, .recording)
    }

    func testKeyOnLeavesNoneAutoCustomEmptyAndUnknownAlone() {
        for t in ["", "none", "auto", "custom", "bogus"] {
            let off = config { $0.summarise.template = t; $0.summarise.customTemplate = "## A" }
            var on = off
            on.summarise.untouchedSheetAuto = true
            let a = SummaryTemplateCatalog.resolution(config: off, participants: anna)
            let b = SummaryTemplateCatalog.resolution(config: on, participants: anna)
            XCTAssertEqual(a.template?.id, b.template?.id, t)
            XCTAssertEqual(a.requestedID, b.requestedID, t)
        }
    }

    func testResolveKeepsItsShape() {
        let c = config { $0.summarise.template = "interview" }
        XCTAssertEqual(SummaryTemplateCatalog.resolve(config: c)?.id, "interview")
        XCTAssertEqual(SummaryTemplateCatalog.resolveWithReason(config: c).template?.id, "interview")
        var on = c
        on.summarise.untouchedSheetAuto = true
        XCTAssertEqual(SummaryTemplateCatalog.resolve(config: on, participants: anna)?.id, "project_meeting")
    }

    // MARK: the sheet's "Default from Settings" row

    func testAnExplicitSettingsRowPickWritesTheTemplateWhileTheKeyIsOn() {
        var c = config { $0.summarise.template = "interview" }
        let rows = StopSheetTemplate.choices(config: c)
        // Key off: unchanged, nothing is saved for the row.
        XCTAssertNil(StopSheetTemplate.valueToSave(choices: rows, selectedIndex: 1, config: c))
        c.summarise.untouchedSheetAuto = true
        XCTAssertEqual(StopSheetTemplate.valueToSave(choices: rows, selectedIndex: 1, config: c), "interview",
                       "a deliberate Settings pick must survive the key")
        // Other rows are their own id; a Settings row whose template is none/auto/custom/empty saves nothing.
        XCTAssertEqual(StopSheetTemplate.valueToSave(choices: rows, selectedIndex: 0, config: c), "auto")
        for t in ["", "none", "auto", "custom"] {
            c.summarise.template = t
            XCTAssertNil(StopSheetTemplate.valueToSave(choices: StopSheetTemplate.choices(config: c), selectedIndex: 1, config: c), t)
        }
        // In a folder with a rule the row stands for the rule, which wins in the pipeline: nothing to save.
        c.summarise.template = "interview"
        c.summarise.folderTemplates = ["Clients": "standup"]
        XCTAssertNil(StopSheetTemplate.valueToSave(
            choices: StopSheetTemplate.choices(config: c, folder: "Clients"), selectedIndex: 1, config: c, folder: "Clients"))
    }

    // MARK: the Settings hint

    private typealias Used = StopSheetTemplate.UsedRecording
    private func used(_ n: Int, resolved: String = "interview", requested: String? = nil, source: String = "settings",
                      who: String = "Anna, Bernat from the platform team") -> [Used] {
        Array(repeating: Used(templateID: resolved, participants: who, requestedID: requested ?? resolved, source: source), count: n)
    }

    func testHintNeedsFiveSettingsUsesWithoutAnyWordOfTheTemplate() throws {
        let c = config { $0.summarise.template = "interview" }
        let h = try XCTUnwrap(StopSheetTemplate.hint(config: c, recent: used(5)))
        XCTAssertTrue(h.contains("Interview") && h.contains("5"), h)
        XCTAssertTrue(h.contains("Use Auto for recordings with no template chosen"), "names the switch that fixes it")
        XCTAssertFalse(h.contains("Anna") || h.contains("Bernat"), "never the participants text")
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(4)))
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: []), "no records, no hint")
    }

    func testHintIsAPresenceTestNotAPick() {
        let c = config { $0.summarise.template = "interview" }
        // "interviewer" and "project" together: Auto would pick neither cleanly, but an interview word is there.
        let recent = used(4) + used(1, who: "Anna (interviewer) about the project and the team")
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: recent))
        XCTAssertTrue(TemplateAutoPick.mentions(id: "interview", in: "the recruiter, Sam"))
        XCTAssertFalse(TemplateAutoPick.mentions(id: "interview", in: "Anna, Bernat"))
        XCTAssertFalse(TemplateAutoPick.mentions(id: "interview", in: "a vcr and a cvs-like thing"), "whole words only")
    }

    func testHintCountsOnlyWhatSettingsDecided() {
        let c = config { $0.summarise.template = "interview" }
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, source: "recording")), "a pick on the sheet was deliberate")
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, source: "folder")))
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, resolved: "interview", requested: "auto")),
                     "an interview that Auto picked is not stale")
        XCTAssertNil(StopSheetTemplate.hint(config: c, recent: used(9, resolved: "standup", requested: "standup")))
    }

    func testNoHintForATemplateAutoCouldNeverPickOrWhenTheKeyIsOn() {
        // uk_contracting has no Auto rule: nobody is nagged for using it on purpose.
        XCTAssertFalse(TemplateAutoPick.hasRules(for: "uk_contracting"))
        XCTAssertTrue(TemplateAutoPick.hasRules(for: "interview"))
        let rule = config { $0.summarise.template = "uk_contracting" }
        XCTAssertNil(StopSheetTemplate.hint(config: rule, recent: used(9, resolved: "uk_contracting")))
        // With the switch on, Settings no longer decides for an unpicked recording: nothing to suggest.
        let on = config { $0.summarise.template = "interview"; $0.summarise.untouchedSheetAuto = true }
        XCTAssertNil(StopSheetTemplate.hint(config: on, recent: used(9)))
        for t in ["", "auto", "none", "custom", "bogus"] {
            XCTAssertNil(StopSheetTemplate.hint(config: config { $0.summarise.template = t },
                                                recent: used(9, resolved: t)), t)
        }
    }

    // MARK: reading the records

    func testRecentUsesReadsRecordsNewestFirstAndSkipsVariants() throws {
        let work = TestTemp.root.appendingPathComponent("distavo-uses-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        func add(_ base: String, minutesAgo: Double, who: String?, record: TemplateRecord?) throws {
            TranscriptMeta.storeTemplate(record, workDir: work, base: base)
            if let who { try SpeakerHints(participants: who).save(workDir: work, base: base) }
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -minutesAgo * 60)],
                                                  ofItemAtPath: TranscriptMeta.url(workDir: work, base: base).path)
        }
        let rec = TemplateRecord(requested: "interview", resolved: "interview", source: "settings")
        try add("a", minutesAgo: 5, who: "Anna", record: rec)
        try add("b", minutesAgo: 1, who: nil, record: rec)
        try add("a@turbo", minutesAgo: 0, who: "Zed", record: rec)       // a variant run: not a recording
        try add("c", minutesAgo: 9, who: "Cleo", record: rec)
        // A meta file with a language only (no record) is not a use.
        TranscriptMeta.store(dominant: "ca", workDir: work, base: "d")
        let uses = TemplateRecord.recentUses(workDir: work, limit: 2)
        XCTAssertEqual(uses.map(\.participants), ["", "Anna"], "newest first, limit applied after skipping variants and empties")
        XCTAssertEqual(uses.first?.templateID, "interview")
        XCTAssertEqual(uses.first?.requestedID, "interview")
        XCTAssertEqual(uses.first?.source, "settings")
        XCTAssertEqual(TemplateRecord.recentUses(workDir: work, limit: 20).count, 3)
        XCTAssertEqual(TemplateRecord.recentUses(workDir: work.appendingPathComponent("missing"), limit: 5).count, 0)
    }
}
