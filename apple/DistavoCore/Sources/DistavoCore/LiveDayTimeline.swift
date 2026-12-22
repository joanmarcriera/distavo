// LiveDayTimeline.swift — one live text over a whole day recording (`live_assist.day_mode`). Spec:
// docs/superpowers/specs/2026-12-22-day-live-assist-design.md, "The day's live session".
//
// A day is many takes and, within a take, the live model is loaded and released as calls come and go; each new
// transcriber counts from zero. So every line of the day is kept on ONE clock: seconds since the midnight before the
// session started (so `LiveTime.label` reads as the time of day, and it keeps growing past the next midnight).
//  - `offset(at:after:)`: what a new attachment's times are shifted by (`LiveTextUpdate.shifted(by:)`), never earlier
//    than the text already there, so a new transcriber can neither wipe nor hide it (`LiveAssistFeed.detach`).
//  - dividers: one where a meeting changes (a take change after quiet, or a new-meeting mark). One shows only under
//    some text, and of several with no text between them only the last, so nothing stacks up over a silent stretch.
//  - `currentLog`: what Catch me up and Ask read, the text since the last divider.
// Pure: no live text is written anywhere.

import Foundation

public struct LiveDayTimeline: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case takeChange, mark }

    public struct Divider: Equatable, Sendable {
        /// Seconds on the day's clock.
        public let at: Double
        public let source: Source
        let order: Int

        /// "14:32 · New meeting".
        public var label: String {
            let s = Int(max(0, at.isFinite ? at : 0))
            return String(format: "%02d:%02d \u{00B7} New meeting", s / 3600 % 24, s % 3600 / 60)
        }
    }

    public enum Row: Equatable, Sendable {
        case line(LiveTranscriptLine)
        case divider(Divider)
    }

    private let midnight: Date
    private var added = 0
    /// In time order.
    public private(set) var dividers: [Divider] = []

    public init(startedAt: Date, calendar: Calendar = .current) {
        midnight = calendar.startOfDay(for: startedAt)
    }

    public func seconds(for date: Date) -> Double { max(0, date.timeIntervalSince(midnight)) }

    public func offset(at date: Date, after log: LiveTranscriptLog) -> Double {
        let now = seconds(for: date)
        guard let end = log.lastEnd else { return now }
        return max(now, end + 0.001)
    }

    public mutating func meetingChanged(at seconds: Double, source: Source) {
        guard seconds.isFinite else { return }
        added += 1
        let divider = Divider(at: seconds, source: source, order: added)
        dividers.insert(divider, at: dividers.firstIndex { $0.at > seconds } ?? dividers.count)
    }

    /// The owner removed the last new-meeting mark.
    public mutating func removeLastMark() {
        let marks = dividers.indices.filter { dividers[$0].source == .mark }
        guard let last = marks.max(by: { dividers[$0].order < dividers[$1].order }) else { return }
        dividers.remove(at: last)
    }

    public func currentLog(_ log: LiveTranscriptLog) -> LiveTranscriptLog {
        guard let from = dividers.last?.at else { return log }
        var out = LiveTranscriptLog()
        for line in log.lines where line.start >= from { out.append(line) }
        return out
    }

    /// Lines and dividers in time order; nothing at all when there is no text.
    public func rows(_ lines: [LiveTranscriptLine]) -> [Row] {
        guard !lines.isEmpty else { return [] }
        var out: [Row] = []
        var pending: Divider?
        var next = 0
        for line in lines {
            while next < dividers.count, dividers[next].at <= line.start {
                pending = dividers[next]
                next += 1
            }
            // Nothing above it = nothing to divide.
            if let divider = pending, !out.isEmpty { out.append(.divider(divider)) }
            pending = nil
            out.append(.line(line))
        }
        if next < dividers.count, let last = dividers.last { out.append(.divider(last)) }
        return out
    }
}

extension LiveTextUpdate {
    /// The same update on a clock that began `offset` seconds earlier.
    public func shifted(by offset: Double) -> LiveTextUpdate {
        LiveTextUpdate(side: side, replaceFrom: max(0, replaceFrom) + offset,
                       lines: lines.map { LiveTextLine(start: $0.start + offset, end: $0.end + offset,
                                                       text: $0.text, side: $0.side, isFinal: $0.isFinal) })
    }
}
