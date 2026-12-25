// LiveTranscriptSearch.swift — "find" in the Live Assist panel. Spec: docs/live-assist.md, "The panel".
//
// Pure, over the live log in memory. NOTHING here stores or logs the query or the text.
//
// Rules (each pinned by `LiveTranscriptSearchTests`):
//  - Words: everything that is not a letter or a digit separates them; case and diacritics are folded ("reunio"
//    finds "Reunió", "don't" finds "don’t"). A query with no word finds nothing.
//  - A match is the query's words said CONSECUTIVELY, in order; every word but the last is a whole word, the last
//    one is a prefix ("price li" finds "price list", "pric list" does not).
//  - The line's shown speaker word ("me" / "them"; `LiveSpeakerWord`) stands before its first word, so "them price"
//    finds their line that begins with "price". It is matched only as a WHOLE word, also as the last one: "the"
//    must not hit every line of the other side. A line without a name (one room) has none.
//  - A phrase may run on into the next line of the SAME side when that line starts within `joinGap` seconds of the
//    end of this one (the live text is cut into lines every sentence, pause or 30 words). The hit is the line where
//    it starts; the highlight covers both. It never runs into the other side or across a pause.
//  - One hit per line, NEWEST FIRST. The counter reads "i of n" with 1 = the newest, and keeps its line while new
//    hits arrive (a hit is its line's side and start, not its position).
//  - `step`: by +1 = older, by -1 = newer, wrapping; from nothing = the newest; from a line that is gone = the
//    nearest one in time.
//  - `excerpt`: the rows a jump shows, the line with `radius` lines each side. A window that does not reach the end
//    of the log drops the trailing meeting / one-room dividers `LiveRoomMode.items` would add for later text.

import Foundation

/// The word the panel shows before a live line. Panel, search and copy all go through here, so the one-room rule
/// ("no me/them names") cannot differ between them.
public enum LiveSpeakerWord {
    public static func word(_ side: LiveSide, named: Bool) -> String {
        guard named else { return "" }
        switch side {
        case .me: return "me"
        case .them: return "them"
        case .unknown: return "?"
        }
    }
}

extension LiveTranscriptLine {
    /// The identity of a line across updates: its side and its start (the panel's row id).
    public var rowID: String { "\(side.rawValue)-\(start)" }
}

public struct LiveSearchHit: Equatable, Sendable, Identifiable {
    /// The line's `rowID`.
    public let id: String
    public let start: Double
}

/// What to highlight on one line: the speaker word and/or words of the text (by their position among its words).
public struct LiveSearchMark: Equatable, Sendable {
    public var who: Bool
    public var words: Set<Int>

    public init(who: Bool, words: Set<Int>) {
        self.who = who
        self.words = words
    }
}

public struct LiveSearchResults: Equatable, Sendable {
    /// Newest first.
    public var hits: [LiveSearchHit] = []
    /// By line `rowID`.
    public var marks: [String: LiveSearchMark] = [:]

    public init() {}
}

public struct LiveTextSegment: Equatable, Sendable {
    public let text: String
    public let isMatch: Bool
}

public enum LiveTranscriptSearch {
    public static let joinGap = 3.0
    /// Lines shown each side of the line a jump goes to.
    public static let excerptRadius = 30

    /// The query (or a text) as folded words.
    public static func words(_ text: String) -> [String] {
        split(fold(text))
    }

    /// Folded once per line, not once per word: a search reruns on every update while a query is typed.
    private static func split(_ folded: String) -> [String] {
        folded.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    private static func wordRanges(_ text: String) -> [Range<String.Index>] {
        text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map { $0.startIndex..<$0.endIndex }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    }

    /// `lines` in log order (sorted by start). `named` = the line carries "me" / "them" on screen.
    public static func search(_ query: String, lines: [LiveTranscriptLine],
                              named: (LiveTranscriptLine) -> Bool) -> LiveSearchResults {
        var out = LiveSearchResults()
        let terms = words(query)
        guard let first = terms.first else { return out }
        var cache: [Int: [String]] = [:]
        func wordsOf(_ i: Int) -> [String] {
            if let known = cache[i] { return known }
            let w = split(fold(lines[i].text))
            cache[i] = w
            return w
        }
        /// The next line of the same side that starts soon enough after line `i`.
        func next(after i: Int) -> Int? {
            let latest = lines[i].end + joinGap
            var j = i + 1
            while j < lines.count, lines[j].start <= latest {
                if lines[j].side == lines[i].side { return j }
                j += 1
            }
            return nil
        }

        for (i, line) in lines.enumerated() {
            let who = fold(LiveSpeakerWord.word(line.side, named: named(line)))
            // The first word of a match is in its own line, so most lines are ruled out without splitting them.
            let folded = fold(line.text)
            guard who == first || folded.contains(first) else { continue }
            if cache[i] == nil { cache[i] = split(folded) }
            let count = wordsOf(i).count
            // -1 = the match starts at the speaker word.
            for start in (who.isEmpty ? 0 : -1)..<count {
                var term = 0
                var at = i
                var position = start
                var touched: [(line: Int, word: Int)] = []
                while term < terms.count {
                    if position >= wordsOf(at).count {
                        guard let j = next(after: at) else { break }
                        at = j
                        position = 0
                        continue
                    }
                    let token = position < 0 ? who : wordsOf(at)[position]
                    let wanted = terms[term]
                    let isPrefixTerm = term == terms.count - 1 && position >= 0
                    guard isPrefixTerm ? token.hasPrefix(wanted) : token == wanted else { break }
                    touched.append((at, position))
                    term += 1
                    position += 1
                }
                guard term == terms.count else { continue }
                if out.hits.last?.id != line.rowID { out.hits.append(LiveSearchHit(id: line.rowID, start: line.start)) }
                for t in touched {
                    var mark = out.marks[lines[t.line].rowID] ?? LiveSearchMark(who: false, words: [])
                    if t.word < 0 { mark.who = true } else { mark.words.insert(t.word) }
                    out.marks[lines[t.line].rowID] = mark
                }
            }
        }
        out.hits.reverse()
        return out
    }

    /// `text` cut into highlighted and plain pieces; joined, they are the text again. Neighbouring matched words are
    /// one piece, what is between them included.
    public static func segments(_ text: String, words: Set<Int>) -> [LiveTextSegment] {
        let ranges = wordRanges(text)
        var out: [LiveTextSegment] = []
        var done = text.startIndex
        var i = 0
        while i < ranges.count {
            guard words.contains(i) else { i += 1; continue }
            var j = i
            while j + 1 < ranges.count, words.contains(j + 1) { j += 1 }
            let from = ranges[i].lowerBound, to = ranges[j].upperBound
            if done < from { out.append(LiveTextSegment(text: String(text[done..<from]), isMatch: false)) }
            out.append(LiveTextSegment(text: String(text[from..<to]), isMatch: true))
            done = to
            i = j + 1
        }
        if done < text.endIndex { out.append(LiveTextSegment(text: String(text[done...]), isMatch: false)) }
        return out
    }

    public static func step(_ hits: [LiveSearchHit], from current: LiveSearchHit?, by delta: Int) -> LiveSearchHit? {
        guard !hits.isEmpty else { return nil }
        guard let current else { return hits[0] }
        guard let i = hits.firstIndex(where: { $0.id == current.id }) else {
            return hits.min { abs($0.start - current.start) < abs($1.start - current.start) }
        }
        return hits[((i + delta) % hits.count + hits.count) % hits.count]
    }

    public static func counter(_ hits: [LiveSearchHit], current: LiveSearchHit?) -> String {
        guard !hits.isEmpty else { return "No matches" }
        guard let current, let i = hits.firstIndex(where: { $0.id == current.id }) else { return "\(hits.count) found" }
        return "\(i + 1) of \(hits.count) \u{00B7} \(LiveTime.label(current.start))"
    }

    public static func excerpt(around id: String, at start: Double, lines: [LiveTranscriptLine], room: LiveRoomMode,
                               day: LiveDayTimeline?, radius: Int = excerptRadius) -> [LiveRoomMode.Item] {
        let index = lines.firstIndex { $0.rowID == id }
            ?? lines.indices.min { abs(lines[$0].start - start) < abs(lines[$1].start - start) }
        guard let index else { return [] }
        let window = max(0, index - radius)..<min(lines.count, index + radius + 1)
        var items = room.items(Array(lines[window]), day: day)
        if window.upperBound < lines.count {
            while let last = items.last {
                if case .line = last { break }
                items.removeLast()
            }
        }
        return items
    }
}
