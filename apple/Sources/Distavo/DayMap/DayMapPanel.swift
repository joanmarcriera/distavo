import AppKit
import SwiftUI
import DistavoCore

/// Hosts the day map in one reusable, NON-modal window (docs/superpowers/specs/2026-12-09-day-map-design.md,
/// amendment A). Non-modal on purpose: a modal alert would stop the one-second tick of a recording that starts
/// while it is open (`MeetingCaptureController+DayMap.swift`). Same activation pattern as
/// `TodaysMeetingsWindowController`: the app turns `.regular` while it is open and back via `AppActivation.windowClosed`.
/// The owner of the model (`WatcherController+DayMap.swift`) decides what closing means at each stage.
@MainActor
final class DayMapWindowController: NSObject, NSWindowDelegate {
    static let shared = DayMapWindowController()

    private var window: NSWindow?
    /// Called when the window went away by any route (title bar button, `close()`, Quit).
    var onClose: () -> Void = {}

    var isVisible: Bool { window?.isVisible ?? false }

    func show(model: DayMapModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: DayMapView(model: model))
            // The window is as tall as its content (no empty half), whatever the stage.
            hosting.sizingOptions = [.preferredContentSize]
            let window = NSWindow(contentViewController: hosting)
            window.title = "Day Map"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("DistavoDayMapWindow")
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        AppActivation.windowClosed(notification.object as? NSWindow)
        onClose()
    }
}
