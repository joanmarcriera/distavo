import XCTest
@testable import DistavoCore

/// Live check of `SummaryCompleteness` against a real Ollama (2026-12-18). Skipped unless
/// `DISTAVO_LEDGER_LIVE=<transcript file>` names an INVENTED transcript ("[SPEAKER_00]\ntext" turns) and
/// `DISTAVO_LEDGER_MODEL` a model installed on `http://127.0.0.1:11434`. Writes the note next to the transcript
/// (`<file>.note.md`) and prints numbers only. Never use a real recording.
final class SummaryIncompleteLiveTests: XCTestCase {
    func testLiveFactsFirstLongTranscript() async throws {
        guard let path = ProcessInfo.processInfo.environment["DISTAVO_LEDGER_LIVE"] else { throw XCTSkip("DISTAVO_LEDGER_LIVE not set") }
        let model = ProcessInfo.processInfo.environment["DISTAVO_LEDGER_MODEL"] ?? "gemma4:12b"
        let text = try String(contentsOfFile: path, encoding: .utf8)
        let turns: [[String: Any]] = text.components(separatedBy: "\n\n").compactMap { block in
            let lines = block.split(separator: "\n", maxSplits: 1).map(String.init)
            guard lines.count == 2, lines[0].hasPrefix("[") else { return nil }
            return ["speaker": String(lines[0].dropFirst().dropLast()), "text": lines[1]]
        }
        let root = TestTemp.root.appendingPathComponent("distavo-live-\(UUID().uuidString)")
        let rec = root.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus"); try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path; cfg.notesDir = root.appendingPathComponent("notes").path; cfg.workDir = root.appendingPathComponent("work").path
        cfg.summarise.backend = "server"
        cfg.summarise.server = OllamaTarget(url: "http://127.0.0.1:11434", model: model)
        cfg.summarise.promptStyle = .factsFirst
        cfg.summarise.actionItems = true
        let live = PipelineDeps.live()
        let calls = LiveCalls()
        let deps = PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in ["segments": turns] },
            ollamaReachable: { _ in true },
            summarise: { t, target, options, ctx in
                // DISTAVO_LEDGER_IGNORE_CAP=1 plays a model that ignores the capped ledger: that retry gets the uncapped prompt
                // (the probe is shared), so the attempt without a ledger can be seen end to end.
                var c = ctx
                if ProcessInfo.processInfo.environment["DISTAVO_LEDGER_IGNORE_CAP"] == "1", ctx.ledgerRowCap != nil, !ctx.ledgerless { c.ledgerRowCap = nil }
                let out = try await live.summarise(t, target, options, c)
                calls.add("call \(calls.count + 1): ledgerless=\(ctx.ledgerless) ledgerRowCap=\(ctx.ledgerRowCap.map(String.init) ?? "nil") tokens=\(ctx.outputProbe.outputTokens ?? -1) hitLimit=\(ctx.outputProbe.hitLimit)")
                return out
            },
            audioDurationSeconds: { _ in nil })
        let result = await Pipeline.processOne(path: input, config: cfg, deps: deps, stableChecks: 1, stableDelay: 0)
        print("LIVE status=\(result.status) message=\(result.message)")
        calls.lines.forEach { print("LIVE \($0)") }
        if let note = result.notePath, let body = try? String(contentsOf: note, encoding: .utf8) {
            try body.write(toFile: path + ".note.md", atomically: true, encoding: .utf8)
            let heads = body.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
            print("LIVE headings=\(heads.count) hasTasks=\(body.contains("## Tasks")) ledgerRows=\(body.components(separatedBy: "\n").filter { $0.hasPrefix("- ") && $0.contains(" | ") }.count) incomplete=\(body.contains("The summary is incomplete"))")
        }
    }
}

private final class LiveCalls: @unchecked Sendable {
    private let lock = NSLock(); private var _lines: [String] = []
    func add(_ s: String) { lock.lock(); _lines.append(s); lock.unlock() }
    var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
    var count: Int { lines.count }
}
