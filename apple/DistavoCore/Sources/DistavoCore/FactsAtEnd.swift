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
              let end = lines[(start + 1)...].firstIndex(where: { opensSection($0, level: level(lines[start])) })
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

    /// A heading of the ledger's level or above, or one the model wrote as a bold line; "### Money" inside the ledger is part of it.
    private static func opensSection(_ line: String, level ledger: Int) -> Bool {
        (1...max(ledger, 1)).contains(level(line))
            || line.range(of: #"^\s*\*\*[^*|]+\*\*:?\s*$"#, options: .regularExpression) != nil
    }
}
