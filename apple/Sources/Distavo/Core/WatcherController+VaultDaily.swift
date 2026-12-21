import Foundation
import DistavoCore

/// The per-day page in the vault (`notes.vault_daily_page`, `VaultDailyPage`, docs/obsidian-daily-page.md).
/// Called from `exportToVault` inside `SandboxFolders.withVaultAccess`, off the main actor, right after the note's copy
/// was written or found up to date. With the key off nothing here reads, writes or logs.
extension WatcherController {

    /// The page step for one exported note. `.disabled` (and no file access) unless the key is on and a vault is set,
    /// and unless the copy is in the vault: a skipped copy leaves the page alone.
    nonisolated static func refreshVaultDailyPage(after copy: VaultExport.Outcome, base: String, notes: NotesConfig,
                                                  workDir: URL) -> VaultDailyPage.Outcome {
        guard notes.wantsVaultDailyPage else { return .disabled }
        switch copy {
        case .copied, .unchanged: return VaultDailyPage.update(base: base, notes: notes, workDir: workDir)
        case .skipped: return .disabled
        }
    }

    /// Reasons already notified in this launch (a skipped page is logged on every export, shown once).
    private static var notifiedVaultDailyReasons = VaultDailyPage.NotifyOnce()

    /// Log (numbers and paths only) on every export; notify a failure at most once per page per launch. It never affects
    /// the recording or its note.
    func reportVaultDailyPage(_ outcome: VaultDailyPage.Outcome, base: String) {
        if case .disabled = outcome { return }
        log("Vault day page for \(base): \(outcome.message)")
        if case .skipped(let why) = outcome, Self.notifiedVaultDailyReasons.shouldNotify(why) {
            notifier.notify(title: "Day page not updated in your vault", body: "\(base): \(why)")
        }
    }
}
