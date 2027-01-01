import Foundation

/// The facts-first answer must write its "## Facts ledger" before the summary: that order is what makes the notes better.
/// The reader wants the summary first, so the finished note carries the ledger as its last section instead
/// (`notes.facts_at_end`). Nothing in the ledger changes, and a note without one is returned as it is.
enum FactsAtEnd {

    static func move(in body: String) -> String {
        var lines = body.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: LedgerVerifier.isLedgerHeading),
              let end = lines[(start + 1)...].firstIndex(where: { $0.hasPrefix("#") }) else { return body }   // already last
        let ledger = lines[start..<end].joined(separator: "\n").trimmingCharacters(in: .newlines)
        lines.removeSubrange(start..<end)
        let rest = lines.joined(separator: "\n")
        let kept = rest.trimmingCharacters(in: .newlines)
        guard !kept.isEmpty else { return body }
        let tail = String(rest.reversed().prefix { $0 == "\n" })
        return kept + "\n\n" + ledger + tail
    }
}
