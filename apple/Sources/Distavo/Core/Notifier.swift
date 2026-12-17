import AppKit
import Foundation
import UserNotifications
import DistavoCore

/// Thin wrapper over UserNotifications (replaces rumps.notification).
///
/// Also the `UNUserNotificationCenterDelegate`, needed for the actionable
/// silence notification (Vikunja #2665): "Stop recording" / "Keep recording"
/// buttons on a "still recording?" suggestion. Notification actions and the
/// delegate are sandbox-safe and need no extra entitlement, so this is the
/// same in every edition.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// The user's choice on a silence notification: `SilenceNoticeAction` (DistavoCore, D027) maps the
    /// three buttons (Stop and keep / Keep recording / Stop and discard).
    static let silenceCategory = "distavo.silence"
    /// Fixed identifier so the suggestion never stacks and can be withdrawn.
    static let silenceIdentifier = "distavo.silence"

    /// Meeting auto-detect offer (Vikunja #2945): "Record" / "Not now".
    enum MeetingAction { case record, notNow }
    static let meetingCategory = "distavo.meeting"
    static let meetingIdentifier = "distavo.meeting"
    private static let recordActionID = "distavo.meeting.record"
    private static let notNowActionID = "distavo.meeting.notnow"
    /// Called on the main actor when the user taps a meeting action.
    @MainActor var onMeetingAction: ((MeetingAction) -> Void)?

    /// Scheduled recording (docs/scheduled-recording.md): the morning digest ("Open" / a tap on it opens Today's
    /// Meetings), the at-start reminder ("Record", carrying its occurrence) and "<title> was due to end. Still
    /// recording." ("Stop" / "Keep Recording", carrying the occurrence; a plain tap does nothing).
    enum ScheduleAction { case record(occurrence: String?), openToday, stopScheduled(occurrence: String), keepScheduled(occurrence: String) }
    static let scheduleDigestCategory = "distavo.schedule.digest"
    static let scheduleRemindCategory = "distavo.schedule.remind"
    static let scheduleEndCategory = "distavo.schedule.end"
    static let scheduleDigestIdentifier = "distavo.schedule.digest"
    private static let scheduleOpenActionID = "distavo.schedule.open"
    private static let scheduleRecordActionID = "distavo.schedule.record"
    private static let scheduleStopActionID = "distavo.schedule.end.stop"
    private static let scheduleKeepActionID = "distavo.schedule.end.keep"
    @MainActor var onScheduleAction: ((ScheduleAction) -> Void)?

    /// Called on the main actor when the user taps a silence action.
    @MainActor var onSilenceAction: ((SilenceNoticeAction) -> Void)?

    /// "Your microphone is silent" (#3930): the buttons depend on the diagnosis, so there is one category per button
    /// set (`MicNoticePlan.allCategories`). The click carries the recording's token and the settings pane to open.
    /// Called on the main actor.
    static let micIdentifier = "distavo.micsilent"
    @MainActor var onMicAction: ((MicNoticeButton, _ token: String?, _ settings: MicSettingsTarget) -> Void)?

    /// "Who was in your 14:30 meeting?" (Ask Me Later) and "Who is in <file>?" (dropped file): a click, or the
    /// "Answer…" button, opens the participants form for that base. One notification per base, so a repeat
    /// replaces the first and an answer withdraws it.
    enum NamesKind: String { case later, dropped }
    static let namesCategory = "distavo.names"
    private static let namesActionID = "distavo.names.answer"
    /// Called on the main actor with the kind and the recording's base.
    @MainActor var onNamesAction: ((NamesKind, String) -> Void)?

    /// Become the notification delegate and register the silence category.
    /// Call once at launch, before the first notification is posted.
    func configure() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // "Stop and discard" opens the confirmation (discard() asks first), so it brings the app forward.
        let silenceActions = SilenceNoticeAction.buttons.map { button in
            UNNotificationAction(identifier: button.id, title: button.title,
                                 options: button.id == SilenceNoticeAction.stopDiscardID ? [.destructive, .foreground] : [])
        }
        let micCategories = MicNoticePlan.allCategories.map { plan in
            UNNotificationCategory(
                identifier: plan.categoryID,
                // "Switch Input…" opens a chooser, so it brings the app forward; the others act without it.
                actions: plan.buttons.map { UNNotificationAction(identifier: $0.rawValue, title: $0.title,
                                                                 options: $0 == .switchInput ? [.foreground] : []) },
                intentIdentifiers: [], options: [])
        }
        center.setNotificationCategories(Set(micCategories + [
            UNNotificationCategory(identifier: Self.silenceCategory,
                                   actions: silenceActions, intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.meetingCategory,
                                   actions: [UNNotificationAction(identifier: Self.recordActionID,
                                                                  title: "Record", options: [.foreground]),
                                             UNNotificationAction(identifier: Self.notNowActionID,
                                                                  title: "Not now", options: [])],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.scheduleDigestCategory,
                                   actions: [UNNotificationAction(identifier: Self.scheduleOpenActionID,
                                                                  title: "Open", options: [.foreground])],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.scheduleRemindCategory,
                                   actions: [UNNotificationAction(identifier: Self.scheduleRecordActionID,
                                                                  title: "Record", options: [.foreground])],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.scheduleEndCategory,
                                   actions: [UNNotificationAction(identifier: Self.scheduleStopActionID,
                                                                  title: "Stop", options: []),
                                             UNNotificationAction(identifier: Self.scheduleKeepActionID,
                                                                  title: "Keep Recording", options: [])],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.namesCategory,
                                   actions: [UNNotificationAction(identifier: Self.namesActionID,
                                                                  title: "Answer…", options: [.foreground])],
                                   intentIdentifiers: [], options: []),
        ]))
    }

    private static func namesIdentifier(_ kind: NamesKind, _ base: String) -> String { "distavo.names.\(kind.rawValue).\(base)" }

    /// Post (or replace) the participants question for `base`; `userInfo` carries what the click needs.
    func notifyNames(kind: NamesKind, base: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.namesCategory
        content.userInfo = ["kind": kind.rawValue, "base": base]
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.namesIdentifier(kind, base), content: content, trigger: nil))
    }

    func removeNamesNotification(kind: NamesKind, base: String) {
        let center = UNUserNotificationCenter.current()
        let id = Self.namesIdentifier(kind, base)
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(
            identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Post (or replace) the silence suggestion with its two actions.
    func notifySilence(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.silenceCategory
        let request = UNNotificationRequest(
            identifier: Self.silenceIdentifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Post (or replace) the "your microphone is silent" warning with the buttons of `plan`. One at a time: a second
    /// recording's warning replaces a left-over one, and `removeMicNotification` withdraws it when the recording ends.
    func notifyMicSilent(title: String, body: String, plan: MicNoticePlan, token: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = plan.categoryID
        content.userInfo = ["mic_token": token, "mic_settings": plan.settings.rawValue]
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.micIdentifier, content: content, trigger: nil))
    }

    func removeMicNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.micIdentifier])
        center.removePendingNotificationRequests(withIdentifiers: [Self.micIdentifier])
    }

    /// Withdraw the silence suggestion (sound resumed, Keep, or any stop).
    func removeSilenceNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.silenceIdentifier])
        center.removePendingNotificationRequests(withIdentifiers: [Self.silenceIdentifier])
    }

    /// Post (or replace) the "call detected - record it?" offer (Vikunja #2945).
    func notifyMeeting(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.meetingCategory
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: Self.meetingIdentifier, content: content, trigger: nil))
    }

    /// The once-a-day "You have N meetings today" (no titles in it).
    func notifyScheduleDigest(title: String, body: String) {
        post(title: title, body: body, category: Self.scheduleDigestCategory, id: Self.scheduleDigestIdentifier)
    }

    /// "<title> starts now. Record?" with a Record button; one per occurrence so two at once do not replace each other.
    func notifyScheduleReminder(title: String, body: String, occurrence: String) {
        post(title: title, body: body, category: Self.scheduleRemindCategory, id: "distavo.schedule.remind." + occurrence,
             occurrence: occurrence)
    }

    /// "<title> was due to end. Still recording." with Stop and Keep Recording; one per occurrence.
    func notifyScheduleEnd(title: String, body: String, occurrence: String) {
        post(title: title, body: body, category: Self.scheduleEndCategory, id: Self.scheduleEndIdentifier(occurrence),
             occurrence: occurrence)
    }

    /// Withdraw the delivered question: the recording it was about ended (by any route) or the schedule was switched off.
    func removeScheduleEndNotification(occurrence: String) {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.scheduleEndIdentifier(occurrence)])
        center.removePendingNotificationRequests(withIdentifiers: [Self.scheduleEndIdentifier(occurrence)])
    }

    private static func scheduleEndIdentifier(_ occurrence: String) -> String { "distavo.schedule.end." + occurrence }

    private func post(title: String, body: String, category: String, id: String, occurrence: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        if let occurrence { content.userInfo = ["occurrence": occurrence] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    func removeMeetingNotification() {
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [Self.meetingIdentifier])
        center.removePendingNotificationRequests(withIdentifiers: [Self.meetingIdentifier])
    }

    /// True when the user has allowed banners (so the offer can be a notification;
    /// otherwise the caller falls back to a menu-bar hint).
    static func notificationsAllowed() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        default: return false
        }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// Distavo is a menu-bar app that is always "foreground": show banners anyway.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions { [.banner, .list] }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let category = response.notification.request.content.categoryIdentifier
        // The silent-microphone warning: only its three buttons act; a plain tap or a dismissal does nothing.
        if category.hasPrefix(MicNoticePlan.categoryPrefix) {
            guard let button = MicNoticeButton(actionID: response.actionIdentifier) else { return }
            let info = response.notification.request.content.userInfo
            let token = info["mic_token"] as? String
            let settings = (info["mic_settings"] as? String).flatMap(MicSettingsTarget.init(rawValue:)) ?? .soundInput
            // "Open Microphone Settings" needs nothing from the recorder, so it is done here: a click that launched the app
            // (the delegate answers before `onMicAction` is set) still opens it. Only on the owner's click.
            if button == .openSettings {
                if let url = URL(string: settings.urlString) {
                    RunLoop.main.perform(inModes: [.common]) { NSWorkspace.shared.open(url) }
                }
                return
            }
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.onMicAction?(button, token, settings) }
            }
            return
        }
        let occurrence = response.notification.request.content.userInfo["occurrence"] as? String
        let schedule: ScheduleAction? = switch (category, response.actionIdentifier) {
        case (Self.scheduleDigestCategory, Self.scheduleOpenActionID),
             (Self.scheduleDigestCategory, UNNotificationDefaultActionIdentifier): .openToday
        case (Self.scheduleRemindCategory, Self.scheduleRecordActionID): .record(occurrence: occurrence)
        // A plain tap on the end question (or a dismissal) does nothing: only the two buttons act.
        case (Self.scheduleEndCategory, Self.scheduleStopActionID): occurrence.map { .stopScheduled(occurrence: $0) }
        case (Self.scheduleEndCategory, Self.scheduleKeepActionID): occurrence.map { .keepScheduled(occurrence: $0) }
        default: nil
        }
        if let schedule {
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.onScheduleAction?(schedule) }
            }
            return
        }
        let meeting: MeetingAction? = switch response.actionIdentifier {
        case Self.recordActionID: .record
        case Self.notNowActionID: .notNow
        default: nil
        }
        if let meeting {
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.onMeetingAction?(meeting) }
            }
            return
        }
        // The participants question: the banner itself or its "Answer…" button opens the form (a dismissal does not).
        let info = response.notification.request.content.userInfo
        if response.notification.request.content.categoryIdentifier == Self.namesCategory,
           response.actionIdentifier == UNNotificationDefaultActionIdentifier || response.actionIdentifier == Self.namesActionID,
           let raw = info["kind"] as? String, let kind = NamesKind(rawValue: raw), let base = info["base"] as? String {
            // From a run-loop callout: the form is modal (see below).
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.onNamesAction?(kind, base) }
            }
            return
        }
        // Only the three buttons act; a plain tap on the banner (or a dismissal) does nothing.
        guard SilenceNoticeAction.buttons.contains(where: { $0.id == response.actionIdentifier }) else { return }
        let action = SilenceNoticeAction(identifier: response.actionIdentifier)
        // Deliver from a run-loop callout, not a main-queue job: "Stop" ends
        // in a modal dialog, and AppKit does not service main-queue work
        // while a modal loop started from a queued job is up.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated { self?.onSilenceAction?(action) }
        }
    }
}
