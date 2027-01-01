import AppKit
import SwiftUI

/// A read-only, scrollable text pane for `CompareView`: renders Markdown
/// (the note) or plain monospaced text (the transcript), and keeps its
/// scroll position in sync with a sibling pane via a shared `scrollFraction`
/// binding (0...1 of the scrollable range) — an `NSViewRepresentable`
/// because SwiftUI's `ScrollView` has no public API to read or drive an
/// exact scroll offset at this deployment target (macOS 14).
struct MarkdownScrollPane: NSViewRepresentable {
    let text: String
    let plain: Bool
    @Binding var scrollFraction: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(scrollFraction: $scrollFraction) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 14, height: 14)
        // Standard manual (non-`scrollableTextView()`) scrollable-NSTextView
        // wiring: without these, the document view keeps a zero/undefined
        // frame and nothing ever paints — it isn't enough to just assign
        // `scrollView.documentView`.
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        scrollView.contentView.postsBoundsChangedNotifications = true

        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView
        NotificationCenter.default.addObserver(
            context.coordinator, selector: #selector(Coordinator.userDidScroll),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        if context.coordinator.lastRenderedText != text || context.coordinator.lastRenderedPlain != plain {
            context.coordinator.lastRenderedText = text
            context.coordinator.lastRenderedPlain = plain
            context.coordinator.textView?.textStorage?.setAttributedString(Self.render(text, plain: plain))
        }
        context.coordinator.applyExternalScroll(fraction: scrollFraction)
    }

    /// Deliberately NOT `AttributedString(markdown:options:.full)` bridged
    /// through `NSMutableAttributedString(_:)`: Foundation's Markdown parser
    /// records block boundaries (a heading ending, a new paragraph, a list
    /// item) as `PresentationIntent` metadata rather than literal newline
    /// characters — `Text(AttributedString(markdown:))` in pure SwiftUI
    /// understands that metadata and lays out paragraphs correctly, but
    /// `NSMutableAttributedString(_:)` drops it, so `NSTextView` renders
    /// every block run on as one unbroken sentence. Distavo's own notes use
    /// headings, bullets, `**bold**`, tables (the action items), `>` warnings
    /// and `---` (see `Prompt.swift`), so a line-based renderer over the
    /// text's own real newlines covers them, without that bridging bug.
    private static func render(_ text: String, plain: Bool) -> NSAttributedString {
        if plain {
            return NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.labelColor,
            ])
        }
        let bodyFont = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let result = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            // A table: a row, then |---|---|, then the rows that follow.
            if i + 1 < lines.count, let head = cells(lines[i]), isDivider(lines[i + 1]) {
                var rows = [head]
                i += 2
                while i < lines.count, let row = cells(lines[i]) { rows.append(row); i += 1 }
                result.append(table(rows, font: bodyFont))
                continue
            }
            let indent = lines[i].prefix(while: { $0 == " " || $0 == "\t" }).count
            var line = lines[i].dropFirst(indent)
            var font = bodyFont
            var color = NSColor.labelColor
            let style = NSMutableParagraphStyle()
            style.paragraphSpacing = 2
            var prefix = ""
            if let level = [1, 2, 3].first(where: { line.hasPrefix(String(repeating: "#", count: $0) + " ") }) {
                font = .boldSystemFont(ofSize: NSFont.systemFontSize + [6, 3, 1][level - 1]); line = line.dropFirst(level + 1)
                style.paragraphSpacing = 6
            } else if line == "---" {
                line = ""
            } else {
                if line.hasPrefix(">") {
                    line = line.dropFirst().drop(while: { $0 == " " })
                    color = .secondaryLabelColor
                    style.firstLineHeadIndent = 12
                    if line.hasPrefix("[!"), let end = line.firstIndex(of: "]") {
                        line = line[line.index(after: end)...].drop(while: { $0 == " " }); font = .boldSystemFont(ofSize: bodyFont.pointSize)
                    }
                }
                if ["- ", "* ", "+ "].contains(where: line.hasPrefix) {
                    prefix = "•\t"; line = line.dropFirst(2).drop(while: { $0 == " " })
                    style.firstLineHeadIndent += CGFloat(indent) * 4
                    style.tabStops = [NSTextTab(textAlignment: .left, location: style.firstLineHeadIndent + 14)]
                }
                style.headIndent = style.firstLineHeadIndent + (prefix.isEmpty ? 0 : 14)
            }
            let shown = inline(prefix + line, font: font, color: color)
            if i < lines.count - 1 { shown.append(NSAttributedString(string: "\n")) }
            shown.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: shown.length))
            result.append(shown)
            i += 1
        }
        return result
    }

    /// `**bold**` inside a line; an unpaired `**` stays as written.
    private static func inline(_ text: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        let parts = text.components(separatedBy: "**")
        let paired = parts.count % 2 == 1
        let out = NSMutableAttributedString()
        for (i, part) in (paired ? parts : [text]).enumerated() where !part.isEmpty {
            out.append(NSAttributedString(string: part, attributes: [
                .font: i % 2 == 1 ? NSFont.boldSystemFont(ofSize: font.pointSize) : font, .foregroundColor: color,
            ]))
        }
        return out
    }

    private static func cells(_ line: String) -> [String]? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard t.count > 2, t.hasPrefix("|"), t.hasSuffix("|") else { return nil }
        return t.dropFirst().dropLast().replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
            .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    private static func isDivider(_ line: String) -> Bool {
        cells(line)?.allSatisfy { $0.contains("-") && $0.allSatisfy { "-:".contains($0) } } ?? false
    }

    /// The first row is the head. A row with fewer cells is filled up, one with more keeps the rest in its last cell.
    private static func table(_ rows: [[String]], font: NSFont) -> NSAttributedString {
        let columns = rows[0].count
        let table = NSTextTable()
        table.numberOfColumns = columns
        table.collapsesBorders = true
        let out = NSMutableAttributedString()
        for (r, row) in rows.enumerated() {
            for c in 0..<columns {
                let text = c >= row.count ? "" : c == columns - 1 ? row[c...].joined(separator: " | ") : row[c]
                let block = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
                block.setBorderColor(.separatorColor)
                block.setWidth(1, type: .absoluteValueType, for: .border)
                block.setWidth(5, type: .absoluteValueType, for: .padding)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                let cell = inline(text, font: r == 0 ? .boldSystemFont(ofSize: font.pointSize) : font, color: .labelColor)
                cell.append(NSAttributedString(string: "\n", attributes: [.font: font]))
                cell.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: cell.length))
                out.append(cell)
            }
        }
        return out
    }

    @MainActor
    final class Coordinator: NSObject {
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        var lastRenderedText: String?
        var lastRenderedPlain: Bool?
        private var isApplyingExternalScroll = false
        private let binding: Binding<CGFloat>

        init(scrollFraction: Binding<CGFloat>) { self.binding = scrollFraction }

        /// The clip view's bounds changed (a user scroll, or one of ours via
        /// `applyExternalScroll` — guarded off by `isApplyingExternalScroll`
        /// so it doesn't feed back into the binding it just consumed).
        @objc func userDidScroll() {
            guard !isApplyingExternalScroll, let scrollView, let doc = scrollView.documentView else { return }
            let range = max(1, doc.bounds.height - scrollView.contentView.bounds.height)
            binding.wrappedValue = min(1, max(0, scrollView.contentView.bounds.origin.y / range))
        }

        func applyExternalScroll(fraction: CGFloat) {
            guard let scrollView, let doc = scrollView.documentView else { return }
            let range = max(1, doc.bounds.height - scrollView.contentView.bounds.height)
            let target = range * fraction
            guard abs(scrollView.contentView.bounds.origin.y - target) > 1 else { return }
            isApplyingExternalScroll = true
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isApplyingExternalScroll = false
        }
    }
}
