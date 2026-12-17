import XCTest
import Darwin
import DistavoCore
@testable import DistavoEmbedded

/// Long and quality runs of the BUILT live transcriber (`LiveTranscriber`), behind the numbers in the "Long runs"
/// section of `docs/live-transcript-spike.md`. Skipped unless `DISTAVO_LIVE_SOAK_PLAN` names a plan JSON kept
/// outside the repo:
///
///   { "out": "<scratch folder>",
///     "runs": [ { "id": "soak-parakeet", "audio": "<wav>", "seconds": 28800, "speed": 1,
///                 "engine": "parakeet" | "whisper", "models": "<parakeet model folder>",
///                 "whisperFolder": "<whisper model folder>", "tokenizerBase": "<models root>",
///                 "language": "es", "split": true, "sampleEvery": 600, "firstSample": 120,
///                 "maxHop": 3, "fallbacks": 0, "sampleLength": 96,
///                 "reference": "<utterances json>", "offline": false } ] }
///
/// - The audio file is pushed in 100 ms blocks at `speed` x real time and LOOPED until `seconds` of audio have gone
///   in; audio time keeps rising across loops. A stereo file with `split` is two sides (left = microphone).
/// - Every `sampleEvery` s (first at `firstSample`) one numbers-only JSON line is appended to `<out>/<id>.jsonl`:
///   that interval's decodes (count, mean, p95, max), lag of the shown text, final-line delay, the running
///   failures and skipped audio, CPU cores, `phys_footprint` and resident size. The pid goes to `<out>/<id>.pid`
///   so an outside sampler (`heap`, `footprint`) can find the process.
/// - With `reference` (the utterances JSON of a synthetic file, text the measurer wrote), the summary line adds
///   word error rate and the spike's multiset overlap; the hypothesis text goes to `<out>/<id>.hyp.txt`.
///   Never point `reference` at a real recording's text.
/// - `offline`: one whole-file decode instead of the live path (the engine's own ceiling).
/// - `engine: whisper` wraps the spike's `WhisperEngine` (decoder on the CPU, language pinned).
final class LiveSoakLiveTests: XCTestCase {

    struct Plan: Decodable {
        var out: String
        var runs: [Run]
    }

    struct Run: Decodable {
        var id: String
        var audio: String
        var seconds: Double?
        var speed: Double?
        var engine: String
        var models: String?
        var whisperFolder: String?
        var tokenizerBase: String?
        var language: String?
        var split: Bool?
        var sampleEvery: Double?
        var firstSample: Double?
        var maxHop: Double?
        var fallbacks: Int?
        var sampleLength: Int?
        var reference: String?
        var offline: Bool?
    }

    func testSoakPlan() throws {
        guard let planPath = ProcessInfo.processInfo.environment["DISTAVO_LIVE_SOAK_PLAN"] else {
            throw XCTSkip("set DISTAVO_LIVE_SOAK_PLAN to a plan JSON to run the live-transcriber long runs")
        }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
        let longest = plan.runs.map { ($0.seconds ?? 600) / max(1, $0.speed ?? 1) }.reduce(0, +)
        let done = expectation(description: "soak")
        var failure: Error?
        Task {
            do {
                for run in plan.runs { try await Self.execute(run, out: URL(fileURLWithPath: plan.out)) }
            } catch { failure = error }
            done.fulfill()
        }
        wait(for: [done], timeout: longest + 3_600)
        if let failure { throw failure }
    }

    /// The word-error-rate helpers (not gated).
    func testWordErrorRateHelpers() {
        XCTAssertEqual(Self.words("L'estat, fer-la! Instal·lar 10:30"), ["l", "estat", "fer", "la", "instal·lar", "10", "30"])
        XCTAssertEqual(Self.words("Reunión AÑO", fold: true), ["reunion", "ano"])
        XCTAssertEqual(Self.editDistance(["a", "b", "c"], ["a", "c"]), 1)
        XCTAssertEqual(Self.editDistance(["a", "x", "c"], ["a", "b", "c"]), 1)
        XCTAssertEqual(Self.editDistance([], ["a", "b"]), 2)
        XCTAssertEqual(Self.editDistance(["a", "b"], ["b", "a"]), 2)
    }

    /// A looped block never comes up short at the end of the file (not gated).
    func testLoopedBlockWrapsWithoutLosingSamples() {
        let file: [Float] = [0, 1, 2, 3, 4]
        XCTAssertEqual(Self.loopedBlock(file, at: 3, count: 4), [3, 4, 0, 1])
        XCTAssertEqual(Self.loopedBlock(file, at: 5, count: 3), [0, 1, 2])
        XCTAssertEqual(Self.loopedBlock(file, at: 4, count: 12), [4, 0, 1, 2, 3, 4, 0, 1, 2, 3, 4, 0])
    }

    // MARK: decoders

    /// Records every decode's wall time, so drift shows per interval (`Stats` only keeps totals and the max).
    final class TimingDecoder: LiveWindowDecoder, @unchecked Sendable {
        let inner: LiveWindowDecoder
        private let lock = NSLock()
        private var seconds: [Double] = []
        init(_ inner: LiveWindowDecoder) { self.inner = inner }
        func decode(_ samples: [Float]) async throws -> [LiveWord] {
            let t0 = Date()
            defer { let d = Date().timeIntervalSince(t0); lock.withLock { seconds.append(d) } }
            return try await inner.decode(samples)
        }
        func release() async { await inner.release() }
        func drain() -> [Double] { lock.withLock { defer { seconds = [] }; return seconds } }
    }

    /// Whisper on one window through the spike's engine (language pinned, text decoder on the CPU).
    final class WhisperWindowDecoder: LiveWindowDecoder, @unchecked Sendable {
        let engine: LiveTranscriptSpikeLiveTests.WhisperEngine
        init(_ engine: LiveTranscriptSpikeLiveTests.WhisperEngine) { self.engine = engine }
        func decode(_ samples: [Float]) async throws -> [LiveWord] { try await engine.decode(samples) }
        func release() async { await engine.release() }
    }

    static func loadDecoder(_ run: Run) async throws -> LiveWindowDecoder {
        if run.engine == "whisper" {
            let engine = try await LiveTranscriptSpikeLiveTests.WhisperEngine.load(
                folder: run.whisperFolder ?? "", tokenizerBase: URL(fileURLWithPath: run.tokenizerBase ?? ""),
                language: run.language ?? "ca")
            engine.fallbacks = run.fallbacks
            engine.sampleLength = run.sampleLength
            return WhisperWindowDecoder(engine)
        }
        guard let models = run.models else { throw NSError(domain: "soak", code: 1) }
        return try await ParakeetLiveDecoder.load(directory: URL(fileURLWithPath: models), languageHint: run.language)
    }

    // MARK: arrivals

    final class Arrivals: @unchecked Sendable {
        let lock = NSLock()
        var lags: [Double] = []              // this interval: clock minus the new end each time the shown text moves on
        var delays: [Double] = []            // this interval: final lines, clock at arrival minus line end
        var allLags: [Double] = []
        var allDelays: [Double] = []
        var shownEnd: [LiveAudioSide: Double] = [:]
        var finalLines = 0
        var keepText: Bool
        var finals: [LiveTextLine] = []
        init(keepText: Bool) { self.keepText = keepText }

        func add(_ u: LiveTextUpdate, clock: Double) {
            lock.withLock {
                for line in u.lines where line.isFinal {
                    finalLines += 1
                    delays.append(clock - line.end)
                    allDelays.append(clock - line.end)
                    if keepText { finals.append(line) }
                }
                if let end = u.lines.map(\.end).max(), end > shownEnd[u.side] ?? -1 {
                    shownEnd[u.side] = end
                    lags.append(clock - end)
                    allLags.append(clock - end)
                }
            }
        }

        func drain() -> (lags: [Double], delays: [Double]) {
            lock.withLock { defer { lags = []; delays = [] }; return (lags, delays) }
        }
    }

    // MARK: one run

    static func execute(_ run: Run, out: URL) async throws {
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let log = out.appendingPathComponent("\(run.id).jsonl")
        try "\(getpid())\n".write(to: out.appendingPathComponent("\(run.id).pid"), atomically: true, encoding: .utf8)
        let sides = try LiveTranscriptSpikeLiveTests.loadSides(url: URL(fileURLWithPath: run.audio), from: 0,
                                                               seconds: 1e9, split: run.split ?? false)
        let fileSeconds = Double(sides.map(\.samples.count).max() ?? 0) / 16_000
        let total = run.seconds ?? fileSeconds
        let speed = max(1, run.speed ?? 1)
        let reference = try run.reference.map { try referenceText(URL(fileURLWithPath: $0)) }

        let t0 = Date()
        let raw = try await loadDecoder(run)
        let loadSeconds = Date().timeIntervalSince(t0)
        let decoder = TimingDecoder(raw)
        let cpu0 = cpuSeconds()
        append(log, ["id": run.id, "event": "start", "pid": Int(getpid()), "sides": sides.count,
                     "file_s": round2(fileSeconds), "audio_s": total, "speed": speed, "load_s": round2(loadSeconds),
                     "mb_footprint": round1(footprintMB()), "mb_rss": round1(residentMB()), "wall": now()])

        if run.offline == true {
            var finals: [LiveTextLine] = []
            var seconds: [Double] = []
            for s in sides {
                let t = Date()
                let words = try await decoder.decode(s.samples)
                seconds.append(Date().timeIntervalSince(t))
                finals.append(LiveTextLine(start: 0, end: fileSeconds, text: words.map(\.text).joined(separator: " "),
                                           side: s.side, isFinal: true))
            }
            await decoder.release()
            var fields: [String: Any] = ["id": run.id, "event": "end", "offline": true,
                                         "decode_s": seconds.map(round2), "rtf": round3(seconds.reduce(0, +) / fileSeconds)]
            if let reference { fields.merge(quality(finals, reference: reference, out: out, id: run.id)) { $1 } }
            append(log, fields)
            return
        }

        var settings = LiveTranscriber.Settings()
        if let maxHop = run.maxHop {
            let p = settings.planner
            settings.planner = LiveWindowPlanner.Settings(hop: p.hop, minHop: p.minHop, maxHop: maxHop,
                                                          maxWindow: p.maxWindow, leftContext: p.leftContext)
        }
        let live = LiveTranscriber(decoder: decoder, sides: sides.map(\.side), settings: settings)
        let arrivals = Arrivals(keepText: reference != nil)
        let started = Date()
        let clock = { Date().timeIntervalSince(started) * speed }
        let reader = Task { for await u in live.updates { arrivals.add(u, clock: clock()) } }

        let every = run.sampleEvery ?? 600
        var nextSample = run.firstSample ?? every
        var lastCPU = cpu0, lastWall = 0.0
        let block = 1_600
        let totalSamples = Int(total * 16_000)
        var at = 0
        func sample(_ event: String) {
            let wall = Date().timeIntervalSince(started)
            let cpu = cpuSeconds()
            let stats = live.stats
            let d = decoder.drain()
            let a = arrivals.drain()
            append(log, [
                "id": run.id, "event": event, "t_s": round1(clock()), "audio_s": round1(Double(at) / 16_000),
                "decodes": d.count, "decodes_total": stats.decodes,
                "decode_mean_s": round3(d.isEmpty ? 0 : d.reduce(0, +) / Double(d.count)),
                "decode_p95_s": round3(pct(d, 0.95)), "decode_max_s": round3(d.max() ?? 0),
                "failures_total": stats.failures, "skipped_s_total": round1(stats.skippedSeconds),
                "stopped_after_failures": stats.stoppedAfterFailures,
                "lag_med_s": round2(pct(a.lags, 0.5)), "lag_p95_s": round2(pct(a.lags, 0.95)),
                "lag_max_s": round2(a.lags.max() ?? 0),
                "final_delay_med_s": round2(pct(a.delays, 0.5)), "final_delay_p95_s": round2(pct(a.delays, 0.95)),
                "final_lines_total": arrivals.lock.withLock { arrivals.finalLines },
                "cpu_cores": round3((cpu - lastCPU) / max(0.001, wall - lastWall)),
                "mb_footprint": round1(footprintMB()), "mb_rss": round1(residentMB()), "wall": now(),
            ])
            lastCPU = cpu; lastWall = wall
        }
        while at < totalSamples {
            // Every block is a full 100 ms, wrapping into the start of the file. (The 4-5 Dec runs cut the block
            // at the file's end instead, so each loop lost up to 0.1 s and the audio clock fell behind the wall
            // clock by 0.04-0.05 s per loop: that, not the transcriber, is the slow rise of their lag columns.)
            for s in sides { live.push(Self.loopedBlock(s.samples, at: at, count: block), side: s.side) }
            at += block
            let due = Double(at) / 16_000
            let wait = due - clock()
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait / speed * 1e9)) }
            if clock() >= nextSample { sample("sample"); nextSample += every }
        }
        await live.finish()
        await reader.value
        sample("end")
        let stats = live.stats
        var fields: [String: Any] = [
            "id": run.id, "event": "summary", "audio_s": round1(total), "decodes": stats.decodes,
            "failures": stats.failures, "skipped_s": round1(stats.skippedSeconds),
            "decode_mean_s": round3(stats.decodeSeconds / Double(max(1, stats.decodes))),
            "decode_max_s": round3(stats.maxDecodeSeconds), "final_lines": arrivals.finalLines,
            "lag_med_s": round2(pct(arrivals.allLags, 0.5)), "lag_p95_s": round2(pct(arrivals.allLags, 0.95)),
            "lag_max_s": round2(arrivals.allLags.max() ?? 0),
            "final_delay_med_s": round2(pct(arrivals.allDelays, 0.5)),
            "final_delay_p95_s": round2(pct(arrivals.allDelays, 0.95)),
            "cpu_cores_mean": round3((cpuSeconds() - cpu0) / max(0.001, Date().timeIntervalSince(started))),
        ]
        if let reference { fields.merge(quality(arrivals.finals, reference: reference, out: out, id: run.id)) { $1 } }
        append(log, fields)
    }

    /// `count` samples of `samples` played in a loop, starting at overall sample `at`.
    static func loopedBlock(_ samples: [Float], at: Int, count: Int) -> [Float] {
        guard !samples.isEmpty else { return [] }
        var out: [Float] = []
        out.reserveCapacity(count)
        var i = at
        while out.count < count {
            let from = i % samples.count
            let take = min(count - out.count, samples.count - from)
            out += samples[from..<(from + take)]
            i += take
        }
        return out
    }

    // MARK: quality against the measurer's own text

    static func referenceText(_ url: URL) throws -> String {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] ?? [:]
        let utts = json["utterances"] as? [[String: Any]] ?? []
        return utts.compactMap { $0["text"] as? String }.joined(separator: " ")
    }

    static func quality(_ finals: [LiveTextLine], reference: String, out: URL, id: String) -> [String: Any] {
        let hypText = finals.sorted { $0.start < $1.start }.map(\.text).joined(separator: " ")
        try? (hypText + "\n").write(to: out.appendingPathComponent("\(id).hyp.txt"), atomically: true, encoding: .utf8)
        let ref = words(reference), hyp = words(hypText)
        let refFolded = words(reference, fold: true), hypFolded = words(hypText, fold: true)
        let (recall, precision) = LiveTranscriptSpikeLiveTests.overlap(hyp: hyp, ref: ref)
        return ["ref_words": ref.count, "hyp_words": hyp.count,
                "wer": round3(Double(editDistance(hyp, ref)) / Double(max(1, ref.count))),
                "wer_accents_folded": round3(Double(editDistance(hypFolded, refFolded)) / Double(max(1, refFolded.count))),
                "overlap_recall": round3(recall), "overlap_precision": round3(precision)]
    }

    /// Lower case; apostrophes and hyphens split words ("l'estat", "fer-la"); other punctuation dropped; digits kept.
    static func words(_ text: String, fold: Bool = false) -> [String] {
        var t = text.lowercased()
        if fold { t = t.folding(options: [.diacriticInsensitive], locale: nil) }
        let mapped = t.map { c -> Character in
            if c.isLetter || c.isNumber || c == "·" { return c }
            return " "
        }
        return String(mapped).split(separator: " ").map(String.init)
    }

    static func editDistance(_ a: [String], _ b: [String]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: process numbers

    static func footprintMB() -> Double { ModelUnloadSoakTests.footprintMB() }

    static func residentMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Double(info.resident_size) / 1_048_576
    }

    static func cpuSeconds() -> Double { LiveTranscriptSpikeLiveTests.cpuSeconds() }

    static func append(_ url: URL, _ fields: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]) else { return }
        let line = data + Data("\n".utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line); try? h.close()
        } else {
            FileManager.default.createFile(atPath: url.path, contents: line)
        }
    }

    static func now() -> String { ISO8601DateFormatter().string(from: Date()) }
    static func pct(_ xs: [Double], _ p: Double) -> Double { LiveTranscriptSpikeLiveTests.percentile(xs, p) }
    static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}
