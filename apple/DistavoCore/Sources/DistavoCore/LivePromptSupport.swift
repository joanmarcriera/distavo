// LivePromptSupport.swift — what the two model-backed live helpers (`LiveCatchUp`, `LiveAsk`) share.
// Spec: docs/live-assist.md.
//
// Prompt-injection posture (the same as `AskPrompt`, whose `neutralise` is reused): the call's text is DATA.
// It goes inside one delimited block, every line indented two spaces and flattened to one line, with `<` and
// `>` replaced, so a speaker cannot close the block, start a fake line header or fake an instruction block;
// the instructions say the block is untrusted and never to be obeyed.
//
// Budget (reuses `EmbeddedSummaryTokens`, `EmbeddedSummaryBudget.defaultSafetyMargin`, `AskPrompt.effectiveWindow`):
// the lines that fit are chosen from the NEWEST backwards, so a long stretch loses its oldest part, and the
// prompt says so. One line that alone does not fit is cut. The model is a local one reached by the app through
// its own guard; nothing in this file does I/O.

import Foundation

/// The model call the live helpers use: a prompt and an output budget in, the answer text out. The app wires it
/// to the local backend (for `LiveAsk` through `AskEndpointGuard`, see docs/ask-local-only.md); tests inject a fake.
public typealias LiveModel = @Sendable (_ prompt: String, _ maxOutputTokens: Int) async throws -> String

enum LivePromptSupport {
    /// "  [mm:ss] side: text" with the text on one line and `<`/`>` neutralised.
    static func quotedLine(_ line: LiveTranscriptLine, room: Bool = false) -> String {
        var flat = line
        flat.text = AskPrompt.neutralise(line.text, singleLine: true)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return "  " + LiveTranscriptLog.render(flat, named: !room)
    }

    static func cost(of line: LiveTranscriptLine, room: Bool = false) -> Int {
        EmbeddedSummaryTokens.estimate(quotedLine(line, room: room) + "\n")
    }

    /// The one rule line that replaces the "me" / "them" explanation in a room.
    static let oneRoomRule = "- The speakers are not told apart: no line says who spoke, so never say or guess who said something."

    /// The newest lines that fit in `budgetTokens`, oldest first, and how many older ones were left out. A newest
    /// line that alone is too big is cut to fit when there is room for at least a few words.
    static func fit(_ lines: [LiveTranscriptLine], budgetTokens: Int, room: Bool = false) -> (kept: [LiveTranscriptLine], dropped: Int) {
        var remaining = budgetTokens
        var kept: [LiveTranscriptLine] = []
        for line in lines.reversed() {
            let c = cost(of: line, room: room)
            if c <= remaining {
                kept.append(line); remaining -= c
            } else if kept.isEmpty, remaining > 20 {
                var cut = line
                let empty = LiveTranscriptLine(start: line.start, end: line.end, text: "", side: line.side)
                let header = EmbeddedSummaryTokens.estimate(quotedLine(empty, room: room))
                let chars = max(1, (remaining - header - 1) * Int(EmbeddedSummaryTokens.charsPerToken))
                cut.text = String(line.text.prefix(chars))
                kept.append(cut)
                remaining = 0
                break
            } else {
                break
            }
        }
        return (Array(kept.reversed()), lines.count - kept.count)
    }

    /// Tokens left for the call's lines once the fixed parts of the prompt and the answer are accounted for.
    static func lineBudget(window: Int, outputTokens: Int, fixed: String, extra: Int = 0) -> Int {
        window - outputTokens - EmbeddedSummaryBudget.defaultSafetyMargin
            - EmbeddedSummaryTokens.estimate(fixed) - extra
    }

    /// The English name of the language of a code like "ca", "ES-es", "pt_BR"; nil for nothing or an unknown code.
    static func languageName(_ code: String?) -> String? {
        guard let code else { return nil }
        let base = code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? ""
        guard !base.isEmpty else { return nil }
        return WhisperLanguageCatalog.language(forCode: base)?.englishName
    }

    /// The answer without `<think>…</think>` blocks (an unclosed one removes the rest; a lone `</think>` removes
    /// what is before it), trimmed.
    static func stripThinking(_ text: String) -> String {
        var t = text
        if let re = try? NSRegularExpression(pattern: "<think>.*?</think>", options: [.dotMatchesLineSeparators]) {
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        }
        if let open = t.range(of: "<think>") { t = String(t[..<open.lowerBound]) }
        if let close = t.range(of: "</think>", options: .backwards) { t = String(t[close.upperBound...]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Answer sanitiser

    /// A model answer made safe to show as TEXT. What the other side says can reach the model, and the model can
    /// repeat it, so an answer must never yield a clickable link, whatever the UI does with it. Removes thinking
    /// blocks; reduces Markdown links and images (inline, reference-style and shortcut, also when split across a
    /// line break, with nested or escaped brackets or nested parentheses in the URL) to their text; drops link
    /// definition lines at the start of a line; turns `<` `>` into `‹` `›` (autolinks and HTML); breaks every `://`
    /// and the colon of ANY letter-led `scheme:` that is followed at once by a non-space character (replaced by a
    /// space) so no URL stays a URL; and breaks any `](` and `]:` that is left (a definition inside a list item or
    /// a quote is not at the start of a line until a caller strips the bullet). A time citation such as `[01:05]`
    /// is not a link text and is kept (a `(` right after it gets a space). Newlines are otherwise kept.
    ///
    /// NOT neutralised: a bare `www.host/path` and an e-mail address stay as visible text (a viewer that runs data
    /// detectors or GFM autolinking would link them). The UI must STILL render the result as plain text, with no
    /// data detectors and never as Markdown: this is the second line of defence, not the first.
    ///
    /// Bounded: the text after thinking is removed is cut to `maxCharacters` BEFORE any pattern runs (the link
    /// patterns are linear per start position but a model could echo a megabyte of brackets), and a cut that
    /// splits a link in two still ends link-free because the scheme and `](` steps work on what is left.
    /// Schemes are REPLACED, never deleted: `://` and the colon of `mailto:` and friends become a space, so
    /// removing one match can never join two pieces into a new URL (`https:/ab:///x`, `htthttp://ps://x`).
    static func sanitiseAnswer(_ raw: String, maxCharacters: Int = 6000) -> String {
        var t = stripThinking(raw)
        if t.count > maxCharacters { t = String(t.prefix(maxCharacters)) }

        // Link definitions: `[label]: url` lines go, and `[label]` elsewhere becomes plain text.
        var labels = Set<String>()
        if let defs = try? NSRegularExpression(pattern: #"(?m)^[ \t]{0,3}\[((?:\\.|[^\]\\])+)\]:[^\n]*$\n?"#) {
            let ns = t as NSString
            for m in defs.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
                labels.insert(ns.substring(with: m.range(at: 1)).lowercased())
            }
            t = defs.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }

        let text = #"((?:\\.|[^\[\]\\]|\[(?:\\.|[^\[\]\\])*\])*)"#
        let inline = #"!?\["# + text + #"\]\s*\((?:\\.|[^()\\]|\((?:\\.|[^()\\])*\))*\)"#
        let reference = #"!?\["# + text + #"\]\s?\[(?:\\.|[^\]\\])*\]"#
        for pattern in [inline, reference] {
            for _ in 0..<6 {
                let next = replacingLinks(in: t, pattern: pattern)
                if next == t { break }
                t = next
            }
        }

        for label in labels where !label.isEmpty {
            t = t.replacingOccurrences(of: "[" + label + "]", with: label, options: .caseInsensitive)
        }

        t = t.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        // ANY letter-led scheme (two letters or more, as RFC 3986 and CommonMark autolinks need) whose colon is
        // followed at once by a non-space character: `x-apple.systempreferences:com.x`, `steam:run/1`. A time
        // (`05:07`), prose (`Note: x`) and a single letter (`a:b`) are not matched.
        let schemeColon = try? NSRegularExpression(pattern: #"(?i)\b([a-z][a-z0-9+.\-]+):(?=[^\s])"#)
        for _ in 0..<8 {
            var next = t.replacingOccurrences(of: "://", with: " ")
            if let re = schemeColon {
                next = re.stringByReplacingMatches(in: next, range: NSRange(next.startIndex..., in: next), withTemplate: "$1 ")
            }
            if next == t { break }
            t = next
        }
        // `]:` starts a link definition wherever it sits (a list item, a quote), `](` an inline link: break both.
        // Each gets a space, so neither can be rebuilt by removing a neighbour.
        return t.replacingOccurrences(of: "]:", with: "] :").replacingOccurrences(of: "](", with: "] (")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let timeCitationText = try? NSRegularExpression(
        pattern: #"^\s*\d{1,5}:\d{2}(?::\d{2})?(?:\s*[,;]\s*\d{1,5}:\d{2}(?::\d{2})?)*\s*$"#)

    /// Replaces each match of a link pattern by its text (capture 1), except where that text is a time citation.
    private static func replacingLinks(in text: String, pattern: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        var out = text
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            let inner = ns.substring(with: m.range(at: 1))
            if let time = timeCitationText,
               time.firstMatch(in: inner, range: NSRange(location: 0, length: (inner as NSString).length)) != nil { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: inner)
        }
        return out
    }

    static func capped(_ s: String, _ n: Int) -> String {
        s.count <= n ? s : String(s.prefix(n - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
