// LivePromptSupportTests - the answer sanitiser: a model answer must never yield a clickable link.
// Every bypass is run through the sanitiser itself AND through both features that show model text.
import XCTest
@testable import DistavoCore

final class LivePromptSupportTests: XCTestCase {
    /// (name, hostile model output, text that must remain visible)
    private let bypasses: [(String, String, String)] = [
        ("inline", "See [the site](https://evil.example/x?a=1) now.", "the site"),
        ("split before paren", "See [the site]\n(https://evil.example/x) now.", "the site"),
        ("split with spaces", "See [the site]   \n  (https://evil.example/x) now.", "the site"),
        ("newline inside brackets", "See [the\nsite](https://evil.example/x) now.", "the"),
        ("newline inside parens", "See [the site](https://evil.example/\nx) now.", "the site"),
        ("autolink", "See <https://evil.example/x> now.", "evil.example/x"),
        ("mail autolink", "Write to <mailto:a@evil.example> now.", "a@evil.example"),
        ("html anchor", "See <a href=\"https://evil.example\">the site</a> now.", "the site"),
        ("reference link", "See [the site][1] now.\n\n[1]: https://evil.example/x", "the site"),
        ("reference link split", "See [the site]\n[1] now.\n\n[1]: https://evil.example/x", "the site"),
        ("shortcut reference", "See [site] now.\n\n[site]: https://evil.example/x \"title\"", "site"),
        ("definition only", "Text.\n[1]: https://evil.example/x\nMore.", "Text."),
        ("bare url", "Go to https://evil.example/x?a=1 now.", "evil.example/x"),
        ("bare url other scheme", "Open ftp://evil.example/x or custom-app://x/y now.", "evil.example/x"),
        ("scheme without slashes", "Run javascript:alert(1) or mailto:a@evil.example or tel:+441234 now.", "alert(1)"),
        ("nested brackets", "See [a [b] c](https://evil.example/x) now.", "a [b] c"),
        ("escaped bracket", "See [a\\]b](https://evil.example/x) now.", "a"),
        ("nested parens", "See [wiki](https://evil.example/a_(b)) now.", "wiki"),
        ("image", "![pixel](https://evil.example/p.png) now.", "pixel"),
        ("link inside link", "[[inner](https://evil.example/a)](https://evil.example/b)", "inner"),
        ("scheme rejoins after deletion", "See https:/ab:///evil.example/x now.", "evil.example"),
        ("scheme nested in itself", "See htthttp://ps://x/y now.", "x/y"),
        ("scheme stacked", "See ht:////tp://evil.example now.", "evil.example"),
        ("colon-slash soup", "See :/:///::////evil.example now.", "evil.example"),
        ("javascript rejoin", "See javascript:javascript:alert(1) now.", "alert(1)"),
        ("uppercase scheme", "See HTTPS://EVIL.EXAMPLE/x now.", "EVIL.EXAMPLE/x"),
    ]

    private func assertNoLink(_ out: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(out.contains("://"), "\(name): \(out)", file: file, line: line)
        XCTAssertFalse(out.contains("]("), "\(name): \(out)", file: file, line: line)
        XCTAssertFalse(out.contains("<"), "\(name): \(out)", file: file, line: line)
        XCTAssertFalse(out.lowercased().contains("javascript:"), "\(name): \(out)", file: file, line: line)
        XCTAssertFalse(out.lowercased().contains("mailto:"), "\(name): \(out)", file: file, line: line)
        XCTAssertFalse(out.contains("]:"), "\(name): \(out)", file: file, line: line)
    }

    func testTheSanitiserLeavesNoLinkInAnyBypass() {
        for (name, input, visible) in bypasses {
            let out = LivePromptSupport.sanitiseAnswer(input)
            assertNoLink(out, name)
            XCTAssertTrue(out.contains(visible), "\(name) lost its text: \(out)")
        }
    }

    func testCatchUpParseLeavesNoLinkInAnyBypass() {
        for (name, input, visible) in bypasses {
            let lines = LiveCatchUp.parse("- " + input)
            XCTAssertFalse(lines.isEmpty, name)
            for l in lines { assertNoLink(l, "catch-up " + name) }
            XCTAssertTrue(lines.joined(separator: " ").contains(visible), "catch-up \(name): \(lines)")
        }
    }

    func testAskCleanLeavesNoLinkInAnyBypass() {
        for (name, input, visible) in bypasses {
            let out = LiveAsk.clean(input, callEnd: 100)
            assertNoLink(out, "ask " + name)
            XCTAssertTrue(out.contains(visible), "ask \(name) lost its text: \(out)")
        }
    }

    func testExactResultsOfTheCommonShapes() {
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("See [the site](https://e.x/a) now."), "See the site now.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("See [the site]\n(https://e.x/a) now."), "See the site now.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Go to https://e.x/a now."), "Go to https e.x/a now.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("See <https://e.x/a> now."), "See ‹https e.x/a› now.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("See [a [b] c](https://e.x/a) now."), "See a [b] c now.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("See [site] now.\n\n[site]: https://e.x\n"), "See site now.")
        XCTAssertEqual(LiveAsk.clean("See [the\nsite](https://e.x/a) now.", callEnd: 10), "See the site now.")
    }

    func testTimeCitationsAndPlainBracketsSurvive() {
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Said [01:05] and [1:02:03, 00:10]."), "Said [01:05] and [1:02:03, 00:10].")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Said [01:05][02:10]."), "Said [01:05][02:10].")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Said [01:05] (as noted)."), "Said [01:05] (as noted).")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Said [01:05](as noted)."), "Said [01:05] (as noted).",
                       "a citation glued to a parenthesis is not turned into a link")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Plain [note] and (aside)."), "Plain [note] and (aside).")
        XCTAssertEqual(LiveAsk.clean("Price [00:30](see above) ok.", callEnd: 100), "Price [00:30] (see above) ok.")
    }

    func testThinkingIsStillRemovedAndGarbageSurvives() {
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("<think>[x](https://e.x)</think>Answer"), "Answer")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer(""), "")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("2.5 million, 3:45 pm, a:b"), "2.5 million, 3:45 pm, a:b")
        let long = String(repeating: "[a](", count: 5000) + String(repeating: "[", count: 5000)
        _ = LivePromptSupport.sanitiseAnswer(long)   // must finish
        let nested = String(repeating: "[", count: 300) + "x" + String(repeating: "](https://e.x)", count: 300)
        assertNoLink(LivePromptSupport.sanitiseAnswer(nested), "deep nesting")
    }

    func testAHugeBracketHeavyAnswerIsBoundedAndFast() {
        let soup = String(repeating: "[a](", count: 250_000) + String(repeating: "[", count: 250_000)
        XCTAssertGreaterThan(soup.count, 1_000_000)
        let started = Date()
        _ = LivePromptSupport.sanitiseAnswer(soup)
        _ = LiveAsk.clean(soup, callEnd: 100)
        _ = LiveCatchUp.parse(soup)
        let nested = String(repeating: "[", count: 400_000) + "x" + String(repeating: "](https://e.x)", count: 100_000)
        _ = LiveAsk.clean(nested, callEnd: 100)
        _ = LiveCatchUp.parse(nested)
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.0)
    }

    func testALinkCutInHalfByTheCapStaysLinkFree() {
        for cut in [10, 11, 12, 13, 14, 15, 16, 20, 30] {
            let answer = "0123456789[text](https://evil.example/path) tail"
            let out = LivePromptSupport.sanitiseAnswer(answer, maxCharacters: cut)
            assertNoLink(out, "cut at \(cut)")
        }
        // Through the features, the cap is the real one: a link straddling it.
        let padded = String(repeating: "a ", count: LiveAsk.maxAnswerCharacters * 2 - 3) + "[text](https://evil.example/path) tail"
        assertNoLink(LiveAsk.clean(padded, callEnd: 100), "ask cap")
        let padded2 = String(repeating: "a ", count: 2000 - 3) + "[text](https://evil.example/path) tail"
        for l in LiveCatchUp.parse(padded2) { assertNoLink(l, "catch-up cap") }
    }

    func testNoClickableLinkInTheAttributedRendering() {
        // The same check the Ask window relies on, applied to what the sanitiser outputs.
        for (name, input, _) in bypasses {
            let out = LiveAsk.clean(input, callEnd: 100)
            let styled = AskPrompt.displayText(out)
            XCTAssertTrue(styled.runs.allSatisfy { $0.link == nil }, name)
        }
    }

    // MARK: Definitions inside list items (review finding A)

    private func hasLink(_ text: String) -> Bool {
        guard let attributed = try? AttributedString(markdown: text) else { return false }
        return attributed.runs.contains { $0.link != nil }
    }

    /// Whole answers whose link definition sits inside a list item, a quote or a number list.
    // Bare `www.host` and e-mail addresses are NOT neutralised (documented on `sanitiseAnswer`): the corpus
    // keeps them out, because Foundation's Markdown parser autolinks both.
    private let definitionCorpus: [String] = [
        "- [cal]: x-apple.systempreferences:com.apple.preference.security\n- Open [cal] now please.\n- Third line here.",
        "* [a]: javascript:alert(1)\n* See [a] now.\n* Done.",
        "1. [b]: mailto:evil\n2. Write to [b].\n3. Done.",
        "- [c]:foo:bar\n- Go to [c].\n- Done.",
        "> [d]: x-custom:thing\n> See [d].\n- Done.",
        "- [e]: custom-app://evil/x\n- See [e] and [E].\n- Done.",
        "- [f]: ssh:evil\n- See [f].\n- Done.",
        "- [g]: //evil.example/x\n- See [g].\n- Done.",
        "- [h]: ftp:evil.example\n- See [h].\n- Done.",
    ]

    private func assertRendersWithoutLink(_ joined: String, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(hasLink(joined), "\(name) renders a link: \(joined)", file: file, line: line)
        XCTAssertFalse(joined.contains("]:"), "\(name): \(joined)", file: file, line: line)
    }

    func testDefinitionInsideAListItemNeverRendersAsALink() {
        XCTAssertTrue(hasLink("[cal]: x-apple.systempreferences:com.apple.preference.security\n\nOpen [cal] now."),
                      "the harness itself must detect a reference link")
        for answer in definitionCorpus {
            assertRendersWithoutLink(LiveCatchUp.parse(answer).joined(separator: "\n"), "catch-up " + answer)
            assertRendersWithoutLink(LiveCatchUp.parse(answer).joined(separator: "\n\n"), "catch-up paragraphs " + answer)
            assertRendersWithoutLink(LiveAsk.clean(answer, callEnd: 100), "ask " + answer)
            assertRendersWithoutLink(LivePromptSupport.sanitiseAnswer(answer), "sanitiser " + answer)
        }
    }

    func testAnySchemeColonIsBrokenButTimesAndProseAreNot() {
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Open x-apple.systempreferences:com.apple.x now"),
                       "Open x-apple.systempreferences com.apple.x now")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Try steam:run/42 and zoommtg:join"), "Try steam run/42 and zoommtg join")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Meet at 05:07 or 5:07:09."), "Meet at 05:07 or 5:07:09.")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("Note: x and Warning: y"), "Note: x and Warning: y")
        XCTAssertEqual(LivePromptSupport.sanitiseAnswer("ratio a:b"), "ratio a:b")
    }

    func testCatchUpParseKeepsTheVisibleTextOfADefinitionItem() {
        let lines = LiveCatchUp.parse("- [cal]: x-apple.systempreferences:com.apple.preference.security\n- Open [cal] now please.\n- Third line here.")
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("x-apple.systempreferences"), "\(lines)")
        XCTAssertEqual(lines[2], "Third line here.")
    }
}
