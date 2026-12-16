// LiveTranscriptStitcher.swift — turns overlapping window decodes of one side into stable live text
// (spike and numbers: docs/live-transcript-spike.md; seam: LiveTranscribing.swift).
//
// A live engine decodes the newest few seconds again and again ("windows" that overlap). Rules:
//  - Words that end more than `commitMargin` before the window's end were heard with right-hand context: they are
//    COMMITTED and never change. Words closer to the end are TENTATIVE: shown, and replaced by the next window.
//    A window with `commitAll` (the end of the stream, or a cut at a pause) commits everything. Words are taken
//    in start order and commitment stops at the first tentative word, so overlapping word times never commit a
//    word twice.
//  - `committedUntil` is the time up to which this side is final: the cut, or the start of a word that straddles
//    it, so a word cut in two by the margin is decided by the next window, never lost.
//  - Duplicates at joins: a word whose midpoint lies before `committedUntil` was already decided by an earlier
//    window and is dropped; so is a repeat of the last committed word that starts within `joinTolerance` of its
//    end (the same word placed a little later by the next window).
//  - Lines: a new line after a pause longer than `lineGap`, after a sentence end (. ? !), or after
//    `maxLineWords`. A line is final once the next committed word starts another line, or as soon as nothing can
//    join it any more (`openLineIsSettled`: its last committed word ends a sentence, it is full, or
//    this side's committed time is past the line gap plus half a longest word).
//  - Updates: every `ingest` returns a `LiveTextUpdate` that replaces this side's lines from the earliest line
//    that was not final in the previous update. A final line is sent once and then forgotten, so memory is
//    bounded by one open line plus the tentative words, over an 8-hour day as over a minute.
//
// `LiveWindowPlanner` decides when to decode and which audio: a window ends at the newest audio, starts
// `leftContext` before `committedUntil`, and is never longer than `maxWindow` (the engine's input limit).
// The caller asks for the next window only after the previous decode finished, so nothing ever queues; a decode
// that takes more than half the hop doubles the hop (up to `maxHop`), one under a quarter halves it again.
// When the committed time falls more than `maxWindow` behind the newest audio, the window keeps the newest
// audio and reports the seconds it skipped.

import Foundation

/// A decoded word, times in seconds since the start of the recording.
public struct LiveWord: Equatable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text; self.start = start; self.end = end
    }

    var mid: Double { (start + end) / 2 }
}

/// One engine decode of `[windowStart, windowEnd]`; `words` carry absolute times.
public struct LiveWindowDecode: Equatable, Sendable {
    public var windowStart: Double
    public var windowEnd: Double
    public var words: [LiveWord]
    /// Commit every word (end of the stream, or a window cut at a pause).
    public var commitAll: Bool

    public init(windowStart: Double, windowEnd: Double, words: [LiveWord], commitAll: Bool = false) {
        self.windowStart = windowStart; self.windowEnd = windowEnd; self.words = words; self.commitAll = commitAll
    }
}

public struct LiveTranscriptStitcher: Sendable {
    public struct Settings: Equatable, Sendable {
        public var commitMargin: Double
        public var lineGap: Double
        public var maxLineWords: Int
        public var joinTolerance: Double
        /// No word lasts longer: a decoder end time past `start + maxWordSeconds` is its own artefact (see `ingest`).
        public var maxWordSeconds: Double

        public init(commitMargin: Double = 1.5, lineGap: Double = 1.0, maxLineWords: Int = 30,
                    joinTolerance: Double = 0.3, maxWordSeconds: Double = 3) {
            self.commitMargin = commitMargin; self.lineGap = lineGap
            self.maxLineWords = maxLineWords; self.joinTolerance = joinTolerance
            self.maxWordSeconds = maxWordSeconds
        }
    }

    public let side: LiveAudioSide
    public let settings: Settings
    /// This side is final up to here.
    public private(set) var committedUntil: Double = 0
    /// The words shown but not yet committed (for display tests and the spike's stability count).
    public private(set) var tentative: [LiveWord] = []
    /// The words the latest `ingest` committed (each word appears here exactly once over a recording).
    public private(set) var newlyCommitted: [LiveWord] = []

    private var lastCommitted: LiveWord?
    /// The tentative word that straddled the last cut (it set `committedUntil` to its start).
    private var heldBack: LiveWord?
    private var openLine: [LiveWord] = []
    private var closedUnsent: [[LiveWord]] = []
    /// Start of the first non-final line of the previous update (the consumer still holds lines from there).
    private var pendingFrom: Double?

    public init(side: LiveAudioSide, settings: Settings = Settings()) {
        self.side = side
        self.settings = settings
    }

    /// Words this stitcher still holds; stays small however long the recording runs.
    public var retainedWordCount: Int {
        openLine.count + tentative.count + closedUnsent.reduce(0) { $0 + $1.count }
    }

    public mutating func ingest(_ decode: LiveWindowDecode) -> LiveTextUpdate {
        let cut = decode.commitAll ? decode.windowEnd : decode.windowEnd - settings.commitMargin
        // A word's end is capped at `maxWordSeconds` after its start. Parakeet glues a "." (or ",") it emits late,
        // at the end of the audio or at the next word, onto the word before it, so the last word of a sentence ended
        // at the window end however long the pause after it: it stayed tentative window after window, pinned
        // `committedUntil`, and once the pause was 14 s old the planner skipped past it and the word was lost (8 h
        // soak: 3 s skipped per loop of the file). Spoken words measured 0.96 s at most; only punctuated ones stretched.
        var candidates = decode.words
            .map { word -> LiveWord in
                var w = word
                w.end = min(w.end, w.start + settings.maxWordSeconds)
                return w
            }
            .sorted { $0.start < $1.start }
        // A word is new when its midpoint is past the committed time. The word that straddled the last cut was
        // never committed, and `committedUntil` is its start: a re-decode that places it a little earlier would
        // fail the midpoint test and be lost, so it is let through by its text and start.
        var straddlerTaken = false
        candidates = candidates.filter { word in
            if word.mid >= committedUntil - 1e-9 { return true }
            guard !straddlerTaken, let held = heldBack, Self.normalised(word.text) == Self.normalised(held.text),
                  abs(word.start - held.start) <= settings.joinTolerance else { return false }
            straddlerTaken = true
            return true
        }
        if let last = lastCommitted, let first = candidates.first,
           Self.normalised(first.text) == Self.normalised(last.text),
           first.start < last.end + settings.joinTolerance {
            candidates.removeFirst()
        }

        // Only the start-ordered PREFIX of words that end before the cut is committed: the first tentative word
        // ends it, and every word after it stays tentative too. A short word placed inside a longer one (times
        // that overlap or are not monotonic) can then never be committed ahead of, and again behind, that one.
        var newTentative: [LiveWord] = []
        newlyCommitted = []
        for word in candidates {
            if newTentative.isEmpty, decode.commitAll || word.end <= cut + 1e-9 {
                commit(word)
            } else {
                newTentative.append(word)
            }
        }
        tentative = newTentative

        var reached = decode.commitAll ? decode.windowEnd : cut
        if let straddler = newTentative.first, straddler.start < reached { reached = straddler.start }
        heldBack = newTentative.first.flatMap { $0.start < (decode.commitAll ? decode.windowEnd : cut) ? $0 : nil }
        committedUntil = max(committedUntil, reached)

        if !openLine.isEmpty, decode.commitAll || openLineIsSettled() {
            closedUnsent.append(openLine)
            openLine = []
        }
        return makeUpdate()
    }

    // MARK: private

    private mutating func commit(_ word: LiveWord) {
        if let last = openLine.last, startsNewLine(after: last, count: openLine.count, next: word) {
            closedUnsent.append(openLine)
            openLine = []
        }
        openLine.append(word)
        lastCommitted = word
        newlyCommitted.append(word)
    }

    /// The open line can get no further word: whatever comes next starts another line. Without this a line was
    /// final only once the same side spoke again, so in a two-sided call the other side's last line stayed
    /// tentative through one's own whole answer (p95 18-20 s in the 8-hour run) and its cue card came that late.
    private func openLineIsSettled() -> Bool {
        guard let last = openLine.last else { return false }
        if openLine.count >= settings.maxLineWords || Self.endsSentence(last.text) { return true }
        // Silence after the line, judged on COMMITTED time only: a tentative word after a gap proves nothing, the
        // next window may still hear a word in between (review of 5 Dec 2026). A later word has its midpoint past
        // `committedUntil` and is at most `maxWordSeconds` long, so it starts at most half of that before it.
        return committedUntil - last.end > settings.lineGap + settings.maxWordSeconds / 2
    }

    private func startsNewLine(after last: LiveWord, count: Int, next: LiveWord) -> Bool {
        next.start - last.end > settings.lineGap
            || count >= settings.maxLineWords
            || Self.endsSentence(last.text)
    }

    private mutating func makeUpdate() -> LiveTextUpdate {
        var lines = closedUnsent.map { line(of: $0, isFinal: true) }
        closedUnsent = []
        // The open line and the tentative words, grouped by the same rules; none of it is final yet.
        var group: [LiveWord] = []
        for word in openLine + tentative {
            if let last = group.last, startsNewLine(after: last, count: group.count, next: word) {
                lines.append(line(of: group, isFinal: false))
                group = []
            }
            group.append(word)
        }
        if !group.isEmpty { lines.append(line(of: group, isFinal: false)) }

        let candidates = [pendingFrom, lines.first?.start].compactMap { $0 }
        let replaceFrom = candidates.min() ?? committedUntil
        pendingFrom = lines.first(where: { !$0.isFinal })?.start
        return LiveTextUpdate(side: side, replaceFrom: replaceFrom, lines: lines)
    }

    private func line(of words: [LiveWord], isFinal: Bool) -> LiveTextLine {
        LiveTextLine(start: words.first?.start ?? committedUntil, end: words.map(\.end).max() ?? committedUntil,
                     text: words.map(\.text).joined(separator: " "), side: side, isFinal: isFinal)
    }

    /// Lower-case letters and digits only: how two decodes of the same word are compared.
    public static func normalised(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return last == "." || last == "?" || last == "!"
    }
}

/// The next window to decode: `[start, end]` in seconds; `skippedSeconds` of committed-side audio were never
/// decoded because decoding fell behind.
public struct LivePlannedWindow: Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var skippedSeconds: Double

    public init(start: Double, end: Double, skippedSeconds: Double) {
        self.start = start; self.end = end; self.skippedSeconds = skippedSeconds
    }
}

public struct LiveWindowPlanner: Sendable {
    public struct Settings: Equatable, Sendable {
        public var hop: Double
        public var minHop: Double
        public var maxHop: Double
        public var maxWindow: Double
        public var leftContext: Double

        public init(hop: Double, minHop: Double, maxHop: Double, maxWindow: Double, leftContext: Double) {
            self.hop = hop; self.minHop = minHop; self.maxHop = maxHop
            self.maxWindow = maxWindow; self.leftContext = leftContext
        }
    }

    public let settings: Settings
    /// Seconds of new audio between two decodes; adapts to how long decodes take.
    public private(set) var hop: Double
    private var lastEnd: Double = 0

    public init(settings: Settings) {
        self.settings = settings
        self.hop = settings.hop
    }

    /// The window to decode once `available` seconds of audio exist, or nil while less than a hop is new.
    public mutating func nextWindow(available: Double, committedUntil: Double) -> LivePlannedWindow? {
        guard available - lastEnd >= hop - 1e-9 else { return nil }
        let wanted = max(0, committedUntil - settings.leftContext)
        let earliest = max(0, available - settings.maxWindow)
        let start = max(wanted, earliest)
        lastEnd = available
        return LivePlannedWindow(start: start, end: available,
                                 skippedSeconds: max(0, earliest - committedUntil))
    }

    /// Feed how long the last decode took (wall clock seconds).
    public mutating func recordDecode(seconds: Double) {
        if seconds > hop * 0.5 {
            hop = min(settings.maxHop, hop * 2)
        } else if seconds < hop * 0.25 {
            hop = max(settings.minHop, hop / 2)
        }
    }
}

/// The newest `capacitySeconds` of one side's samples, in a fixed ring: appending never allocates once full, and
/// memory is the same after a minute or eight hours. Times count from the first sample ever appended.
public struct LiveSampleBuffer: Sendable {
    public let sampleRate: Double
    private var ring: [Float]
    private var written = 0          // samples ever appended

    public init(sampleRate: Double = 16_000, capacitySeconds: Double) {
        self.sampleRate = sampleRate
        self.ring = [Float](repeating: 0, count: max(1, Int(sampleRate * capacitySeconds)))
    }

    public var storedCount: Int { min(written, ring.count) }
    public var endTime: Double { Double(written) / sampleRate }
    public var startTime: Double { Double(written - storedCount) / sampleRate }

    public mutating func append(_ samples: [Float]) {
        let capacity = ring.count
        var source = samples[...]
        if source.count > capacity {                 // only the newest `capacity` can be kept
            written += source.count - capacity
            source = source.suffix(capacity)
        }
        var at = written % capacity
        ring.withUnsafeMutableBufferPointer { dst in
            for value in source {
                dst[at] = value
                at += 1
                if at == capacity { at = 0 }
            }
        }
        written += source.count
    }

    /// The samples of `[from, to)` that are still held (clipped; empty when none are).
    public func slice(from: Double, to: Double) -> [Float] {
        guard from.isFinite, to.isFinite else { return [] }
        // Clamp in Double first: `Int(1e300)` would trap too.
        let held = Double(written - storedCount), top = Double(written)
        let firstD = min(max(held, (from * sampleRate).rounded()), top)
        let lastD = min(max(held, (to * sampleRate).rounded()), top)
        let first = Int(firstD), last = Int(lastD)
        guard last > first else { return [] }
        let capacity = ring.count
        // The ring is at most two contiguous blocks: from `first % capacity` to its end, then from 0.
        let begin = first % capacity
        let count = last - first
        let firstBlock = min(count, capacity - begin)
        var out = Array(ring[begin..<(begin + firstBlock)])
        if count > firstBlock { out.append(contentsOf: ring[0..<(count - firstBlock)]) }
        return out
    }
}
