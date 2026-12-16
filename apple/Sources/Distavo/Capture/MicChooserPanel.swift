import AppKit
import DistavoCore

/// The "Switch Input…" chooser of the silent-microphone warning (#3930), as an ordinary small window and NOT a modal
/// alert: a modal loop stops the controller's one-second tick (write-health stop, length cap, silence, call-end,
/// scheduled end) for as long as it is open, and a recording must never depend on somebody answering a question.
/// It closes itself after `timeoutSeconds` (treated as Cancel: nothing changes). `onFinish` runs exactly once, with the
/// choice or nil, unless `dismissWithoutAnswer()` ended it (the recording ended: nothing to ask any more).
@MainActor
final class MicChooserPanel: NSObject, NSWindowDelegate {
    static let timeoutSeconds: TimeInterval = 60

    private let choices: [MicInputChoice]
    private var onFinish: ((MicInputChoice?) -> Void)?
    private let panel: NSPanel
    private let popup: NSPopUpButton
    private var timeout: Timer?

    init(choices: [MicInputChoice], onFinish: @escaping (MicInputChoice?) -> Void) {
        self.choices = choices
        self.onFinish = onFinish
        let width: CGFloat = 380
        popup = NSPopUpButton(frame: NSRect(x: 20, y: 70, width: width - 40, height: 26), pullsDown: false)
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 150),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Switch the microphone"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.delegate = self

        let label = NSTextField(wrappingLabelWithString:
            "Choose the input to record your side from. Distavo moves this recording to it; the Mac's own default input does not change.")
        label.frame = NSRect(x: 20, y: 98, width: width - 40, height: 40)
        popup.addItems(withTitles: choices.map(\.label))
        // Preselect the first input that is not the current one, so pressing Return does something.
        popup.selectItem(at: choices.firstIndex { !$0.isCurrent } ?? 0)

        let switchButton = NSButton(title: "Switch", target: self, action: #selector(confirm))
        switchButton.keyEquivalent = "\r"
        switchButton.frame = NSRect(x: width - 20 - 90, y: 20, width: 90, height: 30)
        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.frame = NSRect(x: width - 20 - 90 - 100, y: 20, width: 90, height: 30)
        for v in [label, popup, switchButton, cancelButton] as [NSView] { panel.contentView?.addSubview(v) }
    }

    func show() {
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        timeout = Timer.scheduledTimer(withTimeInterval: Self.timeoutSeconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }   // nobody answered: same as Cancel
        }
    }

    /// A second click on the notification while the chooser is open brings it forward instead of opening another.
    func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    /// The recording ended while the chooser was open: close it and never call `onFinish`.
    func dismissWithoutAnswer() {
        onFinish = nil
        finish(nil)
    }

    @objc private func confirm() {
        finish(choices.indices.contains(popup.indexOfSelectedItem) ? choices[popup.indexOfSelectedItem] : nil)
    }

    @objc private func cancel() { finish(nil) }

    func windowWillClose(_ notification: Notification) { finish(nil) }   // the title bar's close button

    private func finish(_ choice: MicInputChoice?) {
        timeout?.invalidate()
        timeout = nil
        let done = onFinish
        onFinish = nil
        panel.delegate = nil
        panel.orderOut(nil)
        done?(choice)
    }
}
