import XCTest
@testable import DistavoCore

final class TakePublishTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("publish-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private var part: URL { folder.appendingPathComponent("Meeting a.wav.part") }
    private var url: URL { folder.appendingPathComponent("Meeting a.wav") }

    /// The real balance, with a scratch log so a test never writes to the owner's.
    private func publish() -> Bool {
        TakePublish.publish(part: part, to: url) {
            try StereoBalancer.balance(from: $0, to: $1,
                                       activityLog: ActivityLog(url: self.folder.appendingPathComponent("log.txt")))
        }
    }

    func testATakeSomebodyElseAlreadyPublishedIsNeverDeleted() throws {
        // Another Distavo (a build without the lock) finalised the .part this one was holding back.
        try Data("the meeting".utf8).write(to: url)
        XCTAssertTrue(publish(), "the recording exists under its name")
        XCTAssertEqual(try Data(contentsOf: url), Data("the meeting".utf8))
    }

    func testWithNeitherFileItSaysSo() {
        XCTAssertFalse(publish())
    }

    func testATakeThatCannotBeBalancedIsDeliveredRawOverAHalfWrittenWav() throws {
        try Data("the whole take, not audio".utf8).write(to: part)
        try Data("half".utf8).write(to: url)
        XCTAssertTrue(publish())
        XCTAssertEqual(try Data(contentsOf: url), Data("the whole take, not audio".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
    }
}
