import Foundation
import AVFoundation

/// Long recordings are transcribed in bounded parts (Vikunja #6759).
///
/// A 4 h 21 min recording aborted Distavo inside CoreML twice and then on every relaunch: every engine loads
/// the whole file as one float array (WhisperKit, the dropped-speech pass and SpeakerKit each hold a copy, so
/// memory and the CoreML buffers grew with the length of the meeting). The same audio cut into 20-minute
/// pieces transcribed without a crash. So a converted work WAV longer than `thresholdSeconds` is cut into
/// parts of about `partSeconds`, each part goes through the ordinary `transcribe` dependency (any engine),
/// and the parts' results are stitched back into one WhisperX-shaped result with absolute timestamps.
///
/// - Cuts land on the quietest second within `searchSeconds` of each nominal boundary, so a word is rarely
///   split in two.
/// - A part with (almost) no sound is not sent to an engine at all: forgotten recordings are mostly silence.
/// - Each finished part is cached beside the work files (`<base>.part-NN.json`, keyed to the work WAV's size
///   and date), so a deferral, a quit or a crash resumes at the next part instead of starting again. The
///   caches go once the note is written (`removeCaches`).
/// - Only the part files and one part's result are in memory at a time; the work WAV is read in 64k-frame
///   buffers (`RecordingSplit.windowRMS`, `RecordingSplit.cut`).
///
/// Speaker labels come from a diariser that only ever saw one part: its `SPEAKER_00` in part 1 and in part 2
/// are whoever it met first, usually two different people. Two ways of giving the stitched transcript one set
/// of labels, and the note's footer says which one ran:
///
/// - BY VOICE (`joinSpeakers`), when `transcribe(voices:)` is handed the voice-embedding seam
///   (`PipelineDeps.voiceEmbeddings`) and it returns at least one sample. Every speaker of every part is
///   sampled from that part's own longest turns in the work WAV (`voiceRanges`, the `VoiceSampler` rules, in
///   one engine call). Parts are then taken in order: a part speaker joins the label whose voice is at least
///   `VoiceProfileStore.defaultThreshold` (0.60) similar and `defaultMargin` (0.10) clear of the next label;
///   two speakers of one part never join the same label (the better score keeps it); a speaker who is unsure,
///   or who spoke too little to be sampled, gets a label of their own rather than a wrong join. So a label is
///   one person, but one person can hold two labels (Rename Speakers merges them). Labels are numbered by talk
///   time over the whole recording. The samples live in memory for the length of the call only: nothing about
///   a voice is written, the part caches included, so a resumed run samples again and gets the same labels.
///   `partSpeakersKey` tells `VoiceRecognition.relabel` which labels were heard in the same part, so a
///   remembered name can go to two labels that never met (the same person, left unjoined) but never to two
///   people of one part.
/// - BY TALK TIME (`speakerRenumbering`), without the seam or when no sample came back: per part, the person
///   who spoke most is `SPEAKER_00`. Two people can swap labels at a part boundary, and with more than a
///   couple of speakers a label is a different person in each part; the output is what it was before the join
///   existed.
///
/// Shorter recordings never come here and are transcribed exactly as before.
public enum LongRecording {

    /// Work WAVs longer than this are transcribed in parts (90 min: the longest takes seen working whole
    /// were 61 and 84 minutes; the crash was at 4 h 21 min).
    public static let thresholdSeconds: Double = 90 * 60
    /// Nominal part length.
    public static let partSeconds: Double = 30 * 60
    /// How far either side of a nominal boundary to look for the quietest second.
    public static let searchSeconds: Double = 60
    /// A trailing remainder shorter than this joins the part before it.
    public static let minimumTailSeconds: Double = 5 * 60
    /// The longest part `plan` can make: a middle part ends at most `searchSeconds` past its nominal boundary,
    /// and the last part absorbs a remainder shorter than `minimumTailSeconds`. 35 minutes.
    public static let maxPartSeconds: Double = partSeconds + max(searchSeconds, minimumTailSeconds)
    /// A part with fewer sounding seconds than this is silent and skipped.
    public static let minimumSoundingSeconds = 3

    /// One part of the recording, in seconds of the work WAV.
    public struct Part: Equatable, Codable, Sendable {
        public var index: Int
        public var start: Double
        public var end: Double
        /// Fewer than `minimumSoundingSeconds` seconds above the noise gate: not worth an engine run.
        public var isSilent: Bool
        public var duration: Double { end - start }
    }

    // MARK: Planning (pure)

    /// The parts for a recording of `duration` seconds, from its per-second loudness (`windowRMS[i]` = second i,
    /// as `RecordingSplit.windowRMS` measures it). Empty when the recording is not long enough to need parts.
    public static func plan(windowRMS: [Float], duration: Double,
                            threshold: Double = thresholdSeconds, part: Double = partSeconds,
                            search: Double = searchSeconds, minimumTail: Double = minimumTailSeconds,
                            gate: Float = StereoBalancer.noiseGate) -> [Part] {
        guard duration > threshold, part > 0 else { return [] }
        var cuts: [Double] = []
        var previous = 0.0
        var nominal = part
        while nominal < duration - minimumTail {
            // Search the window around the nominal boundary, but never so early that a part would be shorter
            // than half a part, and never past the point that leaves less than the minimum tail.
            let low = max(previous + part / 2, nominal - search)
            let high = min(duration - minimumTail, nominal + search)
            let cut = high > low ? quietestSecond(windowRMS, from: low, to: high) : nominal
            cuts.append(cut)
            previous = cut
            nominal = cut + part
        }
        var parts: [Part] = []
        var start = 0.0
        for (i, end) in (cuts + [duration]).enumerated() {
            parts.append(Part(index: i, start: start, end: end,
                              isSilent: soundingSeconds(windowRMS, from: start, to: end, gate: gate) < minimumSoundingSeconds))
            start = end
        }
        return parts
    }

    /// The start of the quietest one-second window in `[from, to]` (the earliest on a tie), in seconds.
    static func quietestSecond(_ rms: [Float], from: Double, to: Double) -> Double {
        let lo = max(0, Int(from.rounded(.up)))
        let hi = min(rms.count - 1, Int(to.rounded(.down)))
        guard lo <= hi else { return from }
        var best = lo
        for i in lo...hi where rms[i] < rms[best] { best = i }
        return Double(best)
    }

    static func soundingSeconds(_ rms: [Float], from: Double, to: Double, gate: Float) -> Int {
        let lo = max(0, Int(from))
        let hi = min(rms.count, Int(to.rounded(.up)))
        guard lo < hi else { return 0 }
        return rms[lo..<hi].reduce(0) { $0 + ($1 > gate ? 1 : 0) }
    }

    // MARK: Stitching (pure)

    /// What one part produced: its result (nil = skipped as silent, or no speech), or why it failed.
    public struct PartOutcome {
        public var part: Part
        public var result: [String: Any]?
        public var failure: String?
        public init(part: Part, result: [String: Any]?, failure: String? = nil) {
            self.part = part; self.result = result; self.failure = failure
        }
    }

    /// One WhisperX-shaped result from the parts, in order: timestamps shifted to the whole recording,
    /// speakers relabelled (by `speakers` when the parts were joined by voice, else per part by talk time),
    /// detections weighted by each part's speech, footer notes merged (duplicates dropped) plus the lines
    /// saying the recording was transcribed in parts and which part, if any, is missing. Keys the stitcher
    /// does not know are taken from the first part that has them.
    public static func stitch(_ outcomes: [PartOutcome], speakers: SpeakerJoin? = nil) -> [String: Any] {
        var out: [String: Any] = [:]
        var segments: [[String: Any]] = []
        var engines: [String] = [], languagesUsed: [String] = [], notes: [String] = []
        var weighted: [String: Double] = [:]
        var speechTotal = 0.0
        for outcome in outcomes {
            guard let result = outcome.result else { continue }
            let offset = outcome.part.start
            let partSegments = (result["segments"] as? [[String: Any]]) ?? []
            let names = speakers?.labels[outcome.part.index] ?? speakerRenumbering(partSegments)
            var speech = 0.0
            for var seg in partSegments {
                let s = (seg["start"] as? Double) ?? 0, e = (seg["end"] as? Double) ?? s
                speech += max(0, e - s)
                seg["start"] = s + offset
                seg["end"] = e + offset
                if let spk = seg["speaker"] as? String, let renamed = names[spk] { seg["speaker"] = renamed }
                if let words = seg["words"] as? [[String: Any]] {
                    seg["words"] = words.map { w in
                        var w = w
                        if let spk = w["speaker"] as? String, let renamed = names[spk] { w["speaker"] = renamed }
                        if let ws = w["start"] as? Double { w["start"] = ws + offset }
                        if let we = w["end"] as? Double { w["end"] = we + offset }
                        return w
                    }
                }
                segments.append(seg)
            }
            // A part brings one reading per detector window (up to three): its speech is shared between them,
            // so the stitched figure stays a mean (it read "English 219%" when each window took it whole).
            let partDetections = (result["detections"] as? [[String: Any]]) ?? []
            for d in partDetections {
                guard let code = d["code"] as? String else { continue }
                weighted[code, default: 0] += ((d["probability"] as? Double) ?? 0) * max(speech, 1)
                    / Double(partDetections.count)
            }
            if !partDetections.isEmpty { speechTotal += max(speech, 1) }
            if let e = result["engine"] as? String, !engines.contains(e) { engines.append(e) }
            if let l = result["language_used"] as? String, !languagesUsed.contains(l) { languagesUsed.append(l) }
            for n in (result["footer_notes"] as? [String]) ?? [] where !notes.contains(n) { notes.append(n) }
            for (key, value) in result where out[key] == nil
                && !["segments", "detections", "engine", "language_used", "footer_notes", partSpeakersKey].contains(key) {
                out[key] = value
            }
        }
        out["segments"] = segments
        if !weighted.isEmpty, speechTotal > 0 {
            out["detections"] = weighted.sorted { $0.value > $1.value }
                .map { ["code": $0.key, "probability": $0.value / speechTotal] as [String: Any] }
        }
        if !engines.isEmpty { out["engine"] = engines.joined(separator: " + ") }
        if !languagesUsed.isEmpty { out["language_used"] = languagesUsed.joined(separator: ", ") }
        if !notes.isEmpty { out["footer_notes"] = notes }
        // Said in the note on every engine path: the provenance footer (`footer_notes`) is only written when the
        // engine names itself, which the WhisperX server path never does.
        var own = [partsFooterLine(outcomes.map(\.part), byVoice: speakers != nil)]
        if let speakers {
            out[partSpeakersKey] = outcomes.compactMap { o in
                speakers.labels[o.part.index].map { Array(Set($0.values)).sorted() }
            }.filter { !$0.isEmpty }
        }
        for o in outcomes { if let why = o.failure { own.append(missingPartLine(o.part, reason: why)) } }
        out[notesKey] = own
        return out
    }

    /// Result key holding the lines the note must carry about a recording transcribed in parts (#6759);
    /// `Pipeline.processOne` adds them to the note's footer notes whatever engine ran.
    public static let notesKey = "long_recording_notes"

    /// Per-part speaker labels -> `SPEAKER_00`, `SPEAKER_01`, ... in order of talk time (ties: label order).
    static func speakerRenumbering(_ segments: [[String: Any]]) -> [String: String] {
        var talk: [String: Double] = [:]
        for seg in segments {
            guard let spk = seg["speaker"] as? String else { continue }
            let s = (seg["start"] as? Double) ?? 0, e = (seg["end"] as? Double) ?? s
            talk[spk, default: 0] += max(0, e - s)
        }
        let order = talk.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        var map: [String: String] = [:]
        for (i, spk) in order.enumerated() { map[spk] = String(format: "SPEAKER_%02d", i) }
        return map
    }

    static func partsFooterLine(_ parts: [Part], byVoice: Bool = false) -> String {
        let silent = parts.filter(\.isSilent).count
        return "This recording is longer than \(Int(thresholdSeconds / 60)) minutes, so it was transcribed in "
            + "\(parts.count) parts of about \(Int(partSeconds / 60)) minutes"
            + (silent > 0 ? " (\(silent) silent, skipped)" : "")
            + (byVoice
                ? ". Speaker labels are matched between parts by voice: a label is one person throughout, and a "
                    + "voice that could not be matched with confidence has a label of its own, so one person can "
                    + "appear under two labels (Rename Speakers merges them)."
                : ". Speaker labels are matched between parts by how much each person spoke and can swap at a part boundary.")
    }

    // MARK: Speakers across parts, by voice (pure)

    /// Result key (voice join only): for each transcribed part, the stitched labels heard in it. Labels only.
    public static let partSpeakersKey = "long_recording_part_speakers"

    /// One speaker of one part, as the part's diariser labelled them.
    public struct PartSpeaker: Equatable, Sendable {
        public var part: Int
        public var label: String
        /// Seconds of speech in the part.
        public var talk: Double
        /// Their voice sample; nil when they spoke too little to take one, or the engine gave none.
        public var voice: [Float]?
        public init(part: Int, label: String, talk: Double, voice: [Float]? = nil) {
            self.part = part; self.label = label; self.talk = talk; self.voice = voice
        }
    }

    /// The labels of the whole recording: part index -> that part's label -> stitched label.
    public struct SpeakerJoin: Equatable, Sendable {
        public var labels: [Int: [String: String]]
        /// How many different stitched labels there are.
        public var count: Int
    }

    /// Joins part speakers into labels that mean one person (the rules are in the header of this file).
    /// Deterministic: parts in index order, ties by label.
    public static func joinSpeakers(_ speakers: [PartSpeaker],
                                    threshold: Float = VoiceProfileStore.defaultThreshold,
                                    margin: Float = VoiceProfileStore.defaultMargin) -> SpeakerJoin {
        struct Person { var samples: [[Float]]; var talk: Double; var firstPart: Int; var firstLabel: String }
        var people: [Person] = []
        var member: [Int: [String: Int]] = [:]   // part -> label -> index in `people`
        let epoch = Date(timeIntervalSince1970: 0)
        for part in Set(speakers.map(\.part)).sorted() {
            let here = speakers.filter { $0.part == part }.sorted { $0.label < $1.label }
            var voices: [String: [Float]] = [:]
            for s in here { if let v = s.voice.flatMap(VoiceProfileStore.normalised) { voices[s.label] = v } }
            // The people known from the earlier parts are the "remembered voices" of this part: the same
            // threshold, margin and one-speaker-per-voice rule as naming a remembered voice.
            let known = VoiceProfileStore(model: "", profiles: people.enumerated().filter { !$0.element.samples.isEmpty }.map {
                VoiceProfile(name: String($0.offset), samples: $0.element.samples, enrolments: 1, created: epoch, updated: epoch)
            })
            let matched = known.match(speakers: voices, threshold: threshold, margin: margin)
            for s in here {
                if let i = matched[s.label].flatMap({ Int($0.name) }) {
                    people[i].talk += s.talk
                    if let v = voices[s.label] { people[i].samples.append(v) }
                    member[part, default: [:]][s.label] = i
                } else {
                    people.append(Person(samples: voices[s.label].map { [$0] } ?? [], talk: s.talk,
                                         firstPart: part, firstLabel: s.label))
                    member[part, default: [:]][s.label] = people.count - 1
                }
            }
        }
        let order = people.indices.sorted { a, b in
            let x = people[a], y = people[b]
            if x.talk != y.talk { return x.talk > y.talk }
            if x.firstPart != y.firstPart { return x.firstPart < y.firstPart }
            return x.firstLabel < y.firstLabel
        }
        var name: [Int: String] = [:]
        for (rank, i) in order.enumerated() { name[i] = String(format: "SPEAKER_%02d", rank) }
        return SpeakerJoin(labels: member.mapValues { $0.compactMapValues { name[$0] } }, count: people.count)
    }

    /// Every labelled speaker of every transcribed part with their talk time, in part order.
    static func partSpeakers(_ outcomes: [PartOutcome]) -> [PartSpeaker] {
        var out: [PartSpeaker] = []
        for o in outcomes {
            var talk: [String: Double] = [:]
            for seg in (o.result?["segments"] as? [[String: Any]]) ?? [] {
                guard let spk = seg["speaker"] as? String else { continue }
                let s = (seg["start"] as? Double) ?? 0, e = (seg["end"] as? Double) ?? s
                talk[spk, default: 0] += max(0, e - s)
            }
            for label in talk.keys.sorted() { out.append(PartSpeaker(part: o.part.index, label: label, talk: talk[label]!)) }
        }
        return out
    }

    static func voiceKey(part: Int, label: String) -> String { "\(part)|\(label)" }

    /// Where in the work WAV to sample each part speaker (key = `voiceKey`): the stretches `VoiceSampler` picks
    /// from the part's own turns, in seconds of the whole recording.
    static func voiceRanges(_ outcomes: [PartOutcome]) -> [String: [ClosedRange<Double>]] {
        var out: [String: [ClosedRange<Double>]] = [:]
        for o in outcomes {
            guard let result = o.result, let timed = TranscriptSegments(whisperXResult: result) else { continue }
            for (label, ranges) in VoiceSampler.ranges(for: timed.segments) {
                out[voiceKey(part: o.part.index, label: label)] = ranges.map {
                    ($0.lowerBound + o.part.start)...($0.upperBound + o.part.start)
                }
            }
        }
        return out
    }

    static func missingPartLine(_ part: Part, reason: String) -> String {
        "Part \(part.index + 1) (\(clock(part.start))-\(clock(part.end))) could not be transcribed and is missing "
            + "from the transcript: \(reason)"
    }

    /// "1:05:00" style offset.
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    // MARK: Driver (AVFoundation + files)

    /// The parts for the work WAV at `wav`, or [] when it is short, unreadable or not a file (tests that inject
    /// a fake converter write no WAV, so they keep the whole-file path).
    public static func plan(wav: URL) -> [Part] {
        guard let file = try? AVAudioFile(forReading: wav) else { return [] }
        let rate = file.processingFormat.sampleRate
        let duration = rate > 0 ? Double(file.length) / rate : 0
        guard duration > thresholdSeconds else { return [] }
        // Loudness unreadable: cut at the nominal boundaries with every part treated as sounding. Falling back to
        // the whole file would be the path that crashed.
        guard let measured = try? RecordingSplit.windowRMS(of: wav), !measured.rms.isEmpty else {
            return plan(windowRMS: [Float](repeating: 1, count: Int(duration.rounded(.up)) + 1), duration: duration)
        }
        return plan(windowRMS: measured.rms, duration: measured.duration)
    }

    /// Transcribes `parts` of `wav` one at a time through `transcribe`, reusing cached parts, and returns the
    /// stitched result. A part that hears nothing yields no segments; a part that fails for a reason that is
    /// not a retryable dependency is recorded and the rest carry on (a missing half hour beats losing four
    /// hours); a retryable error or a cancellation stops the run with the finished parts cached. When no part
    /// produced any segment and one failed, the first failure is rethrown, as a whole-file run would have.
    /// `voices` (the voice-embedding seam): when given, speakers are joined across parts by voice; nil, or no
    /// sample back, keeps the talk-time numbering.
    public static func transcribe(
        wav: URL, parts: [Part], base: String, workDir: URL, config: TranscribeConfig,
        transcribe: (URL, TranscribeConfig) async throws -> [String: Any],
        voices: VoiceRecognition.Embed? = nil,
        log: (String) -> Void = { print("[Distavo] \($0)") }
    ) async throws -> [String: Any] {
        // The owner's confirmed spoken language (`<base>.language.json`) is found by the work WAV's base, which a
        // part file does not carry: resolve it once here, for every part (a no-op when the language is fixed).
        let config = LanguageOverride.applying(to: config, workDir: workDir, wavBase: base)
        let key = WavKey(wav, config: config)
        var outcomes: [PartOutcome] = []
        var firstError: Error?
        log("long recording \(base): \(parts.count) parts of about \(Int(partSeconds / 60)) min")
        for part in parts {
            try Task.checkCancellation()
            if part.isSilent { outcomes.append(PartOutcome(part: part, result: nil)); continue }
            if let cached = loadCache(workDir: workDir, base: base, part: part, key: key) {
                outcomes.append(PartOutcome(part: part, result: cached)); continue
            }
            let partWav = workDir.appendingPathComponent("\(base).part-\(String(format: "%02d", part.index + 1)).wav")
            defer { try? FileManager.default.removeItem(at: partWav) }
            do {
                try RecordingSplit.cut(source: wav, range: part.start...part.end, destination: partWav)
            } catch {
                // A full disk or a lost permission is the machine's problem: defer with the parts so far cached.
                if Pipeline.isMachineLevelConvertFailure(error) {
                    throw RetryableDependencyError("could not cut part \(part.index + 1): \(error.localizedDescription) - will retry")
                }
                throw error
            }
            log("long recording \(base): part \(part.index + 1)/\(parts.count) (\(clock(part.start))-\(clock(part.end)))")
            do {
                let result = try await transcribe(partWav, config)
                outcomes.append(PartOutcome(part: part, result: result))
                saveCache(result, workDir: workDir, base: base, part: part, key: key)
            } catch is CancellationError {
                throw CancellationError()
            } catch let retry as RetryableDependencyError {
                throw retry
            } catch let empty as EmptyTranscriptSignal where empty.isEmptyTranscript {
                let none: [String: Any] = ["segments": [[String: Any]]()]
                outcomes.append(PartOutcome(part: part, result: none))
                saveCache(none, workDir: workDir, base: base, part: part, key: key)
            } catch {
                try Task.checkCancellation()   // a cancel the engine wrapped in its own error type
                // A server or network failure says nothing about this part: stop as a whole-file run would (the
                // pipeline decides retry or failure), keeping the finished parts cached. Only an error the engine
                // raised about this audio is tolerated as one missing part.
                if Self.isConnectionFailure(error) { throw error }
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                log("long recording \(base): part \(part.index + 1) failed: \(reason)")
                if firstError == nil { firstError = error }
                outcomes.append(PartOutcome(part: part, result: nil, failure: reason))
            }
        }
        try Task.checkCancellation()
        // Speakers across parts, by voice. Sampled here, after the parts (cached or fresh) are all in hand, so
        // a resumed run gets the labels of a run in one go; the samples are never written anywhere.
        var join: SpeakerJoin?
        if let voices {
            let ranges = voiceRanges(outcomes)
            let samples = ranges.isEmpty ? [:] : await voices(wav, ranges)
            try Task.checkCancellation()
            if !samples.values.contains(where: { !$0.isEmpty }) {
                log("long recording \(base): no voice samples, speakers numbered per part by talk time")
            } else {
                let speakers = partSpeakers(outcomes).map { s -> PartSpeaker in
                    var s = s; s.voice = samples[voiceKey(part: s.part, label: s.label)]; return s
                }
                let joined = joinSpeakers(speakers)
                log("long recording \(base): \(speakers.count) part speakers (\(samples.count) sampled) joined by voice into \(joined.count) labels")
                join = joined
            }
        }
        let stitched = stitch(outcomes, speakers: join)
        if let firstError, ((stitched["segments"] as? [[String: Any]]) ?? []).isEmpty { throw firstError }
        return stitched
    }

    /// The WhisperX server path and anything network-shaped: not a fault of one part.
    static func isConnectionFailure(_ error: Error) -> Bool {
        if error is WhisperXError || error is URLError { return true }
        if NetworkScope.describesOfflineFailure(error) { return true }
        if Pipeline.isMachineLevelConvertFailure(error) { return true }
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain
    }

    // MARK: Part caches

    /// Identifies what a cache was made from: the work WAV (a re-conversion changes its date or size) and the
    /// transcription settings (engine, model, language, vocabulary, speakers...), so a retry after a settings
    /// change never reuses a part transcribed the old way.
    struct WavKey: Equatable {
        var size: Int
        var modified: Double
        var settings: String
        init(size: Int, modified: Double, settings: String = "") {
            self.size = size; self.modified = modified; self.settings = settings
        }
        init(_ url: URL, config: TranscribeConfig) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            size = (attrs?[.size] as? Int) ?? -1
            modified = ((attrs?[.modificationDate] as? Date) ?? .distantPast).timeIntervalSince1970
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            settings = (try? encoder.encode(config)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        }
    }

    static func cacheURL(workDir: URL, base: String, part: Part) -> URL {
        workDir.appendingPathComponent("\(base).part-\(String(format: "%02d", part.index + 1)).json")
    }

    static func saveCache(_ result: [String: Any], workDir: URL, base: String, part: Part, key: WavKey) {
        let envelope: [String: Any] = ["wav_size": key.size, "wav_modified": key.modified, "settings": key.settings,
                                       "start": part.start, "end": part.end, "result": result]
        // Best effort: a result that is not plain JSON (or a full disk) only costs the resume.
        guard JSONSerialization.isValidJSONObject(envelope),
              let data = try? JSONSerialization.data(withJSONObject: envelope) else { return }
        try? data.write(to: cacheURL(workDir: workDir, base: base, part: part), options: .atomic)
    }

    static func loadCache(workDir: URL, base: String, part: Part, key: WavKey) -> [String: Any]? {
        guard let data = try? Data(contentsOf: cacheURL(workDir: workDir, base: base, part: part)),
              let env = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (env["wav_size"] as? Int) == key.size,
              let modified = env["wav_modified"] as? Double, abs(modified - key.modified) < 0.001,
              (env["settings"] as? String) == key.settings,
              let start = env["start"] as? Double, abs(start - part.start) < 0.001,
              let end = env["end"] as? Double, abs(end - part.end) < 0.001 else { return nil }
        return env["result"] as? [String: Any]
    }

    /// Removes every part cache and leftover part WAV of `base` (after the note is written).
    public static func removeCaches(workDir: URL, base: String) {
        let prefix = "\(base).part-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDir.path)) ?? []
        for name in names where name.hasPrefix(prefix) && (name.hasSuffix(".json") || name.hasSuffix(".wav")) {
            let middle = name.dropFirst(prefix.count).dropLast(name.hasSuffix(".json") ? 5 : 4)
            guard middle.count == 2, middle.allSatisfy(\.isNumber) else { continue }
            try? FileManager.default.removeItem(at: workDir.appendingPathComponent(name))
        }
    }
}
