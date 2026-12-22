import XCTest
@testable import DistavoCore

/// The people typed in Quick Notes belong to the meeting during which they were typed, not to the first part.
/// Names are invented.
final class DayCutPeopleTests: XCTestCase {
    private var work: URL!

    override func setUpWithError() throws {
        work = FileManager.default.temporaryDirectory.appendingPathComponent("people-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: work) }

    private func save(at: Int?) throws {
        var notes = ScratchpadNotes(people: "Anna Example")
        notes.peopleAt = at
        try notes.save(workDir: work, base: "take")
    }
    private func people(_ base: String) -> String? { ScratchpadNotes.load(workDir: work, base: base)?.people }

    private let plan = SplitPlan(cuts: [300, 900], duration: 1_200)

    private func route(at: Int?) throws -> Int {
        try save(at: at)
        let part = plan.partForTypedPeople(workDir: work, firstBase: "take")
        try plan.route(workDir: work, bases: ["take", "two", "three"], sources: [nil, nil, nil])
        return part
    }

    func testPeopleTypedInALaterMeetingGoToIt() throws {
        XCTAssertEqual(try route(at: 500), 1)
        XCTAssertNil(people("take"))
        XCTAssertEqual(people("two"), "Anna Example")
        XCTAssertNil(people("three"))
        XCTAssertEqual(ScratchpadNotes.load(workDir: work, base: "two")?.peopleAt, 200, "timed from the part's start")
    }

    func testPeopleTypedInTheLastMeetingGoToIt() throws {
        XCTAssertEqual(try route(at: 1_000), 2)
        XCTAssertEqual(people("three"), "Anna Example")
        XCTAssertNil(people("take"))
        XCTAssertNil(people("two"))
    }

    func testPeopleTypedBeforeTheFirstCutOrAtNoKnownTimeStayWithTheFirstPart() throws {
        for at in [100, nil] as [Int?] {
            XCTAssertEqual(try route(at: at), 0)
            XCTAssertEqual(people("take"), "Anna Example")
            XCTAssertNil(people("two"))
        }
    }
}
