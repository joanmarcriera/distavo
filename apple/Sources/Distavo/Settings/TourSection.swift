import SwiftUI
import AppKit
import DistavoCore

/// Where the tour's "Show Me" lands inside Settings (docs/app-tour.md, "Show Me lands on the thing"). `focus` is asked for
/// by the controller after it has opened the window on the right pane; `SettingsView` scrolls to the section and calls
/// `scrolled`, which highlights it for a few seconds and tells VoiceOver. The anchors are `SettingsAnchors` (DistavoCore).
@MainActor
final class SettingsTourFocus: ObservableObject {
    static let shared = SettingsTourFocus()

    /// The anchor still to scroll to.
    @Published private(set) var pending: String?
    /// The section drawn highlighted right now.
    @Published private(set) var highlighted: String?
    /// Changes on every request, so asking for the same section twice scrolls twice.
    @Published private(set) var token = 0
    /// The badge on the highlighted heading: what asked for the jump (the tour, or the Features overview).
    @Published private(set) var caption = TourSection<EmptyView>.tourCaption

    func focus(_ anchor: String, caption: String = TourSection<EmptyView>.tourCaption) {
        pending = anchor; self.caption = caption; token += 1
    }

    /// Forget a request nobody can act on (the Settings filter hides every pane, or the window closed): otherwise the
    /// old section would scroll and light up the next time the pane is drawn.
    func clear() { pending = nil; highlighted = nil }

    func scrolled(to anchor: String) {
        pending = nil
        highlighted = anchor
        if let title = SettingsAnchors.all.first(where: { $0.id == anchor })?.title {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: "Showing the \(title) section", .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        let token = self.token
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.token == token, self?.highlighted == anchor { self?.highlighted = nil }
        }
    }
}

/// A Settings section the tour can point at. Drop-in for `Section("Title") { ... }`: the title becomes the section header
/// that `SettingsView` scrolls to, and while the tour points at it its rows are tinted with the accent colour (a gentle
/// pulse, or a steady tint under Reduce Motion) and the header says "Here". Every `TourSection(title, anchor:)` must be in
/// `SettingsAnchors` and the other way round (`TourTeachesTests`).
struct TourSection<Content: View>: View {
    nonisolated static var tourCaption: String { "This is what the tour is showing" }

    let title: String
    let anchor: String
    @ViewBuilder let content: Content

    init(_ title: String, anchor: String, @ViewBuilder content: () -> Content) {
        self.title = title; self.anchor = anchor; self.content = content()
    }

    @ObservedObject private var focus = SettingsTourFocus.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bright = false

    private var on: Bool { focus.highlighted == anchor }

    var body: some View {
        Section {
            content.listRowBackground(on ? Color.accentColor.opacity(reduceMotion ? 0.20 : (bright ? 0.30 : 0.10)) : nil)
        } header: {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(on ? Color.accentColor : Color.primary)
                if on {
                    Label(focus.caption, systemImage: "arrow.down")
                        .font(.caption.bold()).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(reduceMotion ? 1 : (bright ? 1 : 0.55))))
                }
            }
            .id(anchor)
        }
        .onChange(of: on) { _, nowOn in
            guard !reduceMotion else { bright = false; return }
            if nowOn { withAnimation(.easeInOut(duration: 0.7).repeatCount(6, autoreverses: true)) { bright = true } }
            else { withAnimation(.none) { bright = false } }
        }
    }
}
