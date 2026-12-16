import AppKit
import SwiftUI
import DistavoCore

/// What the tour window shows and does (docs/app-tour.md). The steps and the rules for which ones come from
/// `TourCatalog` / `TourPlanner` (DistavoCore); this model only holds the page being shown and forwards "Show Me"
/// to the controller, which maps a `TourAction` onto an existing window.
@MainActor
final class TourModel: ObservableObject {
    enum Kind { case full, whatsNew }

    @Published private(set) var kind: Kind = .full
    @Published private(set) var steps: [TourStep] = []
    @Published private(set) var index = 0
    /// The running version, for the what's-new title.
    private(set) var version = ""

    /// The "Show what's new after an update" checkbox. Held here, not in `@AppStorage`, so a test home can keep it in
    /// memory only (`persistsChoice` false): UserDefaults is not redirected by a test home.
    @Published var showAfterUpdates = true {
        didSet {
            if persistsChoice, oldValue != showAfterUpdates {
                UserDefaults.standard.set(showAfterUpdates, forKey: WatcherController.tourShowAfterUpdatesKey)
            }
        }
    }
    private var persistsChoice = true

    /// Reads the stored choice (`stored`) and says whether a change is written back.
    func loadChoice(stored: Bool, persists: Bool) {
        persistsChoice = false
        showAfterUpdates = stored
        persistsChoice = persists
    }

    var onShowMe: (TourAction) -> Void = { _ in }
    var onTakeFullTour: () -> Void = {}
    var onDone: () -> Void = {}

    func configure(kind: Kind, steps: [TourStep], version: String) {
        self.kind = kind
        self.steps = steps
        self.version = version
        index = 0
    }

    var current: TourStep? { steps.indices.contains(index) ? steps[index] : nil }
    var isFirst: Bool { index == 0 }
    var isLast: Bool { index >= steps.count - 1 }

    func back() { if index > 0 { index -= 1 } }

    /// Next, or Done on the last step.
    func next() {
        if isLast { onDone() } else { index += 1 }
    }

    var windowTitle: String {
        switch kind {
        case .full: return "Welcome to Distavo"
        case .whatsNew: return version.isEmpty ? "What's New in Distavo" : "What's New in Distavo \(version)"
        }
    }
}

/// An ordinary window that Esc closes.
private final class TourWindow: NSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

/// Hosts `TourView` in one reusable window, same pattern as `TodaysMeetingsWindowController`: the app turns
/// `.regular` while it is open and back to `.accessory` on close (`AppActivation.windowClosed`). A normal window (it
/// does not float over other apps); "Show Me" moves it beside the window it opened (`placeBeside`) so it covers nothing.
/// `show` while the same tour is already open only brings it to the front and keeps the page; a different tour (full
/// vs what's new) replaces it.
@MainActor
final class TourWindowController: NSObject, NSWindowDelegate {
    static let shared = TourWindowController()

    let model = TourModel()
    private var window: NSWindow?

    var isOpen: Bool { window?.isVisible ?? false }

    func show(kind: TourModel.Kind, steps: [TourStep], version: String) {
        let alreadyOpen = isOpen && model.kind == kind
        if !alreadyOpen {
            model.configure(kind: kind, steps: steps, version: version)
        }
        model.onDone = { [weak self] in self?.window?.close() }
        if window == nil {
            let hosting = NSHostingController(rootView: TourView(model: model))
            let window = TourWindow(contentViewController: hosting)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setContentSize(NSSize(width: 520, height: 420))
            window.center()
            self.window = window
        }
        window?.title = model.windowTitle
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// After "Show Me" opened something: put the tour left of the frontmost other window of the app when there is room,
    /// else right of it, else at the left edge of the visible screen area, so the tour never covers what it opened.
    /// Moves only the tour; focus stays with the opened window.
    func placeBeside() {
        guard let window, window.isVisible else { return }
        let target = NSApp.orderedWindows.first {
            $0 !== window && $0.isVisible && $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }
        guard let visible = (target?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame else { return }
        let margin: CGFloat = 12
        var frame = window.frame
        if let t = target?.frame, t.minX - visible.minX >= frame.width + 2 * margin {
            frame.origin.x = t.minX - frame.width - margin
        } else if let t = target?.frame, visible.maxX - t.maxX >= frame.width + 2 * margin {
            frame.origin.x = t.maxX + margin
        } else {
            frame.origin.x = visible.minX + margin
        }
        frame.origin.y = max(visible.minY, min(visible.midY - frame.height / 2, visible.maxY - frame.height))
        window.setFrame(frame, display: true, animate: true)
    }

    func windowWillClose(_ notification: Notification) {
        AppActivation.windowClosed(notification.object as? NSWindow)
    }
}
