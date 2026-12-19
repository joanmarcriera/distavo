// CockpitConfig.swift — the `cockpit` section of the config: the day cockpit's opt-in pieces (docs/day-board.md).
//
// Piece 1 is the day board: one window of today's finished sessions, the people in them with what is open, today's
// typed objectives and the open tasks of today's notes. Inert-until-switched-on rule: `day_board` decodes to
// false for a config predating the section (and for a wrong-typed value), and `Config.recommendedForThisMac()`
// leaves it off. Off means no menu item, no window, no timer, no file and no log line. The window itself exists in
// the Direct edition only; the key is read by every edition and does nothing in the others.
//
// Piece 2 is `spoken_proposals` (docs/superpowers/specs/2026-12-18-spoken-proposals-design.md): the board's "Heard
// today" section, proposals made from FINISHED sessions of today (a tick the owner said was done, a plan the owner
// spoke). Same rule: off on decode, for a wrong type, and for fresh installs; it counts only while `day_board` is on
// (`spokenProposalsActive`). Off means no section, no file, no log line and no extra scan work.

import Foundation

public struct CockpitConfig: Codable, Equatable, Sendable {
    public var dayBoard: Bool
    public var spokenProposals: Bool

    enum CodingKeys: String, CodingKey {
        case dayBoard = "day_board"
        case spokenProposals = "spoken_proposals"
    }

    public init(dayBoard: Bool = false, spokenProposals: Bool = false) {
        self.dayBoard = dayBoard
        self.spokenProposals = spokenProposals
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        dayBoard = (try? c.decodeIfPresent(Bool.self, forKey: .dayBoard)).flatMap { $0 } ?? false
        spokenProposals = (try? c.decodeIfPresent(Bool.self, forKey: .spokenProposals)).flatMap { $0 } ?? false
    }

    /// The spoken proposals run only on a board that is on.
    public var spokenProposalsActive: Bool { dayBoard && spokenProposals }
}
