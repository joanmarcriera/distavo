import SwiftUI
import DistavoCore

/// The small examples beside a tour step (docs/app-tour.md). Real SwiftUI views over `TourExamples` (invented people):
/// the colours come from `SpeakerColour`, the app's own helper, so they are the colours the transcript window uses.
/// Every example says "Example". All text is `Text(verbatim:)`.
struct TourIllustrationView: View {
    let kind: TourIllustration

    var body: some View {
        switch kind {
        case .none: EmptyView()
        case .speakerNaming: SpeakerNamingExampleView()
        case .dayBoard: DayBoardExampleView()
        }
    }
}

private struct ExampleBadge: View {
    let text: String
    var body: some View {
        Text(verbatim: text.uppercased())
            .font(.caption2.weight(.bold)).tracking(0.8)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.18)))
            .foregroundStyle(.secondary)
    }
}

private struct SpeakerNamingExampleView: View {
    private let ex = TourExamples.speakerNaming

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ExampleBadge(text: ex.badge)
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ex.lines, id: \.speaker) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(verbatim: line.time).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            SpeakerColour.dot(line.colourIndex)
                            Text(verbatim: line.speaker).font(.callout.bold())
                                .foregroundStyle(SpeakerColour.textColor(line.colourIndex))
                                .underline(line.speaker == ex.callout.label, color: .accentColor)
                            Text(verbatim: line.text).font(.callout).lineLimit(1)
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
                VStack(spacing: 2) {
                    Image(systemName: "arrow.left").font(.title3.bold()).foregroundStyle(Color.accentColor)
                    Text(verbatim: "right-click").font(.caption2).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(ex.callout.menu.enumerated()), id: \.offset) { i, title in
                        Text(verbatim: title).font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if i < ex.callout.menu.count - 1 { Divider() }
                    }
                }
                .frame(width: 150)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
                .shadow(radius: 2, y: 1)
            }
            Text(verbatim: "After naming, \(ex.callout.label) becomes a name with its own colour. A speaker who already has a name offers only: \(ex.namedMenu.joined(separator: ", "))")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Example: a transcript with three speakers in three colours. Right-click the unnamed speaker to choose \(ex.callout.menu.joined(separator: ", or "))."))
    }
}

private struct DayBoardExampleView: View {
    private let ex = TourExamples.dayBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ExampleBadge(text: ex.badge)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "Today").font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(ex.sessions, id: \.start) { s in
                        HStack(spacing: 6) {
                            Text(verbatim: s.start).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.7)).frame(width: 4, height: 24)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: s.title).font(.callout)
                                Text(verbatim: s.people).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: "Open tasks").font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(ex.tasks, id: \.self) { t in
                        Label { Text(verbatim: t).font(.callout) } icon: { Image(systemName: "square") }
                    }
                    Text(verbatim: "Objectives").font(.caption.bold()).foregroundStyle(.secondary).padding(.top, 4)
                    ForEach(ex.objectives, id: \.self) { t in
                        Label { Text(verbatim: t).font(.callout) } icon: { Image(systemName: "target") }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.3)))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Example: a day board with three sessions, two open tasks and two objectives."))
    }
}
