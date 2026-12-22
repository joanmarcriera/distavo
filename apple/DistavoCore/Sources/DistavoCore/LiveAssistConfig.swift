// LiveAssistConfig.swift — the `live_assist` section of the config (live assist during a recording).
// Spec: docs/live-assist.md.
//
// Live assist is three opt-in helpers that work from a transcript made WHILE a recording runs:
//  - cue cards: the owner's own Markdown cards, shown when the other side says one of the card's triggers
//    (`CueCards.swift`; deterministic, no model);
//  - catch me up: three short lines about the last few minutes (`LiveCatchUp.swift`, local model);
//  - ask: a typed question answered from the call so far (`LiveAsk.swift`, local model, local-only guard).
//
// Inert-until-switched-on rule: EVERYTHING decodes to off for a config predating the section, and
// `Config.recommendedForThisMac()` leaves it off too. `enabled` is the master switch: the per-feature flags
// only count when it is on (`cueCardsOn`, `catchUpOn`, `askOn`), so one switch turns the whole thing off
// without forgetting which features the owner had chosen.
//
// Live coach (three more deterministic helpers, no model; each counts only while `enabled` is on):
//  - `open_question`: the other side's last question, pinned at the top of the panel (`LiveOpenQuestion.swift`);
//  - `talk_balance`: one quiet line with the owner's share of the talk and the current monologue
//    (`LiveTalkBalance.swift`); `monologue_seconds` (default 150, 30...900, config file only) is when that line
//    turns to a highlight colour;
//  - `points_to_cover`: the owner's "[ ]" Quick Notes lines, ticked as they come up (`PointsToCover.swift`).
//
// `day_mode` (off on decode and for fresh installs; counts only while `enabled` is on; Direct edition): live assist
// also runs during a day recording. Spec: docs/superpowers/specs/2026-12-22-day-live-assist-design.md.
//
// Ranges (clamped on init and on decode, a wrong-typed value falls back to its default, never fails the config):
//  - `catch_up_minutes` 1...15 (default 3);
//  - `max_cards_shown` 1...5 (default 2);
//  - `card_cooldown_seconds` 0...3600 (default 300; 0 = a card may come up again at once).
// `cue_cards_folder` (default "cue-cards") goes through `Config.resolvePath`: `~` expands, an absolute path is
// kept, a bare name lives under the data base dir (`~/Documents/Distavo`). Blank = the default name.

import Foundation

public struct LiveAssistConfig: Codable, Equatable, Sendable {
    /// Master switch. Off = nothing of live assist runs, whatever the flags below say.
    public var enabled: Bool
    public var cueCards: Bool
    public var catchUp: Bool
    public var ask: Bool
    public var cueCardsFolder: String
    public var catchUpMinutes: Int
    public var maxCardsShown: Int
    public var cardCooldownSeconds: Int
    public var openQuestion: Bool
    public var talkBalance: Bool
    public var pointsToCover: Bool
    public var monologueSeconds: Int
    public var dayMode: Bool

    public static let defaultCueCardsFolder = "cue-cards"
    public static let catchUpMinutesRange = 1...15
    public static let maxCardsShownRange = 1...5
    public static let cardCooldownRange = 0...3600
    public static let defaultMonologueSeconds = 150
    public static let monologueSecondsRange = 30...900

    enum CodingKeys: String, CodingKey {
        case enabled
        case cueCards = "cue_cards"
        case catchUp = "catch_up"
        case ask
        case cueCardsFolder = "cue_cards_folder"
        case catchUpMinutes = "catch_up_minutes"
        case maxCardsShown = "max_cards_shown"
        case cardCooldownSeconds = "card_cooldown_seconds"
        case openQuestion = "open_question"
        case talkBalance = "talk_balance"
        case pointsToCover = "points_to_cover"
        case monologueSeconds = "monologue_seconds"
        case dayMode = "day_mode"
    }

    public init(enabled: Bool = false, cueCards: Bool = false, catchUp: Bool = false, ask: Bool = false,
                cueCardsFolder: String = LiveAssistConfig.defaultCueCardsFolder,
                catchUpMinutes: Int = 3, maxCardsShown: Int = 2, cardCooldownSeconds: Int = 300,
                openQuestion: Bool = false, talkBalance: Bool = false, pointsToCover: Bool = false,
                monologueSeconds: Int = LiveAssistConfig.defaultMonologueSeconds, dayMode: Bool = false) {
        self.dayMode = dayMode
        self.openQuestion = openQuestion
        self.talkBalance = talkBalance
        self.pointsToCover = pointsToCover
        self.monologueSeconds = Self.clamp(monologueSeconds, Self.monologueSecondsRange)
        self.enabled = enabled
        self.cueCards = cueCards
        self.catchUp = catchUp
        self.ask = ask
        self.cueCardsFolder = cueCardsFolder
        self.catchUpMinutes = Self.clamp(catchUpMinutes, Self.catchUpMinutesRange)
        self.maxCardsShown = Self.clamp(maxCardsShown, Self.maxCardsShownRange)
        self.cardCooldownSeconds = Self.clamp(cardCooldownSeconds, Self.cardCooldownRange)
    }

    public init(from decoder: Decoder) throws {
        let d = LiveAssistConfig()
        guard let c = try? decoder.container(keyedBy: CodingKeys.self) else { self = d; return }
        func bool(_ k: CodingKeys, _ fallback: Bool) -> Bool {
            (try? c.decodeIfPresent(Bool.self, forKey: k)).flatMap { $0 } ?? fallback
        }
        func int(_ k: CodingKeys, _ fallback: Int) -> Int {
            (try? c.decodeIfPresent(Int.self, forKey: k)).flatMap { $0 } ?? fallback
        }
        enabled = bool(.enabled, d.enabled)
        cueCards = bool(.cueCards, d.cueCards)
        catchUp = bool(.catchUp, d.catchUp)
        ask = bool(.ask, d.ask)
        cueCardsFolder = (try? c.decodeIfPresent(String.self, forKey: .cueCardsFolder)).flatMap { $0 } ?? d.cueCardsFolder
        catchUpMinutes = Self.clamp(int(.catchUpMinutes, d.catchUpMinutes), Self.catchUpMinutesRange)
        maxCardsShown = Self.clamp(int(.maxCardsShown, d.maxCardsShown), Self.maxCardsShownRange)
        cardCooldownSeconds = Self.clamp(int(.cardCooldownSeconds, d.cardCooldownSeconds), Self.cardCooldownRange)
        openQuestion = bool(.openQuestion, d.openQuestion)
        talkBalance = bool(.talkBalance, d.talkBalance)
        pointsToCover = bool(.pointsToCover, d.pointsToCover)
        monologueSeconds = Self.clamp(int(.monologueSeconds, d.monologueSeconds), Self.monologueSecondsRange)
        dayMode = bool(.dayMode, d.dayMode)
    }

    static func clamp(_ v: Int, _ r: ClosedRange<Int>) -> Int { min(max(v, r.lowerBound), r.upperBound) }

    // MARK: Effective switches

    public var cueCardsOn: Bool { enabled && cueCards }
    public var catchUpOn: Bool { enabled && catchUp }
    public var askOn: Bool { enabled && ask }
    public var openQuestionOn: Bool { enabled && openQuestion }
    public var talkBalanceOn: Bool { enabled && talkBalance }
    public var pointsToCoverOn: Bool { enabled && pointsToCover }
    public var dayModeOn: Bool { enabled && dayMode }

    // MARK: Paths

    /// The cards folder, resolved like every other path setting. Blank = the default name.
    public var resolvedCueCardsFolder: URL {
        let trimmed = cueCardsFolder.trimmingCharacters(in: .whitespacesAndNewlines)
        return Config.resolvePath(trimmed.isEmpty ? Self.defaultCueCardsFolder : trimmed)
    }
}
