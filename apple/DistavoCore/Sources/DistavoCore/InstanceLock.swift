import Foundation

/// One Distavo per data folder may take recordings (the running take of 22 December was taken away by a second
/// instance whose start-up recovery finalised it).
///
/// Rule: `<workDir>/instance.lock` is opened and locked with `flock(LOCK_EX|LOCK_NB)`, and the descriptor is kept
/// for the life of the process. The kernel frees the lock when the process ends, also on a crash or `kill -9`, so a
/// stale file never blocks anybody and the file itself is never deleted or read. The descriptor is close-on-exec: a
/// helper Distavo starts must not keep the lock alive after it.
///
/// - `.held`: this process has the lock.
/// - `.heldElsewhere`: another process has it. This process does no start-up recovery (`StartupRecovery`) and does
///   not start a recording; asking again later can succeed.
/// - `.unsupported`: the folder cannot be opened or its file system has no locks. Nothing is refused; the age of an
///   unfinished recording is then the only protection (`OrphanPartRecovery.looksAlive`).
///
/// The lock only covers processes that share the work folder and take it. The App Store edition has its own
/// container (so its own lock), and builds from before this file take no lock: for both, the age rule is what counts.
public final class InstanceLock {
    public enum State: Equatable, Sendable {
        case held, heldElsewhere, unsupported

        /// Only a lock somebody else holds refuses a new recording.
        public var refusesRecording: Bool { self == .heldElsewhere }
    }

    public static let fileName = "instance.lock"
    public static let refusalTitle = "Another Distavo is running"
    public static let refusalText = "Recording not started: another copy of Distavo is open and uses the same data "
        + "folder. Record with that one, or quit it and try again."

    /// The files locked so far, by identity (device and inode), so the same folder reached through another path
    /// is recognised as ours instead of being refused by our own descriptor.
    private var held: [Identity: Int32] = [:]
    private let lockCall: (Int32, Int32) -> Int32

    private struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    // `flock` is both a struct and a function in Darwin; the closure's types pick the function.
    public convenience init() { self.init(flock: { (fd: Int32, op: Int32) -> Int32 in flock(fd, op) }) }

    init(flock: @escaping (Int32, Int32) -> Int32) { lockCall = flock }

    deinit { held.values.forEach { _ = close($0) } }

    /// Take (or confirm) the lock of `workDir`, creating the folder if needed. Never blocks.
    public func acquire(workDir: URL) -> State {
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let path = workDir.appendingPathComponent(Self.fileName).path
        let descriptor = open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return .unsupported }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            return .unsupported
        }
        let identity = Identity(device: info.st_dev, inode: info.st_ino)
        if held[identity] != nil {
            close(descriptor)   // `flock` belongs to the open file, so this does not release ours
            return .held
        }
        var result: Int32
        repeat { result = lockCall(descriptor, LOCK_EX | LOCK_NB) } while result != 0 && errno == EINTR
        guard result == 0 else {
            let elsewhere = errno == EWOULDBLOCK
            close(descriptor)
            return elsewhere ? .heldElsewhere : .unsupported
        }
        held[identity] = descriptor
        return .held
    }
}
