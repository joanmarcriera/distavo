import XCTest
import AVFoundation
import Darwin
import CoreML
import WhisperKit
import FluidAudio
@testable import DistavoEmbedded
import DistavoCore

/// The measuring harness behind `docs/live-transcript-spike.md`. Skipped unless `DISTAVO_LIVE_SPIKE_PLAN` names a
/// JSON plan (kept outside the repo, so no recording path or name is ever in the code):
///
///   { "models": "<copy of the models folder>", "out": "<scratch file for result lines>",
///     "runs": [ { "id": "R1", "audio": "<wav>", "segments": "<base>.segments.json", "from": 0, "seconds": 600,
///                 "split": true, "engine": "parakeet" | "whisper", "whisperFolder": "<variant folder>",
///                 "language": "en", "scheme": "fixed" | "pause" | "sliding" | "offline",
///                 "hop": 2, "maxWindow": 12, "leftContext": 4, "margin": 1.5,
///                 "chunk": 4, "right": 1.5, "heap": false } ] }
///
/// "Live" is simulated with a virtual clock: audio second t is available at clock t; a decode starts when the
/// decoder is free and the planner asks for it, takes its MEASURED wall time, and its words are shown at the
/// clock it ends. Both sides of a stereo file share one decoder, as they would live. Prints numbers only: no
/// transcript text, no file names.
final class LiveTranscriptSpikeLiveTests: XCTestCase {

    // MARK: plan

    struct Plan: Decodable {
        var models: String
        var out: String
        var runs: [Run]
    }

    struct Run: Decodable {
        var id: String
        var audio: String
        var segments: String
        var from: Double
        var seconds: Double
        var split: Bool?
        var engine: String
        var whisperFolder: String?
        var language: String?
        var scheme: String
        var hop: Double?
        var maxWindow: Double?
        var leftContext: Double?
        var margin: Double?
        var chunk: Double?
        var right: Double?
        var heap: Bool?
        var label: String?
        var maxHop: Double?
        var fallbacks: Int?        // Whisper temperature fallbacks (default 5)
        var sampleLength: Int?     // Whisper max tokens per window (default 224)
    }

    func testSpike() throws {
        guard let planPath = ProcessInfo.processInfo.environment["DISTAVO_LIVE_SPIKE_PLAN"] else {
            throw XCTSkip("set DISTAVO_LIVE_SPIKE_PLAN to a plan JSON to run the live-transcript spike")
        }
        let plan = try JSONDecoder().decode(Plan.self, from: Data(contentsOf: URL(fileURLWithPath: planPath)))
        let done = expectation(description: "spike")
        var failure: Error?
        Task {
            do {
                for run in plan.runs {
                    let line = try await Self.execute(run, plan: plan)
                    print("SPIKE " + line)
                    if let h = FileHandle(forWritingAtPath: plan.out) {
                        h.seekToEndOfFile(); h.write((line + "\n").data(using: .utf8)!); h.closeFile()
                    } else {
                        FileManager.default.createFile(atPath: plan.out, contents: (line + "\n").data(using: .utf8))
                    }
                }
            } catch { failure = error }
            done.fulfill()
        }
        wait(for: [done], timeout: 6 * 3600)
        if let failure { throw failure }
    }

    // MARK: engines

    protocol Engine: AnyObject {
        /// Words with times relative to the start of `samples`.
        func decode(_ samples: [Float]) async throws -> [LiveWord]
        func release() async
    }

    final class ParakeetEngine: Engine {
        let asr: AsrManager
        let language: Language?
        init(asr: AsrManager, language: Language?) { self.asr = asr; self.language = language }

        static func load(models dir: URL, language: String?) async throws -> ParakeetEngine {
            let models = try await AsrModels.load(from: dir, version: .v3)
            let asr = AsrManager(config: .default, models: models)
            return ParakeetEngine(asr: asr, language: language.flatMap { Language(rawValue: $0) })
        }

        func decode(_ samples: [Float]) async throws -> [LiveWord] {
            var input = samples
            if input.count < 16_000 { input += [Float](repeating: 0, count: 16_000 - input.count) }
            var state = TdtDecoderState.make()
            let result = try await asr.transcribe(input, decoderState: &state, language: language)
            return buildWordTimings(from: result.tokenTimings ?? []).map {
                LiveWord(text: $0.word, start: $0.startTime, end: $0.endTime)
            }
        }

        func release() async { await asr.cleanup() }
    }

    final class WhisperEngine: Engine {
        let whisper: WhisperKit
        let language: String
        var fallbacks: Int?
        var sampleLength: Int?
        init(whisper: WhisperKit, language: String) { self.whisper = whisper; self.language = language }

        static func load(folder: String, tokenizerBase: URL, language: String) async throws -> WhisperEngine {
            let config = WhisperKitConfig(
                modelFolder: folder, tokenizerFolder: tokenizerBase,
                computeOptions: ModelComputeOptions(textDecoderCompute: EmbeddedTranscriber.textDecoderCompute),
                verbose: false, prewarm: false, load: true, download: false)
            return WhisperEngine(whisper: try await WhisperKit(config), language: language)
        }

        var options: DecodingOptions {
            var o = DecodingOptions()
            o.language = language
            o.detectLanguage = false
            o.usePrefillPrompt = true
            o.wordTimestamps = true
            o.skipSpecialTokens = true
            if let fallbacks { o.temperatureFallbackCount = fallbacks }
            if let sampleLength { o.sampleLength = sampleLength }
            return o
        }

        func decode(_ samples: [Float]) async throws -> [LiveWord] {
            let results = try await whisper.transcribe(audioArray: samples, decodeOptions: options)
            return Self.words(results)
        }

        func decodeLong(_ samples: [Float]) async throws -> [LiveWord] {
            var o = options
            o.chunkingStrategy = .vad
            return Self.words(try await whisper.transcribe(audioArray: samples, decodeOptions: o))
        }

        static func words(_ results: [TranscriptionResult]) -> [LiveWord] {
            results.flatMap(\.segments).flatMap { $0.words ?? [] }.compactMap { w in
                let text = w.word.trimmingCharacters(in: .whitespaces)
                guard !text.isEmpty, !text.hasPrefix("<|") else { return nil }
                return LiveWord(text: text, start: Double(w.start), end: Double(w.end))
            }
        }

        func release() async { await whisper.unloadModels() }
    }

    // MARK: one run

    struct Metrics {
        var commitDelays: [Double] = []
        var shownDelays: [Double] = []
        var decodeSeconds: [Double] = []
        var committed: [LiveWord] = []
        var shownTentative: [LiveWord] = []
        var shownAt: [Double] = []             // first time each `shownTentative` word was shown
        var skipped: Double = 0
        var footprints: [Double] = []
        var heapCounts: [[String: Int]] = []
    }

    static func execute(_ run: Run, plan: Plan) async throws -> String {
        let sides = try loadSides(url: URL(fileURLWithPath: run.audio), from: run.from, seconds: run.seconds,
                                  split: run.split ?? false)
        let duration = sides.map { Double($0.samples.count) / 16_000 }.max() ?? 0
        let reference = try referenceWords(segments: URL(fileURLWithPath: run.segments), from: run.from,
                                           seconds: duration)
        let modelsBase = URL(fileURLWithPath: plan.models)
        let baseline = footprintMB()

        let loadStart = Date()
        var engine: Engine?
        if run.engine == "parakeet" {
            let dir = modelsBase.appendingPathComponent("parakeet/parakeet-tdt-0.6b-v3")
            if run.scheme != "sliding" {
                engine = try await ParakeetEngine.load(models: dir, language: run.language)
            }
        } else {
            let whisper = try await WhisperEngine.load(folder: run.whisperFolder ?? "",
                                                       tokenizerBase: modelsBase,
                                                       language: run.language ?? "en")
            whisper.fallbacks = run.fallbacks
            whisper.sampleLength = run.sampleLength
            engine = whisper
        }
        var loadSeconds = Date().timeIntervalSince(loadStart)
        let afterLoad = footprintMB()

        let cpuStart = cpuSeconds()
        var m = Metrics()
        switch run.scheme {
        case "fixed": try await runFixed(run, sides: sides, duration: duration, engine: engine!, m: &m)
        case "pause": try await runPause(run, sides: sides, duration: duration, engine: engine!, m: &m)
        case "offline": try await runOffline(run, sides: sides, engine: engine!, m: &m)
        case "sliding":
            let t = Date()
            let models = try await AsrModels.load(
                from: modelsBase.appendingPathComponent("parakeet/parakeet-tdt-0.6b-v3"), version: .v3)
            loadSeconds = Date().timeIntervalSince(t)
            try await runSliding(run, models: models, sides: sides, duration: duration, m: &m)
        default: throw NSError(domain: "spike", code: 1, userInfo: [NSLocalizedDescriptionKey: "unknown scheme"])
        }
        let cpu = cpuSeconds() - cpuStart
        let end = footprintMB()
        await engine?.release()
        engine = nil

        // Stability: a tentative word "changed" when no committed word with the same text starts within 0.5 s.
        var changed = 0
        for t in m.shownTentative {
            let n = LiveTranscriptStitcher.normalised(t.text)
            if !m.committed.contains(where: { abs($0.start - t.start) < 0.5 && LiveTranscriptStitcher.normalised($0.text) == n }) {
                changed += 1
            }
        }
        let (recall, precision) = overlap(hyp: m.committed.map(\.text), ref: reference)
        let audioSides = Double(sides.count) * duration
        var fields: [String: Any] = [
            "id": run.id, "label": run.label ?? "", "engine": run.engine, "scheme": run.scheme,
            "language": run.language ?? "", "sides": sides.count, "audio_s": round1(duration),
            "load_s": round2(loadSeconds), "decodes": m.decodeSeconds.count,
            "rtf": round3(m.decodeSeconds.reduce(0, +) / audioSides),
            "decode_med_s": round2(percentile(m.decodeSeconds, 0.5)),
            "decode_max_s": round2(m.decodeSeconds.max() ?? 0),
            "cpu_cores_at_realtime": round2(cpu / duration),
            "shown_delay_med_s": round2(percentile(m.shownDelays, 0.5)),
            "shown_delay_p95_s": round2(percentile(m.shownDelays, 0.95)),
            "shown_delay_max_s": round2(m.shownDelays.max() ?? 0),
            "commit_delay_med_s": round2(percentile(m.commitDelays, 0.5)),
            "commit_delay_p95_s": round2(percentile(m.commitDelays, 0.95)),
            "commit_delay_max_s": round2(m.commitDelays.max() ?? 0),
            "tentative_shown": m.shownTentative.count, "tentative_changed": changed,
            "changed_ratio": m.shownTentative.isEmpty ? 0 : round3(Double(changed) / Double(m.shownTentative.count)),
            "hyp_words": m.committed.count, "ref_words": reference.count,
            "overlap_recall": round3(recall), "overlap_precision": round3(precision),
            "skipped_s": round1(m.skipped),
            "mb_before_load": round1(baseline), "mb_after_load": round1(afterLoad), "mb_end": round1(end),
            "mb_peak": round1(m.footprints.max() ?? end),
        ]
        if m.footprints.count >= 4 {
            // growth from the 2nd sample (after warm-up) to the last
            fields["mb_growth_after_warmup"] = round1(m.footprints.last! - m.footprints[1])
            fields["mb_samples"] = m.footprints.map(round1)
        }
        if !m.heapCounts.isEmpty { fields["heap"] = m.heapCounts }
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        return String(data: data, encoding: .utf8)!
    }

    // MARK: schemes

    struct SideState {
        var side: LiveAudioSide
        var samples: [Float]
        var planner: LiveWindowPlanner
        var stitcher: LiveTranscriptStitcher
        var finished = false
    }

    /// A: decode the newest window every hop (both sides share the decoder), stitch.
    static func runFixed(_ run: Run, sides: [(side: LiveAudioSide, samples: [Float])], duration: Double,
                         engine: Engine, m: inout Metrics) async throws {
        let ps = LiveWindowPlanner.Settings(hop: run.hop ?? 2, minHop: run.hop ?? 2, maxHop: run.maxHop ?? 16,
                                            maxWindow: run.maxWindow ?? 12, leftContext: run.leftContext ?? 4)
        let ss = LiveTranscriptStitcher.Settings(commitMargin: run.margin ?? 1.5)
        var states = sides.map {
            SideState(side: $0.side, samples: $0.samples, planner: LiveWindowPlanner(settings: ps),
                      stitcher: LiveTranscriptStitcher(side: $0.side, settings: ss))
        }
        var clock = 0.0
        var nextSample = 60.0
        var turn = 0
        var firstShown: [String: Double] = [:]
        while states.contains(where: { !$0.finished }) {
            var did = false
            for k in 0..<states.count {
                let i = (turn + k) % states.count
                guard !states[i].finished else { continue }
                let available = min(clock, Double(states[i].samples.count) / 16_000)
                let atEnd = clock >= Double(states[i].samples.count) / 16_000
                var window = states[i].planner.nextWindow(available: available,
                                                          committedUntil: states[i].stitcher.committedUntil)
                if window == nil && atEnd {
                    let cu = states[i].stitcher.committedUntil
                    let earliest = max(0, available - ps.maxWindow)
                    window = LivePlannedWindow(start: max(earliest, cu - ps.leftContext), end: available,
                                               skippedSeconds: max(0, earliest - cu))
                }
                guard let w = window else { continue }
                let slice = Array(states[i].samples[Int(w.start * 16_000)..<min(states[i].samples.count, Int(w.end * 16_000))])
                let t0 = Date()
                let words = slice.count >= 4_800 ? try await engine.decode(slice) : []
                let d = Date().timeIntervalSince(t0)
                m.decodeSeconds.append(d)
                m.skipped += w.skippedSeconds
                states[i].planner.recordDecode(seconds: d)
                clock += d
                let shifted = words.map { LiveWord(text: $0.text, start: $0.start + w.start, end: $0.end + w.start) }
                _ = states[i].stitcher.ingest(LiveWindowDecode(windowStart: w.start, windowEnd: w.end,
                                                               words: shifted, commitAll: atEnd))
                record(&m, side: states[i].side, committed: states[i].stitcher.newlyCommitted,
                       tentative: states[i].stitcher.tentative, at: clock, firstShown: &firstShown)
                if atEnd { states[i].finished = true }
                turn = i + 1
                did = true
                break
            }
            if !did { clock += 0.05 }
            if clock >= nextSample { m.footprints.append(footprintMB()); nextSample += 60 }
            if run.heap == true, m.heapCounts.isEmpty, clock >= 120 { m.heapCounts.append(heapCounts()) }
        }
        m.footprints.append(footprintMB())
        if run.heap == true { m.heapCounts.append(heapCounts()) }
    }

    /// A': decode a speech segment once, when a pause (or 12 s) closes it; everything is final at once.
    static func runPause(_ run: Run, sides: [(side: LiveAudioSide, samples: [Float])], duration: Double,
                         engine: Engine, m: inout Metrics) async throws {
        struct Cut { var side: Int; var start: Double; var end: Double; var hasSpeech: Bool }
        var cuts: [Cut] = []
        for (i, s) in sides.enumerated() {
            for c in pauseCuts(s.samples, maxSegment: run.maxWindow ?? 12) {
                cuts.append(Cut(side: i, start: c.start, end: c.end, hasSpeech: c.speech))
            }
        }
        cuts.sort { $0.end < $1.end }
        var stitchers = sides.map { LiveTranscriptStitcher(side: $0.side) }
        var clock = 0.0
        var nextSample = 60.0
        var firstShown: [String: Double] = [:]
        for c in cuts {
            clock = max(clock, c.end)
            guard c.hasSpeech else {
                _ = stitchers[c.side].ingest(LiveWindowDecode(windowStart: c.start, windowEnd: c.end, words: [], commitAll: true))
                continue
            }
            let from = max(0, c.start - 0.5)
            let samples = sides[c.side].samples
            let slice = Array(samples[Int(from * 16_000)..<min(samples.count, Int(c.end * 16_000))])
            let t0 = Date()
            let words = try await engine.decode(slice)
            let d = Date().timeIntervalSince(t0)
            m.decodeSeconds.append(d)
            clock += d
            let shifted = words.map { LiveWord(text: $0.text, start: $0.start + from, end: $0.end + from) }
            _ = stitchers[c.side].ingest(LiveWindowDecode(windowStart: from, windowEnd: c.end, words: shifted, commitAll: true))
            record(&m, side: sides[c.side].side, committed: stitchers[c.side].newlyCommitted, tentative: [],
                   at: clock, firstShown: &firstShown)
            if clock >= nextSample { m.footprints.append(footprintMB()); nextSample += 60 }
        }
        m.footprints.append(footprintMB())
        _ = duration
    }

    /// The whole excerpt at once (the engine's own long-audio path): the ceiling for agreement.
    static func runOffline(_ run: Run, sides: [(side: LiveAudioSide, samples: [Float])], engine: Engine,
                           m: inout Metrics) async throws {
        for s in sides {
            let t0 = Date()
            let words: [LiveWord]
            if let w = engine as? WhisperEngine { words = try await w.decodeLong(s.samples) }
            else { words = try await engine.decode(s.samples) }
            m.decodeSeconds.append(Date().timeIntervalSince(t0))
            m.committed += words
        }
        m.footprints.append(footprintMB())
    }

    /// B: FluidAudio's own `SlidingWindowAsrManager`, fed one chunk at a time; one manager per side.
    static func runSliding(_ run: Run, models: AsrModels, sides: [(side: LiveAudioSide, samples: [Float])],
                           duration: Double, m: inout Metrics) async throws {
        let chunk = run.chunk ?? 11, right = run.right ?? 2
        let left = run.leftContext ?? (15 - chunk - right)
        let config = SlidingWindowAsrConfig(chunkSeconds: chunk, hypothesisChunkSeconds: 1, leftContextSeconds: left,
                                            rightContextSeconds: right, minContextForConfirmation: 10,
                                            confirmationThreshold: 0.85,
                                            language: run.language.flatMap { Language(rawValue: $0) })
        final class Box: @unchecked Sendable {
            let lock = NSLock()
            var updates: [(SlidingWindowTranscriptionUpdate, Date)] = []
            func add(_ u: SlidingWindowTranscriptionUpdate) { lock.lock(); updates.append((u, Date())); lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return updates.count }
            func last() -> (SlidingWindowTranscriptionUpdate, Date)? { lock.lock(); defer { lock.unlock() }; return updates.last }
        }
        var nextSample = 60.0
        var firstShown: [String: Double] = [:]
        var clockFree = 0.0
        for s in sides {
            let manager = SlidingWindowAsrManager(config: config)
            try await manager.loadModels(models)
            let box = Box()
            let stream = await manager.transcriptionUpdates
            let collector = Task { for await u in stream { box.add(u) } }
            try await manager.startStreaming(source: .system)
            var fed = 0
            var boundary = Int((chunk + right) * 16_000)
            while fed < s.samples.count {
                let target = min(boundary, s.samples.count)
                let before = box.count
                let t0 = Date()
                await feed(manager, Array(s.samples[fed..<target]))
                fed = target
                guard target == boundary else { break }
                let deadline = Date().addingTimeInterval(60)
                while box.count == before && Date() < deadline { try await Task.sleep(nanoseconds: 2_000_000) }
                if let (u, at) = box.last(), box.count > before {
                    let d = at.timeIntervalSince(t0)
                    m.decodeSeconds.append(d)
                    let windowEnd = Double(boundary) / 16_000
                    clockFree = max(clockFree, windowEnd) + d
                    let words = buildWordTimings(from: u.tokenTimings).map {
                        LiveWord(text: $0.word, start: $0.startTime, end: $0.endTime)
                    }
                    record(&m, side: s.side, committed: words, tentative: [], at: clockFree, firstShown: &firstShown)
                }
                boundary += Int(chunk * 16_000)
                if Double(fed) / 16_000 >= nextSample { m.footprints.append(footprintMB()); nextSample += 60 }
            }
            let before = box.count
            let t0 = Date()
            _ = try await manager.finish()
            let d = Date().timeIntervalSince(t0)
            let tail = box.count - before
            if tail > 0 {
                m.decodeSeconds.append(d)
                clockFree = max(clockFree, duration) + d
                let all = { () -> [(SlidingWindowTranscriptionUpdate, Date)] in box.lock.lock(); defer { box.lock.unlock() }; return box.updates }()
                for (u, _) in all.suffix(tail) {
                    let words = buildWordTimings(from: u.tokenTimings).map {
                        LiveWord(text: $0.word, start: $0.startTime, end: $0.endTime)
                    }
                    record(&m, side: s.side, committed: words, tentative: [], at: clockFree, firstShown: &firstShown)
                }
            }
            collector.cancel()
            await manager.cleanup()
        }
        m.footprints.append(footprintMB())
    }

    static func feed(_ manager: SlidingWindowAsrManager, _ samples: [Float]) async {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        await manager.streamAudio(buffer)
    }

    // MARK: bookkeeping

    static func record(_ m: inout Metrics, side: LiveAudioSide, committed: [LiveWord], tentative: [LiveWord],
                       at clock: Double, firstShown: inout [String: Double]) {
        func key(_ w: LiveWord) -> String { "\(side.rawValue)|\(LiveTranscriptStitcher.normalised(w.text))|\(Int((w.start * 2).rounded()))" }
        for w in tentative where firstShown[key(w)] == nil {
            firstShown[key(w)] = clock
            m.shownTentative.append(w)
        }
        for w in committed {
            m.committed.append(w)
            m.commitDelays.append(clock - w.end)
            m.shownDelays.append((firstShown[key(w)] ?? clock) - w.end)
        }
    }

    /// Energy segmentation for the pause scheme: 100 ms frames; a frame is speech above max(0.003, 3 x the 10th
    /// percentile of the last 30 s); a segment closes after 0.4 s of non-speech once it is 1 s long, or at
    /// `maxSegment` at the quietest frame of its last 3 s.
    static func pauseCuts(_ samples: [Float], maxSegment: Double) -> [(start: Double, end: Double, speech: Bool)] {
        let frame = 1_600
        let n = samples.count / frame
        var rms = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var s: Float = 0
            for j in (i * frame)..<((i + 1) * frame) { s += samples[j] * samples[j] }
            rms[i] = (s / Float(frame)).squareRoot()
        }
        var cuts: [(Double, Double, Bool)] = []
        var segStart = 0, silentRun = 0, sawSpeech = false
        for i in 0..<n {
            let lo = max(0, i - 300)
            let floor = rms[lo...i].sorted()[Int(Double(i - lo) * 0.1)]
            let speech = rms[i] > max(0.003, floor * 3)
            if speech { sawSpeech = true; silentRun = 0 } else { silentRun += 1 }
            let length = i + 1 - segStart
            if length >= 10 && silentRun >= 4 {
                cuts.append((Double(segStart) / 10, Double(i + 1) / 10, sawSpeech))
                segStart = i + 1; sawSpeech = false; silentRun = 0
            } else if Double(length) >= maxSegment * 10 {
                let from = max(segStart + 1, i - 29)
                let q = (from...i).min(by: { rms[$0] < rms[$1] }) ?? i
                cuts.append((Double(segStart) / 10, Double(q + 1) / 10, true))
                segStart = q + 1; sawSpeech = true; silentRun = 0
            }
        }
        if segStart < n { cuts.append((Double(segStart) / 10, Double(samples.count) / 16_000, sawSpeech)) }
        return cuts.map { (start: $0.0, end: $0.1, speech: $0.2) }
    }

    /// 16 kHz mono per side; read in 60 s blocks so the source never sits in memory at 48 kHz.
    static func loadSides(url: URL, from: Double, seconds: Double, split: Bool) throws
        -> [(side: LiveAudioSide, samples: [Float])] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        file.framePosition = AVAudioFramePosition(from * rate)
        let total = AVAudioFrameCount(min(seconds * rate, Double(file.length - file.framePosition)))
        let outSides: [LiveAudioSide] = (split && channels >= 2) ? [.microphone, .system] : [.mixed]
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)
        else { throw NSError(domain: "spike", code: 2) }
        var converters = outSides.map { _ in AVAudioConverter(from: mono, to: target)! }
        var outputs = outSides.map { _ in [Float]() }
        let block = AVAudioFrameCount(rate * 60)
        var readSoFar: AVAudioFrameCount = 0
        while readSoFar < total {
            let count = min(block, total - readSoFar)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { break }
            try file.read(into: buffer, frameCount: count)
            readSoFar += buffer.frameLength
            let isLast = readSoFar >= total || buffer.frameLength == 0
            for (k, side) in outSides.enumerated() {
                guard let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: buffer.frameLength) else { continue }
                input.frameLength = buffer.frameLength
                let dst = input.floatChannelData![0]
                let src = buffer.floatChannelData!
                for f in 0..<Int(buffer.frameLength) {
                    switch side {
                    case .microphone: dst[f] = src[0][f]
                    case .system: dst[f] = src[1][f]
                    case .mixed:
                        var s: Float = 0
                        for c in 0..<channels { s += src[c][f] }
                        dst[f] = s / Float(channels)
                    }
                }
                outputs[k] += convert(input, with: &converters[k], to: target, endOfStream: isLast)
            }
            if buffer.frameLength == 0 { break }
        }
        return zip(outSides, outputs).map { (side: $0.0, samples: $0.1) }
    }

    static func convert(_ input: AVAudioPCMBuffer, with converter: inout AVAudioConverter, to target: AVAudioFormat,
                        endOfStream: Bool) -> [Float] {
        let capacity = AVAudioFrameCount(Double(input.frameLength) * target.sampleRate / input.format.sampleRate) + 1_024
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = endOfStream ? .endOfStream : .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return input
        }
        return Array(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength)))
    }

    /// The final transcript's words in the excerpt (from the timed sidecar), times shifted to the excerpt.
    static func referenceWords(segments: URL, from: Double, seconds: Double) throws -> [String] {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: segments)) as? [String: Any] ?? [:]
        let segs = json["segments"] as? [[String: Any]] ?? []
        var words: [String] = []
        for seg in segs {
            for w in seg["words"] as? [[String: Any]] ?? [] {
                let start = (w["start"] as? Double) ?? 0
                guard start >= from, start < from + seconds else { continue }
                words.append((w["word"] as? String) ?? "")
            }
        }
        return words
    }

    /// Multiset word overlap: (shared / reference words, shared / hypothesis words).
    static func overlap(hyp: [String], ref: [String]) -> (Double, Double) {
        func bag(_ words: [String]) -> [String: Int] {
            var b: [String: Int] = [:]
            for w in words {
                let n = LiveTranscriptStitcher.normalised(w)
                if !n.isEmpty { b[n, default: 0] += 1 }
            }
            return b
        }
        let h = bag(hyp), r = bag(ref)
        let shared = r.reduce(0) { $0 + min($1.value, h[$1.key] ?? 0) }
        let rc = r.values.reduce(0, +), hc = h.values.reduce(0, +)
        return (rc == 0 ? 0 : Double(shared) / Double(rc), hc == 0 ? 0 : Double(shared) / Double(hc))
    }

    // MARK: process numbers

    static func footprintMB() -> Double { ModelUnloadSoakTests.footprintMB() }

    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }

    /// Live object counts of the classes the GPU decoder leak left behind (`heap` on this process).
    static func heapCounts() -> [String: Int] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/heap")
        p.arguments = ["\(getpid())"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return ["heap_failed": 1] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var counts = ["MPSNDArray": 0, "IOSurface": 0, "AGX": 0]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let first = parts.first, let n = Int(first) else { continue }
            for key in ["MPSNDArray", "IOSurface", "AGX"] where line.contains(key) { counts[key]! += n }
        }
        // Resident memory of this process (counts mapped model weights, unlike phys_footprint) and of the
        // system's Neural Engine daemon, where a compiled ANE program lives.
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        counts["rss_mb"] = Int(info.resident_size / 1_048_576)
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/sh")
        ps.arguments = ["-c", "ps -o rss= -p $(pgrep -x aned | head -1)"]
        let out = Pipe()
        ps.standardOutput = out
        ps.standardError = Pipe()
        if (try? ps.run()) != nil {
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            ps.waitUntilExit()
            counts["aned_rss_mb"] = (Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1024) / 1024
        }
        return counts
    }

    static func percentile(_ xs: [Double], _ p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
    }

    static func round1(_ x: Double) -> Double { (x * 10).rounded() / 10 }
    static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }
    static func round3(_ x: Double) -> Double { (x * 1000).rounded() / 1000 }
}
