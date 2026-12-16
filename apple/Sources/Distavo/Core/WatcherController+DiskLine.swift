import Foundation
import DistavoCore

/// The menu's low-disk line (Vikunja #6670). Called from the watch loop that already runs every 10 s to 5 min:
/// the volume is read only when `DiskLineThrottle` says a minute has passed, and off the main actor. Pure
/// thresholds and wording live in `RecordingStorage.lowDiskMenuLine`; an unreadable volume hides the line.
extension WatcherController {
    func refreshDiskLine() async {
        let now = ProcessInfo.processInfo.systemUptime
        guard DiskLineThrottle.due(last: lastDiskRead, now: now) else { return }
        lastDiskRead = now
        let folder = Config.resolvePath(config.recordingsDir)
        let free = await Task.detached(priority: .utility) { RecordingStorage.freeBytes(at: folder) }.value
        lowDiskLine = RecordingStorage.lowDiskMenuLine(freeBytes: free)
    }
}
