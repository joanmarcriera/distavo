#if EDITION_SETAPP
import AppKit
import Setapp

/// The Setapp edition: Setapp checks the licence and updates the app. No other edition contains any of this.
enum SetappEdition {
    @MainActor private static var menuObserver: NSObjectProtocol?

    /// Called once at launch. Touching `shared` starts the framework, which quits an app that carries it unused.
    @MainActor static func start() {
        SetappManager.shared.showReleaseNotesWindowIfNeeded()
        // A menu-bar app never becomes active, so Setapp asks it to report when the person opens its menu.
        // Only the fact that a menu was opened is reported; nothing about recordings or notes.
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { _ in
            SetappManager.shared.reportUsageEvent(.userInteraction)
        }
    }
}
#endif
