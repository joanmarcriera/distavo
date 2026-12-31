import XCTest
@testable import DistavoUnlock

final class UnlockRulesTests: XCTestCase {

    // MARK: Versions

    func testVersionsCompareAsNumbersNotAsText() throws {
        func v(_ s: String) throws -> AppVersion { try XCTUnwrap(AppVersion(s), s) }
        XCTAssertLessThan(try v("1.9"), try v("1.10"))
        XCTAssertLessThan(try v("1.9.1"), try v("1.27.0"))
        XCTAssertLessThan(try v("9.0"), try v("10.0"))
        XCTAssertEqual(try v("1.0"), try v("1.0.0"))
        XCTAssertEqual(try v("1.27"), try v("1.27.0"))
        XCTAssertFalse(try v("1.28.0") < v("1.28"))
        for bad in ["", "  ", "1..2", "beta", "1.2b", "-1.0", "1.", "99999999999999999999.1"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func testTheFirstFreeVersionConstantIsAVersion() { XCTAssertNotNil(AppVersion(UnlockRules.firstFreeVersion)) }

    // MARK: Entitlement

    private let first = "1.10.0"
    private func decide(_ app: AppPurchaseEvidence, _ purchase: UnlockPurchaseEvidence = .none,
                        _ memory: UnlockMemory = .init()) -> Entitlement {
        UnlockRules.entitlement(StoreEvidence(app: app, purchase: purchase), memory: memory, firstFreeVersion: first)
    }
    private func store(_ version: String) -> AppPurchaseEvidence { .verified(originalVersion: version, environment: .production) }

    func testWhoeverGotTheAppBeforeItWasFreeKeepsEverything() {
        XCTAssertEqual(decide(store("1.9.1")), .unlocked(.paidUpFront))
        XCTAssertEqual(decide(store("1.0")), .unlocked(.paidUpFront))
    }

    func testTheFirstFreeVersionAndLaterStartOnTheFreeNotes() {
        XCTAssertEqual(decide(store("1.10")), .notUnlocked)
        XCTAssertEqual(decide(store("1.11.0")), .notUnlocked)
        XCTAssertEqual(decide(store("2.0")), .notUnlocked)
    }

    /// The sandbox (App Review, TestFlight) always says "1.0": taken at face value nobody there would ever see the purchase.
    func testTheSandboxVersionProvesNothing() {
        for env in [StoreEnvironment.sandbox, .xcode] {
            XCTAssertEqual(decide(.verified(originalVersion: "1.0", environment: env)), .notUnlocked)
            XCTAssertEqual(decide(.verified(originalVersion: "1.0", environment: env), .owned), .unlocked(.purchased))
        }
    }

    func testWhatCannotBeVerifiedIsUnknownAndNeverLocks() {
        XCTAssertEqual(decide(.unavailable), .unknown)
        XCTAssertEqual(decide(store("beta")), .unknown)
        XCTAssertEqual(decide(.unavailable, .unverified), .unknown)
        XCTAssertNil(NoteAllowance(entitlement: .unknown, notesUsed: 500).notesLeft)
        XCTAssertTrue(NoteAllowance(entitlement: .unknown, notesUsed: 500).mayWriteNewNote)
    }

    func testAPurchaseUnlocksWhateverTheAppRecordSays() {
        XCTAssertEqual(decide(store("1.12"), .owned), .unlocked(.purchased))
        XCTAssertEqual(decide(.unavailable, .owned), .unlocked(.purchased))
    }

    func testAnUnlockSeenBeforeSurvivesAStoreThatSaysNothing() {
        let bought = UnlockMemory(purchasedIn: .production)
        XCTAssertEqual(decide(.unavailable, .none, bought), .unlocked(.purchased))
        XCTAssertEqual(decide(store("1.12"), .none, bought), .unlocked(.purchased), "missing is not refunded")
        XCTAssertEqual(decide(store("1.12"), .unverified, bought), .unlocked(.purchased))
        XCTAssertEqual(decide(.unavailable, .none, UnlockMemory(paidUpFront: true)), .unlocked(.paidUpFront))
    }

    func testARefundEndsAPurchaseButNotAnEarlierPaidDownload() {
        let bought = UnlockMemory(purchasedIn: .production)
        XCTAssertEqual(decide(store("1.12"), .revoked, bought), .notUnlocked)
        XCTAssertEqual(decide(store("1.9"), .revoked, bought), .unlocked(.paidUpFront))
        XCTAssertNil(bought.updated(with: StoreEvidence(app: store("1.12"), purchase: .revoked), firstFreeVersion: first).purchasedIn)
    }

    func testATestPurchaseIsNotRememberedInTheRealStore() {
        XCTAssertEqual(decide(store("1.12"), .none, UnlockMemory(purchasedIn: .sandbox)), .notUnlocked)
    }

    func testMemoryIsWrittenFromVerifiedEvidenceOnly() {
        let m = UnlockMemory()
        XCTAssertEqual(m.updated(with: .init(app: store("1.9"), purchase: .none), firstFreeVersion: first), UnlockMemory(paidUpFront: true))
        XCTAssertEqual(m.updated(with: .init(app: store("1.12"), purchase: .owned), firstFreeVersion: first), UnlockMemory(purchasedIn: .production))
        XCTAssertEqual(m.updated(with: .init(app: .unavailable, purchase: .unverified), firstFreeVersion: first), m)
        XCTAssertEqual(m.updated(with: .init(app: .verified(originalVersion: "1.0", environment: .sandbox), purchase: .none), firstFreeVersion: first), m)
    }

    // MARK: Allowance and wording

    func testTenNotesThenWait() {
        XCTAssertEqual(UnlockRules.freeNotes, 10)
        XCTAssertTrue(NoteAllowance(entitlement: .notUnlocked, notesUsed: 9).mayWriteNewNote)
        XCTAssertEqual(NoteAllowance(entitlement: .notUnlocked, notesUsed: 9).notesLeft, 1)
        XCTAssertFalse(NoteAllowance(entitlement: .notUnlocked, notesUsed: 10).mayWriteNewNote)
        XCTAssertEqual(NoteAllowance(entitlement: .notUnlocked, notesUsed: 12).notesLeft, 0)
        XCTAssertTrue(NoteAllowance(entitlement: .unlocked(.purchased), notesUsed: 12).mayWriteNewNote)
    }

    func testTheWordsSayTheTermsAndNeverInventAPrice() {
        XCTAssertEqual(UnlockText.line(.init(entitlement: .notUnlocked, notesUsed: 7)), "3 of 10 free notes left")
        XCTAssertEqual(UnlockText.line(.init(entitlement: .notUnlocked, notesUsed: 10)), "The 10 free notes are used")
        XCTAssertNil(UnlockText.line(.init(entitlement: .unlocked(.paidUpFront), notesUsed: 7)))
        XCTAssertNil(UnlockText.line(.init(entitlement: .unknown, notesUsed: 7)))
        XCTAssertTrue(UnlockText.terms(price: "£24.99").contains("£24.99 once"))
        let none = UnlockText.terms(price: nil)
        XCTAssertNil(none.rangeOfCharacter(from: CharacterSet(charactersIn: "£$€")))
        XCTAssertTrue(none.contains("Recording and transcription are free"))
        XCTAssertEqual(UnlockText.waiting(1), "1 note is waiting")
        XCTAssertEqual(UnlockText.waiting(2), "2 notes are waiting")
    }
}
