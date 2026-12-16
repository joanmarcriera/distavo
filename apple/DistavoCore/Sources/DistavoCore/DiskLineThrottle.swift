import Foundation

/// How often the menu's low-disk line re-reads the recordings volume (Vikunja #6670): the app calls this from the
/// watch loop it already has (every 10 s to 5 min, whatever the owner chose) and reads the volume only when
/// a minute has passed, so there is no new timer and no read more than once a minute. `last` and `now` are
/// monotonic (uptime) seconds; a `last` in the future (the clock the caller used went back) never silences
/// the read for good.
public enum DiskLineThrottle {
    public static let minimumSeconds: TimeInterval = 60

    public static func due(last: TimeInterval?, now: TimeInterval) -> Bool {
        guard let last, last <= now else { return true }
        return now - last >= minimumSeconds
    }
}
