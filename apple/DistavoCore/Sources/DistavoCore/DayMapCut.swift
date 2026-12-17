// DayMapCut.swift — writing the day map's parts to disk (docs/superpowers/specs/2026-12-09-day-map-design.md,
// sections 2 and 3, and the amendment): one pass over the held-back take, the records that make the cut
// reversible, and the routing of what was typed and marked during the recording.
//
// `DayMap` says where a long take should be cut; this is the file side. It is not `TwoMeetingsSplit.splitPart`
// repeated, for two reasons found in review. A day has up to 15 cuts of a take of 5-10 GB, and `splitPart` copies
// the whole rest of the take once per cut. And the solo stretches are not next to each other, so they cannot be
// one contiguous cut: the day log is made of several ranges of the take, in order. So the take is read ONCE, in
// time order, and every chunk is appended to the temporary file of the output whose range it belongs to.
//
// Pure Foundation and AVFoundation, like `RecordingSplit`. Nothing here knows about the recorder, the queue,
// the recordings folder or a clock; the caller chooses the destination names (the recorder names a part by its
// own start) and passes them in.
//
// What `write` guarantees, and why:
//  1. It refuses, changing nothing, when: the destinations are not as many as the outputs, or one of them exists
//     or appears twice (`nameTaken`: a file is never overwritten); the file and the tick clock differ by more
//     than `TwoMeetingsSplit.maxClockDrift` (`clockMismatch`, rule 8 there: a stalled audio device makes the
//     ticks run ahead of or behind the file, and then the quiet seconds the map found are not where it thinks);
//     or the ranges of all outputs, sorted, do not run from the first frame to the end of the file without a
//     hole or an overlap, or one of them is empty (`rangesDoNotCover`). A hole would lose audio; an overlap
//     would put a frame in two files.
//  2. Seconds become frames as `RecordingSplit.cut` does it (`Int64((seconds * rate).rounded())`), so the end of
//     one range and the start of the next, being the same number, are the same frame. The last range runs to
//     the real end of the file, whether the ticks said a little less or a little more (within the drift above):
//     every frame of the take is in exactly one output.
//  3. Outputs are written in the take's own format (the file settings of the take, no resampling, 16-bit stays
//     16-bit), under hidden `.split-<uuid>-<n>.part` names beside the take. Recovery of interrupted recordings
//     takes `.wav.part` only and the scanner takes recording extensions only, so neither sees them.
//  4. After the pass each temporary file is opened again and must hold exactly the frames of its ranges, and
//     together exactly the take's length (`framesMissing`). Any failure, `cancelled()` (polled once per 65 536
//     frames) included, removes the temporary files and leaves the take as it was.
//  5. Publishing: each temporary file is renamed to its destination, and only when all are in place is the take
//     removed. If a rename fails, or the take cannot be removed while it is still there, everything this call
//     published is removed again, the take stays and the call throws. If removing the take fails but it is no
//     longer there, the cut counts as done.
//
// The one window that remains: a crash or a power cut between the first rename and the removal of the take
// leaves the take AND its parts. Nothing is lost: the audio is twice on disk, and the take is still the
// held-back `.wav.part` that start-up recovery saves as one recording, as for any crash before this call. The
// parts are then also real recordings, so the owner may find the same hour twice; that is the price of never
// being without the original. A crash before the first rename leaves only hidden temporary files and the take.
//
// The caller saves `DayMapRecord` for every output BEFORE calling `write` and removes them when it throws: a part
// must never exist without the record that says how to put the take back together (design, "Must never
// happen"). The record holds seconds, not frames; it is enough for a frame-exact rebuild because the rounding of
// rule 2 is fixed and the last range always runs to the end of the file. `DayLogRecord` only places headings in
// the note, so it may be saved before `write` from `rangeOffsets(of:)` (at most a frame per stretch off) or
// after it from `Written.File.rangeOffsets` (exact); it is not needed to rebuild the take.
// CAVEAT (review 2026-12-09): that holds for the files this writer leaves. The app then finalises each part like
// any take (`StereoBalancer`, `TrailingSilence.trim`), which changes gain and drops a long silent end, so the
// published parts are NOT frame for frame the take; the record still says where each part sat in it.
//
// Sidecars (`route`): Quick Notes lines and key moments typed or marked at a time of the take go to the output
// whose range holds that time, re-timed to that output's file; for the day log the time is the offset of the
// range inside the file plus the time inside the range. A time on a cut belongs to the part that starts there; a
// time past the last range stays in the last output, at its end. The typed people (`ScratchpadNotes.people`) are
// not timed: they stay with the first conversation (or with the first output when there is no conversation), and
// the day log never gets them. An output that receives nothing gets no sidecar. The take's own sidecars are
// removed only after every sidecar of every output has been written; a write that fails removes what this call
// wrote, gives back what it overwrote (an output may be named like the take, and then its sidecar replaces the
// take's) and leaves the take's sidecars as they were.

import AVFoundation
import Foundation

public enum DayMapCut {

    public enum CutError: Error, Equatable {
        case countMismatch, nameTaken, clockMismatch, rangesDoNotCover, framesMissing
        /// A rename failed; what was published has been removed again. The text is the system's reason.
        case publishFailed(String)
        /// The take could not be removed; what was published has been removed again and the take stays.
        case takeNotRemoved(String)
    }

    /// What was written, in the order of the outputs given.
    public struct Written: Equatable, Sendable {
        public struct File: Equatable, Sendable {
            public var destination: URL
            public var frames: Int64
            /// Where each range of the output begins inside the file, in seconds, in the order of its ranges.
            public var rangeOffsets: [Double]
        }
        public var files: [File]
        public var sampleRate: Double
        /// The length of the take: the sum over all outputs.
        public var totalFrames: Int64
    }

    /// How many frames are read and written at a time.
    static let chunkFrames: AVAudioFrameCount = 1 << 16

    /// Where each range of `output` begins inside its file, from the ranges in seconds. A frame at most apart
    /// per range from what `write` reports, which is counted in frames.
    public static func rangeOffsets(of output: DayMap.Output) -> [Double] {
        var at = 0.0
        return output.ranges.map { r in defer { at += r.upperBound - r.lowerBound }; return at }
    }

    // MARK: The pass

    /// Cuts the take at `part` (a `.wav.part` held back at Stop) into `outputs`, `destinations[i]` receiving
    /// `outputs[i]`; see the header for what is refused and for the order of publishing. Returns what was
    /// written. Runs on the caller's thread for as long as the copy takes: call it off the main actor.
    @discardableResult
    public static func write(part: URL, outputs: [DayMap.Output], destinations: [URL], tickDuration: Double,
                             cancelled: () -> Bool = { false }) throws -> Written {
        try perform(part: part, outputs: outputs, destinations: destinations, tickDuration: tickDuration,
                    cancelled: cancelled,
                    rename: { try FileManager.default.moveItem(at: $0, to: $1) },
                    removeTake: { try FileManager.default.removeItem(at: $0) })
    }

    /// `write` with the two file operations that can fail after the long copy as parameters, so a test can fail
    /// them on purpose.
    @discardableResult
    static func perform(part: URL, outputs: [DayMap.Output], destinations: [URL], tickDuration: Double,
                        cancelled: () -> Bool,
                        rename: (URL, URL) throws -> Void,
                        removeTake: (URL) throws -> Void) throws -> Written {
        let fm = FileManager.default
        guard destinations.count == outputs.count else { throw CutError.countMismatch }
        var seen = Set<String>()
        for d in destinations {
            guard !fm.fileExists(atPath: d.path), seen.insert(d.standardizedFileURL.path).inserted else {
                throw CutError.nameTaken
            }
        }

        let reader = try AVAudioFile(forReading: part, commonFormat: .pcmFormatFloat32, interleaved: false)
        let rate = reader.processingFormat.sampleRate
        let length = reader.length
        guard abs(Double(length) / rate - tickDuration) <= TwoMeetingsSplit.maxClockDrift else {
            throw CutError.clockMismatch
        }
        let segments = try plan(outputs: outputs, rate: rate, length: length)
        var expected = [Int64](repeating: 0, count: outputs.count)
        for s in segments { expected[s.output] += s.end - s.start }

        let id = UUID().uuidString
        let folder = part.deletingLastPathComponent()
        let temps = outputs.indices.map { folder.appendingPathComponent(".split-\(id)-\($0).part") }
        func removeTemps() { for t in temps { try? fm.removeItem(at: t) } }

        do {
            try copy(reader: reader, segments: segments, temps: temps, expected: expected, cancelled: cancelled)
        } catch {
            removeTemps()
            throw error
        }

        // Publishing. Everything this call publishes is remembered, so a failure can take it back.
        var published: [URL] = []
        func takeBack() {
            for url in published { try? fm.removeItem(at: url) }
            removeTemps()
        }
        for (i, temp) in temps.enumerated() {
            do { try rename(temp, destinations[i]) }
            catch {
                takeBack()
                throw CutError.publishFailed(error.localizedDescription)
            }
            published.append(destinations[i])
        }
        do { try removeTake(part) }
        catch {
            if fm.fileExists(atPath: part.path) {
                takeBack()
                throw CutError.takeNotRemoved(error.localizedDescription)
            }
        }

        var offsets = [[Double]](repeating: [], count: outputs.count)
        var at = [Int64](repeating: 0, count: outputs.count)
        for s in segments.sorted(by: { ($0.output, $0.range) < ($1.output, $1.range) }) {
            offsets[s.output].append(Double(at[s.output]) / rate)
            at[s.output] += s.end - s.start
        }
        return Written(files: outputs.indices.map { .init(destination: destinations[$0], frames: expected[$0], rangeOffsets: offsets[$0]) },
                       sampleRate: rate, totalFrames: length)
    }

    /// One range of one output, in frames of the take.
    private struct Segment {
        var output: Int
        /// Position of the range among the output's own ranges.
        var range: Int
        var start: Int64
        var end: Int64
    }

    /// The ranges of every output as frames, in time order, checked to run from frame 0 to the last frame of the
    /// file with nothing between them. The end of the last one becomes the end of the file.
    private static func plan(outputs: [DayMap.Output], rate: Double, length: Int64) throws -> [Segment] {
        var segments: [Segment] = []
        var times: [Double] = []
        for (o, output) in outputs.enumerated() {
            guard !output.ranges.isEmpty else { throw CutError.rangesDoNotCover }
            for (k, r) in output.ranges.enumerated() {
                guard r.lowerBound.isFinite, r.upperBound.isFinite, r.lowerBound >= 0 else { throw CutError.rangesDoNotCover }
                segments.append(Segment(output: o, range: k, start: Int64((r.lowerBound * rate).rounded()),
                                        end: Int64((r.upperBound * rate).rounded())))
                times.append(r.lowerBound)
            }
        }
        guard !segments.isEmpty else { throw CutError.rangesDoNotCover }
        let order = segments.indices.sorted { (times[$0], segments[$0].start) < (times[$1], segments[$1].start) }
        var sorted = order.map { segments[$0] }
        guard let last = sorted.last,
              abs(Double(last.end) / rate - Double(length) / rate) <= TwoMeetingsSplit.maxClockDrift else {
            throw CutError.rangesDoNotCover
        }
        sorted[sorted.count - 1].end = length
        var cursor: Int64 = 0
        for s in sorted {
            guard s.start == cursor, s.start < length, s.end > s.start else { throw CutError.rangesDoNotCover }
            cursor = s.end
        }
        guard cursor == length else { throw CutError.rangesDoNotCover }
        return sorted
    }

    /// The pass itself: reads the take once, front to back, and appends each chunk to its output's temporary file.
    private static func copy(reader: AVAudioFile, segments: [Segment], temps: [URL], expected: [Int64],
                             cancelled: () -> Bool) throws {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: reader.processingFormat, frameCapacity: chunkFrames) else {
            throw CutError.framesMissing
        }
        var writers = [AVAudioFile?](repeating: nil, count: temps.count)
        var counted = [Int64](repeating: 0, count: temps.count)
        reader.framePosition = 0
        for s in segments {
            var remaining = s.end - s.start
            while remaining > 0 {
                if cancelled() { throw CancellationError() }
                let want = AVAudioFrameCount(min(Int64(chunkFrames), remaining))
                try reader.read(into: buffer, frameCount: want)   // may return fewer frames than asked
                guard buffer.frameLength > 0 else { throw CutError.framesMissing }
                if writers[s.output] == nil {
                    writers[s.output] = try AVAudioFile(forWriting: temps[s.output], settings: reader.fileFormat.settings,
                                                        commonFormat: .pcmFormatFloat32, interleaved: false)
                }
                try writers[s.output]!.write(from: buffer)
                counted[s.output] += Int64(buffer.frameLength)
                remaining -= Int64(buffer.frameLength)
            }
        }
        writers = []   // closes the files: what is on disk is what is measured next
        for (i, temp) in temps.enumerated() {
            let onDisk = try AVAudioFile(forReading: temp).length
            guard counted[i] == expected[i], onDisk == expected[i] else { throw CutError.framesMissing }
        }
        guard expected.reduce(0, +) == reader.length else { throw CutError.framesMissing }
    }

    // MARK: Records

    /// The record of each output (`<base>.daymap.json`), in the order of `outputs`. `bases[i]` names output `i`;
    /// every record lists all the bases in the time order of the outputs, whatever order they were given in.
    /// Nothing is made when the counts differ.
    public static func records(take: String, takeStart: Date?, outputs: [DayMap.Output], bases: [String],
                               unattended: Bool) -> [DayMapRecord] {
        guard bases.count == outputs.count else { return [] }
        let siblings = outputs.indices.sorted { outputs[$0].start < outputs[$1].start }.map { bases[$0] }
        return outputs.indices.map { i in
            DayMapRecord(take: take, takeStart: takeStart, kind: outputs[i].kind,
                         ranges: outputs[i].ranges.map { .init(start: $0.lowerBound, end: $0.upperBound) },
                         siblings: siblings, unattended: unattended)
        }
    }

    /// Saves every record, or none: a record that cannot be written removes the ones this call wrote.
    public static func saveRecords(_ records: [DayMapRecord], workDir: URL, bases: [String]) throws {
        guard records.count == bases.count else { throw CutError.countMismatch }
        var written: [String] = []
        do {
            for (record, base) in zip(records, bases) {
                try record.save(workDir: workDir, base: base)
                written.append(base)
            }
        } catch {
            for base in written { DayMapRecord.delete(workDir: workDir, base: base) }
            throw error
        }
    }

    // MARK: Typed notes and key moments

    /// One range of the take as the place it ends up in.
    private struct Slot {
        var output: Int
        var lower: Double
        var length: Double
        /// Where the range begins inside its output's file.
        var offset: Double
    }

    /// Sends what was typed and marked during the recording to the output its time falls in (see the header).
    /// `bases[i]` and `sources[i]` belong to `outputs[i]`; `sources[i]` is the recordings-relative path the
    /// key-moment sidecar records. Returns how many typed lines and key moments were routed.
    @discardableResult
    public static func route(workDir: URL, takeBase: String, outputs: [DayMap.Output], bases: [String],
                             sources: [String]) throws -> (lines: Int, marks: Int) {
        guard bases.count == outputs.count, sources.count == outputs.count else { throw CutError.countMismatch }
        guard !outputs.isEmpty else { return (0, 0) }
        let fm = FileManager.default

        var slots: [Slot] = []
        for (o, output) in outputs.enumerated() {
            for (r, offset) in zip(output.ranges, rangeOffsets(of: output)) {
                slots.append(Slot(output: o, lower: r.lowerBound, length: r.upperBound - r.lowerBound, offset: offset))
            }
        }
        guard !slots.isEmpty else { throw CutError.countMismatch }
        slots.sort { $0.lower < $1.lower }
        /// The output holding take time `t` and the time inside its file. A time before the first range, or in a
        /// hole between ranges, goes to the range before (or the first), never nowhere.
        func place(_ t: Double) -> (output: Int, time: Double) {
            let slot = slots.last(where: { $0.lower <= t }) ?? slots[0]
            return (slot.output, slot.offset + min(max(0, t - slot.lower), slot.length))
        }

        // What the take left behind. A file that cannot be read is left alone, and so is its content.
        let notesURL = ScratchpadNotes.url(workDir: workDir, base: takeBase)
        let marksURL = RecordingBookmarks.url(workDir: workDir, base: takeBase)
        // Raw decode: `ScratchpadNotes.load` applies the prompt caps, which are per note, not per recording.
        let notes = (try? Data(contentsOf: notesURL)).flatMap { try? JSONDecoder().decode(ScratchpadNotes.self, from: $0) }
        let marks = (try? Data(contentsOf: marksURL)).flatMap { try? JSONDecoder().decode(RecordingBookmarks.self, from: $0) }?.sanitised()

        var lines = [[ScratchpadNotes.Line]](repeating: [], count: outputs.count)
        for line in notes?.lines ?? [] {
            var l = line
            let at = place(Double(line.offsetSeconds))
            l.offsetSeconds = max(0, Int(at.time.rounded(.down)))
            lines[at.output].append(l)
        }
        var moments = [[RecordingBookmarks.Mark]](repeating: [], count: outputs.count)
        for mark in marks?.marks ?? [] {
            let at = place(mark.offsetSeconds)
            moments[at.output].append(.init(offsetSeconds: (at.time * 10).rounded() / 10, label: mark.label))
        }
        let peopleOwner = outputs.firstIndex { $0.kind == .conversation } ?? 0
        let people = notes?.cleanPeople == nil ? nil : notes?.people

        // The writes, in the order of the outputs, each remembering what it replaced.
        var plan: [(url: URL, write: () throws -> Void)] = []
        for i in outputs.indices {
            let carriesPeople = i == peopleOwner && people != nil
            if !lines[i].isEmpty || carriesPeople {
                var out = ScratchpadNotes(lines: lines[i], people: carriesPeople ? people : nil)
                out.version = notes?.version ?? out.version
                let base = bases[i]
                plan.append((ScratchpadNotes.url(workDir: workDir, base: base), { try out.save(workDir: workDir, base: base) }))
            }
            if !moments[i].isEmpty {
                let out = RecordingBookmarks(marks: moments[i], source: sources[i])
                let base = bases[i]
                plan.append((RecordingBookmarks.url(workDir: workDir, base: base), { try out.save(workDir: workDir, base: base) }))
            }
        }
        var done: [(url: URL, previous: Data?)] = []
        do {
            for item in plan {
                let previous = try? Data(contentsOf: item.url)
                try item.write()
                done.append((item.url, previous))
            }
        } catch {
            for d in done.reversed() {
                if let previous = d.previous { try? previous.write(to: d.url, options: .atomic) }
                else { try? fm.removeItem(at: d.url) }
            }
            throw error
        }

        // Only now are the take's own sidecars consumed, except a file an output has just taken over.
        let written = Set(plan.map { $0.url.standardizedFileURL.path })
        if notes != nil, !written.contains(notesURL.standardizedFileURL.path) { try? fm.removeItem(at: notesURL) }
        if marks != nil, !written.contains(marksURL.standardizedFileURL.path) { try? fm.removeItem(at: marksURL) }
        return (lines.reduce(0) { $0 + $1.count }, moments.reduce(0) { $0 + $1.count })
    }
}

// MARK: - `<base>.daymap.json`

/// What a part of a cut take remembers about the cut: the take it came from and which seconds of it it holds,
/// written for EVERY output (`DayMapCut`). With the records of all siblings the take can be rebuilt frame for
/// frame from its parts; a command that does so is not part of this design, the record that makes it possible is.
/// Numbers and names only, no text of the recording. Work-folder sidecar keyed `<base>.*`, so it moves with
/// `CalendarMatch.moveSidecars` and is deleted with the recording (`DayModeDisposal.sidecarKinds`).
public struct DayMapRecord: Codable, Equatable, Sendable {
    /// A range of the take, in seconds from its start.
    public struct Span: Codable, Equatable, Sendable {
        public var start: Double
        public var end: Double
        public init(start: Double, end: Double) { self.start = start; self.end = end }
    }

    public var version: Int
    /// File name of the take the part was cut from.
    public var take: String
    /// When the take began, when known (ISO 8601, whole seconds).
    public var takeStart: Date?
    /// `conversation` or `solo` (the day log); never `silence`, which has no part of its own.
    public var kind: DayMap.Kind
    /// This output's ranges of the take, in order. A conversation has one; the day log has one per stretch.
    public var ranges: [Span]
    /// The bases of every output of this cut (this one included), in time order.
    public var siblings: [String]
    /// The cut was made without the owner (a forgotten take), not from the window.
    public var unattended: Bool

    public init(take: String, takeStart: Date?, kind: DayMap.Kind, ranges: [Span], siblings: [String], unattended: Bool) {
        self.version = 1
        self.take = take; self.takeStart = takeStart; self.kind = kind; self.ranges = ranges
        self.siblings = siblings; self.unattended = unattended
    }

    public static func url(workDir: URL, base: String) -> URL { workDir.appendingPathComponent("\(base).daymap.json") }

    /// nil when there is no record or it cannot be read.
    public static func load(workDir: URL, base: String) -> DayMapRecord? {
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(DayMapRecord.self, from: data)
    }

    /// Atomic write.
    public func save(workDir: URL, base: String) throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(workDir: workDir, base: base), options: .atomic)
    }

    /// Missing is fine.
    public static func delete(workDir: URL, base: String) {
        try? FileManager.default.removeItem(at: url(workDir: workDir, base: base))
    }
}

// MARK: - `<base>.daylog.json`

/// Marks a recording as a day log (`DayMapCut`, design section 3): all the solo stretches of one take, one after
/// the other. For each stretch the offset inside the file, the offset in the take and its length, so the note can
/// head every stretch with the clock time it began. Written only for the solo output.
public struct DayLogRecord: Codable, Equatable, Sendable {
    public struct Stretch: Codable, Equatable, Sendable {
        /// Seconds from the start of the day log's file.
        public var offset: Double
        /// Seconds from the start of the take it was cut from.
        public var takeOffset: Double
        public var length: Double
        public init(offset: Double, takeOffset: Double, length: Double) {
            self.offset = offset; self.takeOffset = takeOffset; self.length = length
        }
    }

    public var version: Int
    /// When the take began, when known.
    public var takeStart: Date?
    public var stretches: [Stretch]

    public init(takeStart: Date?, stretches: [Stretch]) {
        self.version = 1; self.takeStart = takeStart; self.stretches = stretches
    }

    /// The stretches of `output`, whose ranges begin at `rangeOffsets` inside its file (`DayMapCut.Written`, or
    /// `DayMapCut.rangeOffsets(of:)` when only the map is at hand).
    public init(output: DayMap.Output, rangeOffsets: [Double], takeStart: Date?) {
        self.init(takeStart: takeStart,
                  stretches: zip(output.ranges, rangeOffsets).map {
                      Stretch(offset: $1, takeOffset: $0.lowerBound, length: $0.upperBound - $0.lowerBound)
                  })
    }

    /// The clock time a stretch began, nil when the take's start is not known.
    public func clockStart(of stretch: Stretch) -> Date? { takeStart?.addingTimeInterval(stretch.takeOffset) }

    public static func url(workDir: URL, base: String) -> URL { workDir.appendingPathComponent("\(base).daylog.json") }

    public static func load(workDir: URL, base: String) -> DayLogRecord? {
        guard let data = try? Data(contentsOf: url(workDir: workDir, base: base)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(DayLogRecord.self, from: data)
    }

    public func save(workDir: URL, base: String) throws {
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(workDir: workDir, base: base), options: .atomic)
    }

    public static func delete(workDir: URL, base: String) {
        try? FileManager.default.removeItem(at: url(workDir: workDir, base: base))
    }
}
