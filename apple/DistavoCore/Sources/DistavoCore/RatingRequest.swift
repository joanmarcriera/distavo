import Foundation

/// When the App Store edition may ask for a rating with Apple's own dialog: somebody who has several notes is reading
/// them, nothing is being recorded, no note is held back, and it was not asked for this version or in the last four
/// months. Apple shows the dialog at most three times a year and may show nothing.
public enum RatingRequest {
    public static let minimumNotes = 5
    static let pause: TimeInterval = 120 * 86_400

    public struct Asked: Codable, Equatable, Sendable {
        public var version: String
        public var at: Date
        public init(version: String, at: Date) { self.version = version; self.at = at }
    }

    public static func isDue(notes: Int, busy: Bool, last: Asked?, version: String, now: Date) -> Bool {
        guard notes >= minimumNotes, !busy else { return false }
        guard let last else { return true }
        return last.version != version && now.timeIntervalSince(last.at) >= pause
    }
}
