import AppKit
import SwiftUI
import DistavoCore

/// What the "Today's Meetings…" window shows and does (docs/scheduled-recording.md). The rows come from
/// `MeetingDigest.rows` (DistavoCore); this model only holds them and forwards a choice to the controller, which
/// saves it through `MeetingSchedule.applying` into `schedule.occurrence_choices` / `schedule.series_rules`.
@MainActor
final class TodaysMeetingsModel: ObservableObject {
    struct Item: Identifiable, Equatable {
        let row: MeetingDigest.Row
        /// A recurring meeting: "Always for this series" applies.
        let isRecurring: Bool
        var id: String { row.occurrenceKey }
    }

    @Published private(set) var items: [Item] = []
    /// Why the list is empty or what to do about it ("Allow calendar access…"); nil when there is nothing to say.
    @Published private(set) var notice: String?
    /// (occurrence key, plan, always for the series)
    var onChoose: (String, RecordPlan, Bool) -> Void = { _, _, _ in }

    func update(items: [Item], notice: String?) {
        if self.items != items { self.items = items }
        if self.notice != notice { self.notice = notice }
    }
}

/// Hosts `TodaysMeetingsView` in one reusable window, same pattern as `AskWindowController`: the app turns
/// `.regular` while it is open and back to `.accessory` on close (`AppActivation.windowClosed`).
@MainActor
final class TodaysMeetingsWindowController: NSObject, NSWindowDelegate {
    static let shared = TodaysMeetingsWindowController()

    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible ?? false }

    func show(model: TodaysMeetingsModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: TodaysMeetingsView(model: model))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Today's Meetings"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 560, height: 420))
            window.center()
            window.setFrameAutosaveName("DistavoTodaysMeetingsWindow")
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        AppActivation.windowClosed(notification.object as? NSWindow)
    }
}
