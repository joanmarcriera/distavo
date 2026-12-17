import Foundation

// RecordingInput.swift — the microphone a recording ended on, after an automatic switch (Vikunja #4039).
//
// `recording.mic_auto_switch` can move the built-in recorder to another input when the first one is silent
// (`MicFallback`). The app target writes `<base>.input.json` in the work dir ONLY when such a switch happened;
// the pipeline (and Regenerate) read it and add one provenance-footer line. A recording without a switch has no
// sidecar and no line, so its note is byte-identical to before. The sidecar holds device names only (no audio,
// no text) and, being keyed `<base>.*`, moves with the recording in `CalendarMatch.moveSidecars`.

public struct RecordingInput: Codable, Equatable, Sendable {
    /// The input the take ended on (or was on at its last switch).
    public var inputName: String
    /// The input the take started on.
    public var startedOn: String
    public var switched: Bool
    /// True when the owner chose an input by hand during the recording (the "Switch Input…" button of the silent-microphone
    /// notification, #3930). Additive: absent in older sidecars, and only written when true, so an automatic
    /// switch keeps the sidecar and footer it always had.
    public var manual: Bool

    public init(inputName: String, startedOn: String, switched: Bool, manual: Bool = false) {
        self.inputName = inputName; self.startedOn = startedOn; self.switched = switched; self.manual = manual
    }

    enum CodingKeys: String, CodingKey { case inputName = "input_name", startedOn = "started_on", switched, manual }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        inputName = try c.decode(String.self, forKey: .inputName)
        startedOn = try c.decode(String.self, forKey: .startedOn)
        switched = try c.decode(Bool.self, forKey: .switched)
        manual = try c.decodeIfPresent(Bool.self, forKey: .manual) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(inputName, forKey: .inputName)
        try c.encode(startedOn, forKey: .startedOn)
        try c.encode(switched, forKey: .switched)
        if manual { try c.encode(true, forKey: .manual) }
    }

    public static let maxNameLength = 60

    /// A device name is chosen by hardware or a driver: control and bidirectional-override characters are stripped,
    /// whitespace collapsed and the length capped (with an ellipsis), so it is safe in a note's footer.
    public static func sanitisedName(_ name: String) -> String {
        let bidi: Set<UInt32> = [0x200E, 0x200F, 0x061C, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                 0x2066, 0x2067, 0x2068, 0x2069, 0x200B, 0x200C, 0x200D, 0xFEFF]
        // Control characters are removed outright (a newline or tab inside a name is not a word break).
        let kept = name.unicodeScalars.filter { !($0.value < 0x20 || $0.value == 0x7F || ($0.value >= 0x80 && $0.value < 0xA0)) && !bidi.contains($0.value) }
        var out = TranscriptCleaner.normaliseSpace(String(String.UnicodeScalarView(kept)))
        if out.count > maxNameLength { out = String(out.prefix(maxNameLength)) + "\u{2026}" }
        return out
    }

    /// One footer sentence, or nil when no switch happened.
    public func footerNote() -> String? {
        guard switched else { return nil }
        let now = Self.sanitisedName(inputName)
        let first = Self.sanitisedName(startedOn)
        // A -> B -> C says only where it started and where it ended, never that C was the whole recording.
        if manual {
            // Any switch by hand: the first input need not have been silent, and Distavo did not choose the last one.
            return "Microphone: started on \(first.isEmpty ? "the first input" : first); "
                + "ended on \(now.isEmpty ? "another input" : now) after the input was switched during the recording."
        }
        return "Microphone: started on \(first.isEmpty ? "the first input" : first), which was silent; "
            + "ended on \(now.isEmpty ? "another input" : now) after Distavo switched inputs."
    }

    public static func url(workDir: URL, base: String) -> URL {
        workDir.appendingPathComponent("\(base).input.json")
    }

    /// nil when absent or unreadable.
    public static func load(workDir: URL, base: String) -> RecordingInput? {
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)) else { return nil }
        return try? JSONDecoder().decode(RecordingInput.self, from: data)
    }

    public func save(workDir: URL, base: String) throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(workDir: workDir, base: base), options: .atomic)
    }
}
