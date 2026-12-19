import SwiftUI
import AppKit
import DistavoCore

/// Recording pane, "Scheduled recording" section (Vikunja #4008): the one place that switches on calendar-driven
/// recording and says how it behaves. Everything here edits `Config.schedule` (`ScheduleConfig`, pure and tested
/// in DistavoCore); the pane only renders it. Off by default, like every 1.17+ option. Which calendars are
/// consulted is the Notes > Calendar list (`calendar.calendars`), shared on purpose so there is one answer.
/// macOS is asked for Calendar access only when the user presses "Allow calendar access…" here (or in Notes).
/// Spec: docs/scheduled-recording.md. Adapted from the Auto-record 8 branch (b63da16).
struct ScheduledRecordingSection: View {
    @ObservedObject var model: SettingsModel
    @State private var access = EventKitCalendarProvider.shared.access

    private var schedule: Binding<ScheduleConfig> { $model.draft.schedule }

    /// Digest time as a `Date` (today at that minute) for the DatePicker; only hour/minute are read back.
    private var digestTime: Binding<Date> {
        Binding(
            get: {
                let m = model.draft.schedule.digestAtMinute
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                model.draft.schedule.digestAtMinute = (c.hour ?? 8) * 60 + (c.minute ?? 0)
            })
    }

    var body: some View {
        TourSection("Scheduled recording", anchor: "scheduled-recording") {
            Toggle("Offer to record my calendar meetings", isOn: schedule.enabled)
                .withHelp("Looks at today's calendar for meetings with a call link (Meet, Teams, Zoom, Webex) or at least two attendees, and either reminds you when one starts or starts the recorder for you. Only events you organise or have accepted are used. Distavo only reads your calendar, and nothing leaves your Mac. macOS asks for permission the first time you press Allow calendar access.")
            if model.draft.schedule.enabled {
                accessRow
                DatePicker("Morning summary at", selection: digestTime, displayedComponents: .hourAndMinute)
                    .withHelp("Once a day, at this time (or when the Mac wakes after it), one notification says how many meetings you have today and opens Today's Meetings, where you choose per meeting to skip, be reminded, or record automatically. Nothing appears on days without meetings.")
                Picker("Meetings with no choice", selection: schedule.defaultPlan) {
                    Text("Remind me when it starts").tag(RecordPlan.remind)
                    Text("Record automatically").tag(RecordPlan.record)
                    Text("Do nothing").tag(RecordPlan.skip)
                }
                .withHelp("What happens to a meeting you did not choose for. A reminder has a Record button; automatic recording waits for the call to start (when Meeting detection is on), and falls back to a reminder if no call is heard within about 10 minutes. Automatic recording always shows a Recording started notification. You are responsible for telling the other participants that they are being recorded.")
                Picker("Stop", selection: schedule.stopBehaviour) {
                    Text("When the call ends").tag(StopBehaviour.whenCallEnds)
                    Text("Ask me after the scheduled end").tag(StopBehaviour.askAtScheduledEnd)
                }
                .withHelp("How a recording that the schedule started should end. The calendar end never stops a recording by itself, so a 30-minute meeting that runs 45 is not cut. \"When the call ends\": about a minute after the call app lets go of the microphone, and only if it held the microphone for a while first (an in-person meeting is never stopped this way, and a call in a browser only counts when the browser option in Meeting detection is on). \"Ask me\": one notification at the scheduled end, and one more 30 minutes later if it still runs. A recording you started yourself is never touched.")
                SettingCaption("Applies only to recordings the schedule started (automatic, or the Record button of a reminder). With notifications not allowed there is no question: stop from the menu.")
                SettingCaption("Calendars consulted: the ones chosen in Notes > Calendar (all by default). \"Today's Meetings…\" in the menu bar menu lists today's meetings and keeps the always-do-this choices for recurring ones.")
            }
        }
        .onAppear { access = EventKitCalendarProvider.shared.access }
    }

    @ViewBuilder private var accessRow: some View {
        HStack {
            switch access {
            case .granted:
                Label("Calendar access allowed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            case .notDetermined:
                Text("Distavo has not asked for calendar access yet.").foregroundStyle(.secondary)
                Spacer()
                Button("Allow calendar access…") {
                    Task { access = await EventKitCalendarProvider.shared.requestAccess() }
                }
            case .denied, .restricted:
                Text(access == .denied ? "Calendar access is off." : "Calendar access is restricted on this Mac.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Open System Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        }
        if access != .granted {
            SettingCaption("Until access is allowed, no meetings are offered.")
        }
    }
}
