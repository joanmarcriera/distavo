import AppKit
import SwiftUI
import DistavoCore

/// An ordinary window that Esc closes (the same arrangement as the tour's).
private final class SetupWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

/// Hosts `SetupView` in one reusable window; the app turns `.regular` while it is open and back to `.accessory` on
/// close (`AppActivation.windowClosed`). `onClose` runs once when the window closes however it is closed (Done, Skip
/// All, Esc, the red button): on a first launch the app starts the tour decision from it.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()

    private(set) var model: SetupModel?
    private var window: NSWindow?
    private var onClose: (() -> Void)?

    /// 600 wide, up to 700 tall, never taller than the visible area of the main screen less 80 points (a 13-inch
    /// laptop): the list inside scrolls, the buttons below it never move.
    static var contentSize: NSSize {
        // Test home only: `DISTAVO_TEST_SETUP_SIZE=WxH` forces a small window to check the list scrolls (docs/setup-journey.md).
        if Config.homeDir.standardizedFileURL.path != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
           let raw = ProcessInfo.processInfo.environment["DISTAVO_TEST_SETUP_SIZE"] {
            let parts = raw.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, parts[0] >= 400, parts[1] >= 300 { return NSSize(width: parts[0], height: parts[1]) }
        }
        let visible = NSScreen.main?.visibleFrame.height ?? 800
        return NSSize(width: 600, height: min(700, max(440, visible - 80)))
    }

    var isOpen: Bool { window?.isVisible ?? false }

    func show(model: SetupModel, onClose: (() -> Void)?) {
        if isOpen {   // already open: bring it forward, keep the ticks
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return
        }
        self.model = model
        self.onClose = onClose
        model.onDone = { [weak self] in self?.window?.close() }
        let hosting = NSHostingController(rootView: SetupView(model: model))
        let window = SetupWindow(contentViewController: hosting)
        window.title = "Set Up Distavo"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(Self.contentSize)
        window.center()
        self.window = window
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        AppActivation.windowClosed(notification.object as? NSWindow)
        window = nil
        let done = onClose
        onClose = nil
        done?()
    }
}
