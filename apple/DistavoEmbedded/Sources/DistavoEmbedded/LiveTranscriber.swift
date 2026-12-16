import Foundation
import FluidAudio
import DistavoCore

/// Decodes one window of 16 kHz mono samples. Word times are relative to the start of the window.
public protocol LiveWindowDecoder: AnyObject, Sendable {
    func decode(_ samples: [Float]) async throws -> [LiveWord]
    /// Release the model. Called once, when the recording stops.
    func release() async
}

public enum LiveTranscriberError: LocalizedError, Equatable {
    case modelNotDownloaded
    case released

    public var errorDescription: String? {
        switch self {
        case .modelNotDownloaded: return "The Fast (Parakeet) model is not downloaded yet, so live text is off."
        case .released: return "The live transcriber was already stopped."
        }
    }
}

/// NVIDIA Parakeet TDT v3 (FluidAudio) on one window at a time: the engine the spike chose
/// (`docs/live-transcript-spike.md`). It runs on the Neural Engine (no GPU, so no part of the Whisper decoder
/// leak), takes about 0.1 s per 12 s window, and is loaded ONCE for the life of a recording.
///
/// It never downloads: when the model is not on disk, `load` throws `.modelNotDownloaded` and the recording
/// goes on without live text. It does not take `ModelCoordinator`'s exclusive access either, which would hold
/// the pipeline back for the whole recording: while a recording runs, this model (about 0.5 GB on disk) can be
/// loaded next to the pipeline's own.
public actor ParakeetLiveDecoder: LiveWindowDecoder {
    private var asr: AsrManager?
    private let language: Language?

    private init(asr: AsrManager, language: Language?) {
        self.asr = asr
        self.language = language
    }

    /// `languageHint`: a Whisper code Parakeet covers ("en", "es", …) narrows its token filter; anything else
    /// (nil, "auto", "ca") decodes without a hint.
    public static func load(directory: URL = EmbeddedModelStore.parakeetDirectory,
                            languageHint: String?) async throws -> ParakeetLiveDecoder {
        guard HardwareProbe.supportsEmbeddedTranscription else { throw EmbeddedTranscriberError.unsupportedHardware }
        guard AsrModels.modelsExist(at: directory) else { throw LiveTranscriberError.modelNotDownloaded }
        let models = try await AsrModels.load(from: directory, version: .v3)
        return ParakeetLiveDecoder(asr: AsrManager(config: .default, models: models),
                                   language: ParakeetTranscriber.fluidLanguage(languageHint))
    }

    public func decode(_ samples: [Float]) async throws -> [LiveWord] {
        guard let asr else { throw LiveTranscriberError.released }
        var input = samples
        // The model needs a little audio; pad a short tail with silence.
        if input.count < 16_000 { input += [Float](repeating: 0, count: 16_000 - input.count) }
        var state = TdtDecoderState.make()   // a fresh decoder state per window: windows are independent
        let result = try await asr.transcribe(input, decoderState: &state, language: language)
        return buildWordTimings(from: result.tokenTimings ?? []).map {
            LiveWord(text: $0.word, start: $0.startTime, end: $0.endTime)
        }
    }

    public func release() async {
        await asr?.cleanup()
        asr = nil
    }
}

/// Transcribes while a recording runs (`LiveTranscribing`): one decoder for the life of the recording, a
/// bounded ring of the newest audio per side, windows planned by `LiveWindowPlanner` and stitched by
/// `LiveTranscriptStitcher` (both in DistavoCore, unit-tested).
///
/// - `push` copies the samples into the side's ring under a lock held for that copy only, and returns. It never
///   waits for a decode. Samples must already be 16 kHz mono (the recorder resamples off its audio queue).
/// - One worker task decodes the sides in turn. It asks for the next window only after the previous decode
///   finished, so nothing queues; when decodes get slow the planner widens the hop, and when they fall more
///   than a window behind the oldest audio is skipped (`Stats.skippedSeconds`), never buffered.
/// - Five failed decodes in a row stop live decoding (the recording itself is not affected).
/// - `finish()` decodes the tail of each side with everything committed, releases the model and ends `updates`.
/// - A stop path that calls neither `finish()` nor `cancel()` cannot leak the model: the worker holds only the
///   private `Engine` (state, decoder, stream), never this object, so dropping the last reference runs `deinit`,
///   which cancels the worker; it releases the decoder and ends `updates` at its next turn (within `idleTick`
///   or the decode in flight).
public final class LiveTranscriber: LiveTranscribing, @unchecked Sendable {
    public typealias Settings = Engine.Settings
    public typealias Stats = Engine.Stats

    public let updates: AsyncStream<LiveTextUpdate>
    public let sides: [LiveAudioSide]
    private let engine: Engine

    public init(decoder: LiveWindowDecoder, sides: [LiveAudioSide], settings: Settings = Settings()) {
        let engine = Engine(decoder: decoder, sides: sides, settings: settings)
        self.engine = engine
        self.sides = sides
        self.updates = engine.updates
        engine.start()
    }

    deinit { engine.requestStop(.cancel) }

    public var stats: Stats { engine.stats }
    public func push(_ samples: [Float], side: LiveAudioSide) { engine.push(samples, side: side) }
    public func finish() async { await engine.finish() }
    public func cancel() async { await engine.cancel() }

    /// Everything the worker needs. The worker task holds this, not the `LiveTranscriber`.
    public final class Engine: @unchecked Sendable {
        public struct Settings: Equatable, Sendable {
            /// The spike's choice: decode every 3 s the newest 14 s (Parakeet's input limit is 15 s), from 6 s before
            /// the committed time; words commit once they are 3 s old.
            public var planner = LiveWindowPlanner.Settings(hop: 3, minHop: 3, maxHop: 24, maxWindow: 14, leftContext: 6)
            public var stitcher = LiveTranscriptStitcher.Settings(commitMargin: 3)
            public var bufferSeconds: Double = 30
            public var idleTick: Double = 0.25
            public var maxConsecutiveFailures = 5
            public init() {}
        }

        public struct Stats: Equatable, Sendable {
            public var decodes = 0
            public var failures = 0
            public var skippedSeconds: Double = 0
            public var decodeSeconds: Double = 0
            public var maxDecodeSeconds: Double = 0
            public var stoppedAfterFailures = false
        }

        let updates: AsyncStream<LiveTextUpdate>
        let sides: [LiveAudioSide]

        private let decoder: LiveWindowDecoder
        private let settings: Settings
        private let continuation: AsyncStream<LiveTextUpdate>.Continuation
        private let lock = NSLock()
        private var buffers: [LiveAudioSide: LiveSampleBuffer]   // guarded by `lock`
        private var stopRequest: StopRequest?                     // guarded by `lock`
        private var statsStorage = Stats()                        // guarded by `lock`
        private var worker: Task<Void, Never>?

        enum StopRequest { case finish, cancel }

        init(decoder: LiveWindowDecoder, sides: [LiveAudioSide], settings: Settings) {
            self.decoder = decoder
            self.sides = sides
            self.settings = settings
            var buffers: [LiveAudioSide: LiveSampleBuffer] = [:]
            for side in sides { buffers[side] = LiveSampleBuffer(capacitySeconds: settings.bufferSeconds) }
            self.buffers = buffers
            // UNBOUNDED on purpose: an update is one small line list, sent about once per hop (3 s) per side, so an
            // unread stream grows by a few hundred bytes every few seconds. A bounded policy would silently drop the
            // OLDEST updates, and a final line is sent only once (the stitcher forgets it), so a slow reader would
            // lose text for good.
            (updates, continuation) = AsyncStream.makeStream(of: LiveTextUpdate.self, bufferingPolicy: .unbounded)
        }

        /// Starts the worker. It holds this engine (never the `LiveTranscriber`) until it ends.
        func start() {
            worker = Task.detached(priority: .utility) { [self] in await run() }
        }

        func requestStop(_ request: StopRequest) {
            lock.withLock { if stopRequest == nil || request == .cancel { stopRequest = request } }
        }

        var stats: Stats { lock.withLock { statsStorage } }

        func push(_ samples: [Float], side: LiveAudioSide) {
            lock.withLock {
                guard stopRequest == nil else { return }
                buffers[side]?.append(samples)
            }
        }

        func finish() async {
            requestStop(.finish)
            await worker?.value
        }

        func cancel() async {
            requestStop(.cancel)
            await worker?.value
        }

        // MARK: worker

        private struct SideWork {
            var planner: LiveWindowPlanner
            var stitcher: LiveTranscriptStitcher
            var hasOpenLines = false
        }

        private func run() async {
            var work: [LiveAudioSide: SideWork] = [:]
            for side in sides {
                work[side] = SideWork(planner: LiveWindowPlanner(settings: settings.planner),
                                      stitcher: LiveTranscriptStitcher(side: side, settings: settings.stitcher))
            }
            var turn = 0
            var consecutiveFailures = 0
            loop: while true {
                switch lock.withLock({ stopRequest }) {
                case .cancel?: break loop
                case .finish?:
                    for side in sides { await decodeTail(side, work: &work) }
                    break loop
                case nil: break
                }
                var decoded = false
                for k in 0..<sides.count {
                    let side = sides[(turn + k) % sides.count]
                    guard var w = work[side] else { continue }
                    let available = lock.withLock { buffers[side]?.endTime ?? 0 }
                    guard let window = w.planner.nextWindow(available: available,
                                                            committedUntil: w.stitcher.committedUntil) else { continue }
                    let ok = await decode(window, side: side, commitAll: false, work: &w)
                    work[side] = w
                    consecutiveFailures = ok ? 0 : consecutiveFailures + 1
                    turn = (turn + k + 1) % sides.count
                    decoded = true
                    break
                }
                if consecutiveFailures >= settings.maxConsecutiveFailures {
                    lock.withLock { statsStorage.stoppedAfterFailures = true }
                    break loop
                }
                if !decoded { try? await Task.sleep(nanoseconds: UInt64(settings.idleTick * 1e9)) }
            }
            await decoder.release()
            continuation.finish()
        }

        private func decodeTail(_ side: LiveAudioSide, work: inout [LiveAudioSide: SideWork]) async {
            guard var w = work[side] else { return }
            let (start, end) = lock.withLock { (buffers[side]?.startTime ?? 0, buffers[side]?.endTime ?? 0) }
            let committed = w.stitcher.committedUntil
            guard end > committed else { return }
            let earliest = max(start, end - settings.planner.maxWindow)
            let from = max(earliest, committed - settings.planner.leftContext)
            let window = LivePlannedWindow(start: from, end: end, skippedSeconds: max(0, earliest - committed))
            _ = await decode(window, side: side, commitAll: true, work: &w)
            work[side] = w
        }

        /// Decode one window and send its update; false when the engine threw.
        private func decode(_ window: LivePlannedWindow, side: LiveAudioSide, commitAll: Bool,
                            work w: inout SideWork) async -> Bool {
            let samples = lock.withLock { buffers[side]?.slice(from: window.start, to: window.end) ?? [] }
            let started = Date()
            var words: [LiveWord] = []
            var ok = true
            if samples.count >= 4_800 {   // under 0.3 s there is nothing to decode
                do { words = try await decoder.decode(samples) } catch { ok = false }
            }
            let seconds = Date().timeIntervalSince(started)
            w.planner.recordDecode(seconds: seconds)
            lock.withLock {
                statsStorage.decodes += 1
                if !ok { statsStorage.failures += 1 }
                statsStorage.skippedSeconds += window.skippedSeconds
                statsStorage.decodeSeconds += seconds
                statsStorage.maxDecodeSeconds = max(statsStorage.maxDecodeSeconds, seconds)
            }
            guard ok else { return false }
            let shifted = words.map { LiveWord(text: $0.text, start: $0.start + window.start, end: $0.end + window.start) }
            let update = w.stitcher.ingest(LiveWindowDecode(windowStart: window.start, windowEnd: window.end,
                                                            words: shifted, commitAll: commitAll))
            if !update.lines.isEmpty || w.hasOpenLines { continuation.yield(update) }
            w.hasOpenLines = update.lines.contains { !$0.isFinal }
            return true
        }
    }
}
