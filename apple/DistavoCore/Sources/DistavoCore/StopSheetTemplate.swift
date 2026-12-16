import Foundation

/// The "Note template" row of the sheet shown when a recording stops (Vikunja #6667).
///
/// A stale `summarise.template = interview` from the job-search weeks produced candidate-shaped notes for
/// onboarding calls, because the sheet's first row ("Default from Settings") was preselected and nobody
/// looked at it. Rules, all pure so the AppKit sheet only renders them:
///
/// * **Auto is the first row.** The second row is still "Default from Settings (…)" (value nil) so a
///   deliberate fixed template stays one click away.
/// * **Preselection** is, in order: the last pick the owner made for this recordings subfolder (if it
///   still exists), the folder rule from `summarise.folder_templates`, otherwise Auto. A fixed global
///   Settings template is therefore not preselected (it is the stale-default trap); an untouched sheet
///   summarises with Auto, and the sheet always writes the preselected id, so the choice is in the sidecar.
/// * The pipeline logs the template it used (`StopSheetTemplate.logLine`).
/// * `hint` is the one-line Settings warning for a fixed template used 5+ times on recordings whose
///   participants text has no matching words.
public enum StopSheetTemplate {

    /// One popup row. `value == nil` means "no override: folder rule / Settings decide".
    public struct Choice: Equatable, Sendable {
        public let title: String
        public let value: String?
    }

    /// Rows in popup order: Auto, the Settings default, "No template", the bundled templates, Custom (if usable).
    public static func choices(config: Config, folder: String = "") -> [Choice] {
        var rows: [Choice] = [
            Choice(title: "Auto (from the participants)", value: SummaryTemplateCatalog.autoID),
            Choice(title: SettingsDefaults.templateLabel(config, folder: folder), value: nil),
            Choice(title: "No template", value: SummaryTemplateCatalog.noneID),
        ]
        rows += SummaryTemplateCatalog.bundledTemplates.map { Choice(title: $0.name, value: $0.id) }
        if SummaryTemplateCatalog.customTemplate(config: config) != nil {
            rows.append(Choice(title: "Custom", value: SummaryTemplateCatalog.customID))
        }
        return rows
    }

    /// The row index to preselect. `lastPicks` maps a normalised folder key to the last id picked there.
    public static func preselectedIndex(config: Config, folder: String, lastPicks: [String: String]) -> Int {
        let rows = choices(config: config, folder: folder)
        func index(of id: String?) -> Int? {
            guard let id = id?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !id.isEmpty else { return nil }
            return rows.firstIndex { $0.value == id }
        }
        // The root has no key: the recorder always writes there, so a root pick would be one global,
        // sticky choice (the stale-default trap again). Only a named subfolder remembers.
        let key = folderKey(folder)
        if !key.isEmpty, let i = index(of: lastPicks[key]) { return i }
        if let i = index(of: SummaryTemplateCatalog.folderTemplateID(folder: folder, map: config.summarise.folderTemplates)) {
            return i
        }
        return 0   // Auto
    }

    /// The id the sheet writes to the sidecar for the selected row: the row's own id, or - for the
    /// "Default from Settings" row - nil (nothing is saved, Settings decide as before).
    public static func valueToSave(choices: [Choice], selectedIndex: Int) -> String? {
        guard choices.indices.contains(selectedIndex) else { return nil }
        return choices[selectedIndex].value
    }

    /// `valueToSave` for a config with `summarise.untouched_sheet_auto` on: there a recording with no saved
    /// template follows Auto, so a deliberate "Default from Settings" pick must write the Settings template
    /// itself or it would be turned into Auto. A folder rule needs nothing (it wins over Settings anyway),
    /// and a Settings value the key does not replace (none, auto, custom, empty, or a template Auto has no words for) needs nothing, so nothing is saved.
    public static func valueToSave(choices: [Choice], selectedIndex: Int, config: Config, folder: String = "") -> String? {
        let plain = valueToSave(choices: choices, selectedIndex: selectedIndex)
        guard plain == nil, choices.indices.contains(selectedIndex), config.summarise.untouchedSheetAuto,
              SummaryTemplateCatalog.folderTemplateID(folder: folder, map: config.summarise.folderTemplates) == nil,
              SummaryTemplateCatalog.autoReplaces(config.summarise.template) else { return plain }
        return config.summarise.template.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// True when the selected row is "Default from Settings" (no id of its own): a deliberate choice that the
    /// sidecar records (`LanguageOverride.settingsRow`) when the key is off and so nothing else is saved for it.
    public static func isSettingsRow(choices: [Choice], selectedIndex: Int) -> Bool {
        choices.indices.contains(selectedIndex) && choices[selectedIndex].value == nil
    }

    // MARK: Remembering the last pick per folder

    /// Lower-cased "/"-joined folder; "" (the recordings root) is its own key.
    public static func folderKey(_ folder: String) -> String {
        folder.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// `picks` with `id` remembered for `folder`. A nil id (the Settings row) forgets the folder's pick.
    public static func remembering(_ id: String?, folder: String, in picks: [String: String]) -> [String: String] {
        var out = picks
        let key = folderKey(folder)
        guard !key.isEmpty else { return out }
        if let id, !id.isEmpty { out[key] = id.lowercased() } else { out.removeValue(forKey: key) }
        return out
    }

    // MARK: Settings hint

    /// How many recordings a fixed template must have been used for before the hint can show.
    public static let hintThreshold = 5

    /// A recording as far as the hint cares: the template its note used, what was asked for, which level named
    /// it (`TemplateRecord`) and the participants text (only ever read, never shown).
    public struct UsedRecording: Equatable, Sendable {
        public let templateID: String
        public let participants: String
        public let requestedID: String
        public let source: String
        public init(templateID: String, participants: String, requestedID: String? = nil, source: String = "settings") {
            self.templateID = templateID; self.participants = participants
            self.requestedID = requestedID ?? templateID; self.source = source
        }
    }

    /// One line for Settings, or nil. Shows only while `summarise.untouched_sheet_auto` is off, when
    /// `summarise.template` is a fixed bundled template that Auto has words for, and at least `hintThreshold`
    /// of the `recent` recordings were given exactly that template BY SETTINGS (not by a pick, the sheet's
    /// "Default from Settings" row or a folder rule, not by Auto) and have a participants text with none of its words. Count and template name only.
    public static func hint(config: Config, recent: [UsedRecording]) -> String? {
        let fixed = config.summarise.template.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !config.summarise.untouchedSheetAuto,
              !fixed.isEmpty, fixed != SummaryTemplateCatalog.autoID, fixed != SummaryTemplateCatalog.noneID,
              TemplateAutoPick.hasRules(for: fixed),
              let template = SummaryTemplateCatalog.template(id: fixed, config: config) else { return nil }
        // A recording with no participants text says nothing about the meeting: it is not evidence either way.
        let used = recent.filter {
            $0.templateID.lowercased() == fixed && $0.requestedID.lowercased() == fixed && $0.source == "settings"
                && !$0.participants.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard used.count >= hintThreshold else { return nil }
        guard !used.contains(where: { TemplateAutoPick.mentions(id: fixed, in: $0.participants) }) else { return nil }
        return "\"\(template.name)\" (the Note template above) was used for \(used.count) recent recordings whose participants "
            + "do not mention anything like it. Switch on \"Use Auto for recordings with no template chosen\", or set the Note template to Auto."
    }

    // MARK: Log line

    /// "Summary template for <base>: Project meeting (auto, matched project, deployment)" - no content, only names.
    public static func logLine(base: String, template: SummaryTemplate?, autoNote: String?) -> String {
        let name = template?.name ?? "standard notes"
        var line = "Summary template for \(base): \(name)"
        if let note = autoNote, let open = note.range(of: "(") { line += " " + note[open.lowerBound...] }
        return line
    }
}
