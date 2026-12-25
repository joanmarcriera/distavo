import XCTest
@testable import DistavoCore

/// Two holders in one process are two open file descriptions, so `flock` treats them like two processes; one test
/// uses a real child process (perl, part of macOS) to show the kernel frees the lock when its holder is killed.
final class InstanceLockTests: XCTestCase {
    private var root: URL!
    private var workDir: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("instance-lock-\(UUID().uuidString)")
        workDir = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func testFirstHolderGetsTheLockAndCreatesTheFolder() {
        let lock = InstanceLock()
        XCTAssertEqual(lock.acquire(workDir: workDir), .held)
        XCTAssertTrue(FileManager.default.fileExists(atPath: workDir.appendingPathComponent("instance.lock").path))
    }

    func testSecondHolderIsRefusedUntilTheFirstIsGone() {
        var first: InstanceLock? = InstanceLock()
        let second = InstanceLock()
        XCTAssertEqual(first?.acquire(workDir: workDir), .held)
        XCTAssertEqual(second.acquire(workDir: workDir), .heldElsewhere)
        XCTAssertEqual(second.acquire(workDir: workDir), .heldElsewhere, "asking again changes nothing")
        first = nil
        XCTAssertEqual(second.acquire(workDir: workDir), .held, "the lock is obtained later")
    }

    func testAskingAgainForAHeldLockStaysHeld() {
        let lock = InstanceLock()
        XCTAssertEqual(lock.acquire(workDir: workDir), .held)
        XCTAssertEqual(lock.acquire(workDir: workDir), .held)
    }

    func testTheSameFolderThroughALinkIsStillOurOwnLock() throws {
        let lock = InstanceLock()
        XCTAssertEqual(lock.acquire(workDir: workDir), .held)
        let link = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: workDir)
        XCTAssertEqual(lock.acquire(workDir: link), .held, "never refused because of its own descriptor")
    }

    func testAnotherDataFolderIsAnotherLock() {
        let first = InstanceLock()
        let second = InstanceLock()
        XCTAssertEqual(first.acquire(workDir: workDir), .held)
        XCTAssertEqual(second.acquire(workDir: root.appendingPathComponent("other")), .held)
    }

    func testAChildProcessDoesNotInheritTheLock() throws {
        var first: InstanceLock? = InstanceLock()
        XCTAssertEqual(first?.acquire(workDir: workDir), .held)
        // posix_spawn without "close on exec by default": only the descriptor's own flag keeps it out of the child.
        var pid = pid_t()
        let args: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("30"), nil]
        defer { args.forEach { free($0) } }
        XCTAssertEqual(posix_spawn(&pid, "/bin/sleep", nil, nil, args, nil), 0)
        defer { kill(pid, SIGKILL); var status: Int32 = 0; waitpid(pid, &status, 0) }   // our own child
        first = nil
        XCTAssertEqual(InstanceLock().acquire(workDir: workDir), .held)
    }

    func testAChildProcessHoldingTheLockIsSeenAndItsDeathFreesIt() throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-e", """
            use Fcntl qw(:flock); open(my $f, ">>", $ARGV[0]) or die; flock($f, LOCK_EX | LOCK_NB) or die;
            $| = 1; print "locked\\n"; sleep 60;
            """, workDir.appendingPathComponent("instance.lock").path]
        let out = Pipe()
        child.standardOutput = out
        try child.run()
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() } }
        XCTAssertEqual(String(data: out.fileHandleForReading.availableData, encoding: .utf8), "locked\n")

        let lock = InstanceLock()
        XCTAssertEqual(lock.acquire(workDir: workDir), .heldElsewhere)
        kill(child.processIdentifier, SIGKILL)   // our own child: as a crash, nothing is cleaned up
        child.waitUntilExit()
        XCTAssertEqual(lock.acquire(workDir: workDir), .held)
    }

    func testAFolderThatCannotBeUsedIsUnsupported() throws {
        let file = root.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(InstanceLock().acquire(workDir: file.appendingPathComponent("work")), .unsupported)
    }

    func testAFileSystemWithoutLocksIsUnsupported() {
        let lock = InstanceLock(flock: { _, _ in errno = ENOTSUP; return -1 })
        XCTAssertEqual(lock.acquire(workDir: workDir), .unsupported)
    }

    func testOnlyALockHeldElsewhereRefusesARecording() {
        XCTAssertTrue(InstanceLock.State.heldElsewhere.refusesRecording)
        XCTAssertFalse(InstanceLock.State.held.refusesRecording)
        XCTAssertFalse(InstanceLock.State.unsupported.refusesRecording)
    }
}
