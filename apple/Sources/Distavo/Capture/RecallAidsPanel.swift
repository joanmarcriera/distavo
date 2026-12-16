// RecallAidsPanel.swift — what jogs the memory when the late "who was there?" form opens (Vikunja #4021).
//
// Shown above the fields of the LATE form only (`MeetingCaptureController.askNames`: the Ask Me Later reminder, the
// "N meetings need names" menu line, the dropped-file question). The ordinary end-of-recording sheet never gets one.
// The form opens at once with a "Looking…" line; the sidecars are read off the main actor (`RecallAidsLoader`:
// the length and, only with evidence, the start time, the matched calendar title, Quick Notes, key moments and, once
// `.segments.json` exists, two or three lines per speaker label) and the panel fills in. Nothing here is written,
// logged or sent: transcript lines and calendar text are user data and untrusted text, cleaned in Core
// (`DeferredQuestionContext.cleanText`) and shown with `stringValue` only (never markup, never a prompt).
//
// The ▶ button plays that stretch of the recording itself with `AVAudioPlayer` (like the Voices window): no clip
// file is cut and no audio or voiceprint is kept. Buttons exist only when, decided off the main actor, the file is
// there, its bytes are on this Mac (an iCloud placeholder would start a download) and its length is known; the
// player is created off the main actor too, and a failed `play()` puts the icon back. The form has no
// label-to-name mapping (documented decision), so this is read-only help.
//
// Height: the caller passes what `RecallPanelSizing` allows for this screen (nil = no panel at all).
import AppKit
import AVFoundation
import DistavoCore

@MainActor
final class RecallAidsPanel: NSObject {
    /// Same width as the form's rows (140 label + 8 + 300 field).
    nonisolated static let width: CGFloat = 448
    /// Room taken from the text by the bezel (2 x 1), the stack's insets (2 x 8) and a legacy scroller.
    nonisolated static let textWidth: CGFloat = width - 40
    nonisolated static let lineWidth: CGFloat = textWidth - 26   // play button + spacing

    let view: NSView
    private let scroll = NSScrollView()
    private let content = RecallFlippedStack()
    private let recording: URL
    private let workDir: URL
    private let base: String
    private var loadTask: Task<Void, Never>?
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var player: AVAudioPlayer?
    private var generation = 0
    private var clips: [SpeakerRecallAids.Line] = []
    private var playing: NSButton?
    private var playable = false

    /// The panel for a form whose own rows are `formHeight` tall, or nil when this screen has no room for it
    /// (`RecallPanelSizing`: the fields and the Save row always fit).
    static func make(recording: URL, workDir: URL, base: String, formHeight: CGFloat) -> RecallAidsPanel? {
        let visible = NSScreen.main?.visibleFrame.height ?? 700
        guard let height = RecallPanelSizing.height(visibleHeight: Double(visible), formHeight: Double(formHeight)) else { return nil }
        return RecallAidsPanel(recording: recording, workDir: workDir, base: base, height: CGFloat(height))
    }

    private init(recording: URL, workDir: URL, base: String, height: CGFloat) {
        self.recording = recording
        self.workDir = workDir
        self.base = base
        view = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        super.init()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        view.heightAnchor.constraint(equalToConstant: height).isActive = true
        scroll.frame = view.bounds
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .bezelBorder
        view.addSubview(scroll)
        // The stack is the scroll view's document: pinned to the clip view's top and sides, so its width follows the
        // visible width and its height is its own content's (the document grows, the clip view scrolls).
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 5
        content.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = content
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: clip.topAnchor),
            content.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        ])
        show([Self.small("Looking at what Distavo knows about this recording…")])
    }

    /// Reads the sidecars off the main actor, then fills the panel. Call once, just before the form runs.
    func start() {
        let recording = recording, workDir = workDir, base = base
        loadTask = Task { [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) { () -> (DeferredQuestionContext, Bool) in
                // A file that is not here, or only a cloud placeholder, is never opened (it would be downloaded).
                let here = RecallAidsLoader.isMaterialised(recording)
                let seconds = here ? AudioConverter.durationSeconds(of: recording) : nil
                let context = RecallAidsLoader.load(
                    workDir: workDir, base: base,
                    evidenceStart: Pipeline.recordingStartEvidenceSync(recording, readMedia: here),
                    audioSeconds: seconds, callApp: nil, timeZone: .current)
                return (context, seconds != nil)
            }.value
            guard !Task.isCancelled else { return }
            self?.playable = loaded.1
            self?.fill(loaded.0)
        }
    }

    /// The form closed: nothing keeps playing, a load still running is dropped.
    func stop() {
        loadTask?.cancel(); loadTask = nil
        stopPlaying()
    }

    // MARK: Rendering

    private func fill(_ context: DeferredQuestionContext) {
        guard context.hasAnythingToShow else {
            show([Self.small("Distavo could not read anything about this recording.")])
            return
        }
        clips = []
        var rows: [NSView] = []
        if let line = context.contextLine { rows.append(Self.bold(line)) }
        if let title = context.eventTitle { rows.append(Self.text("Calendar: \(title)")) }
        if !context.attendees.isEmpty { rows.append(Self.text("Invited: " + context.attendees.joined(separator: ", "))) }
        if !context.typedNotes.isEmpty {
            rows.append(Self.small("You typed during the call:"))
            rows += context.typedNotes.map { Self.text("• \($0)") }
        }
        if !context.keyMoments.isEmpty { rows.append(Self.text("Key moments: " + context.keyMoments.joined(separator: ", "))) }
        if context.speakers.isEmpty {
            rows.append(Self.small("Who said what appears here once the recording has been transcribed."))
        } else {
            rows.append(Self.small("What each voice said (the names go in the fields below):"))
            for speaker in context.speakers {
                rows.append(Self.bold(speaker.speaker))
                for line in speaker.lines { rows.append(lineRow(line)) }
            }
        }
        show(rows)
    }

    private func lineRow(_ line: SpeakerRecallAids.Line) -> NSView {
        let label = Self.text("“\(line.text)”", width: playable ? Self.lineWidth : Self.textWidth)
        guard playable else { return label }
        let button = NSButton(title: "", target: self, action: #selector(playClicked(_:)))
        button.image = Self.playIcon
        button.bezelStyle = .inline
        button.isBordered = false
        button.tag = clips.count
        button.toolTip = "Play a few seconds of the recording from here"
        clips.append(line)
        let row = NSStackView(views: [button, label])
        row.orientation = .horizontal
        row.alignment = .firstBaseline
        row.spacing = 4
        return row
    }

    private func show(_ rows: [NSView]) {
        stopPlaying()
        content.arrangedSubviews.forEach { content.removeArrangedSubview($0); $0.removeFromSuperview() }
        rows.forEach { content.addArrangedSubview($0) }
        scroll.documentView?.scroll(.zero)
    }

    private static let playIcon = NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play this stretch")
    private static let stopIcon = NSImage(systemSymbolName: "stop.fill", accessibilityDescription: "Stop")

    private static func text(_ s: String, width: CGFloat = RecallAidsPanel.textWidth) -> NSTextField {
        let f = NSTextField(wrappingLabelWithString: s)
        f.isSelectable = false
        f.font = .systemFont(ofSize: 12)
        f.preferredMaxLayoutWidth = width
        f.widthAnchor.constraint(lessThanOrEqualToConstant: width).isActive = true
        return f
    }

    private static func bold(_ s: String) -> NSTextField {
        let f = text(s)
        f.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return f
    }

    private static func small(_ s: String) -> NSTextField {
        let f = text(s)
        f.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        f.textColor = .secondaryLabelColor
        return f
    }

    // MARK: Playing

    @objc private func playClicked(_ sender: NSButton) {
        if playing === sender { stopPlaying(); return }
        stopPlaying()
        guard clips.indices.contains(sender.tag) else { return }
        let clip = clips[sender.tag], url = recording
        playing = sender
        sender.image = Self.stopIcon
        let mine = generation
        // The player is made off the main actor (it maps the file); a click or a close meanwhile bumps `generation`.
        startTask = Task { [weak self] in
            let box = await Task.detached(priority: .userInitiated) { () -> PlayerBox? in
                guard let p = try? AVAudioPlayer(contentsOf: url) else { return nil }
                p.prepareToPlay()
                return PlayerBox(p)
            }.value
            guard let self, self.generation == mine, !Task.isCancelled else { return }
            guard let p = box?.player, clip.clipStart < p.duration else { self.stopPlaying(); return }
            p.currentTime = clip.clipStart
            guard p.play() else { self.stopPlaying(); return }
            self.player = p
            let seconds = max(1, min(clip.clipEnd, p.duration) - clip.clipStart)
            self.stopTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !Task.isCancelled, self?.generation == mine { self?.stopPlaying() }
            }
        }
    }

    private func stopPlaying() {
        generation += 1
        startTask?.cancel(); startTask = nil
        stopTask?.cancel(); stopTask = nil
        player?.stop(); player = nil
        playing?.image = Self.playIcon
        playing = nil
    }
}

/// `AVAudioPlayer` is not `Sendable`; it is made on one task and handed over once, never shared.
private final class PlayerBox: @unchecked Sendable {
    let player: AVAudioPlayer
    init(_ p: AVAudioPlayer) { player = p }
}

/// A stack that is the scroll view's document: flipped so the first row is at the top.
private final class RecallFlippedStack: NSStackView {
    override var isFlipped: Bool { true }
}
