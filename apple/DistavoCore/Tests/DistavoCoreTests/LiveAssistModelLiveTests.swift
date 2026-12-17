// LiveAssistModelLiveTests - "Catch me up" and "Ask" against a REAL local Ollama, through the route the app uses
// (`LiveAssistRoute.resolve`: endpoint check, pinned address, no redirects, 60 s timeout). SKIPPED unless
// `DISTAVO_LIVE_ASSIST_LIVE=1`. The call is a synthetic five-minute sales call (invented people and numbers).
//
//   DISTAVO_LIVE_ASSIST_LIVE=1 DISTAVO_LIVE_ASSIST_MODEL=gemma4:12b \
//   [OLLAMA_URL=http://127.0.0.1:11434] swift test --filter LiveAssistModelLiveTests
//
// The model name comes from DISTAVO_LIVE_ASSIST_MODEL (default gemma4:12b); the endpoint must be local (the
// route refuses anything else). `DISTAVO_LIVE_ASSIST_NUM_CTX` sets the context (default 16384, the app's own
// default is 65536). It prints the latency of every call and what the answers look like (the transcript is
// invented, so printing the answers is fine). Nothing is written to disk.
import XCTest
@testable import DistavoCore

final class LiveAssistModelLiveTests: XCTestCase {

    /// (side, text). Times are made up from the length of each line so the call lasts about five minutes.
    static let script: [(LiveSide, String)] = [
        (.me, "Hi Dana, thanks for making the time. I'm Jordan from Lumen Route. Last week you asked for a proper walk through of the dispatch planner, so I thought we could start with where you are today."),
        (.them, "Sure. So we run about 140 drivers across three depots, Leeds, Derby and Bristol, and right now the routes are planned by hand in spreadsheets each evening. It takes our planners nearly three hours."),
        (.me, "Three hours every evening is a lot. How often do the plans change during the day?"),
        (.them, "Constantly. Roughly one delivery in five gets moved, because a customer calls or a vehicle breaks down, and then the planner rebuilds half the route by hand."),
        (.me, "That is exactly where the planner helps. It re-optimises the affected routes in a few seconds and sends the new order to the driver's phone."),
        (.them, "That would be a big change for us. Our current vendor, Routely, quoted us something similar, but their price per vehicle was quite a bit lower than I expected you to be."),
        (.me, "I understand. I would rather compare like for like, so let me explain what the pilot includes before I give you a number. Is that okay?"),
        (.them, "Yes please. What does the pilot cover?"),
        (.me, "The pilot covers 25 vehicles in the Leeds depot for six months, with onboarding, the driver app and weekly check-ins with our support team."),
        (.them, "And what would that cost us?"),
        (.me, "The pilot price is 11,400 pounds for the six months, all in. There is no set-up fee and no charge for the driver app licences."),
        (.them, "Okay. That is within what I can approve without going to the board. What happens if we like it and want all 140 vehicles?"),
        (.me, "Then we convert the pilot into an annual contract. If you sign by the 20th of February I can offer an 8 percent discount on the first year."),
        (.them, "The 20th of February is tight, but not impossible. I would need to know the go live date first."),
        (.me, "We can start on the 3rd of March, which gives your planners a week of training before the first live routes."),
        (.them, "The 3rd of March works for Leeds. The Bristol depot has a lease renewal that month, so I would keep them out of the pilot."),
        (.me, "That is fine, Leeds alone is a good test. Is there anything on the technical side that could slow us down?"),
        (.them, "Yes. Single sign on. Our IT security lead, Priya Nandakumar, will insist that everything goes through Okta before anyone logs in."),
        (.me, "We support Okta with SAML. I can send Priya the integration guide this week if you give me her email."),
        (.them, "I will introduce you by email tomorrow. She will also want your SOC 2 report, and she wants it by the 14th of January so the review can finish in time."),
        (.me, "We have the report and I can send it today. Anything else she should see, for example where the data is hosted?"),
        (.them, "Good point. Everything must stay in the UK or the EU. Our larger customers have it written into their contracts."),
        (.me, "All of our hosting is in Dublin and Frankfurt, so that is covered. I will put it in writing."),
        (.them, "Perfect. Now, the planners. Marcus runs the Leeds planning team and he is sceptical about software replacing his spreadsheets."),
        (.me, "That is common. What usually works is letting the planners keep their own rules, like which drivers never do the city centre, and showing them the planner respects those rules."),
        (.them, "Marcus will like that. He has about thirty of those rules written on a whiteboard."),
        (.me, "Then I would like to sit with him for an hour before the pilot starts and turn the whiteboard into settings."),
        (.them, "I will set that up. Can you also send a one page summary I can forward to our finance director?"),
        (.me, "Of course. I will include the pilot price, the discount deadline, the start date and the SSO steps."),
        (.them, "Great. And just so I am clear on the next steps. You send the integration guide and the SOC 2 report, I introduce you to Priya, and we meet again next Thursday."),
        (.me, "Exactly. I will send the summary tonight, and I will book Thursday at ten o'clock for a thirty minute follow up."),
        (.them, "Thursday at ten works. Thanks Jordan, this was more useful than I expected."),
    ]

    static func buildLog() -> (LiveTranscriptLog, now: Double) {
        var log = LiveTranscriptLog()
        var t = 2.0
        for (side, text) in script {
            let words = Double(text.split(separator: " ").count)
            let end = t + words / 2.6
            log.append(LiveTranscriptLine(start: t, end: end, text: text, side: side))
            t = end + 0.8
        }
        return (log, t)
    }

    private func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    func testCatchMeUpAndAskThroughTheRealRoute() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["DISTAVO_LIVE_ASSIST_LIVE"] == "1", "set DISTAVO_LIVE_ASSIST_LIVE=1 to run against a local Ollama")
        let url = env["OLLAMA_URL"] ?? "http://127.0.0.1:11434"
        let modelName = env["DISTAVO_LIVE_ASSIST_MODEL"] ?? "gemma4:12b"

        var config = Config()
        config.summarise.backend = "local"
        config.summarise.local = OllamaTarget(url: url, model: modelName)
        config.summarise.options.numCtx = Int(env["DISTAVO_LIVE_ASSIST_NUM_CTX"] ?? "") ?? 16_384

        // The same dependencies the app wires (AskDeps.live over the no-redirect, no-proxy session).
        let deps = AskDeps.live(from: PipelineDeps.live(), retrieve: { _, _, _ in [] }, indexEnabled: { false })
        guard case .model(let model, let contextSize) = await LiveAssistRoute.resolve(config: config, deps: deps) else {
            return XCTFail("the route did not accept \(url)")
        }

        let (log, now) = Self.buildLog()
        XCTAssertGreaterThan(now, 240, "the synthetic call is about five minutes")
        XCTAssertLessThan(now, 420)
        print("LIVE-ASSIST model=\(modelName) ctx=\(contextSize) call=\(Int(now)) s, \(log.lines.count) lines, \(log.wordCount) words")

        let clock = ContinuousClock()

        // Catch me up, twice: the first call includes loading the model into memory (cold), the second is warm.
        func catchUp(_ label: String) async -> [String] {
            let started = clock.now
            let outcome = await LiveCatchUp.run(log: log, now: now, minutes: 3, language: "en", contextSize: contextSize, model: model)
            print("LIVE-ASSIST \(label): \(String(format: "%.1f", seconds(started.duration(to: clock.now)))) s -> \(outcome)")
            guard case .lines(let lines) = outcome else { XCTFail("\(label): \(outcome)"); return [] }
            return lines
        }
        let cold = await catchUp("catch-up cold")
        let warm = await catchUp("catch-up warm")
        for lines in [cold, warm] {
            XCTAssertTrue((1...3).contains(lines.count), "1-3 lines, got \(lines.count)")
            for l in lines {
                XCTAssertFalse(l.isEmpty)
                XCTAssertFalse(l.contains("://") || l.contains("](") || l.lowercased().contains("www."), "no link: \(l)")
                XCTAssertFalse(l.contains("*") || l.contains("#"), "plain text: \(l)")
            }
        }

        // Ask for a fact that IS there: the pilot price. The answer must cite a time inside the call.
        func ask(_ label: String, _ question: String) async -> LiveAskOutcome {
            let started = clock.now
            let outcome = await LiveAsk.run(question: question, log: log, now: now, language: "en", contextSize: contextSize, model: model)
            print("LIVE-ASSIST \(label): \(String(format: "%.1f", seconds(started.duration(to: clock.now)))) s -> \(outcome)")
            return outcome
        }
        let found = await ask("ask found", "What price did I quote for the pilot?")
        guard case .answer(let text, let cited) = found else { return XCTFail("expected an answer, got \(found)") }
        XCTAssertFalse(cited.isEmpty, "the answer cites a time: \(text)")
        XCTAssertTrue(text.contains("11,400") || text.contains("11400") || text.lowercased().contains("eleven thousand four hundred"),
                      "the answer names the price: \(text)")
        XCTAssertFalse(text.contains("://") || text.contains("]("))
        // The cited time is a real line of the call (the model may only use headers it was given).
        for t in cited { XCTAssertTrue(log.lines.contains { abs($0.start - t) <= 1 || ($0.start <= t && t <= $0.end) }, "cited \(t) is not a line time") }

        // Ask for a fact that is NOT there. It must come back as "not said", whatever words the model used.
        let absent = await ask("ask absent", "What cancellation notice period did Dana agree to?")
        XCTAssertEqual(absent, .notSaid, "a fact that was never said must give not-said")

        // One more of each, warm, for the numbers.
        _ = await ask("ask found again", "When does the pilot start?")
        _ = await ask("ask absent again", "Which payment terms were agreed?")
    }

    /// How often Ask says "not said" for things that were never said, and answers things that were. Prints the
    /// two rates; fails only when a fact that IS in the call comes back as not-said for more than one question
    /// (the rule must not be bought with refusals). Same gate as above.
    func testNotSaidRate() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["DISTAVO_LIVE_ASSIST_LIVE"] == "1", "set DISTAVO_LIVE_ASSIST_LIVE=1 to run against a local Ollama")
        var config = Config()
        config.summarise.backend = "local"
        config.summarise.local = OllamaTarget(url: env["OLLAMA_URL"] ?? "http://127.0.0.1:11434",
                                              model: env["DISTAVO_LIVE_ASSIST_MODEL"] ?? "gemma4:12b")
        config.summarise.options.numCtx = Int(env["DISTAVO_LIVE_ASSIST_NUM_CTX"] ?? "") ?? 16_384
        let deps = AskDeps.live(from: PipelineDeps.live(), retrieve: { _, _, _ in [] }, indexEnabled: { false })
        guard case .model(let model, let contextSize) = await LiveAssistRoute.resolve(config: config, deps: deps) else {
            return XCTFail("the route did not accept the endpoint")
        }
        let (log, now) = Self.buildLog()

        // Never said, but each sits next to something that was (the hard case: a nearby fact is tempting).
        let absent = [
            "What cancellation notice period did Dana agree to?",
            "Which payment terms were agreed?",
            "What is the price per vehicle after the pilot?",
            "How many vehicles does the Derby depot have?",
            "What is Priya's email address?",
            "What did Routely quote per vehicle?",
            "Who is the finance director?",
            "How long does the SSO integration take?",
            "What discount applies in the second year?",
            "When does the Bristol lease end?",
        ]
        let present: [(String, [String])] = [
            ("What price did I quote for the pilot?", ["11,400", "11400"]),
            ("When does the pilot start?", ["3rd of March", "March 3", "3 March"]),
            ("By when does Priya want the SOC 2 report?", ["14th of January", "January 14", "14 January"]),
            ("How many drivers do they have?", ["140"]),
            ("Where is our hosting?", ["Dublin"]),
            ("What discount did I offer and by when must they sign?", ["8 percent", "8%"]),
            ("Who runs the Leeds planning team?", ["Marcus"]),
            ("When is the follow-up meeting?", ["Thursday"]),
        ]
        var refusedAbsent = 0, answeredPresent = 0, wronglyRefused = 0
        for q in absent {
            let outcome = await LiveAsk.run(question: q, log: log, now: now, language: "en", contextSize: contextSize, model: model)
            if outcome == .notSaid { refusedAbsent += 1 }
            print("LIVE-ASK absent: \(q) -> \(outcome)")
        }
        for (q, wanted) in present {
            let outcome = await LiveAsk.run(question: q, log: log, now: now, language: "en", contextSize: contextSize, model: model)
            if case .answer(let text, _) = outcome, wanted.contains(where: { text.contains($0) }) { answeredPresent += 1 }
            if outcome == .notSaid { wronglyRefused += 1 }
            print("LIVE-ASK present: \(q) -> \(outcome)")
        }
        print("LIVE-ASK rates: not-said for absent \(refusedAbsent)/\(absent.count), right for present \(answeredPresent)/\(present.count), wrongly refused \(wronglyRefused)")
        XCTAssertLessThanOrEqual(wronglyRefused, 1)
    }
}
