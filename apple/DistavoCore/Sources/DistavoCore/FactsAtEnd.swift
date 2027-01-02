import Foundation

/// The facts-first answer must write its "## Facts ledger" before the summary: that order is what makes the notes better.
/// The reader wants the summary first, so the finished note carries the ledger as its last section instead
/// (`notes.facts_at_end`). Nothing in the ledger changes, and a note without one is returned as it is.
enum FactsAtEnd {

    static func move(in body: String) -> String {
        var lines = body.components(separatedBy: "\n")
        // An answer in a code fence, or with two ledgers, has no order to trust.
        guard let start = lines.firstIndex(where: LedgerVerifier.isLedgerHeading),
              !lines[(start + 1)...].contains(where: LedgerVerifier.isLedgerHeading),
              !lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("```") }),
              let end = end(of: start, in: lines)
        else { return body }   // already last
        let ledger = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .newlines)
        lines.removeSubrange(start..<end)
        let rest = lines.joined(separator: "\n")
        let kept = rest.trimmingCharacters(in: .newlines)
        guard !kept.isEmpty else { return body }
        let tail = String(rest.reversed().prefix { $0 == "\n" })
        return kept + "\n\n" + ledger + tail
    }

    private static func level(_ line: String) -> Int { RelativeDates.isHeading(line) ? line.prefix { $0 == "#" }.count : 0 }

    /// The line after the ledger that starts at `start`, or nil when it is the last section. It ends at a heading of its level
    /// or above, or at one the model wrote as a bold line. "### Money", and "**Money**" with more facts under it, are part of it.
    static func end(of start: Int, in lines: [String]) -> Int? {
        let ledger = max(level(lines[start]), 1)
        return lines.indices.dropFirst(start + 1).first { i in
            if (1...ledger).contains(level(lines[i])) { return true }
            guard lines[i].range(of: #"^\s*\*\*[^*|]+\*\*:?\s*$"#, options: .regularExpression) != nil else { return false }
            let title = lines[i].trimmingCharacters(in: CharacterSet(charactersIn: " *:\t")).lowercased()
            let next = lines[(i + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            return RelativeDates.isTaskHeading(title) || LedgerVerifier.Row(next) == nil && !next.hasPrefix("| Fact")
        }
    }
}
