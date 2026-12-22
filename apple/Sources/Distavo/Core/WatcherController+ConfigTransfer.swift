import Foundation
import DistavoCore

/// Export, import, restore and "start again" for the settings file (`ConfigTransfer.swift` in DistavoCore holds every
/// rule; this only wires it to the running app). The file is written by Core (backup first, atomic), then the
/// running app takes the new config exactly as a Settings save does: `applyConfig` (timers, schedule, hotkeys, the
/// menu items). No `distavo://` command reaches any of this, and Core refuses while a recording is running.
extension WatcherController {
    /// What this edition can import: the App Store edition's folders are sandbox bookmarks, so a path from a file is never taken.
    static var configTransferPlatform: ConfigTransfer.Platform {
        #if EDITION_APPSTORE
        ConfigTransfer.Platform(embeddedSupported: HardwareProbe.supportsEmbeddedTranscription, allowsFolderImport: false, edition: .appStore)
        #elseif EDITION_SETAPP
        ConfigTransfer.Platform(embeddedSupported: HardwareProbe.supportsEmbeddedTranscription, allowsFolderImport: true, edition: .setapp)
        #else
        ConfigTransfer.Platform(embeddedSupported: HardwareProbe.supportsEmbeddedTranscription, allowsFolderImport: true, edition: .direct)
        #endif
    }

    /// Why an import, restore or restore-defaults cannot run right now (nil = it can).
    var configTransferBlockedReason: String? {
        if capture.ownerBusy { return "Not while a recording is running or a question is open." }
        if isScanning { return "Not while a recording is being processed." }
        return nil
    }

    /// The backups of the settings file, newest first, each compared with the settings now.
    nonisolated static func configBackups(current: Config) -> [ConfigBackups.Entry] {
        ConfigBackups.list(configURL: Config.defaultConfigURL, current: current)
    }

    /// Write an import or a restore-defaults the owner has reviewed, then make the running app use it. The decision is
    /// made again against the config as it is NOW (a menu item or a toggle may have changed it while the sheet was
    /// open), with the same ticks, so what is written never rests on a stale copy. Returns how many settings changed.
    @discardableResult
    func applyConfigPreview(_ preview: ConfigTransfer.Preview, what: String) throws -> Int {
        let fresh = try preview.refreshed(against: config)
        let written = try ConfigTransfer.apply(fresh, configURL: Config.defaultConfigURL,
                                               recordingInProgress: capture.ownerBusy)
        applyConfig(written)
        log("\(what): \(fresh.diff.logLine)")
        return fresh.diff.count
    }

    /// Put an earlier version back (the current file is kept as a backup first), then make the running app use it.
    /// Core writes the canonical encoding once, so the app's own persist inside `applyConfig` rewrites identical bytes
    /// and makes no second backup.
    func restoreConfigBackup(_ entry: ConfigBackups.Entry) throws {
        let restored = try ConfigBackups.restore(entry, configURL: Config.defaultConfigURL,
                                                 recordingInProgress: capture.ownerBusy)
        let diff = ConfigDiff(from: config, to: restored)
        applyConfig(restored)
        log("Settings restored from an earlier version: \(diff.logLine)")
    }
}
