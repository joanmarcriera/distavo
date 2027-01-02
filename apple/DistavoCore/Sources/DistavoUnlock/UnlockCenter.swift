import Combine
import DistavoCore
import Foundation

/// The App Store as `UnlockCenter` needs it. The app target implements it with StoreKit 2 (`StoreKitPurchaseStore`);
/// tests use `ScriptedPurchaseStore`.
@MainActor
public protocol PurchaseStore: AnyObject {
    func evidence() async -> StoreEvidence
    /// The price as the App Store formats it for this customer; nil when it cannot be loaded.
    func price() async -> String?
    func purchase() async throws -> PurchaseOutcome
    /// Restore Purchases. May ask for the Apple Account password, so only ever on a click; `CancellationError` when the
    /// customer closes that question.
    func restore() async throws
    /// Tell the App Store that its transactions were handled. Called once what they mean is saved.
    func finishTransactions() async
    /// One element whenever a transaction arrives from outside a purchase made here: Ask to Buy, another Mac, a refund.
    func changes() -> AsyncStream<Void>
}

public enum PurchaseOutcome: Equatable, Sendable { case completed, pending, cancelled, unverified, unavailable }

/// Holds the entitlement and the count of free notes, and answers the pipeline (`NoteGate`). Its file is one small JSON in
/// Distavo's support folder: which recordings had a free note, and what the store verified earlier. Nothing leaves the Mac.
@MainActor
public final class UnlockCenter: ObservableObject {
    @Published public private(set) var entitlement: Entitlement = .unknown
    @Published public private(set) var price: String?
    @Published public private(set) var busy = false
    /// The answer to the last click, in words; nil when there is nothing to say.
    @Published public private(set) var notice: String?
    @Published private var saved: Saved

    /// Called whenever the entitlement changes, the first answer after launch included.
    public var onChange: (() -> Void)?
    /// Called when the limit goes away (bought, restored, approved): notes that were waiting may be written.
    public var onUnlocked: (() -> Void)?
    public var log: (String) -> Void = { _ in }

    struct Saved: Codable, Equatable {
        /// Recordings that had one of the free notes (a set, so the same recording never counts twice).
        var counted: Set<String> = []
        var memory = UnlockMemory()
        var announcedWaiting = false
    }

    /// An unanswered question is put to the store again after this long, not at every scan.
    public static let retryInterval: TimeInterval = 300

    private let store: PurchaseStore
    private let fileURL: URL
    private var answered = false
    private var lastAsked: Date?
    /// The end of the one wait for the store's first answer.
    private var patienceEnds: Date?
    private var updates: Task<Void, Never>?

    public init(store: PurchaseStore, fileURL: URL) {
        self.store = store
        self.fileURL = fileURL
        saved = (try? JSONDecoder().decode(Saved.self, from: Data(contentsOf: fileURL))) ?? Saved()
    }

    deinit { updates?.cancel() }

    /// At launch: listen before asking, so that nothing that arrives meanwhile is missed.
    public func start() {
        guard updates == nil else { return }
        let changes = store.changes()
        updates = Task { [weak self] in
            for await _ in changes { await self?.storeChanged() }
        }
        Task { await refresh() }
    }

    public var allowance: NoteAllowance { .init(entitlement: entitlement, notesUsed: saved.counted.count) }
    /// New notes have to wait right now.
    public var isHolding: Bool { !allowance.mayWriteNewNote }

    // MARK: The pipeline's questions

    /// Why the note of this recording has to wait, or nil. Right after launch it waits a moment for the store's first
    /// answer; a store that stays silent holds nothing back.
    public func holdReason(for base: String, patience: TimeInterval = 15) async -> String? {
        await waitForFirstAnswer(patience: patience)
        return isHolding && !saved.counted.contains(base) ? UnlockText.hold : nil
    }

    /// One wait in all, however many callers: with a store that never answers, later calls return at once.
    public func waitForFirstAnswer(patience: TimeInterval = 15) async {
        let deadline = patienceEnds ?? Date().addingTimeInterval(patience)
        patienceEnds = deadline
        while !answered, Date() < deadline, !Task.isCancelled { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// A first note was written for this recording. Notes written while unlocked are not counted.
    public func noteWritten(_ base: String) {
        guard !entitlement.isUnlocked, saved.counted.insert(base).inserted else { return }
        save()
    }

    /// True once, ever: the first waiting note is explained in a notification, later ones only where notes are listed.
    public func shouldAnnounceWaiting() -> Bool {
        guard !saved.announcedWaiting else { return false }
        saved.announcedWaiting = true
        save()
        return true
    }

    // MARK: The store

    /// `justBought`: the store has just confirmed a purchase made here. That counts, even if its list is behind.
    public func refresh(justBought: Bool = false) async {
        lastAsked = Date()
        var evidence = await store.evidence()
        if justBought { evidence.purchase = .owned }
        let memory = saved.memory.updated(with: evidence)
        if memory != saved.memory { saved.memory = memory; save() }
        let before = entitlement
        entitlement = UnlockRules.entitlement(evidence, memory: memory)
        answered = true
        if entitlement != before {
            log("Unlock: \(UnlockText.status(entitlement))")
            onChange?()
        }
        if entitlement.isUnlocked, notice != nil { notice = nil }
        if before == .notUnlocked, entitlement != before { onUnlocked?() }
        if !entitlement.isUnlocked, price == nil { price = await store.price() }
    }

    /// Called at every scan; asks the store only while an answer (or the price) is missing.
    public func refreshIfNeeded(now: Date = Date()) async {
        guard entitlement == .unknown || (price == nil && !entitlement.isUnlocked),
              lastAsked.map({ now.timeIntervalSince($0) >= Self.retryInterval }) ?? true else { return }
        await refresh()
    }

    /// The same without waiting: a scan holds the processing lock, and an App Store call can hang.
    public func refreshInBackgroundIfNeeded(now: Date = Date()) {
        Task { await refreshIfNeeded(now: now) }
    }

    func storeChanged(justBought: Bool = false) async {
        await refresh(justBought: justBought)
        await store.finishTransactions()
    }

    public func buy() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do {
            switch try await store.purchase() {
            case .completed: await storeChanged(justBought: true)
            case .pending: notice = UnlockText.pending
            case .cancelled: break
            case .unverified: notice = UnlockText.unverified
            case .unavailable: notice = UnlockText.unavailable
            }
        } catch {
            log("Unlock: the purchase failed (\(error.localizedDescription))")
            notice = UnlockText.purchaseFailed
        }
    }

    public func restore() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        notice = nil
        do { try await store.restore() } catch is CancellationError { return } catch {
            log("Unlock: restore failed (\(error.localizedDescription))")
            await refresh()
            if !entitlement.isUnlocked { notice = UnlockText.restoreFailed }
            return
        }
        await storeChanged()
        if entitlement == .notUnlocked { notice = UnlockText.nothingToRestore }
        if entitlement == .unknown { notice = UnlockText.restoreFailed }
    }

    /// The App Store's own sheet for a code was closed: the store says what it was worth. The sheet also reports success
    /// when nothing was redeemed on some systems, so this never unlocks by itself (unlike `buy`).
    public func codeSheetClosed(failed: Bool) async {
        notice = nil
        await storeChanged()
        if !entitlement.isUnlocked { notice = failed ? UnlockText.codeFailed : UnlockText.codeProcessing }
    }

    /// A count that cannot be saved is only kept until Distavo quits: that errs on the customer's side.
    private func save() {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: fileURL, options: .atomic)
        } catch { log("Unlock: could not save the note count (\(error.localizedDescription))") }
    }
}

#if DEBUG
/// A store that answers what it is told: unit tests, and a DEBUG build in a test home (`DISTAVO_TEST_UNLOCK`).
@MainActor
public final class ScriptedPurchaseStore: PurchaseStore {
    public var evidenceNow: StoreEvidence
    public var outcome: PurchaseOutcome
    public var failure: Error?
    /// false = a completed purchase is confirmed but not listed.
    public var listsPurchases = true
    /// `evidence()` never returns.
    public var hangs = false
    public var finished: () -> Void = {}
    public private(set) var evidenceCalls = 0, restoreCalls = 0, finishCalls = 0

    public init(_ evidence: StoreEvidence, outcome: PurchaseOutcome = .completed) {
        evidenceNow = evidence; self.outcome = outcome
    }

    public func evidence() async -> StoreEvidence {
        evidenceCalls += 1
        while hangs, !Task.isCancelled { try? await Task.sleep(nanoseconds: 50_000_000) }
        return evidenceNow
    }
    /// `DISTAVO_TEST_PRICE` stands in for the store's price in a screenshot.
    public func price() async -> String? { ProcessInfo.processInfo.environment["DISTAVO_TEST_PRICE"] ?? "£0.00 (test)" }
    public func purchase() async throws -> PurchaseOutcome {
        if let failure { throw failure }
        if outcome == .completed, listsPurchases { evidenceNow.purchase = .owned }
        return outcome
    }
    public func restore() async throws { restoreCalls += 1; if let failure { throw failure } }
    public func finishTransactions() async { finishCalls += 1; finished() }
    public func changes() -> AsyncStream<Void> { AsyncStream { _ in } }
}
#endif

/// The store of a test home, where nothing ever talks to the App Store: `DISTAVO_TEST_UNLOCK=new|bought|paid|offline`,
/// `new` when it is not set. nil outside a test home, and always in a Release build (the app target has no DEBUG
/// condition of its own, this package does).
@MainActor
public func testHomePurchaseStore() -> PurchaseStore? {
    #if DEBUG
    guard Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    else { return nil }
    let newer: AppPurchaseEvidence = .verified(originalVersion: UnlockRules.firstFreeVersion, environment: .production)
    switch ProcessInfo.processInfo.environment["DISTAVO_TEST_UNLOCK"] {
    case "bought": return ScriptedPurchaseStore(.init(app: newer, purchase: .owned))
    case "paid": return ScriptedPurchaseStore(.init(app: .verified(originalVersion: "1.0", environment: .production), purchase: .none))
    case "offline": return ScriptedPurchaseStore(.init(app: .unavailable, purchase: .none))
    default: return ScriptedPurchaseStore(.init(app: newer, purchase: .none))
    }
    #else
    return nil
    #endif
}
