import XCTest
@testable import DistavoCore

final class OrphanPartRecoveryTests: XCTestCase {

    func testNoWavPromotesPart() {
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: nil, partSize: 10_000_000), .promotePart)
    }

    func testHeaderOnlyWavDoesNotDeleteCompletePart() {
        // The bug: a 44-byte truncated WAV made recovery delete the 10 MB take.
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: 44, partSize: 10 * 1024 * 1024), .promotePart)
    }

    func testEqualSizesKeepWavAndDiscardPart() {
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: 5_000_000, partSize: 5_000_000), .discardPart)
    }

    func testLargerWavKeepsWavAndDiscardsPart() {
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: 10_000_000, partSize: 44), .discardPart)
    }

    func testUnreadablePartTouchesNothing() {
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: 44, partSize: nil), .keepBoth)
        XCTAssertEqual(OrphanPartRecovery.decide(wavSize: nil, partSize: nil), .keepBoth)
    }

    // MARK: A take that is still being written

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAPartWrittenInTheLastTwoMinutesIsAlive() {
        XCTAssertTrue(OrphanPartRecovery.looksAlive(modified: now, now: now))
        XCTAssertTrue(OrphanPartRecovery.looksAlive(modified: now.addingTimeInterval(-120), now: now))
        XCTAssertFalse(OrphanPartRecovery.looksAlive(modified: now.addingTimeInterval(-121), now: now))
    }

    func testAnUnreadableDateCountsAsAliveAndAFarFutureOneDoesNot() {
        XCTAssertTrue(OrphanPartRecovery.looksAlive(modified: nil, now: now))
        XCTAssertTrue(OrphanPartRecovery.looksAlive(modified: now.addingTimeInterval(5), now: now))
        XCTAssertFalse(OrphanPartRecovery.looksAlive(modified: now.addingTimeInterval(3600), now: now))
    }

    // MARK: The sweep of the recordings folder

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("orphans-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func file(_ name: String, bytes: Int = 100, age: TimeInterval) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    /// The app's finalise stands in as a plain move.
    private func sweep() -> OrphanPartRecovery.Sweep {
        OrphanPartRecovery.sweep(OrphanPartRecovery.found(in: folder), now: { self.now }) { part, url in
            try? FileManager.default.moveItem(at: part, to: url)
        }
    }

    func testARunningTakeIsLeftAloneAndCounted() throws {
        try file("Meeting a.wav.part", age: 1)
        XCTAssertEqual(sweep(), OrphanPartRecovery.Sweep(recovered: [], stillBeingWritten: 1))
        XCTAssertTrue(exists("Meeting a.wav.part"))
        XCTAssertFalse(exists("Meeting a.wav"))
    }

    func testAnAbandonedTakeIsRecovered() throws {
        try file("Meeting a.wav.part", age: 600)
        try file("notes.txt", age: 600)
        let result = sweep()
        XCTAssertEqual(result.recovered.map(\.lastPathComponent), ["Meeting a.wav"])
        XCTAssertEqual(result.stillBeingWritten, 0)
        XCTAssertFalse(exists("Meeting a.wav.part"))
        XCTAssertTrue(exists("notes.txt"))
    }

    func testAnOldPartBesideAWavBeingWrittenIsLeftAlone() throws {
        // Somebody else is balancing this take into the .wav right now.
        try file("Meeting a.wav.part", bytes: 100, age: 600)
        try file("Meeting a.wav", bytes: 40, age: 2)
        XCTAssertEqual(sweep(), OrphanPartRecovery.Sweep(recovered: [], stillBeingWritten: 1))
        XCTAssertTrue(exists("Meeting a.wav.part"))
        XCTAssertTrue(exists("Meeting a.wav"))
    }

    func testOldLeftoversKeepTheLargerFile() throws {
        try file("Meeting a.wav.part", bytes: 40, age: 600)
        try file("Meeting a.wav", bytes: 100, age: 600)
        try file("Meeting b.wav.part", bytes: 100, age: 600)
        try file("Meeting b.wav", bytes: 40, age: 600)
        XCTAssertEqual(sweep().recovered.map(\.lastPathComponent), ["Meeting b.wav"])
        XCTAssertFalse(exists("Meeting a.wav.part"))
        XCTAssertEqual(DistavoState.fileSize(folder.appendingPathComponent("Meeting a.wav")), 100)
        XCTAssertEqual(DistavoState.fileSize(folder.appendingPathComponent("Meeting b.wav")), 100)
    }
}

/// What a sweep may touch: only what was there, unfinished, when this process first had the folder to itself.
final class OrphanPartSweepScopeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("scope-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func file(_ name: String, age: TimeInterval) throws {
        let url = folder.appendingPathComponent(name)
        try Data(count: 100).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    private func sweep(_ found: OrphanPartRecovery.Found) -> OrphanPartRecovery.Sweep {
        OrphanPartRecovery.sweep(found, now: { self.now }) { part, url in
            try? FileManager.default.moveItem(at: part, to: url)
        }
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    func testAHeldTakeRenamedAfterTheCalendarMatchIsNeverTaken() throws {
        let found = OrphanPartRecovery.found(in: folder)   // at launch: nothing unfinished
        // Later this process records, stops, and renames the held take after its meeting. A rename keeps the date
        // of the last write, so after a long question it looks abandoned.
        try file("Planning.wav.part", age: 600)
        XCTAssertEqual(sweep(found), OrphanPartRecovery.Sweep(recovered: [], stillBeingWritten: 0))
        XCTAssertTrue(exists("Planning.wav.part"))
    }

    func testAPartSomebodyWroteToSinceIsLeftAlone() throws {
        try file("Meeting a.wav.part", age: 900)
        let found = OrphanPartRecovery.found(in: folder)
        try file("Meeting a.wav.part", age: 300)   // a Distavo without the lock was recording it, and now holds it
        XCTAssertEqual(sweep(found), OrphanPartRecovery.Sweep(recovered: [], stillBeingWritten: 0))
        XCTAssertTrue(exists("Meeting a.wav.part"))
    }

    func testAnUntouchedLeftoverFoundAtTheStartIsRecovered() throws {
        try file("Meeting a.wav.part", age: 600)
        let found = OrphanPartRecovery.found(in: folder)
        XCTAssertEqual(sweep(found).recovered.map(\.lastPathComponent), ["Meeting a.wav"])
    }
}
