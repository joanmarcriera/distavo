import Foundation

// The rules of the one-time unlock (docs/unlock-design.md): who has it, how many free notes are left, and what is said
// about it. Pure: no StoreKit, no files, no UI. A module of its own so that only the App Store target links it.
//
//   * Recording and transcription are free without limit. The first `freeNotes` notes are free.
//   * Whoever got the app before it became free keeps everything (`firstFreeVersion`).
//   * What cannot be verified never locks anybody out: `.unknown` writes notes, and the store is asked again later.

public enum UnlockRules {
    public static let productID = "uk.co.riera.distavo.unlock"
    public static let freeNotes = 10

    /// The first version that people get for free. Everybody whose FIRST download was an earlier version keeps everything.
    /// It must be HIGHER than the version on sale at the moment the price is switched to free, otherwise people who paid
    /// for that version are taken for free users (docs/unlock-design.md, "Release order"). Provisional: confirm it
    /// before the build that carries it is submitted.
    public static let firstFreeVersion = "1.29.0"

    public static func entitlement(_ evidence: StoreEvidence, memory: UnlockMemory,
                                   firstFreeVersion: String = UnlockRules.firstFreeVersion) -> Entitlement {
        if evidence.purchase == .owned { return .unlocked(.purchased) }
        let paid = paidUpFront(evidence.app, firstFreeVersion: firstFreeVersion)
        if paid == true || memory.paidUpFront { return .unlocked(.paidUpFront) }
        // An empty or unverifiable answer is not a refund: only a revoked transaction ends a purchase seen before.
        if evidence.purchase != .revoked, let bought = memory.purchasedIn {
            guard case .verified(_, let environment) = evidence.app, environment != bought else { return .unlocked(.purchased) }
        }
        return paid == nil ? .unknown : .notUnlocked
    }

    /// nil = cannot be told. Outside the real store the original version is always "1.0" (App Review and TestFlight
    /// included), so there it proves nothing and counts as a new customer.
    static func paidUpFront(_ app: AppPurchaseEvidence, firstFreeVersion: String) -> Bool? {
        guard case .verified(let original, let environment) = app else { return nil }
        guard environment == .production else { return false }
        guard let original = AppVersion(original), let first = AppVersion(firstFreeVersion) else { return nil }
        return original < first
    }
}

/// "1.27.0" compared number by number; missing parts are 0, so 1.27 == 1.27.0. nil for anything else.
public struct AppVersion: Comparable {
    let parts: [Int]

    public init?(_ text: String) {
        var parts: [Int] = []
        for piece in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard !piece.isEmpty, piece.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(piece) else { return nil }
            parts.append(n)
        }
        while parts.count > 1, parts.last == 0 { parts.removeLast() }
        self.parts = parts
    }

    public static func < (a: AppVersion, b: AppVersion) -> Bool { a.parts.lexicographicallyPrecedes(b.parts) }
}

public enum StoreEnvironment: String, Codable, Sendable { case production, sandbox, xcode }

/// What the store says about the download of the app itself.
public enum AppPurchaseEvidence: Equatable, Sendable {
    /// `originalVersion`: on macOS the marketing version (CFBundleShortVersionString) first downloaded.
    case verified(originalVersion: String, environment: StoreEnvironment)
    case unavailable
}

/// What the store says about the unlock.
public enum UnlockPurchaseEvidence: Equatable, Sendable { case owned, revoked, unverified, none }

public struct StoreEvidence: Equatable, Sendable {
    public var app: AppPurchaseEvidence
    public var purchase: UnlockPurchaseEvidence
    public init(app: AppPurchaseEvidence, purchase: UnlockPurchaseEvidence) { self.app = app; self.purchase = purchase }
}

public enum Entitlement: Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case purchased, paidUpFront }
    case unlocked(Reason)
    case notUnlocked
    case unknown

    public var isUnlocked: Bool { if case .unlocked = self { return true }; return false }
}

/// What verified evidence showed earlier, so that being offline takes nothing away.
public struct UnlockMemory: Codable, Equatable, Sendable {
    public var paidUpFront: Bool
    /// Where the unlock was bought: a test purchase does not unlock the real app.
    public var purchasedIn: StoreEnvironment?

    public init(paidUpFront: Bool = false, purchasedIn: StoreEnvironment? = nil) {
        self.paidUpFront = paidUpFront; self.purchasedIn = purchasedIn
    }

    public func updated(with evidence: StoreEvidence, firstFreeVersion: String = UnlockRules.firstFreeVersion) -> UnlockMemory {
        var next = self
        if UnlockRules.paidUpFront(evidence.app, firstFreeVersion: firstFreeVersion) == true { next.paidUpFront = true }
        switch evidence.purchase {
        case .owned:
            if case .verified(_, let environment) = evidence.app { next.purchasedIn = environment }
            else if next.purchasedIn == nil { next.purchasedIn = .production }
        case .revoked: next.purchasedIn = nil
        case .unverified, .none: break
        }
        return next
    }
}

public struct NoteAllowance: Equatable, Sendable {
    public var entitlement: Entitlement
    public var notesUsed: Int
    public init(entitlement: Entitlement, notesUsed: Int) { self.entitlement = entitlement; self.notesUsed = notesUsed }

    /// nil = no limit applies.
    public var notesLeft: Int? { entitlement == .notUnlocked ? max(0, UnlockRules.freeNotes - notesUsed) : nil }
    public var mayWriteNewNote: Bool { notesLeft != 0 }
}

/// Every sentence about the unlock, in one place. The price is always the one the App Store returned.
public enum UnlockText {
    /// The one quiet line; nil when there is nothing to say.
    public static func line(_ allowance: NoteAllowance) -> String? {
        guard let left = allowance.notesLeft else { return nil }
        return left == 0 ? "The \(UnlockRules.freeNotes) free notes are used" : "\(left) of \(UnlockRules.freeNotes) free notes left"
    }

    public static func terms(price: String?) -> String {
        "Recording and transcription are free, with no limit. Your first \(UnlockRules.freeNotes) notes are free too. "
            + "After that, writing new notes costs " + (price.map { "\($0) once" } ?? "a single payment")
            + ". It is not a subscription. Regenerating a note never counts, and everything you already have stays yours."
    }

    public static func status(_ entitlement: Entitlement) -> String {
        switch entitlement {
        case .unlocked(.purchased): return "Unlocked. Thank you for buying Distavo."
        case .unlocked(.paidUpFront): return "Unlocked. Everything is included with your copy of Distavo."
        case .notUnlocked: return "Not unlocked"
        case .unknown: return "Distavo could not check with the App Store yet. Your notes are written as usual, and it will check again later."
        }
    }

    public static func waiting(_ count: Int) -> String { count == 1 ? "1 note is waiting" : "\(count) notes are waiting" }

    /// Why a recording has no note yet (queue, log).
    public static let hold = "Transcribed. The note is waiting: the free notes are used"
    public static let waitingExplained = "The recording and its transcript are saved, and you can open the transcript now. "
        + "The note is written automatically once Distavo is unlocked."

    public static let pending = "Your purchase is waiting for approval. Nothing else to do: the notes are written as soon as it is approved."
    public static let purchaseFailed = "The purchase did not go through. Check your internet connection and try again."
    public static let unverified = "The App Store's answer could not be verified, so nothing was unlocked. Try Restore Purchases in a few minutes."
    public static let unavailable = "The App Store is not offering the unlock right now. Try again later."
    public static let nothingToRestore = "No earlier purchase was found for this Apple Account."
    public static let codeFailed = "The code could not be used. Check it and try again, or redeem it in the App Store."
    public static let codeProcessing = "If the App Store accepted your code, the unlock arrives in a moment."
    public static let restoreFailed = "The App Store could not be reached. Try again later."
}
