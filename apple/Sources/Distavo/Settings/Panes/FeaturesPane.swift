import SwiftUI
import DistavoCore

/// Features: every optional feature in one list, grouped, with whether it is on, one plain sentence about it and a button
/// that goes to the real control (docs/features-overview.md). All text, the grouping, the filters and the one edit a switch
/// makes come from `FeatureCatalog` in DistavoCore; this view only draws them. A plain on/off is switched here in the same
/// Settings draft every other pane edits (so Save and Revert cover it); anything that needs a permission, a folder, a
/// download, a consent or a shortcut shows its state and a button to its section.
struct FeaturesPane: View {
    @ObservedObject var model: SettingsModel
    /// Goes to a pane and, when it has one, a section (`SettingsView.jump`).
    let jump: (SettingsPane, String?) -> Void

    @State private var query = ""
    @State private var filter = FeatureFilter.all
    /// What a new install would have, read once: it depends on this Mac, not on the draft.
    @State private var newInstall = Config.recommendedForThisMac()

    private var hardwareID: String? {
        #if EDITION_DIRECT
        MachineIdentity.hardwareID
        #else
        nil
        #endif
    }

    private var allRows: [FeatureRow] {
        FeatureCatalog.rows(config: model.draft, edition: WatcherController.tourEdition,
                            hasRecorder: MeetingCaptureController.isSupported,
                            freshInstall: newInstall, hardwareID: hardwareID)
    }

    var body: some View {
        let rows = allRows
        let shown = FeatureCatalog.filter(FeatureCatalog.apply(filter, to: rows), query: query)
        let counts = FeatureCatalog.counts(rows)

        Section {
            HStack {
                Text(counts.label).font(.headline)
                    .accessibilityLabel("\(counts.on) of \(counts.total) features are on")
                Spacer()
                if shown.count != rows.count {
                    Text("Showing \(shown.count)").font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("Search features", text: $query)
                .labelsHidden()
                .accessibilityLabel("Search features")
            Picker("Show", selection: $filter) {
                ForEach(FeatureFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SettingCaption("Almost everything here is off until you switch it on. A switch changes your settings like any other: press Save to apply it.")
        }

        if shown.isEmpty {
            Section {
                Text(rows.isEmpty ? "No optional features in this edition." : "No feature matches.")
                    .foregroundStyle(.secondary)
            }
        }
        ForEach(FeatureCatalog.grouped(shown), id: \.group) { section in
            Section(section.group.title) {
                ForEach(section.rows) { row in FeatureRowView(row: row, model: model, jump: jump) }
            }
        }
    }
}

/// One feature: the switch (or its state), the sentence, what it is waiting for, and the way to its real control.
private struct FeatureRowView: View {
    let row: FeatureRow
    @ObservedObject var model: SettingsModel
    let jump: (SettingsPane, String?) -> Void

    private var switchBinding: Binding<Bool> {
        Binding(get: { row.isOn },
                set: { model.draft = FeatureCatalog.setting(row.id, to: $0, in: model.draft) })
    }

    /// State is words as well as a symbol, never colour alone.
    private var stateText: String {
        guard row.isOn else { return "Off" }
        return row.detail.map { "On: \($0)" } ?? "On"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if row.canSwitch {
                    Toggle(row.title, isOn: switchBinding)
                        .disabled(!row.switchEnabled)
                        .accessibilityValue(stateText)
                } else {
                    Text(row.title)
                    Spacer()
                    Label(stateText, systemImage: row.isOn ? "checkmark.circle.fill" : "circle")
                        .font(.callout)
                        .foregroundStyle(row.isOn ? Color.primary : Color.secondary)
                        .accessibilityLabel("\(row.title): \(stateText)")
                }
            }
            Text(row.what)
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if row.canSwitch, let detail = row.detail, row.isOn {
                Text(detail.prefix(1).uppercased() + detail.dropFirst()).font(.caption).foregroundStyle(.secondary)
            }
            if let waiting = row.waitingFor {
                Text(row.isOn ? "Does nothing until \(waiting) is on." : "Needs \(waiting) to be on first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let why = row.noSwitchReason {
                Text(why).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if row.changedFromNewInstall {
                    Text("Differs from a new install").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Show in Settings") { jump(row.pane, row.anchor) }
                    .buttonStyle(.borderless).foregroundStyle(.tint)
                    .help(row.settingsPlace)
                    .accessibilityLabel("Show \(row.title) in Settings")
                    .accessibilityHint(row.settingsPlace)
            }
        }
        .padding(.vertical, 2)
    }
}
