// LiveRoomMode.swift — "one room": whether live assist can tell "me" from "them". Spec: docs/live-assist.md, "One room".
//
// Live assist knows who spoke by channel only: the microphone is "me", what the Mac plays is "them". When the call
// runs on another device (a phone or a second laptop on speaker) or people are in the room, every voice arrives on
// the microphone, so naming the lines would be a lie. It is not an option: it is the truth about the audio.
//
// Rules (each pinned by `LiveRoomModeTests`; pure, the clock is passed in):
//  - A live session STARTS in room mode.
//  - It has SIDES once the system-audio side carried speech: a FINAL `.them` line of `speechWords` (3) words or more.
//    A notification sound, music without words or a two-word line does not count; tentative text never does.
//  - It is a ROOM again when the newest such line ended `silenceSeconds` (300) ago or more. A non-finite clock
//    changes nothing.
//  - `changes` keeps where each stretch begins on the recording's clock, and a line belongs to the stretch its
//    START falls in, so LINES ALREADY SHOWN ARE NEVER RENAMED:
//     - room -> sides begins where the text shown before the update that brought the call's words ENDS (not where
//       its newest line starts: a tentative line is still revised and split, and no piece of it may gain a name);
//     - sides -> room begins when the five minutes ran out, or where a line running past that moment ends (never
//       inside a line already shown).
//    Two changes with no line starting between them cancel each other out.
//  - In the panel (`items`) a divider stands between two lines of different stretches, and at the bottom while the
//    newest stretch has no line yet. Nothing above = no divider.
//  - `balanceLines` (talk balance): every `.them` line, and `.me` lines only from a stretch with sides.

import Foundation

public struct LiveRoomMode: Equatable, Sendable {
    public static let silenceSeconds = 300.0
    public static let speechWords = 3
    /// What the talk balance's place says in a room.
    public static let balanceNote = "One microphone: Distavo can't tell who is talking."
    public static let sidesLabel = "Call audio heard: showing who is talking."
    public static let roomLabel = "No call audio for 5 minutes: not showing who is talking."

    public struct Change: Equatable, Sendable {
        /// Lines that start at or after this second belong to the new stretch.
        public let at: Double
        public let isRoom: Bool

        public var label: String { isRoom ? LiveRoomMode.roomLabel : LiveRoomMode.sidesLabel }
    }

    public enum Item: Equatable, Sendable {
        /// `named` = the line may carry "me" / "them" and its colour.
        case line(LiveTranscriptLine, named: Bool)
        case meeting(LiveDayTimeline.Divider)
        case mode(Change)
    }

    public private(set) var changes: [Change] = []
    /// End of the newest final `.them` line of `speechWords` words or more.
    private var heardEnd: Double?

    public init() {}

    /// The mode now.
    public var isRoom: Bool { changes.last?.isRoom ?? true }
    /// Where the current stretch began.
    public var since: Double { changes.last?.at ?? 0 }

    /// The mode of the stretch a line that starts at `start` belongs to.
    public func isRoom(at start: Double) -> Bool {
        changes.last(where: { $0.at <= start })?.isRoom ?? true
    }

    /// `finalLines`: the lines that just became final. `now`: the recording's clock. `shownStart` / `shownEnd`: the
    /// newest start and end of what was on screen before them (nil = nothing). `lines`: the log now.
    /// True = the mode changed.
    @discardableResult
    public mutating func observe(_ finalLines: [LiveTranscriptLine], now: Double, shownStart: Double?,
                                 shownEnd: Double?, lines: [LiveTranscriptLine]) -> Bool {
        for l in finalLines where l.side == .them && ConversationTurns.wordCount(l.text) >= Self.speechWords && l.end.isFinite {
            heardEnd = max(heardEnd ?? l.end, l.end)
        }
        guard now.isFinite, let heard = heardEnd else { return false }
        let room = now - heard >= Self.silenceSeconds
        guard room != isRoom else { return false }
        var at = max(shownStart.map(\.nextUp) ?? 0, shownEnd ?? 0)
        if room {
            let mark = heard + Self.silenceSeconds
            let straddling = lines.filter { $0.start < mark }.map(\.end).max() ?? mark
            at = max(at, mark, straddling)
        }
        if let last = changes.last, (shownStart ?? -1) < last.at {
            changes.removeLast()   // nothing was shown in it
        } else {
            changes.append(Change(at: at, isRoom: room))
        }
        return true
    }

    /// The panel's rows: the lines, the day's meeting dividers, and a divider where the mode changes.
    public func items(_ lines: [LiveTranscriptLine], day: LiveDayTimeline?) -> [Item] {
        var out: [Item] = []
        var last: Double?
        for row in day?.rows(lines) ?? lines.map(LiveDayTimeline.Row.line) {
            switch row {
            case .divider(let d): out.append(.meeting(d))
            case .line(let l):
                let room = isRoom(at: l.start)
                if let last, isRoom(at: last) != room, let change = changes.last(where: { $0.at <= l.start }) {
                    out.append(.mode(change))
                }
                out.append(.line(l, named: !room))
                last = l.start
            }
        }
        if let last, isRoom(at: last) != isRoom, let change = changes.last { out.append(.mode(change)) }
        return out
    }

    public func balanceLines(_ lines: [LiveTranscriptLine]) -> [LiveTranscriptLine] {
        lines.filter { $0.side != .me || !isRoom(at: $0.start) }
    }
}
