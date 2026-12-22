import SwiftUI
import DistavoCore
import DistavoEmbedded
import WhisperKit
import FluidAudio

/// "Download now" with a total, a progress line and Cancel (spec §5.10).
///
/// Progress comes from `controller.modelProgress`, published by
/// `WatcherController` — that controller owns the app's one
/// `ModelCoordinator.setProgressHandler` registration (`wireEmbeddedProgress()`,
/// called once at init), so this view never calls `setProgressHandler` itself;
/// only one handler may exist at runtime.
struct ModelDownloadButton: View {
    @ObservedObject var controller: WatcherController
    /// Download state lives on the model (not view `@State`) so switching Settings
    /// panes — which unmounts this view — never loses an in-flight download or its Cancel.
    @ObservedObject var model: SettingsModel

    private var statusText: String? {
        if model.downloadRunning {
            return model.downloadCancelRequested ? "Cancelling after the current model…" : (controller.modelProgress ?? "Starting…")
        }
        return model.downloadResultMessage
    }

    var body: some View {
        HStack {
            Button(model.downloadRunning ? "Downloading…" : "Download now (\(model.downloadTotalMB) MB)") { model.startDownload() }
                .disabled(model.downloadRunning || model.downloadSet.isEmpty)
            if model.downloadRunning {
                Button("Cancel") {
                    model.downloadCancelRequested = true
                    Task { await ModelCoordinator.shared.cancelDownloads() }
                }
            }
            if let statusText {
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// Implements `ModelCoordinator.prefetch`'s `download` closure using each
/// engine's download-only entry point — no model is loaded into memory here.
enum ModelPrefetcher {
    /// `progress` (Parakeet only) is called on any queue with the downloader's fraction and whether it compiles.
    static func download(_ model: EmbeddedModel?,
                         progress: (@Sendable (Double, Bool) -> Void)? = nil) async throws {
        guard let model else {
            // The language-detector variant, shared by every catalog model.
            _ = try await WhisperKit.download(variant: EmbeddedModelCatalog.languageDetectorName,
                                              downloadBase: EmbeddedModelStore.modelsDirectory,
                                              from: "argmaxinc/whisperkit-coreml")
            return
        }
        switch model.engine {
        case .whisperKit:
            _ = try await WhisperKit.download(variant: model.whisperKitName,
                                              downloadBase: EmbeddedModelStore.modelsDirectory,
                                              from: model.whisperKitRepo ?? "argmaxinc/whisperkit-coreml")
        case .parakeet:
            try await downloadParakeet(progress: progress)
        }
    }

    /// Into a staging folder, moved into place only when whole: a cancelled or failed download must never look
    /// installed (`LiveModelInstall`).
    private static func downloadParakeet(progress: (@Sendable (Double, Bool) -> Void)?) async throws {
        let final = EmbeddedModelStore.parakeetDirectory
        guard !EmbeddedModelStore.isParakeetOnDisk else { return }
        let staging = LiveModelInstall.stagingDirectory(for: final)
        let fm = FileManager.default
        try? fm.removeItem(at: staging.deletingLastPathComponent())
        do {
            if let source = LiveModelInstall.testSource() {   // DEBUG + test home only
                try await copyForTest(from: source, to: staging, progress: progress)
            } else {
                _ = try await AsrModels.download(to: staging, progressHandler: { p in
                    if case .compiling = p.phase { progress?(p.fractionCompleted, true) }
                    else { progress?(p.fractionCompleted, false) }
                })
            }
            try Task.checkCancellation()
            guard AsrModels.modelsExist(at: staging) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try LiveModelInstall.commit(staging: staging, to: final)
        } catch {
            try? fm.removeItem(at: staging.deletingLastPathComponent())
            // A cancelled URLSession call may surface as its own error type.
            try Task.checkCancellation()
            throw error
        }
    }

    /// The test "download": the files of a local copy, one at a time with a pause, so progress and Cancel can be seen.
    private static func copyForTest(from source: URL, to target: URL,
                                    progress: (@Sendable (Double, Bool) -> Void)?) async throws {
        let fm = FileManager.default
        let files = try fm.subpathsOfDirectory(atPath: source.path).filter { path in
            var isDirectory: ObjCBool = false
            return fm.fileExists(atPath: source.appendingPathComponent(path).path, isDirectory: &isDirectory)
                && !isDirectory.boolValue
        }
        for (index, path) in files.enumerated() {
            try await Task.sleep(nanoseconds: 300_000_000)
            let to = target.appendingPathComponent(path)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: source.appendingPathComponent(path), to: to)
            progress?(0.5 * Double(index + 1) / Double(files.count), false)
        }
        progress?(0.75, true)
        try await Task.sleep(nanoseconds: 2_000_000_000)
    }
}
