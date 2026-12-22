// LiveAssistFeed.swift — turns the live transcriber's updates (`LiveTextUpdate`) into the live-assist log
// (`LiveTranscriptLog`). Spec: docs/live-assist.md and docs/live-transcript-spike.md ("Where the tap goes").
//
// Rules:
//  - An update replaces ONLY the lines of its own side that start at or after `replaceFrom`
//    (`LiveTranscriptLog.revise(side:from:with:)`; never the side-less call, which would wipe the other side).
//    `.microphone` = me, `.system` = them, `.mixed` = unknown.
//  - The log is not settled: the transcriber never resends a final line, so there is nothing to protect.
//  - `LiveTranscriptLine` has no "final" flag, so the feed keeps, per side, where that side's tentative text
//    begins (`isTentative`) for the panel to dim.
//  - `apply` returns the lines that became final in this update, each reported once per side (start later than
//    the last reported one). Only those feed the cue-card matcher: tentative text is revised, and matching it
//    would fire cards (and their cooldowns) on words that later disappear.
//  - "One room" (`room`, LiveRoomMode.swift): every update is told to it, and `refreshRoom` moves its clock while
//    nothing arrives.
//  - Echo: with the call on the speakers the microphone hears the other side too. `rawLog` keeps everything the
//    transcriber produced; `log` (what the panel's `tail`, the cue-card matcher, Catch me up and Ask read) is the
//    same without the "me" lines `LiveEchoFilter` calls an echo. The decision is made again after every update,
//    so it is reversible while a line is still being revised. `apply` does not report a hidden line.

import Foundation

public struct LiveAssistFeed: Sendable {
    /// Everything the transcriber produced, echoes included.
    public private(set) var rawLog = LiveTranscriptLog()
    /// `rawLog` without the echo lines: the text of the call as live assist reads it.
    public private(set) var log = LiveTranscriptLog()
    /// Whether "me" and "them" can be told apart (LiveRoomMode.swift).
    public private(set) var room = LiveRoomMode()
    private var tentativeFrom: [LiveSide: Double] = [:]
    private var lastReportedStart: [LiveSide: Double] = [:]

    public init() {}

    public static func side(_ side: LiveAudioSide) -> LiveSide {
        switch side {
        case .microphone: return .me
        case .system: return .them
        case .mixed: return .unknown
        }
    }

    @discardableResult
    public mutating func apply(_ update: LiveTextUpdate, now: Double? = nil) -> [LiveTranscriptLine] {
        guard update.replaceFrom.isFinite else { return [] }
        let side = Self.side(update.side)
        let from = max(0, update.replaceFrom)
        let shown = (start: log.lines.last?.start, end: log.lastEnd)   // what was on screen before this update
        let mine = update.lines.map { LiveTranscriptLine(start: $0.start, end: $0.end, text: $0.text, side: side) }
        rawLog.revise(side: side, from: from, with: mine)
        let echoes = LiveEchoFilter.echoIndices(in: rawLog.lines)
        log = Self.withoutEchoes(rawLog, echoes)

        tentativeFrom[side] = update.lines.filter { !$0.isFinal }.map(\.start).min()
        var reported: [LiveTranscriptLine] = []
        for (l, original) in zip(mine, update.lines) where original.isFinal {
            if let last = lastReportedStart[side], l.start <= last { continue }
            lastReportedStart[side] = l.start
            if side == .me, echoes.contains(where: { rawLog.lines[$0].start == l.start && rawLog.lines[$0].text == l.text }) { continue }
            reported.append(l)
        }
        room.observe(reported, now: Self.clock(now, log), shownStart: shown.start, shownEnd: shown.end,
                     lines: log.lines)
        return reported
    }

    /// Time passes without an update: true when the mode changed. A non-finite `now` changes nothing.
    @discardableResult
    public mutating func refreshRoom(now: Double) -> Bool {
        guard now.isFinite else { return false }
        return room.observe([], now: Self.clock(now, log), shownStart: log.lines.last?.start, shownEnd: log.lastEnd,
                            lines: log.lines)
    }

    private static func clock(_ now: Double?, _ log: LiveTranscriptLog) -> Double {
        let end = log.lastEnd ?? 0
        guard let now, now.isFinite else { return end }
        return max(now, end)
    }

    /// What Catch me up and Ask are handed (their `room` flag is `room.isRoom`). In a room the prompt drops every
    /// name. With sides, the microphone lines of an earlier room stretch are "unknown": they were never "me".
    public func promptLog(_ log: LiveTranscriptLog) -> LiveTranscriptLog {
        guard !room.isRoom, log.lines.contains(where: { $0.side == .me && room.isRoom(at: $0.start) }) else { return log }
        var out = LiveTranscriptLog()
        for var line in log.lines {
            if line.side == .me, room.isRoom(at: line.start) { line.side = .unknown }
            out.append(line)
        }
        return out
    }

    private static func withoutEchoes(_ raw: LiveTranscriptLog, _ echoes: Set<Int>) -> LiveTranscriptLog {
        guard !echoes.isEmpty else { return raw }
        var out = LiveTranscriptLog()
        for (i, l) in raw.lines.enumerated() where !echoes.contains(i) { out.append(l) }
        return out
    }

    /// The transcriber was released (a take change, or no call and no panel): nothing is being revised any more.
    public mutating func detach() {
        tentativeFrom = [:]
    }

    /// The line is still being revised by the transcriber (shown dimmed).
    public func isTentative(_ line: LiveTranscriptLine) -> Bool {
        guard let from = tentativeFrom[line.side] else { return false }
        return line.start >= from
    }

    /// The lines of `log` (echoes already hidden) that are no longer tentative, oldest first. What the live coach
    /// helpers (`LiveOpenQuestion`, `LiveTalkBalance`) read: computed from the current state each time, never from
    /// what `apply` reported, because a "me" line reported as final can be hidden as an echo a moment later (its
    /// "them" source may arrive up to 2 s after it).
    public var finalLines: [LiveTranscriptLine] {
        log.lines.filter { !isTentative($0) }
    }

    /// The newest `count` lines, oldest first.
    public func tail(_ count: Int) -> [LiveTranscriptLine] {
        Array(log.lines.suffix(max(0, count)))
    }
}
