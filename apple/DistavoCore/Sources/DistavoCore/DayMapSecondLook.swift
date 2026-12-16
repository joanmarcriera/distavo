// DayMapSecondLook.swift — the check after transcription of a part the day map cut (docs/superpowers/specs/
// 2026-12-09-day-map-design.md, section 4).
//
// The map (`DayMap`) decides from how densely sound was heard, before anything is transcribed. That is a
// proposal: on three days of one owner 12 of 14 blocks were conversations, the two wrong ones were dense
// dictation, and one 7-minute conversation (25% active) was missed. The transcript settles what the levels
// could not. This file looks at the timed segments of a finished part and returns FINDINGS, nothing else: it
// never moves, relabels or deletes anything, and the app only turns a finding into a line in the note's
// warnings and footer (`noteLine`). Deterministic, pure, no model, no clock.
//
// Evidence for the numbers (`docs/drafts/2026-12-08-day-map-proposal.md`, three days checked against their
// transcripts, no day labelled by hand): conversations had 3.6 to 25 questions per 10 minutes and two or more
// voices; solo dictation had 0 to 1 and one voice; the missed 7-minute conversation had 3 voices and 6.6 per 10
// minutes. All of it is one owner's data; every number is a field of `Policy`.
//
// A part that came out as a CONVERSATION (`judge(kind: .conversation, ...)`):
//  - `looksLikeSolo` when fewer than two voices have `minVoiceSeconds` (30 s) of talk AND there are fewer than
//    `soloQuestionsPer10Min` (2) questions per 10 minutes. BOTH conditions, because a group conversation can
//    have few questions (one of the three days' conversations had 3.6 per 10 minutes, and a calm meeting of
//    people who tell each other things has fewer): the second voice saves it.
//  - A transcript with no speaker label at all (diarisation was off) is not judged: one voice cannot be told
//    from two.
//
// A part that is the DAY LOG (`judge(kind: .solo, ...)`): the log is the solo stretches of a day joined end to end
// (`dayLog`: where each stretch lies in the file, and the clock time it began). A conversation cannot span a
// seam, so windows never do either.
//  - In every stretch a window of `minConversationSeconds` (180 s) slides in steps of `windowStep` (30 s), the
//    last one flush with the stretch end. A window QUALIFIES when two voices each have `minVoiceSeconds` of talk
//    inside it and its questions come to `conversationQuestionsPer10Min` (4) or more per 10 minutes (a window
//    of exactly 3 minutes: 2 questions).
//  - Qualifying windows that touch or overlap are one run, and a run is one finding,
//    `looksLikeConversation(from:to:clockLabel:)`. The window is how evidence is looked for, not what is
//    reported: the reported range is trimmed to where the evidence lies, from the first to the last segment
//    that either holds a question or belongs to a voice other than the run's most talkative one (the owner
//    keeps dictating at the edges of the window; the other voices do not), so a 7-minute conversation is not
//    reported as 9. The range can therefore be shorter than 180 s, and a quiet tail after the last two
//    questions is left out (the finding points at the conversation, it does not draw its edge).
//  - Findings whose trimmed ranges lie less than `joinRunsWithin` (2 minutes, the day map's own `shortSolo`)
//    apart are one. Questions are unevenly spread: a 7-minute conversation with questions 0, 90, 285 and 405 s
//    in has no 3-minute window that holds the middle two, so it would come out as two runs. The join is on the
//    trimmed ranges, not on the runs of windows, because a window reaches up to 3 minutes past its evidence:
//    two runs of windows can touch while the talk behind them is 4 minutes apart (those stay two findings).
//  - Two limits: a stretch whose evidence is spread wider than 180 s (two questions 4 minutes apart and nothing
//    else) is not found, and a window that holds a 2-minute exchange plus a minute of dictation qualifies by
//    the letter of the rule.
//  - `clockLabel` is "HH:mm-HH:mm": the stretch's clock time plus the offset into it (wrapping past
//    midnight), the start rounded down and the end up, so the range contains the evidence. With no day log the
//    whole file is one stretch with no clock, and with a clock label that cannot be read (anything but
//    "H:mm" or "H:mm:ss") the label is the time into the file ("52:10-59:30", "1:02:10-1:09:30") instead.
//
// Counting, so that it agrees with the note's own sections:
//  - QUESTIONS are the ones `QuestionsAsked` finds, counted per turn on the joined text of the speaker's
//    consecutive segments (`QuestionsAsked.questionSpans(in:)`: "?"-terminated, 4 or more words, not a
//    statement with a bare tag). I reused that function, which needs no config, rather than a plainer rule.
//    A question belongs to the window its segment starts in.
//  - A VOICE is a speaker label; segments without one (and "SPEAKER_UNKNOWN") are no voice. Their questions
//    still count: a question is a question.
//  - TALK of a voice is the union of its segment intervals, each segment capped at `maxSegmentSeconds` (30 s):
//    engine segments sometimes span silence (a single segment of several minutes was seen on real data), and
//    would otherwise make a voice out of a pause.
//  - The rate is questions per 10 minutes of the transcript's length (the end of its last segment; a part starts
//    at 0) for a conversation, and per 10 minutes of the window for the day log.
//  - Times are sanitised as `ConversationStats` does (`TranscriptSegments.sanitised`).

import Foundation

public enum DayMapSecondLook {

    /// Where one solo stretch of the day log lies in the file, and when it began on the clock.
    public struct Stretch: Equatable, Sendable {
        /// Seconds from the start of the day-log file.
        public var offset: Double
        public var length: Double
        /// The clock time the stretch began: "HH:mm" or "HH:mm:ss".
        public var clockLabel: String
        public init(offset: Double, length: Double, clockLabel: String) {
            self.offset = offset; self.length = length; self.clockLabel = clockLabel
        }
    }

    public struct Policy: Equatable, Sendable {
        public var minVoiceSeconds: Double = 30
        public var soloQuestionsPer10Min: Double = 2
        public var minConversationSeconds: Double = 180
        public var conversationQuestionsPer10Min: Double = 4
        public var maxSegmentSeconds: Double = 30
        /// How far the window moves each time.
        public var windowStep: Double = 30
        /// Runs of qualifying windows less than this far apart are one conversation (`DayMap.Policy.shortSolo`).
        public var joinRunsWithin: Double = 120
        public init() {}
    }

    public enum Finding: Equatable, Sendable {
        /// A part cut as a conversation that has one voice and almost no questions.
        case looksLikeSolo
        /// A stretch of the day log that has two voices and questions; `from`/`to` are seconds in the file,
        /// `clockLabel` is "17:10-17:17".
        case looksLikeConversation(from: Double, to: Double, clockLabel: String)

        /// The exact text of the note's warning and footer line.
        public var noteLine: String {
            switch self {
            case .looksLikeSolo: return "Day map: this looks like solo talk, not a conversation"
            case .looksLikeConversation(_, _, let label): return "Day map: \(label) looks like a conversation"
            }
        }
    }

    // MARK: Judging

    public static func judge(kind: DayMap.Kind, segments: [TranscriptSegments.Segment], dayLog: [Stretch]?,
                             policy: Policy = Policy()) -> [Finding] {
        guard kind != .silence,
              let prepared = ConversationTurns.prepare(TranscriptSegments(segments: segments)) else { return [] }
        let look = Look(prepared, policy: policy)
        switch kind {
        case .conversation: return look.judgeConversation()
        case .solo: return look.judgeDayLog(dayLog)
        case .silence: return []
        }
    }

    // MARK: The transcript, prepared once

    private struct Item {
        var voice: String?          // nil = no voice
        var start: Double
        var end: Double             // capped
    }

    private struct Question { var start: Double; var end: Double }

    private struct Look {
        let policy: Policy
        let items: [Item]
        let questions: [Question]
        let end: Double
        /// Per voice: its capped intervals, merged.
        let talk: [String: [(start: Double, end: Double)]]

        init(_ prepared: ConversationTurns.Prepared, policy: Policy) {
            self.policy = policy
            items = prepared.segments.map { s in
                let isVoice = s.speaker != ConversationTurns.unknownSpeaker && s.speaker != "SPEAKER_UNKNOWN"
                return Item(voice: isVoice ? s.speaker : nil, start: s.start,
                            end: min(s.end, s.start + policy.maxSegmentSeconds))
            }
            var qs: [Question] = []
            for turn in prepared.turns {
                for q in QuestionsAsked.questionSpans(in: turn) where turn.parts.indices.contains(q.part) {
                    let part = turn.parts[q.part]
                    qs.append(Question(start: part.start, end: min(part.end, part.start + policy.maxSegmentSeconds)))
                }
            }
            questions = qs.sorted { $0.start < $1.start }
            end = prepared.segments.map(\.end).max() ?? 0
            var perVoice: [String: [(start: Double, end: Double)]] = [:]
            for item in items { if let v = item.voice { perVoice[v, default: []].append((item.start, item.end)) } }
            talk = perVoice.mapValues { SpeakerBands.union($0, gap: 0).map { (start: $0.lowerBound, end: $0.upperBound) } }
        }

        var hasLabels: Bool { !talk.isEmpty }

        /// Seconds of each voice's talk inside `lo...hi`.
        func talkSeconds(lo: Double, hi: Double) -> [String: Double] {
            var out: [String: Double] = [:]
            for (voice, spans) in talk {
                let seconds = spans.reduce(0.0) { $0 + max(0, min($1.end, hi) - max($1.start, lo)) }
                if seconds > 0 { out[voice] = seconds }
            }
            return out
        }

        func questionCount(lo: Double, hi: Double) -> Int {
            questions.filter { $0.start >= lo && $0.start <= hi }.count
        }

        // MARK: A conversation part

        func judgeConversation() -> [Finding] {
            guard hasLabels, end > 0 else { return [] }
            let voices = talkSeconds(lo: 0, hi: end).values.filter { $0 >= policy.minVoiceSeconds }.count
            let rate = Double(questions.count) * 600 / end
            return voices < 2 && rate < policy.soloQuestionsPer10Min ? [.looksLikeSolo] : []
        }

        // MARK: The day log

        func judgeDayLog(_ dayLog: [Stretch]?) -> [Finding] {
            guard hasLabels else { return [] }
            let stretches = (dayLog ?? [Stretch(offset: 0, length: end, clockLabel: "")])
                .filter { $0.length.isFinite && $0.offset.isFinite && $0.length >= policy.minConversationSeconds }
                .sorted { $0.offset < $1.offset }
            var findings: [Finding] = []
            for stretch in stretches { findings += judge(stretch) }
            return findings
        }

        private func judge(_ stretch: Stretch) -> [Finding] {
            let lo = stretch.offset, hi = stretch.offset + stretch.length
            let size = policy.minConversationSeconds
            var runs: [(lo: Double, hi: Double)] = []
            var start = lo
            while true {
                let flush = start + size >= hi
                let s = flush ? hi - size : start
                if qualifies(lo: s, hi: s + size) {
                    if let last = runs.last, s <= last.hi {
                        runs[runs.count - 1].hi = max(last.hi, s + size)
                    } else {
                        runs.append((s, s + size))
                    }
                }
                if flush { break }
                start += max(1, policy.windowStep)
            }
            // Each run narrowed to its evidence, then runs whose evidence lies close together joined.
            var ranges: [(from: Double, to: Double)] = []
            for run in runs {
                let range = evidence(lo: run.lo, hi: run.hi)
                if let last = ranges.last, range.from - last.to < max(0, policy.joinRunsWithin) {
                    ranges[ranges.count - 1].to = max(last.to, range.to)
                } else {
                    ranges.append(range)
                }
            }
            return ranges.map { range in
                .looksLikeConversation(from: range.from, to: range.to,
                                       clockLabel: Self.label(from: range.from, to: range.to, in: stretch))
            }
        }

        private func qualifies(lo: Double, hi: Double) -> Bool {
            let voices = talkSeconds(lo: lo, hi: hi).values.filter { $0 >= policy.minVoiceSeconds }.count
            guard voices >= 2 else { return false }
            return Double(questionCount(lo: lo, hi: hi)) * 600 / (hi - lo) >= policy.conversationQuestionsPer10Min
        }

        /// The run narrowed to where the evidence is (see the header).
        private func evidence(lo: Double, hi: Double) -> (from: Double, to: Double) {
            let seconds = talkSeconds(lo: lo, hi: hi)
            let real = seconds.filter { $0.value >= policy.minVoiceSeconds }
            let dominant = real.max { $0.value != $1.value ? $0.value < $1.value : $0.key > $1.key }?.key
            let others = Set(real.keys).subtracting(dominant.map { [$0] } ?? [])
            var from = Double.infinity, to = -Double.infinity
            func take(_ a: Double, _ b: Double) {
                let s = max(a, lo), e = min(b, hi)
                if e > s { from = min(from, s); to = max(to, e) }
            }
            for q in questions { take(q.start, q.end) }
            for item in items { if let v = item.voice, others.contains(v) { take(item.start, item.end) } }
            return from <= to ? (from, to) : (lo, hi)
        }

        // MARK: Clock

        static func label(from: Double, to: Double, in stretch: Stretch) -> String {
            guard let base = secondsOfDay(stretch.clockLabel) else {
                return "\(TwoMeetingsSplit.clock(from.rounded(.down)))-\(TwoMeetingsSplit.clock(to.rounded(.up)))"
            }
            func clock(_ offset: Double, up: Bool) -> String {
                let seconds = Int(base) + Int((offset - stretch.offset).rounded(.down))
                var minutes = seconds / 60 + (up && seconds % 60 != 0 ? 1 : 0)
                minutes = ((minutes % 1440) + 1440) % 1440
                return String(format: "%02d:%02d", minutes / 60, minutes % 60)
            }
            return "\(clock(from, up: false))-\(clock(to, up: true))"
        }

        /// "H:mm" or "H:mm:ss" as seconds into the day, else nil.
        static func secondsOfDay(_ label: String) -> Double? {
            let parts = label.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2 || parts.count == 3, parts.allSatisfy({ !$0.isEmpty && $0.count <= 2 && $0.allSatisfy(\.isNumber) }),
                  let h = Int(parts[0]), let m = Int(parts[1]), h < 24, m < 60 else { return nil }
            let s = parts.count == 3 ? Int(parts[2]) ?? 60 : 0
            guard s < 60 else { return nil }
            return Double(h * 3600 + m * 60 + s)
        }
    }
}
