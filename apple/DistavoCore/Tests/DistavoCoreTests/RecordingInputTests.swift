import XCTest
@testable import DistavoCore

/// Vikunja #4039 follow-ups: no automatic switch when microphone permission is denied, and the input a
/// recording ended on reaches the note's footer, only after a fallback switch. Synthetic device names only.
final class RecordingInputTests: XCTestCase {

    // MARK: Permission denied (policy)

    func testDeniedOrRestrictedPermissionNeverSwitches() {
        for permission in [MicDiagnosis.Permission.denied, .restricted] {
            var fb = MicFallback(ring: ["a", "b", "c"], window: 2, permission: permission)
            XCTAssertTrue(fb.finished)
            var actions: [MicFallback.Action] = []
            for _ in 0..<60 { actions.append(fb.ingest(mic: 0, available: ["a", "b", "c"])) }
            XCTAssertEqual(actions.filter { $0 != .none }, [], "no switch and no all-silent verdict without permission")
        }
    }

    func testGrantedOrUndeterminedPermissionStillSwitches() {
        for permission in [MicDiagnosis.Permission.granted, .undetermined] {
            var fb = MicFallback(ring: ["a", "b"], window: 2, permission: permission)
            _ = fb.ingest(mic: 0, available: ["a", "b"])
            XCTAssertEqual(fb.ingest(mic: 0, available: ["a", "b"]), .switchTo("b"))
        }
    }

    // MARK: Footer line

    func testNoSwitchMeansNoFooterLine() {
        XCTAssertNil(RecordingInput(inputName: "Built-in Microphone", startedOn: "Built-in Microphone", switched: false).footerNote())
    }

    func testSwitchGivesOneFooterSentenceNamingBothInputs() throws {
        let note = try XCTUnwrap(RecordingInput(inputName: "USB Mic", startedOn: "Built-in Microphone", switched: true).footerNote())
        XCTAssertTrue(note.contains("USB Mic"))
        XCTAssertTrue(note.contains("Built-in Microphone"))
        XCTAssertFalse(note.contains("\n"))
    }

    func testDeviceNameIsSanitisedAndCapped() {
        let evil = "Mic\u{0000}\u{0007}\u{202E}evil\u{2066}\n\tname " + String(repeating: "x", count: 300)
        let clean = RecordingInput.sanitisedName(evil)
        XCTAssertFalse(clean.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F })
        for bidi in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C] {
            XCTAssertFalse(clean.unicodeScalars.contains { Int($0.value) == bidi })
        }
        XCTAssertLessThanOrEqual(clean.count, RecordingInput.maxNameLength + 1)
        XCTAssertTrue(clean.hasPrefix("Micevilname"))
        let note = RecordingInput(inputName: evil, startedOn: evil, switched: true).footerNote() ?? ""
        XCTAssertFalse(note.contains("\u{202E}"))
        XCTAssertFalse(note.contains("\n"))
    }

    func testEmptyNamesFallBackToAGenericWord() throws {
        let note = try XCTUnwrap(RecordingInput(inputName: "\u{202E}", startedOn: "", switched: true).footerNote())
        XCTAssertFalse(note.contains("\u{202E}"))
    }

    /// A -> B -> C: the line says where it started and ended, not that C recorded all of it.
    func testFooterSaysStartedAndEnded() throws {
        let note = try XCTUnwrap(RecordingInput(inputName: "Mic C", startedOn: "Mic A", switched: true).footerNote())
        XCTAssertTrue(note.contains("started on Mic A"))
        XCTAssertTrue(note.contains("ended on Mic C"))
        XCTAssertFalse(note.contains("recorded on"))
    }

    /// A deleted day session never leaves its `.input.json` behind.
    func testDayModeDisposalTreatsInputJSONAsASidecar() {
        XCTAssertTrue(DayModeDisposal.isSidecar("Meeting_1.input.json", of: "Meeting_1"))
        XCTAssertFalse(DayModeDisposal.isSidecar("Meeting_1.v2.input.json", of: "Meeting_1"))
    }

    // MARK: Sidecar

    func testSidecarRoundTripAndMissingFile() throws {
        let dir = TestTemp.root.appendingPathComponent("distavo-input-\(UUID().uuidString)")
        XCTAssertNil(RecordingInput.load(workDir: dir, base: "m"))
        let value = RecordingInput(inputName: "USB Mic", startedOn: "Built-in", switched: true)
        try value.save(workDir: dir, base: "m")
        XCTAssertEqual(RecordingInput.load(workDir: dir, base: "m"), value)
        XCTAssertEqual(RecordingInput.url(workDir: dir, base: "m").lastPathComponent, "m.input.json")
    }

    // MARK: Note footer, end to end

    private func run(switched: Bool?) async throws -> String {
        let root = TestTemp.root.appendingPathComponent("distavo-inputnote-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = root.appendingPathComponent("work").path
        if let switched {
            try RecordingInput(inputName: "USB Mic", startedOn: "Built-in Microphone", switched: switched)
                .save(workDir: root.appendingPathComponent("work"), base: "demo")
        }
        let result: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "text": "hello there everyone", "start": 0.0, "end": 2.0]]]
        let deps = PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in result }, ollamaReachable: { _ in true },
            summarise: { _, _, _, _ in PipelineTests.validNote }, audioDurationSeconds: { _ in nil })
        let r = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        XCTAssertEqual(r.status, .done, r.message)
        let notes = try FileManager.default.contentsOfDirectory(atPath: cfg.notesDir).filter { $0.hasSuffix(".md") }
        return try String(contentsOfFile: cfg.notesDir + "/" + XCTUnwrap(notes.first), encoding: .utf8)
    }

    func testNoteFooterNamesTheInputOnlyAfterASwitch() async throws {
        let without = try await run(switched: nil)
        let notSwitched = try await run(switched: false)
        let withSwitch = try await run(switched: true)
        XCTAssertFalse(without.contains("USB Mic"))
        XCTAssertFalse(notSwitched.contains("USB Mic"))
        XCTAssertTrue(withSwitch.contains("USB Mic"))
        XCTAssertTrue(withSwitch.contains("Built-in Microphone"))
    }
}
