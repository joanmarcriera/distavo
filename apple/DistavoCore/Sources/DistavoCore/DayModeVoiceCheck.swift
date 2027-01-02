// DayModeVoiceCheck.swift — "was the owner in this session?" and what happens when not (day mode,
// docs/day-mode.md sections 2 and 3).
//
// Decision of 23 Nov 2026: an all-day recorder must not keep conversations the owner was not part of (family,
// colleagues, a radio), so a session without the owner's voice is deleted, audio and transcript. And the rule
// is conservative: it deletes only on a clear "absent"; with no remembered voice or an unclear check the
// session is KEPT and the note says why.
//
//   present    a speaker scores `presentAt` (0.60, the naming threshold of `VoiceProfileStore`) or more
//              against a remembered sample of the owner's voice;
//   absent     the owner's voice is remembered, every speaker with `minTalkSeconds` (2 s) or more of talk
//              has a voice sample, and every one of them scores under `absentBelow` (0.30);
//   uncertain  everything else (the `Reason` says which).
//
// A speaker label is not always one person (the diariser merges voices; a long recording renumbers them per
// part), so a label is sampled in several stretches over the whole session, not once: one stretch that is the
// owner's makes the session "present". And some sessions are never deleted whatever the voices say
// (`protection`): the owner typed notes or marked a key moment in it, it was transcribed in parts, or its
// labels are the two stereo channels (everybody at the microphone is then one label).
//
// 0.60 and 0.30 are guesses, like the naming threshold: not calibrated on real days. `delete_without_my_voice`
// off (the default since 2026-12-06) keeps an "absent" session and says so in its note, which is how to
// measure them.
//
// `verdict` is pure. `assess` adds the store and the engine seam (`VoiceRecognition.Embed`); it runs on the
// engine result BEFORE voices are named, so the labels are still the diariser's. Nothing is stored: the
// samples computed here live only for the call.
//
// THE WORD FLOOR (`DayModeDisposal`, applied in `Pipeline.processOne` after the voices): a KEPT day session gets
// no note, keeps its recording and is set aside as `.tooshort` (never `.failed`, no notification) when it has
// under 15 words (`minWordsForNote`, 2026-12-16), or is NEAR-WORDLESS (2026-12-24): under 100 words in all AND
// under 8 words a minute of the take (`isNearWordless`; an unknown length leaves only the 15-word rule). Neither
// applies to a session with Quick Notes or a key moment, or with a note already, nor to an ordinary recording.
// Measured on 92 real day-mode takes of 17-24 December 2026 (counts only): microphone hiss in an empty room sits
// between the cutter's gate (0.003 RMS) and its ceiling (0.008), about 200 of every 600 s count as "sound", so a
// 10-minute take is kept every 10 minutes all night (45 in one evening). Loudness cannot separate them: of 58
// takes with under 5 s over the ceiling, two were real meetings (745 and 955 words) with 0 s over it, so
// `DaySessionCutter` is unchanged. Words can: the empty-room takes transcribed to 19-57 words in about 600 s (at
// most 5.7 a minute, invented or stray) and 16 of them still became notes; real sessions had 9 or more words a
// minute, or 100 or more words.

import Foundation

public enum DayModeVoiceCheck {
    public static let presentAt: Float = VoiceProfileStore.defaultThreshold
    public static let absentBelow: Float = 0.30
    /// A speaker with less talk than this is diariser noise and is not asked for a sample.
    public static let minTalkSeconds = 2.0
    /// Talk carrying no speaker label is kept under this key.
    static let unlabelled = ""

    public enum Reason: String, Equatable, Sendable, CaseIterable {
        /// `transcribe.voice_profiles` is off, or this edition has no voice engine.
        case voiceProfilesOff
        /// `note_owner` is not a name, so no remembered voice can be the owner's.
        case ownerNotNamed
        case ownerVoiceNotRemembered
        /// The transcript has no speaker with enough talk.
        case noSpeakers
        /// Somebody spoke too little (or without a label) for a voice sample: it could be the owner.
        case speakerWithoutSample
        /// The best score is between `absentBelow` and `presentAt`.
        case scoreBetween
        /// The owner typed Quick Notes or marked a key moment during the session: it is theirs.
        case ownerNotes
        /// Transcribed in parts (over 90 minutes): labels are per part and a part may be missing.
        case longRecording
        /// Speakers come from the stereo channels: one label holds everybody at the microphone.
        case channelLabels
    }

    /// The owner typed Quick Notes or marked a key moment in this recording.
    public static func ownerTouched(workDir: URL, base: String) -> Bool {
        (ScratchpadNotes.load(workDir: workDir, base: base)?.hasContent ?? false)
            || !(RecordingBookmarks.load(workDir: workDir, base: base)?.marks.isEmpty ?? true)
    }

    /// Why this session must not be deleted whatever the voices say; nil = the verdict decides.
    public static func protection(ownerNotes: Bool, transcribedInParts: Bool, channelLabelled: Bool) -> Reason? {
        if ownerNotes { return .ownerNotes }
        if transcribedInParts { return .longRecording }
        if channelLabelled { return .channelLabels }
        return nil
    }

    public enum Verdict: Equatable, Sendable {
        case present(score: Float)
        case absent(best: Float)
        case uncertain(Reason)
    }

    /// What the check measured, for the activity log: numbers only (no name, no label, no word).
    public struct Measure: Equatable, Sendable {
        public var verdict: Verdict
        /// The best score of any stretch against the owner's voice; nil when nothing could be compared.
        public var best: Float?
        /// Speakers with `minTalkSeconds` or more of talk.
        public var speakers = 0
        /// Of those, the ones without a usable voice sample.
        public var unsampled = 0
        /// Stretches compared with the owner's voice.
        public var stretches = 0

        public init(verdict: Verdict, best: Float? = nil, speakers: Int = 0, unsampled: Int = 0, stretches: Int = 0) {
            self.verdict = verdict; self.best = best
            self.speakers = speakers; self.unsampled = unsampled; self.stretches = stretches
        }
    }

    /// `talkSeconds`: speaker label -> seconds of talk (`unlabelled` for talk without a label).
    /// `embeddings`: speaker label -> the voice samples the engine could take of it (several stretches).
    /// The best stretch counts for "present"; "absent" needs every stretch of every speaker to be far off.
    public static func verdict(ownerSamples: [[Float]], talkSeconds: [String: Double],
                               embeddings: [String: [[Float]]]) -> Verdict {
        measure(ownerSamples: ownerSamples, talkSeconds: talkSeconds, embeddings: embeddings).verdict
    }

    /// `verdict` with the numbers it was decided on.
    public static func measure(ownerSamples: [[Float]], talkSeconds: [String: Double],
                               embeddings: [String: [[Float]]]) -> Measure {
        let owner = ownerSamples.compactMap(VoiceProfileStore.normalised)
        guard !owner.isEmpty else { return Measure(verdict: .uncertain(.ownerVoiceNotRemembered)) }
        let speakers = talkSeconds.filter { $0.value >= minTalkSeconds }.keys
        guard !speakers.isEmpty else { return Measure(verdict: .uncertain(.noSpeakers)) }
        var best: Float = -1, unsampled = 0, stretches = 0
        for speaker in speakers {
            var scores: [Float] = [], refused = false
            for raw in (speaker == unlabelled ? [] : embeddings[speaker] ?? []) {
                // Empty = `VoiceConsensus` heard several voices in this stretch: one of them may be the owner's,
                // so this speaker can never count towards "absent".
                if raw.isEmpty { refused = true; continue }
                guard let unit = VoiceProfileStore.normalised(raw),
                      let score = owner.filter({ $0.count == unit.count }).map({ VoiceProfileStore.cosine($0, unit) }).max()
                else { continue }
                scores.append(score)
            }
            stretches += scores.count
            if refused || scores.isEmpty { unsampled += 1 }
            guard let top = scores.max() else { continue }
            best = max(best, top)
        }
        let verdict: Verdict
        if best >= presentAt { verdict = .present(score: best) }
        else if unsampled > 0 { verdict = .uncertain(.speakerWithoutSample) }
        else if best >= absentBelow { verdict = .uncertain(.scoreBetween) }
        else { verdict = .absent(best: best) }
        return Measure(verdict: verdict, best: stretches > 0 ? best : nil, speakers: speakers.count,
                       unsampled: unsampled, stretches: stretches)
    }

    /// Seconds of talk per speaker label in an engine result.
    public static func talkSeconds(in segments: [TranscriptSegments.Segment]) -> [String: Double] {
        var out: [String: Double] = [:]
        for s in segments where s.end > s.start && !s.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out[(s.speaker ?? unlabelled), default: 0] += s.end - s.start
        }
        return out
    }

    /// The verdict for one transcribed session. `embed` nil = this edition has no voice engine.
    public static func assess(result: [String: Any], audio: URL, noteOwner: String, voiceProfilesOn: Bool,
                              supportDir: URL, model: String, embed: VoiceRecognition.Embed?) async -> Verdict {
        await assessMeasured(result: result, audio: audio, noteOwner: noteOwner, voiceProfilesOn: voiceProfilesOn,
                             supportDir: supportDir, model: model, embed: embed).verdict
    }

    /// `assess` with the numbers it was decided on.
    public static func assessMeasured(result: [String: Any], audio: URL, noteOwner: String, voiceProfilesOn: Bool,
                                      supportDir: URL, model: String, embed: VoiceRecognition.Embed?) async -> Measure {
        guard voiceProfilesOn, let embed else { return Measure(verdict: .uncertain(.voiceProfilesOff)) }
        guard OwnerIdentity.isConfigured(noteOwner) else { return Measure(verdict: .uncertain(.ownerNotNamed)) }
        let store = VoiceProfileStore.load(supportDir: supportDir, model: model)
        let owner = store.profiles.filter { VoiceRecognition.isOwner($0.name, noteOwner: noteOwner) }.flatMap(\.samples)
        guard !owner.isEmpty else { return Measure(verdict: .uncertain(.ownerVoiceNotRemembered)) }
        guard let timed = TranscriptSegments(whisperXResult: result) else { return Measure(verdict: .uncertain(.noSpeakers)) }
        let talk = talkSeconds(in: timed.segments)
        let ranges = sampleRanges(for: timed.segments)
        let samples = ranges.isEmpty ? [:] : await embed(audio, ranges)
        var bySpeaker: [String: [[Float]]] = [:]
        for (key, sample) in samples { bySpeaker[speaker(ofSampleKey: key), default: []].append(sample) }
        return measure(ownerSamples: owner, talkSeconds: talk, embeddings: bySpeaker)
    }

    // MARK: The line in the activity log

    /// Set on a session kept on an earlier run (`DaySession.kept`): it is not judged again.
    public static let logKeptEarlier = "Day mode check: kept on an earlier run, not judged again"

    /// One line for the activity log about a judged session: the verdict, the numbers behind it and what was
    /// done. Numbers and fixed words only: no name, no speaker label, nothing of the transcript, so it can
    /// sit in a log the owner sends with a report. `measure` nil = the session had no words.
    public static func logLine(measure: Measure?, action: Action, protection: Reason? = nil) -> String {
        var line = "Day mode check: "
        if let measure {
            switch measure.verdict {
            case .present: line += "your voice was heard"
            case .absent: line += "your voice was not heard"
            case .uncertain(let reason): line += "unsure (\(reason.rawValue))"
            }
            var numbers: [String] = []
            if let best = measure.best { numbers.append("best " + String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), best)) }
            if measure.speakers > 0 {
                numbers.append("\(measure.speakers) speaker\(measure.speakers == 1 ? "" : "s")")
                numbers.append("\(measure.stretches) stretch\(measure.stretches == 1 ? "" : "es") compared")
                if measure.unsampled > 0 { numbers.append("\(measure.unsampled) without a sample") }
            }
            if !numbers.isEmpty { line += ", " + numbers.joined(separator: ", ") }
        } else {
            line += "no words"
        }
        if let protection { line += "; protected (\(protection.rawValue))" }
        switch action {
        case .keep: line += "; kept"
        case .keepFlagged: line += "; kept and marked"
        case .delete: line += "; deleted"
        }
        return line
    }

    // MARK: Several stretches per speaker

    static let keySeparator: Character = "\u{1}"
    static let stretchSeconds = 10.0
    static let maxStretches = 12

    /// "SPEAKER_00" for the sample key "SPEAKER_00\u{1}3" (and for a plain label).
    public static func speaker(ofSampleKey key: String) -> String {
        key.split(separator: keySeparator, maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? key
    }

    /// The stretches to sample: per speaker up to `maxStretches` groups of turns, each `stretchSeconds` or more
    /// of usable talk (the same turn rules as `VoiceSampler`), spread evenly over the session, keyed
    /// "<label>\u{1}<n>". A speaker with less than `VoiceSampler.minTotalSeconds` of usable talk gets none.
    public static func sampleRanges(for segments: [TranscriptSegments.Segment]) -> [String: [ClosedRange<Double>]] {
        var turns: [String: [ClosedRange<Double>]] = [:]
        for s in segments {
            guard let speaker = s.speaker, !speaker.isEmpty, !VoiceSampler.isMostlySilence(s) else { continue }
            var start = s.start + VoiceSampler.edge
            let end = s.end - VoiceSampler.edge
            guard start >= 0, end - start >= VoiceSampler.minTurnSeconds - 2 * VoiceSampler.edge - 1e-9 else { continue }
            while end - start > VoiceSampler.maxSeconds {   // a monologue: several stretches of it
                turns[speaker, default: []].append(start...(start + VoiceSampler.maxSeconds))
                start += VoiceSampler.maxSeconds
            }
            if end - start >= VoiceSampler.minTurnSeconds - 2 * VoiceSampler.edge - 1e-9 {
                turns[speaker, default: []].append(start...end)
            }
        }
        var out: [String: [ClosedRange<Double>]] = [:]
        for (speaker, list) in turns {
            var groups: [[ClosedRange<Double>]] = [], current: [ClosedRange<Double>] = [], total = 0.0
            for r in list.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                current.append(r); total += r.upperBound - r.lowerBound
                if total >= stretchSeconds { groups.append(current); current = []; total = 0 }
            }
            if !current.isEmpty {
                // What is left joins the last stretch; alone it counts only when it is enough for a sample.
                if groups.isEmpty { if total >= VoiceSampler.minTotalSeconds { groups.append(current) } }
                else { groups[groups.count - 1] += current }
            }
            if groups.count > maxStretches {
                let step = Double(groups.count) / Double(maxStretches)
                groups = (0..<maxStretches).map { groups[Int(Double($0) * step)] }
            }
            for (i, g) in groups.enumerated() { out["\(speaker)\(keySeparator)\(i)"] = g }
        }
        return out
    }

    // MARK: What to do

    public enum DeleteReason: String, Codable, Equatable, Sendable {
        case ownerVoiceAbsent = "owner_voice_absent"
        case noSpeech = "no_speech"

        public var words: String {
            switch self {
            case .ownerVoiceAbsent: return "your voice was not heard"
            case .noSpeech: return "nobody spoke"
            }
        }
    }

    public enum Action: Equatable, Sendable {
        /// Nothing to say: the owner was heard.
        case keep
        /// Keep, with this line in the note.
        case keepFlagged(String)
        case delete(DeleteReason)
    }

    /// `verdict` nil = the session has no words at all. `protection`: see `protection(...)`; a protected
    /// session is kept and marked where it would have been deleted, and is otherwise untouched.
    public static func action(for verdict: Verdict?, deleteEnabled: Bool, protection: Reason? = nil) -> Action {
        if let protection {
            if case .present? = verdict { return .keep }
            return .keepFlagged(keptNote(protection))
        }
        guard let verdict else {
            return deleteEnabled ? .delete(.noSpeech) : .keepFlagged(wouldDelete(.noSpeech))
        }
        switch verdict {
        case .present: return .keep
        case .absent: return deleteEnabled ? .delete(.ownerVoiceAbsent) : .keepFlagged(wouldDelete(.ownerVoiceAbsent))
        case .uncertain(let reason): return .keepFlagged(keptNote(reason))
        }
    }

    static let notePrefix = "Day mode: "

    static func wouldDelete(_ reason: DeleteReason) -> String {
        notePrefix + "\(reason.words) in this session. It was kept because deleting such sessions is switched off "
            + "(Settings, Recording, Day mode)."
    }

    /// The line in the note of a session kept because the check could not decide.
    public static func keptNote(_ reason: Reason) -> String {
        let why: String
        switch reason {
        case .voiceProfilesOff:
            why = "remembered voices are switched off, so Distavo could not check that you were in this session"
        case .ownerNotNamed:
            why = "the note owner has no name in Settings, so Distavo could not check that you were in this session"
        case .ownerVoiceNotRemembered:
            why = "your own voice is not remembered yet, so Distavo could not check that you were in this session"
        case .noSpeakers:
            why = "the transcript has no speakers to compare with your voice"
        case .speakerWithoutSample:
            why = "somebody spoke too little to compare with your voice"
        case .scoreBetween:
            why = "no voice was clearly yours and none was clearly somebody else's"
        case .ownerNotes:
            why = "you typed notes or marked a key moment in this session, so it is yours whatever the voices say"
        case .longRecording:
            why = "a session this long is transcribed in parts, and Distavo does not judge the voices of a session in parts"
        case .channelLabels:
            why = "the speakers come from the two stereo channels, so everybody at the microphone shares one label"
        }
        return notePrefix + why + ". The session was kept; delete it yourself if it is not yours."
    }
}

/// Removes a day session for good and keeps one line about it (docs/day-mode.md section 3).
public enum DayModeDisposal {

    public struct Failure: Error, Equatable, LocalizedError {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// First dot-separated word after "<base>." of every file the pipeline and the recorder write for a base
    /// (CLAUDE.md, "Per-recording sidecars"). A file of another recording whose own name begins with "<base>."
    /// ("Standup.v2.speakers.json" while "Standup" is deleted) starts with something else and is left alone.
    /// `DayModeTests.testOwnerAbsent…` fails when the pipeline writes a kind that is missing here.
    static let sidecarKinds: Set<String> = [
        "wav", "transcript", "segments", "speakers", "language", "call", "also-captured", "speaker-names",
        "scratchpad", "bookmarks", "sheet-offered", "calendar", "vault", "day", "guard", "ask-later", "title", "input", "daymap", "daylog",
        "waiting", "waiting-result"]

    static func isSidecar(_ name: String, of base: String) -> Bool {
        guard name.hasPrefix(base + ".") else { return false }
        let kind = name.dropFirst(base.count + 1).split(separator: ".").first.map(String.init) ?? ""
        return sidecarKinds.contains(kind)
            || kind.range(of: #"^(part|pre-merge)-[0-9A-Za-z-]+$"#, options: .regularExpression) != nil
    }

    /// Deletes the recording, then the work WAV and every top-level sidecar of the base in the work folder
    /// (`isSidecar`; a variant run's `<base>@...` files are another base).
    /// The recording goes first: if it cannot be removed nothing else is touched and the error is thrown, so a
    /// session is never left half deleted with its audio still there. Not the Bin: the point is that the
    /// conversation is gone.
    public static func delete(source: URL, base: String, workDir: URL, fm: FileManager = .default) throws {
        if fm.fileExists(atPath: source.path) {
            do { try fm.removeItem(at: source) }
            catch { throw Failure(message: "day mode could not delete \(source.lastPathComponent): \(error.localizedDescription)") }
        }
        for name in (try? fm.contentsOfDirectory(atPath: workDir.path)) ?? [] where isSidecar(name, of: base) {
            let url = workDir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            try? fm.removeItem(at: url)
        }
    }

    public static func message(_ reason: DayModeVoiceCheck.DeleteReason) -> String {
        "day mode: session deleted, \(reason.words)"
    }

    /// The reason on a KEPT day session that has no words (deleting is off, or the session is protected, or it
    /// was kept on an earlier run). It is set aside like a too-short recording, never marked failed: nothing
    /// went wrong, and the menu then offers to move the recording to the Bin.
    public static let keptWithoutWords = "day mode: nobody spoke in this session; the recording was kept"
    public static let keptWithFewWords = "day mode: only a few words in this session; the recording was kept"
    /// The stored reason of a take `SpeechGate` set aside before transcription (`day_mode.skip_silent_takes`).
    public static let keptNoSpeechDetected = "day mode: no speech was detected in this session; the recording was kept"
    /// The note line when such a take is transcribed after all ("Process now").
    public static let noSpeechKeptNote = DayModeVoiceCheck.notePrefix + "no speech was detected in this session at first, "
        + "so Distavo did not check whose voices it holds. The session was kept; delete it yourself if it is not yours."
    /// A day session with fewer words than this gets no note: a summary of seven words is invented text.
    public static let minWordsForNote = 15
    /// "Near-wordless" (the header's rule): under this many words AND under `nearWordlessWordsPerMinute`.
    public static let nearWordlessWords = 100
    public static let nearWordlessWordsPerMinute = 8.0

    /// Whether a session of `words` words over `seconds` of take is an empty room. An unknown length says nothing:
    /// only `minWordsForNote` applies then.
    public static func isNearWordless(words: Int, seconds: Double?) -> Bool {
        guard let seconds, seconds.isFinite, seconds > 0 else { return false }
        return words < nearWordlessWords && Double(words) * 60 < nearWordlessWordsPerMinute * seconds
    }

    /// The reason on a session set aside by that rule, and its activity-log line: numbers only.
    public static func keptNearWordless(words: Int, seconds: Double) -> String {
        "day mode: \(words) words in \(Int(seconds.rounded())) s, almost no talk; the recording was kept"
    }

}

/// `day-mode-ledger.json` in the work folder: one line per deleted session. Times and a reason only: no name,
/// no text, nothing of the conversation. Entries older than a year are dropped on write.
public struct DayModeLedger: Codable, Equatable, Sendable {
    public static let fileName = "day-mode-ledger.json"
    static let keepSeconds: TimeInterval = 366 * 86_400

    public struct Entry: Codable, Equatable, Sendable {
        /// When the session started; when that is unknown, when it was deleted.
        public var start: Date
        public var seconds: Double?
        public var reason: DayModeVoiceCheck.DeleteReason

        public init(start: Date, seconds: Double?, reason: DayModeVoiceCheck.DeleteReason) {
            self.start = start; self.seconds = seconds; self.reason = reason
        }
    }

    public var entries: [Entry] = []

    public init(entries: [Entry] = []) { self.entries = entries }

    public static func url(workDir: URL) -> URL { workDir.appendingPathComponent(fileName) }

    public static func load(workDir: URL) -> DayModeLedger {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(workDir: workDir)),
              let ledger = try? decoder.decode(DayModeLedger.self, from: data) else { return DayModeLedger() }
        return ledger
    }

    private static let lock = NSLock()

    /// Appends one entry (load, add, write in one turn). Best effort: a ledger that cannot be written never
    /// stops a deletion.
    public static func record(_ entry: Entry, workDir: URL, now: Date = Date()) {
        lock.withLock {
            var ledger = load(workDir: workDir)
            ledger.entries.removeAll { now.timeIntervalSince($0.start) > keepSeconds }
            ledger.entries.append(entry)
            ledger.entries.sort { $0.start < $1.start }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]; encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(ledger) else { return }
            try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
            try? data.write(to: url(workDir: workDir), options: .atomic)
        }
    }

    /// The day log's lines for `day`, oldest first; empty when nothing was deleted that day.
    public func dayLogLines(day: Date, timeZone: TimeZone) -> [String] {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        return entries.filter { cal.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }.map { e in
            let c = cal.dateComponents([.hour, .minute], from: e.start)
            var line = String(format: "- %02d:%02d", c.hour ?? 0, c.minute ?? 0)
            if let s = e.seconds, s > 0 { line += " · \(max(1, Int((s / 60).rounded()))) min" }
            return line + " · deleted: \(e.reason.words)"
        }
    }
}
