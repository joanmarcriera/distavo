import AppKit
import SwiftUI
import DistavoCore

// The text component of the transcript viewer (Vikunja #2951): an NSTextView
// (TextKit 1, built explicitly so it never silently falls back from TextKit 2)
// showing the whole transcript.
//
//  * Highlight: a TEMPORARY layout-manager attribute on the current token only.
//    Moving it touches the previous and the new range - no text-storage edit,
//    no re-layout - so it stays smooth on a 20k-word transcript.
//  * Click-to-seek: in read mode a click without a drag reports the character
//    index; the model maps it to a time.
//  * Edit mode: plain text; `TranscriptLayout.isAllowedChange` keeps every edit
//    inside one segment paragraph and rejects newlines, so the line structure
//    (and with it the mapping back to segments) never changes.

/// NSTextView that reports clicks and the space bar while read-only.
final class ClickableTextView: NSTextView {
    var onClick: ((Int) -> Void)?
    var onSpace: (() -> Void)?
    /// Speaker headers (UTF-16 line ranges) and the palette index of each: a small coloured dot is drawn in the
    /// left margin beside every header, so the colour of a speaker is not the only sign (the name stays text).
    var headerRanges: [NSRange] = []
    var headerColours: [Int] = []
    /// The right-click rows of header number i (empty = no speaker menu there).
    var speakerMenu: ((Int) -> [SpeakerMenuEntry])?

    /// False while the shown text differs from the text the header ranges were measured on (unsaved edits):
    /// the ranges would point at the wrong lines, so no dot is drawn and no speaker menu is offered.
    var markersValid = true

    private static let dotSize: CGFloat = 8

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard markersValid, !headerRanges.isEmpty, headerColours.count == headerRanges.count,
              let lm = layoutManager, let tc = textContainer else { return }
        let origin = textContainerOrigin
        let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = lm.glyphRange(forBoundingRect: local, in: tc)
        let visible = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let length = textStorage?.length ?? 0
        for (i, r) in headerRanges.enumerated() where NSLocationInRange(r.location, visible) && r.location < length {
            let glyph = lm.glyphIndexForCharacter(at: r.location)
            let used = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let d = Self.dotSize
            let dot = NSRect(x: max(2, origin.x - d - 4), y: origin.y + used.midY - d / 2, width: d, height: d)
            guard dot.intersects(rect) else { continue }
            SpeakerColour.nsColor(headerColours[i]).setFill()
            NSBezierPath(ovalIn: dot).fill()
        }
    }

    /// Right-click on a speaker header: the naming rows first, then the usual text menu.
    override func menu(for event: NSEvent) -> NSMenu? {
        let usual = super.menu(for: event)
        guard !isEditable, markersValid, let speakerMenu else { return usual }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        guard let h = headerRanges.firstIndex(where: { index >= $0.location && index <= NSMaxRange($0) }) else { return usual }
        let entries = speakerMenu(h)
        guard !entries.isEmpty else { return usual }
        let menu = NSMenu()
        for entry in entries {
            let item = NSMenuItem(title: entry.title, action: #selector(runSpeakerEntry(_:)), keyEquivalent: "")
            item.target = self
            item.isEnabled = entry.isEnabled
            item.representedObject = SpeakerEntryBox(entry.run)
            menu.addItem(item)
        }
        if let usual, !usual.items.isEmpty {
            menu.addItem(.separator())
            for item in usual.items { usual.removeItem(item); menu.addItem(item) }
        }
        return menu
    }

    @objc private func runSpeakerEntry(_ sender: NSMenuItem) {
        (sender.representedObject as? SpeakerEntryBox)?.run()
    }

    private final class SpeakerEntryBox {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)   // runs the selection tracking loop until mouse-up
        guard !isEditable, selectedRange().length == 0 else { return }
        let point = convert(event.locationInWindow, from: nil)
        onClick?(characterIndexForInsertion(at: point))
    }

    override func keyDown(with event: NSEvent) {
        if !isEditable, event.charactersIgnoringModifiers == " ", event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
            onSpace?()
        } else {
            super.keyDown(with: event)
        }
    }
}

struct TranscriptTextView: NSViewRepresentable {
    let contentID: Int
    let text: String
    /// Line ranges to style as speaker headers (empty for plain text).
    let headerRanges: [NSRange]
    /// Palette index per header (parallel to `headerRanges`; empty = no colours).
    var headerColours: [Int] = []
    /// The right-click rows of header number i.
    var speakerMenu: ((Int) -> [SpeakerMenuEntry])? = nil
    let headerLineIndices: Set<Int>
    let tokenRange: (Int) -> NSRange?
    let highlight: Int?
    let isEditing: Bool
    let followPlayback: Bool
    let onClick: (Int) -> Void
    let onSpace: () -> Void
    let onTextChange: (String) -> Void
    /// The selection (or caret) moved; reported after the current view update.
    var onSelectionChange: (NSRange) -> Void = { _ in }
    /// When the content is replaced: select this and keep the reader where they were, instead of going to the top.
    var selectAfterLoad: NSRange? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let tv = ClickableTextView(frame: .zero, textContainer: container)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isSelectable = true
        tv.isEditable = false
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.textContainerInset = NSSize(width: 16, height: 14)
        tv.delegate = context.coordinator

        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.documentView = tv
        scroll.drawsBackground = true
        context.coordinator.attach(tv, scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let c = context.coordinator
        guard let tv = c.textView else { return }
        c.parent = self
        tv.onClick = onClick
        tv.onSpace = onSpace
        tv.speakerMenu = speakerMenu

        if c.contentID != contentID {
            c.contentID = contentID
            c.highlighted = nil
            tv.headerRanges = headerRanges
            tv.headerColours = headerColours
            tv.markersValid = true
            c.shownText = text
            c.setContent(text: text, headers: headerRanges, colours: headerColours, select: selectAfterLoad)
            tv.needsDisplay = true
            if tv.window?.firstResponder !== tv { tv.window?.makeFirstResponder(tv) }
        }
        if tv.isEditable != isEditing {
            tv.isEditable = isEditing
            if !isEditing { tv.undoManager?.removeAllActions() }
        }

        // Highlight: previous + current range only.
        let wanted = isEditing ? nil : highlight
        if wanted != c.highlighted {
            c.moveHighlight(from: c.highlighted.flatMap(tokenRange), to: wanted.flatMap(tokenRange),
                            scroll: followPlayback && !isEditing)
            c.highlighted = wanted
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: TranscriptTextView?
        weak var textView: ClickableTextView?
        var contentID = -1
        /// The text the header ranges were measured on.
        var shownText = ""
        var highlighted: Int?
        /// Auto-scroll is suspended until this time after the user scrolls.
        private var userScrollUntil = Date.distantPast
        private var observers: [NSObjectProtocol] = []

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }

        func attach(_ tv: ClickableTextView, _ scroll: NSScrollView) {
            textView = tv
            let nc = NotificationCenter.default
            // A live scroll (wheel / trackpad / scroller drag) pauses follow-along for a few seconds.
            observers.append(nc.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                self?.userScrollUntil = .distantFuture
            })
            observers.append(nc.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                self?.userScrollUntil = Date().addingTimeInterval(4)
            })
        }

        /// True while the content is being replaced: the caret the replacement leaves behind is not something
        /// the reader selected (a read-only text view draws no caret, so it would be an invisible target).
        private var settingContent = false

        func setContent(text: String, headers: [NSRange], colours: [Int] = [], select: NSRange? = nil) {
            guard let tv = textView, let storage = tv.textStorage else { return }
            settingContent = true
            defer { settingContent = false }
            let clip = tv.enclosingScrollView?.contentView
            let origin = clip?.bounds.origin
            let body = NSFont.systemFont(ofSize: 14)
            let para = NSMutableParagraphStyle()
            para.lineSpacing = 3
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: para,
            ])
            let headPara = NSMutableParagraphStyle()
            headPara.paragraphSpacingBefore = 12
            for (i, r) in headers.enumerated() where NSMaxRange(r) <= attributed.length {
                // The speaker's own colour (a darker or lighter tone of it, so it reads as text); grey when none.
                let colour = colours.indices.contains(i) && colours.count == headers.count
                    ? SpeakerColour.textNSColor(colours[i]) : NSColor.secondaryLabelColor
                attributed.addAttributes([
                    .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                    .foregroundColor: colour,
                    .paragraphStyle: headPara,
                ], range: r)
            }
            storage.setAttributedString(attributed)
            tv.typingAttributes = [.font: body, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
            if let select, NSMaxRange(select) <= attributed.length, let clip, let origin,
               let lm = tv.layoutManager, let tc = tv.textContainer {
                // A part of the transcript was moved to another speaker: stay where the reader was, with that part selected.
                lm.ensureLayout(for: tc)
                tv.setSelectedRange(select)
                clip.setBoundsOrigin(origin)
                tv.enclosingScrollView?.reflectScrolledClipView(clip)
                tv.scrollRangeToVisible(select)
            } else {
                tv.setSelectedRange(NSRange(location: 0, length: 0))
                tv.scroll(.zero)
            }
        }

        private static let highlightAttributes: [NSAttributedString.Key: Any] = [
            .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.35),
        ]

        func moveHighlight(from old: NSRange?, to new: NSRange?, scroll: Bool) {
            guard let tv = textView, let lm = tv.layoutManager else { return }
            let length = tv.textStorage?.length ?? 0
            if let old, NSMaxRange(old) <= length { lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: old) }
            guard let new, NSMaxRange(new) <= length else { return }
            lm.addTemporaryAttributes(Self.highlightAttributes, forCharacterRange: new)
            if scroll, Date() >= userScrollUntil { reveal(new) }
        }

        /// Scroll only when the token is outside the visible area, then centre it.
        private func reveal(_ range: NSRange) {
            guard let tv = textView, let lm = tv.layoutManager, let tc = tv.textContainer,
                  let clip = tv.enclosingScrollView?.contentView else { return }
            let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            rect.origin.y += tv.textContainerInset.height
            let visible = clip.bounds
            if rect.minY >= visible.minY + 24, rect.maxY <= visible.maxY - 24 { return }
            let y = max(0, rect.midY - visible.height / 2)
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
            tv.enclosingScrollView?.reflectScrolledClipView(clip)
        }

        // MARK: NSTextViewDelegate

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let replacement = replacementString, let parent else { return true }
            return TranscriptLayout.isAllowedChange(
                in: textView.string, range: range, replacement: replacement, headerLines: parent.headerLineIndices)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            var range = tv.selectedRange()
            if settingContent, range.length == 0 { range = NSRange(location: NSNotFound, length: 0) }
            // Never publish from inside a view update (replacing the content moves the selection too).
            DispatchQueue.main.async { [weak self] in self?.parent?.onSelectionChange(range) }
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            let valid = tv.string == shownText
            if let cv = textView, cv.markersValid != valid { cv.markersValid = valid; cv.needsDisplay = true }
            parent?.onTextChange(tv.string)
        }
    }
}
