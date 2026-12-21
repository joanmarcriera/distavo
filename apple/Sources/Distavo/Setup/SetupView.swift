import SwiftUI
import DistavoCore

/// The setup journey (docs/setup-journey.md): one checklist screen, then one screen saying what changed. Every text
/// is the catalogue's plain text shown with `Text(verbatim:)`. Return = Continue / Done, Esc = Skip All.
struct SetupView: View {
    @ObservedObject var model: SetupModel

    var body: some View {
        VStack(spacing: 0) {
            switch model.screen {
            case .choose: choose
            case .done: done
            }
        }
        .padding(24)
        .frame(width: SetupWindowController.contentSize.width, height: SetupWindowController.contentSize.height)
        .background {
            Button("") { model.onDone() }.keyboardShortcut(.cancelAction).opacity(0)
                .accessibilityHidden(true)
        }
    }

    // MARK: Choose

    private var choose: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "checklist.checked")
                    .font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(verbatim: model.firstRun ? "Set up Distavo" : "Set Up Distavo")
                    .font(.title2.bold())
            }
            Text(verbatim: model.firstRun
                 ? "Distavo works without any of these. Nothing is switched on until you tick it and press Continue; anything already on stays ticked. Pick a starting point or tick pieces. You can change every one later in Settings or from Help > Set Up Distavo\u{2026}."
                 : "What is already on is ticked. Continue switches on what you tick and switches off only what you untick; everything else stays as it is.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            presetRow
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(model.pieces) { piece in row(piece) }
                }
                .padding(.vertical, 4)
                .padding(.trailing, 12)
            }
            .scrollIndicators(.visible)
            .overlay(alignment: .top) { Divider() }
            .overlay(alignment: .bottom) { Divider() }
            HStack {
                Button("Skip All") { model.onDone() }
                    .accessibilityHint("Closes this window and changes nothing")
                Spacer()
                Button("Continue") { model.continueTapped() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    /// Four starting points. A preset only ticks the boxes below; nothing is applied until Continue.
    private var presetRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(model.presets) { preset in
                    let selected = model.selectedPreset == preset.id
                    Button { model.pick(preset.id) } label: {
                        VStack(spacing: 2) {
                            Text(verbatim: preset.title).font(.callout.weight(selected ? .bold : .regular))
                            Text(verbatim: preset.id == model.recommendedPreset ? "Recommended" : " ")
                                .font(.caption2).foregroundStyle(Color.accentColor)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08)))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 2 : 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: preset.title + (preset.id == model.recommendedPreset ? ", recommended" : "")))
                    .accessibilityHint(Text(verbatim: preset.whoFor))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text(verbatim: model.presets.first { $0.id == model.selectedPreset }.map(\.whoFor) ?? (model.choices.chosen.isEmpty ? "Nothing is ticked yet." : "Your own selection of pieces."))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: model.recommendationReason + (model.firstRun ? "." : ". Picking one only adds ticks; nothing that is on is switched off."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ piece: SetupPiece) -> some View {
        let binding = Binding(get: { model.isChosen(piece.id) }, set: { model.setChosen(piece.id, $0) })
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: binding) {
                Text(verbatim: piece.title).font(.headline)
            }
            .toggleStyle(.checkbox)
            .disabled(!piece.canRunHere)
            .accessibilityLabel(Text(verbatim: piece.title))
            .accessibilityHint(Text(verbatim: piece.canRunHere ? piece.what + " " + piece.cost : (piece.unavailableReason ?? "")))
            Text(verbatim: piece.what).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 20)
            if let reason = piece.unavailableReason, !piece.canRunHere {
                Text(verbatim: reason).font(.caption).foregroundStyle(.orange)
                    .padding(.leading, 20)
            } else {
                Text(verbatim: piece.cost).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 20)
            }
            if model.isChosen(piece.id) && piece.canRunHere { extras(piece).padding(.leading, 20).padding(.top, 2) }
        }
    }

    @ViewBuilder private func extras(_ piece: SetupPiece) -> some View {
        switch piece.id {
        case .calendar: calendarExtra(piece)
        case .obsidian: vaultExtra
        default: EmptyView()
        }
    }

    @ViewBuilder private func calendarExtra(_ piece: SetupPiece) -> some View {
        HStack {
            switch model.calendarAccess {
            case .granted:
                Label("Calendar access allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .notDetermined:
                Button(piece.permissionButton ?? "Allow calendar access\u{2026}") { model.allowCalendarAccess() }
                Text(verbatim: "macOS asks only when you press this.").font(.caption).foregroundStyle(.secondary)
            case .denied, .restricted:
                Text(verbatim: model.calendarAccess == .denied ? "Calendar access is off in macOS." : "Calendar access is restricted on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Open System Settings\u{2026}") { model.openCalendarPrivacySettings() }
            }
        }
    }

    @ViewBuilder private var vaultExtra: some View {
        HStack {
            Text(verbatim: model.choices.vaultFolder.isEmpty ? "No folder chosen yet" : model.choices.vaultFolder)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button("Choose Folder\u{2026}") { model.chooseVaultFolder() }
        }
        if let problem = model.folderProblem {
            Text(verbatim: "This folder cannot be used: \(problem).").font(.caption).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Done

    private var done: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 34)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(verbatim: model.summary.isEmpty ? "Nothing was changed" : "All set").font(.title2.bold())
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if model.summary.isEmpty {
                        Text(verbatim: "Distavo is set up as it was. Every one of these is in Settings, and Help > Set Up Distavo\u{2026} opens this checklist again.")
                    }
                    ForEach(model.summary.switchedOn) { line($0, "Switched on", $0.settingsPlace) }
                    ForEach(model.summary.switchedOff) { line($0, "Switched off", "Switch it on again in \($0.settingsPlace).") }
                    ForEach(model.summary.waitingForFolder) {
                        line($0, "Still off: no folder chosen", "Choose a folder in \($0.settingsPlace), or press Back here.")
                    }
                    if model.summary.switchedOn.contains(where: { $0.permissionButton != nil }), model.calendarAccess != .granted {
                        Text(verbatim: "Calendar titles work once you allow calendar access: press Back and then Allow calendar access\u{2026}, or use the Calendar section in Settings > Notes.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Back") { model.back() }
                Button("Open Settings\u{2026}") { model.openSettings() }
                Spacer()
                Button("Done") { model.onDone() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func line(_ piece: SetupPiece, _ status: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: "\(piece.title): \(status)").font(.headline)
            Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
