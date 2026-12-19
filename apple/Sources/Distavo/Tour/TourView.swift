import SwiftUI
import DistavoCore

/// One tour step at a time (docs/app-tour.md): symbol, title, body, "Show Me" when the step has something to open,
/// "Step n of m" with dots, Back / Next (Return = Next, the left and right arrow keys move). Every text comes from
/// the catalogue as plain text and is shown with `Text(verbatim:)`, so nothing in it is ever read as markdown.
struct TourView: View {
    @ObservedObject var model: TourModel

    var body: some View {
        VStack(spacing: 0) {
            if let step = model.current {
                page(step)
            } else {
                nothingNew
            }
        }
        .padding(24)
        .frame(width: TourWindowController.contentSize.width, height: TourWindowController.contentSize.height)
        // Arrow keys: zero-size buttons, so they work whichever control has the focus.
        .background(arrowKeys)
    }

    // MARK: A step

    private func page(_ step: TourStep) -> some View {
        VStack(spacing: 12) {
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: step.symbol)
                        .font(.system(size: 44, weight: .regular))
                        .foregroundStyle(.tint)
                        .frame(height: 52)
                        .accessibilityHidden(true)
                    Text(verbatim: step.title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text(verbatim: step.body)
                        .font(.body)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                    let points = step.points(for: model.edition)
                    if !points.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: "What you can do here").font(.subheadline.bold())
                            ForEach(points, id: \.self) { point in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                    Text(verbatim: point).font(.callout).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
                    }
                    if step.illustration != .none { TourIllustrationView(kind: step.illustration) }
                }
                .padding(.horizontal, 2)
            }
            if step.action != .none {
                VStack(spacing: 3) {
                    Button("Show Me") { model.onShowMe(step.action) }
                        .accessibilityHint(Text(verbatim: step.action.caption ?? ""))
                    if let caption = step.action.caption {
                        Text(verbatim: caption).font(.caption).foregroundStyle(.secondary)
                            .accessibilityHidden(true)   // read once, as the button's hint
                    }
                }
            }
            if model.kind == .whatsNew {
                Toggle("Show what's new after an update", isOn: $model.showAfterUpdates)
                    .toggleStyle(.checkbox)
                    .font(.callout)
            }
            footer
        }
    }

    private var footer: some View {
        HStack {
            Button("Back") { model.back() }
                .disabled(model.isFirst)
            Spacer()
            VStack(spacing: 4) {
                Text(verbatim: "Step \(model.index + 1) of \(model.steps.count)")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 5) {
                    ForEach(model.steps.indices, id: \.self) { i in
                        Circle()
                            .fill(i == model.index ? Color.accentColor : Color.secondary.opacity(0.3))
                            .frame(width: 6, height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
            Spacer()
            Button(model.isLast ? "Done" : "Next") { model.next() }
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Nothing to show

    private var nothingNew: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.seal")
                .font(.system(size: 54))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(verbatim: "Nothing new to show for this version.")
                .font(.title3)
            Button("Take the Full Tour") { model.onTakeFullTour() }
                .keyboardShortcut(.defaultAction)
            Spacer()
            Toggle("Show what's new after an update", isOn: $model.showAfterUpdates)
                .toggleStyle(.checkbox)
                .font(.callout)
        }
    }

    private var arrowKeys: some View {
        HStack {
            Button("") { model.back() }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(model.isFirst || model.current == nil)
            Button("") { if !model.isLast { model.next() } }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(model.isLast || model.current == nil)
        }
        .background {
            // Esc closes the window (also through `TourWindow.cancelOperation`).
            Button("") { model.onDone() }.keyboardShortcut(.cancelAction).opacity(0)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}
