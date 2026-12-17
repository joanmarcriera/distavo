// ScheduleOfferDedupe.swift — one BANNER per call (docs/scheduled-recording.md, "What the schedule will not do").
//
// With Meeting detection on, a "Remind me" meeting could raise two banners for one call: the schedule's "<title> starts
// now. Record?" and detection's "<app> is using the microphone. Record this call?". Pure rules, fake-clock tested.
// The rule of the review of 5 Dec 2026: the owner is NEVER left without a prompt. Nothing is consumed; a banner is
// skipped only while the other one is demonstrably there, and the menu item always remains:
//  - Detection's offer always becomes its menu item (`MeetingDetectionController.pendingOffer`); only its BANNER is
//    skipped, and only when the schedule POSTED a reminder less than `window` (5 min) ago for a "Remind me" meeting
//    that has a call link and is still on. A reminder not yet posted never holds anything back; an in-person meeting
//    or one without a link never touches a detection offer.
//  - The schedule's reminder is dropped only while detection's offer is pending RIGHT NOW (not after "Not now", a banner
//    that timed out or was dismissed) and the meeting has a call link. The occurrence still becomes the menu line
//    "Now: <title> - Record" (`ScheduleTicker.offered`).
import Foundation

public enum ScheduleOfferDedupe {
    /// How long a posted reminder covers a detection banner.
    public static let window: TimeInterval = 300

    /// The schedule's reminder for `candidate` is not posted: detection's own offer is up for this call.
    public static func suppressScheduleReminder(_ candidate: RecordCandidate, detectionOfferPending: Bool) -> Bool {
        candidate.hasCallLink && detectionOfferPending
    }

    /// Detection's banner is skipped (its menu item stays): the schedule posted a reminder for this call a moment ago.
    public static func suppressDetectionBanner(candidates: [RecordCandidate], remindedAt: [String: Date], now: Date) -> Bool {
        candidates.contains { c in
            guard c.plan == .remind, c.hasCallLink, now < c.scheduledEnd, let at = remindedAt[c.occurrenceKey] else { return false }
            let age = now.timeIntervalSince(at)
            return age >= 0 && age < window
        }
    }
}
