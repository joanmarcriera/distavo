import AppKit
import XCTest
import StoreKit
import StoreKitTest
import DistavoUnlock
@testable import Host

/// Real StoreKit 2 calls against Apple's local test store: the app's own StoreKitPurchaseStore and UnlockCenter.
/// Run with ops/test-purchase.sh; not part of the app or of `swift test`.
@MainActor final class PurchaseTests: XCTestCase {
    var session: SKTestSession!
    /// StoreKit refuses a purchase (`invalidPresentationContext`) in an app that has no window. In Distavo the button is in one.
    static let window: NSWindow = { let w = NSWindow(contentRect: .init(x: 200, y: 200, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false); w.isReleasedWhenClosed = false; return w }()
    override func setUp() async throws {
        session = try SKTestSession(contentsOf: Bundle(for: Self.self).url(forResource: "DistavoUnlock", withExtension: "storekit")!)
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        Self.window.orderFront(nil)
    }
    func center() -> UnlockCenter {
        UnlockCenter(store: StoreKitPurchaseStore(), fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).json"))
    }
    func show(_ s: String, _ c: UnlockCenter) async { print("RESULT \(s): \(c.entitlement) price=\(c.price ?? "nil") notice=\(c.notice ?? "nil") evidence=\(await StoreKitPurchaseStore().evidence())") }

    func testBuyThenRefund() async throws {
        let c = center(); await c.refresh(); await show("before", c)
        XCTAssertNotEqual(c.entitlement, .unlocked(.purchased))
        await c.buy(); await show("after buying", c)
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
        let again = center(); await again.refresh(); await show("new launch", again)
        XCTAssertEqual(again.entitlement, .unlocked(.purchased))
        try session.refundTransaction(identifier: UInt(session.allTransactions().first!.identifier))
        try await Task.sleep(nanoseconds: 1_500_000_000)
        await c.refresh(); await show("after refund", c)
        XCTAssertNotEqual(c.entitlement, .unlocked(.purchased))
    }
    func testAskToBuy() async throws {
        session.askToBuyEnabled = true
        let c = center(); c.start(); await c.refresh(); await c.buy(); await show("asked", c)
        XCTAssertNotEqual(c.entitlement, .unlocked(.purchased))
        try session.approveAskToBuyTransaction(identifier: UInt(session.allTransactions().first!.identifier))
        try await Task.sleep(nanoseconds: 3_000_000_000); await show("approved, no refresh called", c)
        XCTAssertEqual(c.entitlement, .unlocked(.purchased))
    }
    func testFailure() async throws {
        session.failTransactionsEnabled = true
        let c = center(); await c.refresh(); await c.buy(); await show("failed", c)
        XCTAssertNotEqual(c.entitlement, .unlocked(.purchased)); XCTAssertFalse(c.busy)
    }
}
