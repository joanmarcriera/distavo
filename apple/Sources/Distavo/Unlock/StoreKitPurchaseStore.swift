// The "free with a one-time unlock" prototype (docs/unlock-design.md). Compiled only with DISTAVO_UNLOCK_FLAG=UNLOCK_ENABLED,
// which only configs/AppStore.xcconfig reads.
#if UNLOCK_ENABLED
#if !EDITION_APPSTORE
#error("UNLOCK_ENABLED belongs to the App Store edition only")
#endif
import DistavoUnlock
import Foundation
import StoreKit

/// `PurchaseStore` on StoreKit 2: the only file that talks to the App Store. It reports what the store says; every
/// decision is in `UnlockRules`.
@MainActor
final class StoreKitPurchaseStore: PurchaseStore {
    private var product: Product?

    func evidence() async -> StoreEvidence { StoreEvidence(app: await appEvidence(), purchase: await purchaseEvidence()) }

    private func appEvidence() async -> AppPurchaseEvidence {
        // `shared` never asks for a password; `refresh()` does, so that one is left to Restore Purchases.
        guard case .verified(let app)? = try? await AppTransaction.shared else { return .unavailable }
        let environment: StoreEnvironment
        switch app.environment {
        case .production: environment = .production
        case .xcode: environment = .xcode
        default: environment = .sandbox
        }
        return .verified(originalVersion: app.originalAppVersion, environment: environment)
    }

    private func purchaseEvidence() async -> UnlockPurchaseEvidence {
        var unverified = false
        for await result in Transaction.currentEntitlements {
            switch result {
            case .verified(let t) where t.productID == UnlockRules.productID: return t.revocationDate == nil ? .owned : .revoked
            case .unverified(let t, _) where t.productID == UnlockRules.productID: unverified = true
            default: continue
            }
        }
        // A refunded purchase is simply absent above; only its own transaction says that it was refunded.
        if case .verified(let last)? = await Transaction.latest(for: UnlockRules.productID) {
            return last.revocationDate == nil ? .owned : .revoked
        }
        return unverified ? .unverified : .none
    }

    private func loadProduct() async throws -> Product? {
        if product == nil { product = try await Product.products(for: [UnlockRules.productID]).first }
        return product
    }

    func price() async -> String? { (try? await loadProduct())?.displayPrice }

    func purchase() async throws -> PurchaseOutcome {
        guard let product = try await loadProduct() else { return .unavailable }
        switch try await product.purchase() {
        case .success(.verified): return .completed   // finished by `finishTransactions`, once it is saved
        case .success(.unverified): return .unverified
        case .pending: return .pending
        case .userCancelled: return .cancelled
        @unknown default: return .cancelled
        }
    }

    func restore() async throws {
        do {
            try await AppStore.sync()
            if case .unavailable = await appEvidence() { _ = try await AppTransaction.refresh() }
        } catch StoreKitError.userCancelled { throw CancellationError() }
    }

    func finishTransactions() async {
        for await result in Transaction.unfinished {
            if case .verified(let t) = result, t.productID == UnlockRules.productID { await t.finish() }
        }
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            let task = Task { for await _ in Transaction.updates { continuation.yield() } }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
#endif
