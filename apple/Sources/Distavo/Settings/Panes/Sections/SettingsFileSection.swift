import SwiftUI
import UniformTypeIdentifiers
import DistavoCore

/// General pane, "Settings file" section: a safety net and a way to move the settings. Export writes the saved
/// settings to a file you pick; Import and "Restore an Earlier Version" show every difference BEFORE anything is
/// applied; "Restore Defaults" starts again with the settings of a new install (folders and your name kept). Every
/// change to the file keeps the previous version in `config-backups` (`ConfigBackups`, newest 20). All rules live in
/// DistavoCore (`ConfigTransfer.swift`): this view lists, asks and applies. Sheets and file panels only, never a modal
/// alert: a modal would stop the recorder's once-a-second tick. Import, Restore and Restore Defaults are off while a
/// recording runs, a recording is processed, or the draft has unsaved edits (they would write the old draft back).
struct SettingsFileSection: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var capture: MeetingCaptureController

    @State private var showingExporter = false
    @State private var showingImporter = false
    @State private var exportDocument = SettingsFileDocument(data: Data())
    @State private var sheet: TransferSheetModel?
    @State private var message: String?
    @State private var messageIsError = false
    @State private var testImportDone = false

    init(model: SettingsModel) {
        self.model = model
        self.capture = model.controller.capture
    }

    /// The reason the three risky buttons are off right now (nil = they work).
    private var blockedReason: String? {
        if let reason = model.controller.configTransferBlockedReason { return reason }
        if model.hasUnsavedChanges { return "Save or Revert your changes in Settings first." }
        return nil
    }

    var body: some View {
        TourSection("Settings file", anchor: "settings-file") {
            HStack {
                Button("Export Settings…") { exportSettings() }
                Button("Import Settings…") { showingImporter = true }
                    .disabled(blockedReason != nil)
                Button("Restore an Earlier Version…") { openRestore() }
                    .disabled(blockedReason != nil)
                Button("Restore Defaults…", role: .destructive) { openDefaults() }
                    .disabled(blockedReason != nil)
                HelpButton(text: "Every change to your settings keeps the previous version (the newest 20), so a wrong click can be taken back with Restore an Earlier Version. Export writes your saved settings to a file; it contains your server addresses, folders and names, so keep it private. Import shows every difference first and changes nothing until you press Apply; it never brings another Mac's keyboard shortcuts, calendar, benchmark or day-mode permission, each folder and each new server address needs its own tick, and anything that acts on its own (voice profiles, deleting or shrinking recordings, automatic stops, recording time limit, renaming, exports, model downloads) only comes across if you tick it. Restore Defaults follows the same rule, keeps your folders and your name, and starts again with the settings of a new install. Nothing here is available while a recording runs.")
            }
            if let reason = blockedReason { SettingCaption(reason) }
            if let message {
                Text(verbatim: message)
                    .font(.caption)
                    .foregroundStyle(messageIsError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SettingCaption("Export saves your saved settings to a file. Import and restore show the differences before applying them.")
        }
        .onAppear {
            // UI smoke check (test home, DEBUG): open the import preview on the file `DISTAVO_TEST_IMPORT_FILE` names.
            guard !testImportDone, let url = ConfigTransfer.testImportFile() else { return }
            testImportDone = true
            importPicked(.success(url))
        }
        .fileExporter(isPresented: $showingExporter, document: exportDocument, contentType: .json,
                      defaultFilename: "Distavo settings") { result in
            switch result {
            case .success: show("Settings exported.", error: false)
            case .failure(let e): show("Could not export: \(e.localizedDescription)", error: true)
            }
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json, .plainText]) { result in
            importPicked(result)
        }
        .sheet(item: $sheet) { sheetModel in
            TransferSheet(model: sheetModel, onFinished: { text in
                sheet = nil
                if let text {
                    // The draft must be replaced, not merged: `followLiveConfig` keeps what was typed, and closing the
                    // window would write the old draft back over the new settings.
                    model.revert()
                    show(text, error: false)
                }
            })
        }
    }

    private func show(_ text: String, error: Bool) { message = text; messageIsError = error }

    private func exportSettings() {
        do {
            exportDocument = SettingsFileDocument(data: try ConfigTransfer.exportData(model.controller.config))
            showingExporter = true
        } catch { show("Could not export: \(error.localizedDescription)", error: true) }
    }

    private func importPicked(_ result: Result<URL, Error>) {
        switch result {
        case .failure(let e): show("Could not open the file: \(e.localizedDescription)", error: true)
        case .success(let url):
            // The file may sit on a slow or network volume: read and validate it off the main actor.
            Task {
                let read: Result<ConfigTransfer.Incoming, Error> = await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return Result { try ConfigTransfer.Incoming.read(from: url) }
                }.value
                do {
                    let m = TransferSheetModel(kind: .importFile(try read.get()), controller: model.controller)
                    try m.refresh()   // refuses a file that is not a Distavo config, with the reason
                    message = nil
                    sheet = m
                } catch { show(error.localizedDescription, error: true) }
            }
        }
    }

    private func openRestore() {
        message = nil
        let current = model.controller.config
        Task {
            let entries = await Task.detached { WatcherController.configBackups(current: current) }.value
            sheet = TransferSheetModel(kind: .restore(entries), controller: model.controller)
        }
    }

    private func openDefaults() {
        message = nil
        let m = TransferSheetModel(kind: .defaults, controller: model.controller)
        try? m.refresh()
        sheet = m
    }
}

/// The exported file.
struct SettingsFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// MARK: - Review sheet

/// What one sheet is about, with the preview recomputed whenever a tick changes (Core builds it: what the sheet shows
/// is exactly what Apply writes).
@MainActor
final class TransferSheetModel: ObservableObject, Identifiable {
    enum Kind {
        case importFile(ConfigTransfer.Incoming)
        case restore([ConfigBackups.Entry])
        case defaults
    }
    let id = UUID()
    let kind: Kind
    let controller: WatcherController
    @Published var options = ConfigTransfer.ImportOptions()
    @Published var selected: ConfigBackups.Entry?
    @Published private(set) var preview: ConfigTransfer.Preview?
    @Published var errorText: String?
    @Published var applying = false

    init(kind: Kind, controller: WatcherController) { self.kind = kind; self.controller = controller }

    var platform: ConfigTransfer.Platform { WatcherController.configTransferPlatform }

    func refresh() throws {
        switch kind {
        case .importFile(let incoming):
            preview = try ConfigTransfer.preview(importing: incoming, into: controller.config, options: options, platform: platform)
        case .defaults:
            preview = ConfigTransfer.restoreDefaultsPreview(current: controller.config, options: options, platform: platform)
        case .restore:
            preview = selected.flatMap { ConfigTransfer.restorePreview($0, current: controller.config) }
        }
    }

    func apply() throws -> String {
        guard let preview else { throw ConfigTransferError.notAConfig }
        switch kind {
        case .importFile:
            let changed = try controller.applyConfigPreview(preview, what: "Settings imported")
            return "Settings imported (\(changed) changed)."
        case .defaults:
            try controller.applyConfigPreview(preview, what: "Settings reset to a new install's")
            return "Settings reset. The previous version is kept under Restore an Earlier Version."
        case .restore:
            guard let selected else { throw ConfigTransferError.unreadableBackup }
            try controller.restoreConfigBackup(selected)
            return "Settings restored. The version you replaced is kept under Restore an Earlier Version."
        }
    }
}

struct TransferSheet: View {
    @ObservedObject var model: TransferSheetModel
    /// Called with a status line after Apply, or nil on Cancel.
    let onFinished: (String?) -> Void

    private var title: String {
        switch model.kind {
        case .importFile: return "Import Settings"
        case .restore: return model.selected == nil ? "Restore an Earlier Version" : "Restore This Version"
        case .defaults: return "Restore Defaults"
        }
    }

    private var isRestoreList: Bool { if case .restore = model.kind { return model.selected == nil } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            if isRestoreList { restoreList } else { review }
            if let e = model.errorText { Text(verbatim: e).font(.caption).foregroundStyle(.red) }
            HStack {
                if case .restore = model.kind, model.selected != nil {
                    Button("Back") { model.selected = nil; try? model.refresh(); model.errorText = nil }
                }
                Spacer()
                Button("Cancel", role: .cancel) { onFinished(nil) }
                    .keyboardShortcut(.cancelAction)
                if !isRestoreList { applyButton }
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
    }

    @ViewBuilder private var applyButton: some View {
        let disabled = model.applying || (model.preview?.diff.isEmpty ?? true) || model.controller.configTransferBlockedReason != nil
        switch model.kind {
        case .defaults:
            Button("Restore Defaults", role: .destructive, action: apply).disabled(disabled)
        case .restore:
            Button("Restore", action: apply).disabled(disabled).keyboardShortcut(.defaultAction)
        case .importFile:
            Button("Apply", action: apply).disabled(disabled).keyboardShortcut(.defaultAction)
        }
    }

    private func apply() {
        model.applying = true
        defer { model.applying = false }
        do { onFinished(try model.apply()) }
        catch { model.errorText = error.localizedDescription }
    }

    // The backups.
    @ViewBuilder private var restoreList: some View {
        if case .restore(let entries) = model.kind {
            if entries.isEmpty {
                Text("No earlier versions yet. One is kept each time a save changes your settings.")
                    .foregroundStyle(.secondary)
                Spacer()
            } else {
                List(entries) { entry in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.date.formatted(date: .abbreviated, time: .standard))
                            Text(verbatim: entry.isReadable
                                 ? (entry.differsFromCurrent == 0 ? "Same as now"
                                    : (entry.differsFromCurrent == 1 ? "1 setting differs from now" : "\(entry.differsFromCurrent ?? 0) settings differ from now"))
                                 : "Unreadable: this version cannot be restored")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Review…") { model.selected = entry; try? model.refresh() }
                            .disabled(!entry.isReadable || entry.differsFromCurrent == 0)
                    }
                }
            }
        }
    }

    /// One tick: a folder, a server address, or something that would act on its own. Every text shown is already
    /// cleaned by Core and shown verbatim.
    private func consentToggle(_ r: ConfigTransfer.ConsentRequest) -> some View {
        Toggle(isOn: Binding(
            get: { model.options.consent.contains(r.path) },
            set: { on in
                if on { model.options.consent.insert(r.path) } else { model.options.consent.remove(r.path) }
                try? model.refresh()
            })) {
            VStack(alignment: .leading, spacing: 0) {
                switch r.kind {
                case .folder:
                    Text(verbatim: "\(r.label): \(r.wants)")
                    Text("This Mac keeps its own folder unless you tick it.").font(.caption).foregroundStyle(.secondary)
                case .destination:
                    Text(verbatim: "Also allow: \(r.label)")
                    Text(verbatim: "\(r.wants). Not done unless you tick it.").font(.caption).foregroundStyle(.secondary)
                case .switchOn:
                    Text(verbatim: "Also switch on: \(r.label)")
                    Text(verbatim: "\(r.wants.isEmpty ? "" : r.wants + ". ")\(sourceWords) This Mac keeps its own setting unless you tick it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var sourceWords: String {
        if case .defaults = model.kind { return "A new install has this." } else { return "The file has this." }
    }

    // The differences.
    @ViewBuilder private var review: some View {
        if let p = model.preview {
            if case .defaults = model.kind {
                Text("This starts again with the settings of a new install. The version you have now is kept first.")
                    .font(.callout)
            }
            ForEach(p.notes, id: \.self) { Text(verbatim: $0).font(.caption).foregroundStyle(.secondary) }
            if !p.consentRequests.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(p.consentRequests, id: \.path) { r in consentToggle(r) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 170)
            }
            if p.diff.isEmpty {
                Text(verbatim: p.emptyDiffText).foregroundStyle(.secondary)
                Spacer()
            } else {
                Text("\(p.diff.count) setting\(p.diff.count == 1 ? "" : "s") will change:").font(.callout)
                List {
                    ForEach(p.diff.shown) { c in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: c.label).font(.callout)
                            Text(verbatim: "\(c.old ?? "not set") → \(c.new ?? "not set")")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                    if p.diff.hiddenCount > 0 {
                        Text(verbatim: "and \(p.diff.hiddenCount) more (all of them are applied)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !p.heldBack.isEmpty {
                Text(verbatim: "Kept as they are on this Mac: "
                     + p.heldBack.map(\.label).joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }
}
