import SwiftUI
import DistavoCore

// "Name This Speaker…" / "Rename…" from the transcript window (right-click on a speaker line, or the Speakers
// menu). A small sheet: a name field, and "Remember this voice" only when `SpeakerNaming.plan` offered it
// (voice profiles on, never the App Store edition). What the name may be, and whether it merges two speakers,
// is `SpeakerNaming.check`; this file only renders the answer. Every user-derived string is `Text(verbatim:)`.

struct SpeakerNameSheet: View {
    let request: SpeakerNamingRequest
    let check: (String) -> SpeakerNaming.Check
    /// The name as typed and whether "Remember this voice" is ticked.
    let onApply: (String, Bool) -> Void
    let onCancel: () -> Void
    @State private var name: String
    @State private var remember = false

    init(request: SpeakerNamingRequest, check: @escaping (String) -> SpeakerNaming.Check,
         onApply: @escaping (String, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.request = request; self.check = check; self.onApply = onApply; self.onCancel = onCancel
        _name = State(initialValue: request.prefill)
    }

    private var result: SpeakerNaming.Check { check(name) }
    private var canApply: Bool {
        switch result {
        case .ok, .merge: return true
        case .unchanged, .invalid: return false
        }
    }
    private var isMerge: Bool { if case .merge = result { return true } else { return false } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: request.item == .rename ? "Rename \(request.label)" : "Name \(request.label)").font(.headline)
            Text("The name replaces this speaker in the transcript, the note and the timestamps. The previous note is kept as “….prev-<date>.md”.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $name)
                .onSubmit { if canApply { onApply(name, remember) } }
            if request.offerRemember {
                Toggle("Remember this voice", isOn: $remember)
                    .disabled(!canApply)
                    .help("Keeps a voiceprint of this person on this Mac so Distavo can put their name in future notes. Leave it off for a one-off voice. Voiceprints can be deleted in Settings > Transcription.")
                Text("Nothing is remembered unless you tick this.").font(.caption).foregroundStyle(.secondary)
            }
            if case .invalid(let why) = result, !name.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(verbatim: why.message).font(.caption).foregroundStyle(.orange)
            }
            if case .merge(let into) = result {
                Text(verbatim: "Somebody in this recording is already called \(into). Applying this merges the two speakers, which cannot be undone from the app (a copy of the transcript is kept in the work folder).")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).keyboardShortcut(.cancelAction)
                Button(isMerge ? "Merge" : "Apply") { onApply(name, remember) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
            }
        }
        .padding(16)
        .frame(width: 420)
    }
}
