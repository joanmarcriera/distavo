// CueCards.swift — the owner's own cue cards, and the matcher that shows one when the OTHER side raises its
// topic. Spec: docs/live-assist.md.
//
// A card is one Markdown file in the cards folder (`live_assist.cue_cards_folder`):
//
//     ---
//     title: Price for 50 seats
//     triggers: price, pricing, how much, quant costa, cuánto cuesta
//     ---
//     The card text, Markdown, shown as is.
//
// Deterministic on purpose, no model: a card appears at once, and it can never show anything the owner did
// not write. Nothing here answers anything for the owner.
//
// PARSING (`CueCard.parse`, tolerant, never throws)
//  - Frontmatter is a first line `---` and a closing `---` line. Keys are case-insensitive: `title`, and
//    `triggers` (also `trigger`) as comma- or semicolon-separated text, `[a, b]`, or a `- item` list; entries
//    may be in quotes. No frontmatter, or one that is never closed = the whole file is the body, the title
//    is the file name without `.md`, and the card has no triggers, so it is never shown.
//  - Triggers are trimmed, empty ones and case-insensitive repeats dropped; at most `maxTriggers` (50) per
//    card, and a trigger longer than `maxTriggerCharacters` (80) is dropped.
//  - The body shown is capped at `maxBodyCharacters` = 1500 characters (the last one is "…" when cut,
//    `bodyWasCut` is set). A file is read up to `maxFileCharacters` (20 000) characters.
//
// LIBRARY (`CueCardLibrary.load(folder:files:)`): the file system is behind the `CueCardFiles` seam. Files
// starting with `_` or `.`, and files that do not end in `.md` (any case), are ignored (so `_template.md`
// is the owner's scratch space). Cards are sorted by file name (case-insensitive) and at most `maxCards`
// (200) are kept; the rest are counted in `skippedCount`. A folder that cannot be listed gives an empty
// library and a `problem`; a file that cannot be read is skipped and named in `unreadable`.
//
// MATCHING (`CueCardMatcher`): text and triggers are folded (case and diacritics, so "Cuánto" = "cuanto";
// Catalan and Spanish need that) and cut into words at every character that is not a letter or digit.
// A trigger is a sequence of words and matches a run of the same words:
//  - word boundaries: "price" does not fire on "priceless" or "pricey" (no stemming: list the forms you
//    want). The one tolerance is a regular plural on the LAST word of a trigger: a trailing "s" or "es", in
//    either direction, when the shorter word has 4 or more letters ("price" fires on "prices" and "prices" on
//    "price", "preu"/"preus", "precio"/"precios", "match"/"matches"; "new" does not fire on "news"). Only the
//    last word: "price list" fires on "price lists", not on "prices list";
//  - hyphens, apostrophes (straight or typographic) and the Catalan middle dot are boundaries: "price" fires
//    on "price-list", "oferta" on "l'oferta", "laboració" on "col·laboració"; a trigger written with the
//    same punctuation matches the same text;
//  - a trigger with fewer than `minTriggerCharacters` (3) letters/digits in all is ignored ("ai", "a b");
//  - a multi-word trigger may span two consecutive increments ("…how" / "much…"): the last words of the
//    previous increment are carried, but a match counts only when its LAST word is in the new increment (so
//    old words never re-fire a card once its cooldown has passed). The carry is dropped when the increment in
//    between was not eligible (the owner spoke) or when more than `maxCarrySeconds` (10) passed;
//  - only `.them` and `.unknown` text triggers (a card is for what the OTHER side raises); `includeMe`
//    also lets the owner's own words trigger;
//    In a room (`everySide`, LiveRoomMode.swift) a microphone line can be anybody, so it triggers too.
//  - one increment reads at most its newest `maxCharactersPerFeed` (20 000) characters;
//  - a card that was shown is not shown again for `cooldownSeconds` (default 300; 0 = it may come up again at
//    once, then it moves to the front instead of appearing twice, and revised text that is fed twice can
//    show it twice); at most `maxShown` cards (1...5, default 2) are held, newest first. Within one
//    increment a card whose trigger ends later in the text is newer; equal ends go to the longest trigger,
//    then the file name. A card stays in the stack until pushed out, `dismiss(id:)`ed or `clearShown()`ed;
//    only cards that made it into the stack get a cooldown stamp.
//  - Time: a non-finite timestamp ignores the whole feed; a timestamp earlier than one already seen is
//    treated as the latest one seen (a clock that goes backwards never shortens a cooldown).
//
// `CueCardLog` keeps which card came up when, for the footer line "Cue cards shown: …". It is only data and
// one renderer; the note does not use it yet.

import Foundation

// MARK: - Card

public struct CueCard: Equatable, Sendable {
    /// The file name, the card's identity.
    public let id: String
    public let title: String
    /// As the owner wrote them (trimmed, de-duplicated, bounded); the matcher decides which are usable.
    public let triggers: [String]
    /// Markdown, at most `maxBodyCharacters` characters.
    public let body: String
    public let bodyWasCut: Bool

    public static let maxBodyCharacters = 1500
    public static let maxTriggers = 50
    public static let maxTriggerCharacters = 80
    public static let maxFileCharacters = 20_000

    public init(id: String, title: String, triggers: [String], body: String, bodyWasCut: Bool = false) {
        self.id = id; self.title = title; self.triggers = triggers; self.body = body; self.bodyWasCut = bodyWasCut
    }

    public static func parse(fileName: String, contents: String) -> CueCard {
        var text = String(contents.prefix(maxFileCharacters + 1))
        if text.count > maxFileCharacters { text = String(text.prefix(maxFileCharacters)) }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = text.components(separatedBy: "\n")

        var title: String?
        var rawTriggers: [String] = []
        var body = text

        if let first = lines.first, first.trimmingCharacters(in: .whitespaces) == "---",
           let close = lines.indices.dropFirst().first(where: { lines[$0].trimmingCharacters(in: .whitespaces) == "---" }) {
            var inTriggerList = false
            for line in lines[1..<close] {
                let t = line.trimmingCharacters(in: .whitespaces)
                if inTriggerList, t.hasPrefix("-") {
                    rawTriggers.append(String(t.dropFirst()))
                    continue
                }
                inTriggerList = false
                guard let colon = t.firstIndex(of: ":") else { continue }
                let key = t[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch key {
                case "title":
                    title = unquote(value)
                case "triggers", "trigger":
                    if value.isEmpty { inTriggerList = true } else { rawTriggers += splitList(value) }
                default:
                    break
                }
            }
            body = lines[(close + 1)...].joined(separator: "\n")
        }

        body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        var cut = false
        if body.count > maxBodyCharacters {
            body = String(body.prefix(maxBodyCharacters - 1)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            cut = true
        }
        return CueCard(id: fileName, title: cleanTitle(title) ?? defaultTitle(fileName: fileName),
                       triggers: cleanTriggers(rawTriggers), body: body, bodyWasCut: cut)
    }

    static func defaultTitle(fileName: String) -> String {
        fileName.lowercased().hasSuffix(".md") ? String(fileName.dropLast(3)) : fileName
    }

    private static func cleanTitle(_ t: String?) -> String? {
        guard let t else { return nil }
        let s = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    private static func splitList(_ value: String) -> [String] {
        var v = value.trimmingCharacters(in: .whitespaces)
        if v.hasPrefix("["), v.hasSuffix("]") { v = String(v.dropFirst().dropLast()) }
        return v.split(whereSeparator: { $0 == "," || $0 == ";" }).map(String.init)
    }

    private static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard t.count >= 2, let f = t.first, let l = t.last, f == l, f == "\"" || f == "'" else { return t }
        return String(t.dropFirst().dropLast())
    }

    private static func cleanTriggers(_ raw: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for r in raw {
            let t = unquote(r.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !t.isEmpty, t.count <= maxTriggerCharacters else { continue }
            guard seen.insert(t.lowercased()).inserted else { continue }
            out.append(t)
            if out.count == maxTriggers { break }
        }
        return out
    }
}

// MARK: - Library

/// The file system as the library sees it. `list` gives file NAMES in a folder, `read` the contents of one file.
public struct CueCardFiles: Sendable {
    public var list: @Sendable (URL) throws -> [String]
    public var read: @Sendable (URL) throws -> String

    public init(list: @escaping @Sendable (URL) throws -> [String], read: @escaping @Sendable (URL) throws -> String) {
        self.list = list; self.read = read
    }

    public static let live = CueCardFiles(
        list: { try FileManager.default.contentsOfDirectory(atPath: $0.path) },
        read: { try readBounded($0) })

    /// A file larger than this is skipped (counted as unreadable), never read.
    public static let maxFileBytes = 200_000
    /// At most this many bytes are read of an accepted file (20 000 characters need at most 80 KB of UTF-8).
    public static let maxReadBytes = 80_000

    /// Reads one card file without trusting it: opened non-blocking and checked with `fstat` on the OPEN
    /// descriptor (no check-then-open gap), so a FIFO, a device, a directory or a symlink to one is refused without
    /// blocking; a regular file over `maxFileBytes` is refused; at most `maxReadBytes` are read and decoded
    /// lossily (invalid UTF-8 becomes U+FFFD, it does not fail the card). A symlink to a regular file is followed.
    static func readBounded(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoSuchFile) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= off_t(maxFileBytes) else {
            close(fd)
            throw CocoaError(.fileReadInvalidFileName)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let data = try handle.read(upToCount: maxReadBytes) ?? Data()
        try? handle.close()
        return String(decoding: data, as: UTF8.self)
    }
}

public struct CueCardLibrary: Equatable, Sendable {
    public let cards: [CueCard]
    /// Why nothing could be loaded (the folder is missing or unreadable), for a one-line message.
    public let problem: String?
    /// Cards beyond `maxCards`, not loaded.
    public let skippedCount: Int
    /// Files that could not be read.
    public let unreadable: [String]

    public static let maxCards = 200

    public static func load(folder: URL, files: CueCardFiles = .live) -> CueCardLibrary {
        let names: [String]
        do { names = try files.list(folder) } catch {
            return CueCardLibrary(cards: [], problem: "cannot read the cue cards folder \(folder.lastPathComponent)",
                                  skippedCount: 0, unreadable: [])
        }
        let eligible = names
            .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") && $0.lowercased().hasSuffix(".md") }
            .sorted { a, b in
                let (la, lb) = (a.lowercased(), b.lowercased())
                return la == lb ? a < b : la < lb
            }
        var cards: [CueCard] = [], unreadable: [String] = []
        for name in eligible.prefix(maxCards) {
            do {
                cards.append(CueCard.parse(fileName: name, contents: try files.read(folder.appendingPathComponent(name))))
            } catch {
                unreadable.append(name)
            }
        }
        return CueCardLibrary(cards: cards, problem: nil, skippedCount: max(0, eligible.count - maxCards), unreadable: unreadable)
    }
}

// MARK: - Matcher

/// A card on screen: what to show and why.
public struct CueCardShown: Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    public let bodyWasCut: Bool
    /// The trigger (as the owner wrote it) that brought it up.
    public let trigger: String
    /// Seconds from the start of the recording, on the matcher's monotonic clock.
    public let at: Double

    public init(id: String, title: String, body: String, bodyWasCut: Bool, trigger: String, at: Double) {
        self.id = id; self.title = title; self.body = body; self.bodyWasCut = bodyWasCut; self.trigger = trigger; self.at = at
    }
}

public struct CueCardUpdate: Equatable, Sendable {
    /// The cards to show now, newest first, at most `maxShown`.
    public let shown: [CueCardShown]
    /// The ones that came up on this feed, in the same order.
    public let newlyShown: [CueCardShown]
}

public struct CueCardMatcher: Sendable {
    public static let minTriggerCharacters = 3
    public static let maxCarrySeconds: Double = 10
    public static let maxCharactersPerFeed = 20_000

    public let maxShown: Int
    public let cooldownSeconds: Double
    public let includeMe: Bool
    public private(set) var shown: [CueCardShown] = []

    private struct Compiled {
        let cardIndex: Int
        let tokens: [String]
        /// The words the LAST token may be heard as: itself and its regular plural/singular forms (`lastWordForms`).
        let lastForms: Set<String>
        let original: String
        let weight: Int
    }

    private let cards: [CueCard]
    private let byFirstToken: [String: [Compiled]]
    private let carryLength: Int
    private var stamps: [String: Double] = [:]
    private var tail: [String] = []
    private var tailAt: Double = 0
    private var latest: Double = 0

    public init(cards: [CueCard], maxShown: Int = 2, cooldownSeconds: Double = 300, includeMe: Bool = false) {
        var seen = Set<String>()
        let unique = cards.filter { seen.insert($0.id).inserted }
        self.cards = unique
        self.maxShown = LiveAssistConfig.clamp(maxShown, LiveAssistConfig.maxCardsShownRange)
        self.cooldownSeconds = cooldownSeconds.isNaN ? 300 : min(max(cooldownSeconds, 0), 3600)
        self.includeMe = includeMe
        var index: [String: [Compiled]] = [:]
        var longest = 1
        for (i, card) in unique.enumerated() {
            for trigger in card.triggers {
                let tokens = Self.tokens(trigger)
                let weight = tokens.reduce(0) { $0 + $1.count }
                guard !tokens.isEmpty, weight >= Self.minTriggerCharacters else { continue }
                let compiled = Compiled(cardIndex: i, tokens: tokens, lastForms: Self.lastWordForms(tokens[tokens.count - 1]),
                                        original: trigger, weight: weight)
                if tokens.count == 1 {
                    // The only word is also the last one: it is found under every form it may be heard as.
                    for form in compiled.lastForms { index[form, default: []].append(compiled) }
                } else {
                    index[tokens[0], default: []].append(compiled)
                }
                longest = max(longest, tokens.count)
            }
        }
        self.byFirstToken = index
        self.carryLength = longest - 1
    }

    public init(cards: [CueCard], config: LiveAssistConfig, includeMe: Bool = false) {
        self.init(cards: cards, maxShown: config.maxCardsShown, cooldownSeconds: Double(config.cardCooldownSeconds),
                  includeMe: includeMe)
    }

    /// The forms the last word of a trigger is heard as: the word itself and its plural or singular, a trailing
    /// "s" or "es" (either direction), when the shorter of the two has 4 or more characters ("price"/"prices",
    /// "preu"/"preus", "match"/"matches"; "new"/"news" is not tolerated). Nothing else: no stemming, no verb forms.
    static func lastWordForms(_ word: String) -> Set<String> {
        var forms: Set<String> = [word]
        if word.count >= 4 { forms.insert(word + "s"); forms.insert(word + "es") }
        for suffix in ["s", "es"] where word.hasSuffix(suffix) && word.count - suffix.count >= 4 {
            forms.insert(String(word.dropLast(suffix.count)))
        }
        return forms
    }

    /// Case- and diacritic-folded words (letters and digits).
    static func tokens(_ text: String) -> [String] {
        SearchIndex.tokens(SearchIndex.fold(text))
    }

    @discardableResult
    public mutating func feed(_ line: LiveTranscriptLine, everySide: Bool = false) -> CueCardUpdate {
        feed(text: line.text, side: line.side, at: line.end, everySide: everySide)
    }

    @discardableResult
    public mutating func feed(text: String, side: LiveSide, at time: Double, everySide: Bool = false) -> CueCardUpdate {
        guard time.isFinite else { return CueCardUpdate(shown: shown, newlyShown: []) }
        let now = max(time, latest)
        latest = now
        guard side != .me || includeMe || everySide else {
            tail = []
            return CueCardUpdate(shown: shown, newlyShown: [])
        }
        if now - tailAt > Self.maxCarrySeconds { tail = [] }
        let words = Self.tokens(String(text.suffix(Self.maxCharactersPerFeed)))
        guard !words.isEmpty else { return CueCardUpdate(shown: shown, newlyShown: []) }
        tailAt = now

        let combined = tail + words
        let firstNew = tail.count
        // Best hit per card: the newest end, then the longest trigger.
        var best: [Int: (end: Int, weight: Int, trigger: String)] = [:]
        for i in combined.indices {
            guard let candidates = byFirstToken[combined[i]] else { continue }
            for c in candidates {
                let end = i + c.tokens.count - 1
                guard end < combined.count, end >= firstNew else { continue }
                if c.tokens.count > 1 {
                    guard combined[i..<end].elementsEqual(c.tokens.dropLast()), c.lastForms.contains(combined[end]) else { continue }
                }
                if let b = best[c.cardIndex], (b.end, b.weight) >= (end, c.weight) { continue }
                best[c.cardIndex] = (end, c.weight, c.original)
            }
        }
        tail = carryLength > 0 ? Array(combined.suffix(carryLength)) : []

        let ordered = best
            .filter { index, _ in
                guard let last = stamps[cards[index].id] else { return true }
                return now - last >= cooldownSeconds
            }
            .sorted { a, b in
                if a.value.end != b.value.end { return a.value.end > b.value.end }
                if a.value.weight != b.value.weight { return a.value.weight > b.value.weight }
                return cards[a.key].id < cards[b.key].id
            }
            .prefix(maxShown)
        let taken = ordered.map { index, hit -> CueCardShown in
            let card = cards[index]
            return CueCardShown(id: card.id, title: card.title, body: card.body, bodyWasCut: card.bodyWasCut,
                                trigger: hit.trigger, at: now)
        }
        for t in taken { stamps[t.id] = now }
        let takenIDs = Set(taken.map(\.id))
        shown = Array((taken + shown.filter { !takenIDs.contains($0.id) }).prefix(maxShown))
        return CueCardUpdate(shown: shown, newlyShown: taken)
    }

    /// The owner closed a card. Its cooldown keeps running.
    public mutating func dismiss(id: String) { shown.removeAll { $0.id == id } }

    public mutating func clearShown() { shown = [] }
}

// MARK: - Log

/// Which cards came up at what time during one recording (for the note footer later).
public struct CueCardLog: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let title: String
        public let at: Double
    }

    public private(set) var entries: [Entry] = []
    public static let maxCardsInLine = 20

    public init() {}

    public mutating func record(_ card: CueCardShown) {
        entries.append(Entry(id: card.id, title: card.title, at: card.at))
    }

    /// Logs what became newly visible in this update.
    public mutating func record(_ update: CueCardUpdate) {
        for c in update.newlyShown { record(c) }
    }

    /// "Cue cards shown: Price for 50 seats (12:04), Security (1:02:05)", a card shown twice listed once with
    /// both times, at most `maxCardsInLine` cards then "and N more"; nil when nothing was shown.
    public func footerLine() -> String? {
        guard !entries.isEmpty else { return nil }
        var order: [String] = [], titles: [String: String] = [:], times: [String: [Double]] = [:]
        for e in entries {
            if times[e.id] == nil { order.append(e.id); titles[e.id] = Self.cleanTitle(e.title, fallback: e.id) }
            times[e.id, default: []].append(e.at)
        }
        let parts = order.prefix(Self.maxCardsInLine).map { id in
            "\(titles[id] ?? id) (\(times[id, default: []].map(LiveTime.label).joined(separator: ", ")))"
        }
        var line = "Cue cards shown: " + parts.joined(separator: ", ")
        if order.count > Self.maxCardsInLine { line += ", and \(order.count - Self.maxCardsInLine) more" }
        return line
    }

    static func cleanTitle(_ t: String, fallback: String) -> String {
        let s = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return s.isEmpty ? fallback : s
    }
}
