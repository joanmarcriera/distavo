#if EDITION_DIRECT
import AppKit
import SwiftUI
import DistavoCore

/// Hosts the day board in one reusable window (docs/day-board.md). Asks macOS to leave it out of screen sharing and
/// recordings like Quick Notes (`sharingType = .none`; what that covers differs between macOS versions and sharing
/// apps, so the window also has a Cover button): it shows other people's tasks and holds no live text of a call. In a test home only,
/// `DISTAVO_TEST_SHOW_IN_CAPTURE=1` leaves it visible to screenshots (`Config.homeDir` is redirected by DEBUG
/// builds of DistavoCore only, so a Release build never takes that branch). Activation like the other windows:
/// the app turns `.regular` while it is open and back through `AppActivation.windowClosed`.
@MainActor
final class DayBoardWindowController: NSObject, NSWindowDelegate {
    static let shared = DayBoardWindowController()

    private var window: NSWindow?
    /// Called when the window went away by any route.
    var onClose: () -> Void = {}

    var isVisible: Bool { window?.isVisible ?? false }

    func show(model: DayBoardViewModel) {
        if window == nil {
            let hosting = NSHostingController(rootView: DayBoardView(model: model))
            hosting.sizingOptions = []
            let window = NSWindow(contentViewController: hosting)
            window.title = "Day Board"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentMinSize = NSSize(width: 560, height: 480)
            window.setContentSize(NSSize(width: 1180, height: 760))
            window.center()
            let inTestHome = Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
            let shown = inTestHome && ProcessInfo.processInfo.environment["DISTAVO_TEST_SHOW_IN_CAPTURE"] == "1"
            window.sharingType = shown ? .readOnly : .none
            if !inTestHome { window.setFrameAutosaveName("DistavoDayBoardWindow") }
            if inTestHome {
                // Test home only: a look at dark mode and at a narrow window without touching the system settings.
                let env = ProcessInfo.processInfo.environment
                if env["DISTAVO_TEST_APPEARANCE"] == "dark" { window.appearance = NSAppearance(named: .darkAqua) }
                if env["DISTAVO_TEST_APPEARANCE"] == "light" { window.appearance = NSAppearance(named: .aqua) }
                if let size = env["DISTAVO_TEST_DAYBOARD_SIZE"]?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
                    window.setContentSize(NSSize(width: size[0], height: size[1]))
                }
            }
            self.window = window
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    /// The window's id, for a screenshot by a test run.
    var windowNumber: Int? { window?.windowNumber }

    func windowWillClose(_ notification: Notification) {
        AppActivation.windowClosed(notification.object as? NSWindow)
        onClose()
    }
}
#endif
