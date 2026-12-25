import XCTest
@testable import DistavoCore

final class StartupRecoveryTests: XCTestCase {

    func testALockHeldElsewhereNeverSweepsAndSaysSoOnce() {
        var recovery = StartupRecovery()
        let first = recovery.next(lock: .heldElsewhere, busy: false)
        XCTAssertEqual(first.step, .wait(60))
        XCTAssertNotNil(first.log)
        for _ in 0..<3 {
            XCTAssertEqual(recovery.next(lock: .heldElsewhere, busy: false),
                           StartupRecovery.Decision(step: .wait(60), log: nil))
        }
        XCTAssertEqual(recovery.next(lock: .held, busy: false).step, .sweep, "tried again once the lock is ours")
    }

    func testWithTheLockOrWithoutLockSupportItSweeps() {
        var held = StartupRecovery()
        XCTAssertEqual(held.next(lock: .held, busy: false).step, .sweep)
        var unsupported = StartupRecovery()
        XCTAssertEqual(unsupported.next(lock: .unsupported, busy: false).step, .sweep)
    }

    func testItWaitsWhileThisDistavoHoldsATakeOfItsOwn() {
        var recovery = StartupRecovery()
        XCTAssertEqual(recovery.next(lock: .held, busy: true).step, .wait(30))
        XCTAssertEqual(recovery.next(lock: .held, busy: false).step, .sweep)
    }

    func testNothingStillBeingWrittenEndsIt() {
        var recovery = StartupRecovery()
        _ = recovery.next(lock: .held, busy: false)
        XCTAssertEqual(recovery.swept(stillBeingWritten: 0), StartupRecovery.Decision(step: .done, log: nil))
        XCTAssertEqual(recovery.next(lock: .held, busy: false).step, .done, "never a second start-up recovery")
    }

    func testAPartStillBeingWrittenIsLookedAtAgainAfterThreeMinutes() {
        var recovery = StartupRecovery()
        _ = recovery.next(lock: .held, busy: false)
        let first = recovery.swept(stillBeingWritten: 2)
        XCTAssertEqual(first.step, .wait(180))
        XCTAssertEqual(first.log, "2 unfinished recordings were written to in the last 2 minutes: looking again in 3 minutes")
        XCTAssertEqual(recovery.next(lock: .held, busy: false).step, .sweep)
        XCTAssertEqual(recovery.swept(stillBeingWritten: 1), StartupRecovery.Decision(step: .wait(180), log: nil))
        _ = recovery.next(lock: .held, busy: false)
        XCTAssertEqual(recovery.swept(stillBeingWritten: 0).step, .done)
    }
}

final class StartupRecoveryFoundTests: XCTestCase {

    private func found(_ name: String) -> OrphanPartRecovery.Found {
        OrphanPartRecovery.found(in: URL(fileURLWithPath: "/nonexistent/\(name)"))
    }

    func testTheUnfinishedRecordingsAreTakenOnceWhenTheFolderIsFirstOurs() {
        var recovery = StartupRecovery()
        recovery.observe(lock: .heldElsewhere) { self.found("elsewhere") }
        XCTAssertNil(recovery.found, "somebody else is recording there: nothing is ours to recover yet")
        recovery.observe(lock: .held) { self.found("ours") }
        XCTAssertEqual(recovery.found, found("ours"))
        recovery.observe(lock: .held) { self.found("later") }
        XCTAssertEqual(recovery.found, found("ours"), "never looked for again")
    }

    func testAFolderWithoutLocksCountsAsOursFromTheFirstLook() {
        var recovery = StartupRecovery()
        recovery.observe(lock: .unsupported) { self.found("first") }
        XCTAssertEqual(recovery.found, found("first"))
    }
}
