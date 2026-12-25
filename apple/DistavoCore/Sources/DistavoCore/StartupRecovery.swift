import Foundation

/// When the start-up recovery of unfinished recordings may run (the what is `OrphanPartRecovery.sweep`).
///
/// Rule, asked once at launch and then after each wait it returns:
/// - the data folder's lock is held by another process (`InstanceLock`): nothing is recovered, neither a running
///   take nor one it holds back for a question, the day map or a cut. One log line; asked again in a minute, so the
///   recovery happens once that Distavo has quit and the lock is ours.
/// - this process holds a take of its own (recording, a question open, a cut running): wait.
/// - only what was unfinished when the folder was first ours is ever swept (`observe`, `found`): the sweep can run
///   long after launch, when the folder also holds takes made since.
/// - otherwise (lock held by us, or not supported): sweep. A sweep that left a recording alone because it was
///   still being written is repeated after 3 minutes; a sweep that left none ends it for this launch.
///
/// Pure: the app owns the timer, the lock and the folder.
public struct StartupRecovery {
    public static let retryLockAfter: TimeInterval = 60
    public static let retryBusyAfter: TimeInterval = 30
    public static let lookAgainAfter: TimeInterval = 180

    public enum Step: Equatable {
        case sweep
        case wait(TimeInterval)
        case done
    }

    public struct Decision: Equatable {
        public let step: Step
        /// A line for the activity log, or nil (each thing is said once).
        public let log: String?

        public init(step: Step, log: String?) {
            self.step = step
            self.log = log
        }
    }

    private var finished = false
    private var saidElsewhere = false
    private var saidStillWritten = false

    /// The unfinished recordings that may be recovered, nil until this process has had the folder to itself.
    public private(set) var found: OrphanPartRecovery.Found?

    public init() {}

    /// Called with every answer of the lock, at launch and before a recording starts: the first time the folder
    /// is not somebody else's, `find` lists what is unfinished there, and only that is ever recovered. It must run
    /// before this process creates a `.part` of its own.
    public mutating func observe(lock: InstanceLock.State, find: () -> OrphanPartRecovery.Found) {
        if lock != .heldElsewhere, found == nil { found = find() }
    }

    /// What to do now.
    public mutating func next(lock: InstanceLock.State, busy: Bool) -> Decision {
        if finished { return Decision(step: .done, log: nil) }
        if lock == .heldElsewhere {
            let log = saidElsewhere ? nil
                : "Another Distavo uses this data folder: unfinished recordings are left alone until it quits"
            saidElsewhere = true
            return Decision(step: .wait(Self.retryLockAfter), log: log)
        }
        if busy { return Decision(step: .wait(Self.retryBusyAfter), log: nil) }
        return Decision(step: .sweep, log: nil)
    }

    /// A sweep ran and left `stillBeingWritten` recordings alone.
    public mutating func swept(stillBeingWritten count: Int) -> Decision {
        guard count > 0 else {
            finished = true
            return Decision(step: .done, log: nil)
        }
        let what = count == 1 ? "1 unfinished recording was" : "\(count) unfinished recordings were"
        let log = saidStillWritten ? nil : "\(what) written to in the last 2 minutes: looking again in 3 minutes"
        saidStillWritten = true
        return Decision(step: .wait(Self.lookAgainAfter), log: log)
    }
}
