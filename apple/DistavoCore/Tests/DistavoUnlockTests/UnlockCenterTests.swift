import XCTest
@testable import DistavoUnlock

@MainActor
final class UnlockCenterTests: XCTestCase {

    private var file: URL!
    override func setUp() async throws {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("unlock-\(UUID().uuidString)/unlock.json")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

    private let newCustomer = StoreEvidence(app: .verified(originalVersion: "99.0", environment: .production), purchase: .none)
    private let offline = StoreEvidence(app: .unavailable, purchase: .none)

    private func center(_ store: ScriptedPurchaseStore) -> UnlockCenter { UnlockCenter(store: store, fileURL: file) }

    func testTheEleventhRecordingWaitsAndTheCountSurvivesARelaunch() async {
        let store = ScriptedPurchaseStore(newCustomer)
        let c = center(store)
        await c.refresh()
        for i in 1...10 {
            let hold = await c.holdReason(for: "rec\(i)")
            XCTAssertNil(hold)
            c.noteWritten("rec\(i)")
            c.noteWritten("rec\(i)")   // the same recording again never counts twice
        }
        let eleventh = await c.holdReason(for: "rec11")
        XCTAssertNotNil(eleventh)
        let again = await c.holdReason(for: "rec3")
        XCTAssertNil(again, "a recording that had its note is not a new one")

        let relaunched = center(store)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.allowance.notesLeft, 0)
        XCTAssertTrue(relaunched.isHolding)
    }

    func testBuyingUnlocksRemembersThenFinishesAndSaysSo() async {
        let store = ScriptedPurchaseStore(newCustomer, outcome: .completed)
        store.finished = { [file] in
            XCTAssertNotNil(try? Data(contentsOf: file!), "saved before the transaction is finished")
        }
        let c = center(store)
        var unlocked = 0
        c.onUnlocked = { unlocked += 1 }
        await c.refresh()
        await c.buy()
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
        XCTAssertEqual(unlocked, 1)
        XCTAssertGreaterThan(store.finishCalls, 0)

        store.evidenceNow = offline
        let relaunched = center(store)
        await relaunched.refresh()
        XCTAssertEqual(relaunched.entitlement, .unlocked(.purchased), "offline never locks out a buyer")
    }

    func testPendingAndCancelledLeaveThingsAsTheyAre() async {
        let store = ScriptedPurchaseStore(newCustomer, outcome: .pending)
        let c = center(store)
        await c.refresh()
        await c.buy()
        XCTAssertEqual(c.entitlement, .notUnlocked)
        XCTAssertEqual(c.notice, UnlockText.pending)
        store.outcome = .cancelled
        await c.buy()
        XCTAssertNil(c.notice, "a cancelled purchase needs no comment")
        store.outcome = .unverified
        await c.buy()
        XCTAssertEqual(c.entitlement, .notUnlocked)
        XCTAssertNotNil(c.notice)
        store.failure = URLError(.notConnectedToInternet)
        await c.buy()
        XCTAssertEqual(c.notice, UnlockText.purchaseFailed)
        XCTAssertFalse(c.busy)
    }

    /// The store confirmed the purchase but does not list it yet: the customer has paid and is unlocked, for good.
    func testAConfirmedPurchaseCountsEvenIfTheStoreDoesNotListItYet() async {
        for lagging in [UnlockPurchaseEvidence.none, .unverified, .revoked] {
            try? FileManager.default.removeItem(at: file)
            let store = ScriptedPurchaseStore(newCustomer)
            store.listsPurchases = false
            store.evidenceNow.purchase = lagging
            let c = center(store)
            await c.refresh()
            XCTAssertEqual(c.entitlement, .notUnlocked)
            await c.buy()
            XCTAssertEqual(c.entitlement, .unlocked(.purchased))
            store.evidenceNow.purchase = .none
            let relaunched = center(store)
            await relaunched.refresh()
            XCTAssertEqual(relaunched.entitlement, .unlocked(.purchased))
        }
    }

    /// An App Store call that never returns must not cost more than one short wait after launch.
    func testAStoreThatNeverAnswersCostsOneWaitOnly() async {
        let store = ScriptedPurchaseStore(newCustomer)
        store.hangs = true
        let c = center(store)
        c.start()
        let t = Date()
        await c.waitForFirstAnswer(patience: 0.2)
        for i in 0..<5 {
            let hold = await c.holdReason(for: "r\(i)", patience: 0.2)
            XCTAssertNil(hold)
        }
        c.refreshInBackgroundIfNeeded(now: Date().addingTimeInterval(UnlockCenter.retryInterval + 1))
        XCTAssertLessThan(Date().timeIntervalSince(t), 0.5)
    }

    func testEveryChangeOfTheEntitlementIsReported() async {
        let store = ScriptedPurchaseStore(newCustomer)
        let c = center(store)
        var changes = 0
        c.onChange = { changes += 1 }
        await c.refresh()
        await c.refresh()
        XCTAssertEqual(changes, 1)
        store.evidenceNow.purchase = .owned
        await c.storeChanged()
        store.evidenceNow.purchase = .revoked
        await c.storeChanged()
        XCTAssertEqual(changes, 3)
    }

    /// Ask to Buy approved, a purchase on another Mac, a refund: they all arrive as an update.
    func testAnUpdateFromTheStoreIsActedOn() async {
        let store = ScriptedPurchaseStore(newCustomer, outcome: .pending)
        let c = center(store)
        var unlocked = 0
        c.onUnlocked = { unlocked += 1 }
        await c.refresh()
        await c.buy()
        store.evidenceNow.purchase = .owned
        await c.storeChanged()
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
        XCTAssertNil(c.notice)
        XCTAssertEqual(unlocked, 1)
        store.evidenceNow.purchase = .revoked
        await c.storeChanged()
        XCTAssertEqual(c.entitlement, .notUnlocked)
        let relaunched = center(store)
        store.evidenceNow.purchase = .none
        await relaunched.refresh()
        XCTAssertEqual(relaunched.entitlement, .notUnlocked, "a refund is not undone by an empty answer")
    }

    func testUnknownWritesNotesAndIsAskedAgain() async {
        let store = ScriptedPurchaseStore(offline)
        let c = center(store)
        await c.refresh()
        for i in 0..<12 { c.noteWritten("r\(i)") }
        let hold = await c.holdReason(for: "new")
        XCTAssertNil(hold)
        XCTAssertFalse(c.isHolding)
        store.evidenceNow = newCustomer
        let asked = store.evidenceCalls
        await c.refreshIfNeeded(now: Date())
        XCTAssertEqual(store.evidenceCalls, asked, "not on every scan")
        await c.refreshIfNeeded(now: Date().addingTimeInterval(UnlockCenter.retryInterval + 1))
        XCTAssertEqual(c.entitlement, .notUnlocked)
        XCTAssertTrue(c.isHolding)
    }

    func testNotesWrittenWhileUnlockedAreNotCounted() async {
        let store = ScriptedPurchaseStore(.init(app: .verified(originalVersion: "1.0", environment: .production), purchase: .none))
        let c = center(store)
        await c.refresh()
        c.noteWritten("a")
        XCTAssertEqual(c.allowance.notesUsed, 0)
    }

    func testRestore() async {
        let store = ScriptedPurchaseStore(newCustomer)
        let c = center(store)
        await c.refresh()
        await c.restore()
        XCTAssertEqual(c.notice, UnlockText.nothingToRestore)
        store.evidenceNow.purchase = .owned
        await c.restore()
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
        XCTAssertEqual(store.restoreCalls, 2)
    }

    /// Closing the code sheet unlocks nothing by itself: only what the store then reports does.
    func testAnOfferCode() async {
        let store = ScriptedPurchaseStore(newCustomer)
        let c = center(store)
        await c.refresh()
        await c.codeSheetClosed(failed: true)
        XCTAssertEqual(c.notice, UnlockText.codeFailed)
        XCTAssertFalse(c.entitlement.isUnlocked)
        await c.codeSheetClosed(failed: false)
        XCTAssertEqual(c.notice, UnlockText.codeProcessing)
        XCTAssertFalse(c.entitlement.isUnlocked)
        store.evidenceNow.purchase = .owned
        await c.codeSheetClosed(failed: false)
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
        XCTAssertNil(c.notice)
    }

    /// A store that never answers must not stop recordings from being processed.
    func testASilentStoreDoesNotHoldNotes() async {
        let c = center(ScriptedPurchaseStore(newCustomer))   // refresh never called
        let hold = await c.holdReason(for: "x", patience: 0.05)
        XCTAssertNil(hold)
    }

    func testADamagedFileStartsAfreshAndIsKept() async throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nonsense".utf8).write(to: file)
        let c = center(ScriptedPurchaseStore(newCustomer))
        await c.refresh()
        XCTAssertEqual(c.allowance.notesLeft, 10)
        c.noteWritten("a")
        XCTAssertEqual(center(ScriptedPurchaseStore(newCustomer)).allowance.notesUsed, 1)
    }

    func testTheFirstWaitingNoteIsAnnouncedOnce() async {
        let c = center(ScriptedPurchaseStore(newCustomer))
        XCTAssertTrue(c.shouldAnnounceWaiting())
        XCTAssertFalse(c.shouldAnnounceWaiting())
        XCTAssertFalse(center(ScriptedPurchaseStore(newCustomer)).shouldAnnounceWaiting())
    }
}
