import SwiftUI
import DistavoCore

/// One row per meeting from today's calendar that Distavo would offer to record: Skip / Remind me / Record
/// automatically, and for a recurring meeting "always do this for this series". Titles are the sanitised
/// `safeTitle` and are shown with `Text(verbatim:)` only: calendar text is untrusted. Everything decided here is
/// saved by the controller; nothing in this view starts a recording.
struct TodaysMeetingsView: View {
    @ObservedObject var model: TodaysMeetingsModel

    private static let timeStyle: Date.FormatStyle = .dateTime.hour().minute()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.items.isEmpty {
                VStack(spacing: 8) {
                    Text("No meetings to offer today").font(.headline)
                    Text(model.notice ?? "Meetings with a call link or at least two attendees, that you organise or have accepted, appear here.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                List(model.items) { item in
                    row(item)
                }
                if let notice = model.notice {
                    Text(notice).font(.caption).foregroundStyle(.secondary).padding([.horizontal, .top])
                }
            }
            Text("Automatic recording starts at the meeting's time, or when the call starts if Meeting detection is on, and shows a Recording started notification. It does not stop by itself unless \"Stop when the call ends\" is on. Telling the other participants that they are being recorded is up to you.")
                .font(.caption).foregroundStyle(.secondary)
                .padding()
        }
        .frame(minWidth: 520, minHeight: 300)
    }

    @ViewBuilder private func row(_ item: TodaysMeetingsModel.Item) -> some View {
        let r = item.row
        HStack(alignment: .center, spacing: 12) {
            Text(r.start, format: Self.timeStyle)
                .monospacedDigit()
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: r.safeTitle).lineLimit(2)
                Text(r.isPast ? "Ended" : (r.hasCallLink ? "Call link" : "In person or no link"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: Binding(
                get: { r.plan },
                set: { model.onChoose(r.occurrenceKey, $0, false) })) {
                Text("Skip").tag(RecordPlan.skip)
                Text("Remind me").tag(RecordPlan.remind)
                Text("Record automatically").tag(RecordPlan.record)
            }
            .labelsHidden()
            .frame(width: 180)
            .disabled(r.isPast)
            if item.isRecurring {
                Menu("Always") {
                    Button("Always skip this meeting") { model.onChoose(r.occurrenceKey, .skip, true) }
                    Button("Always remind me") { model.onChoose(r.occurrenceKey, .remind, true) }
                    Button("Always record automatically") { model.onChoose(r.occurrenceKey, .record, true) }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Apply a choice to every occurrence of this recurring meeting")
                .disabled(r.isPast)
            }
        }
        .opacity(r.isPast ? 0.5 : 1)
        .padding(.vertical, 2)
    }
}
