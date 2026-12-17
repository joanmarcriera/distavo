import Foundation
import EventKit
import DistavoCore

// EventKit side of scheduled recording (Vikunja #4004-#4008). READ-ONLY, like `EventKitCalendarProvider`, and it
// never asks for permission: without full access (`CalendarAccess.granted`) it returns [] and nothing is offered.
// The permission is requested from Settings only ("Allow calendar access…").
//
// What it maps: id, recurrence (a recurring meeting's occurrences share `eventIdentifier`, so that id is the
// series id), times, all-day, status, the user's own answer, organiser, calendar kind (the same trust mapping as
// calendar titling), the attendee COUNT, and url/location/notes. Those three texts are read only so
// `MeetingSchedule.hasCallLink` can look for a Meet/Teams/Zoom/Webex link: they are never shown, stored or sent
// anywhere. The title is shown only after `MeetingSchedule.safeTitle` and never goes into a prompt.
// Which events qualify and what to do about them is decided by DistavoCore (`MeetingSchedule.candidates`).
enum ScheduleEventProvider {
    /// Today's events from the readable calendars (`calendarIDs` empty = all), [] without access.
    static func todaysEvents(calendarIDs: [String], now: Date = Date()) -> [ScheduleEvent] {
        let provider = EventKitCalendarProvider.shared
        guard provider.access == .granted else { return [] }
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: now)
        guard let dayEnd = cal.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        let chosen = calendarIDs.isEmpty ? nil : provider.store.calendars(for: .event).filter { calendarIDs.contains($0.calendarIdentifier) }
        if let chosen, chosen.isEmpty { return [] }   // calendars were picked but none exists any more: offer nothing
        let predicate = provider.store.predicateForEvents(withStart: dayStart, end: dayEnd, calendars: chosen)
        return provider.store.events(matching: predicate).map { event in
            let id = event.eventIdentifier ?? event.calendarItemIdentifier
            let me = event.attendees?.first(where: { $0.isCurrentUser })
            return ScheduleEvent(
                id: id,
                seriesID: event.hasRecurrenceRules ? id : nil,
                title: event.title ?? "",
                start: event.startDate, end: event.endDate,
                isAllDay: event.isAllDay,
                status: event.status == .canceled ? .cancelled : .normal,
                selfStatus: EventKitCalendarProvider.selfStatus(of: me),
                isOrganiser: event.organizer?.isCurrentUser ?? false,
                calendarKind: EventKitCalendarProvider.calendarKind(of: event),
                attendeeCount: event.attendees?.count ?? 0,
                url: event.url?.absoluteString ?? "",
                location: event.location ?? "",
                notes: event.notes ?? "")
        }
    }
}
