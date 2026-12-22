import SwiftUI
import DistavoCore
import DistavoEmbedded

/// "Install the Live Speech Model" (docs/live-assist.md): one install for the whole app, shown by the Settings row
/// and the Live Assist panel. It outlives both. Only a click starts it; it is the consent, also during a recording.
/// The download runs off the main actor and takes `ModelCoordinator`'s exclusive access like any other model
/// download, so the recorder is never involved.
@MainActor
final class LiveModelInstaller: ObservableObject {
    static let shared = LiveModelInstaller()

    @Published private(set) var state: LiveModelInstallState = .missing
    /// Live assist, to start live text for the recording that runs (`LiveAssistController`).
    var onInstalled: (() -> Void)?

    private var task: Task<Void, Never>?
    /// Which run a late callback belongs to.
    private var run = 0

    func refresh() {
        let new = state.refreshed(onDisk: EmbeddedModelStore.isParakeetOnDisk)
        if new != state { state = new }
    }

    func install() {
        guard !state.inProgress else { return }
        run += 1
        let run = run
        // Waiting until the download closure is entered: until then something else holds the models.
        state = .waiting
        task = Task { [weak self] in
            do {
                // `.cancelled` that nobody asked for here is a Cancel left over from another download: once more.
                if try await self?.prefetch(run: run) == .cancelled {
                    _ = try await self?.prefetch(run: run)
                }
                self?.finished(run, failure: nil)
            } catch {
                self?.finished(run, failure: error)
            }
        }
    }

    func cancel() {
        guard state.inProgress else { return }
        run += 1
        task?.cancel()
        task = nil
        state = .missing
    }

    private func prefetch(run: Int) async throws -> PrefetchOutcome {
        try await ModelCoordinator.shared.prefetch(ids: [LiveModelInstall.modelID], includeDetector: false) { model in
            await LiveModelInstaller.shared.progressed(run, fraction: 0, compiling: false)
            try await ModelPrefetcher.download(model) { fraction, compiling in
                Task { @MainActor in LiveModelInstaller.shared.progressed(run, fraction: fraction, compiling: compiling) }
            }
        }
    }

    private func progressed(_ run: Int, fraction: Double, compiling: Bool) {
        guard run == self.run else { return }
        let new = state.progressed(fraction: fraction, compiling: compiling)
        if new != state { state = new }
    }

    private func finished(_ run: Int, failure: Error?) {
        guard run == self.run else { return }
        task = nil
        if EmbeddedModelStore.isParakeetOnDisk {
            state = .installed
            onInstalled?()
        } else if let failure, !(failure is CancellationError) {
            state = .failed(LiveModelInstall.failureText(LiveModelDownloadError.plain(failure)))
        } else {
            state = .missing
        }
    }
}

/// The row: what the install is doing, its button, and Cancel while it runs.
struct LiveModelInstallRow: View {
    /// False in the Live Assist panel, whose notice already says the model is missing.
    var saysMissing = true
    @ObservedObject private var installer = LiveModelInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if saysMissing || installer.state != .missing {
                HStack(spacing: 8) {
                    if installer.state.inProgress { ProgressView().controlSize(.small) }
                    Text(verbatim: installer.state.text).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if installer.state.offersInstall {
                Button(LiveModelInstall.buttonTitle) { installer.install() }
            } else if installer.state.inProgress {
                Button("Cancel") { installer.cancel() }
                    .accessibilityLabel("Cancel the live speech model install")
            }
        }
        .onAppear { installer.refresh() }
    }
}
