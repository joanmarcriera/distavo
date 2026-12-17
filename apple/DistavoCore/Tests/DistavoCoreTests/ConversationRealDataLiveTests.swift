import XCTest
@testable import DistavoCore

/// Runs the two deterministic note sections (`ConversationStats`, `QuestionsAsked`) over a folder of REAL timed
/// transcripts and prints AGGREGATE NUMBERS ONLY.
///
///     DISTAVO_CONVERSATION_LIVE=1 DISTAVO_CONVERSATION_DIR="$HOME/Library/Application Support/Distavo/work" \
///       swift test --filter ConversationRealDataLiveTests
///
/// Read-only by construction: files are opened for reading, nothing is written anywhere. The folder holds private
/// and client conversations, so this test NEVER prints, logs or asserts with a file name, a speaker name or the
/// text of a question; failures report counts and kinds only. Skipped unless `DISTAVO_CONVERSATION_LIVE=1`.
final class ConversationRealDataLiveTests: XCTestCase {

    /// Generic confirmation tags (English, Catalan, Spanish): counted, never listed with their sentence.
    private static let tagWords: Set<String> = ["right", "no", "okay", "ok", "yeah", "eh", "huh", "correct", "vale", "oi", "veritat",
                                                "sí", "si", "d'acord", "verdad", "know", "cierto", "t'sembla", "true", "yes", "agree"]

    private func percentile(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return .nan }
        let s = v.sorted()
        return s[min(s.count - 1, Int((Double(s.count - 1) * p).rounded()))]
    }

    private func summary(_ v: [Double]) -> String {
        guard !v.isEmpty else { return "none" }
        return String(format: "min %.1f / p25 %.1f / median %.1f / p75 %.1f / max %.1f",
                      percentile(v, 0), percentile(v, 0.25), percentile(v, 0.5), percentile(v, 0.75), percentile(v, 1))
    }

    /// Every line of a section is a heading, a table row, a list item or the "Whole call" line (or blank).
    private func structureViolations(_ section: String) -> Int {
        section.split(separator: "\n", omittingEmptySubsequences: true).filter { line in
            !(line.hasPrefix("## ") || line.hasPrefix("|") || line.hasPrefix("- ") || line.hasPrefix("Whole call:"))
        }.count
    }

    /// Cells 2...9 (after the empty lead and the label) of a statistics row are numbers in one of the section's
    /// formats: never nan/inf/negative text.
    private func badNumberCells(_ statsSection: String) -> Int {
        let ok = try! NSRegularExpression(pattern: #"^(\d+:\d\d(:\d\d)?|\d+%|\d+|\d+\.\d s|\d+\.\d|–)$"#)
        var bad = 0
        for line in statsSection.split(separator: "\n")
        where line.hasPrefix("| ") && !line.hasPrefix("| Speaker") && !line.hasPrefix("|---") {
            let cells = line.replacingOccurrences(of: "\\\\", with: "").replacingOccurrences(of: "\\|", with: "")
                .split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 11 else { bad += 1; continue }
            for c in cells[2...9] where ok.firstMatch(in: c, range: NSRange(c.startIndex..., in: c)) == nil { bad += 1 }
        }
        return bad
    }

    func testRealTranscriptsAggregate() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["DISTAVO_CONVERSATION_LIVE"] == "1", "set DISTAVO_CONVERSATION_LIVE=1")
        let dirPath = try XCTUnwrap(env["DISTAVO_CONVERSATION_DIR"], "set DISTAVO_CONVERSATION_DIR")
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
            .filter { $0.hasSuffix(".segments.json") }.sorted()

        var parsed = 0, empty = 0, unparsable = 0
        var withStats = 0, withQuestions = 0, noSpeakerLabel = 0
        var speakersPerCall: [Int: Int] = [:]
        var labelKinds = (generic: 0, named: 0, mixed: 0)
        var questionsPerCall: [Double] = []
        var answered = 0, totalQuestions = 0, capHits = 0
        var questionWords: [Int: Int] = [:]
        var tagTailQuestions = 0, shortTailAfterComma = 0
        var delays: [Double] = [], delayRows = 0, rowsTotal = 0
        var slowRenders = 0, maxMillis = 0.0
        var structureBad = 0, numberBad = 0, shareBad = 0, percentBad = 0, cellCountBad = 0
        var emptyTextSegments = 0, totalSegments = 0, zeroLengthSegments = 0, overlapCalls = 0
        var callMinutes: [Double] = [], segmentsPerCall: [Double] = []
        var unknownSpeakerCalls = 0, othersCalls = 0, singleSpeakerWithTalk = 0
        var wpmOver400 = 0, wpmValues: [Double] = []
        var questionsMoreThanOnePerMinute = 0
        var questionsSharePerSpeaker: [Double] = []   // the biggest single speaker's share of a call's questions
        var singleLabelCalls = 0, singleLabelQuestions = 0, singleLabelUnanswered = 0
        var longBuckets = [0, 0, 0, 0], cutQuestions = 0, lowercaseStart = 0
        var tagEnding: [String: Int] = [:]
        var byKind: [String: (Int, Int)] = [:]
        var longCallSpeakers: [Int: Int] = [:]
        var slowInfo: [String] = []
        var wpmOutliers: [String] = []

        for name in names {
            let base = String(name.dropLast(".segments.json".count))
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name), options: .mappedIfSafe) else {
                unparsable += 1; continue
            }
            guard let raw = try? JSONDecoder().decode(TranscriptSegments.self, from: data) else { unparsable += 1; continue }
            parsed += 1
            let transcript = raw.sanitised()
            if transcript.segments.isEmpty { empty += 1; continue }
            totalSegments += transcript.segments.count
            emptyTextSegments += transcript.segments.filter { TranscriptCleaner.normaliseSpace($0.text).isEmpty }.count
            zeroLengthSegments += transcript.segments.filter { $0.end == $0.start }.count
            segmentsPerCall.append(Double(transcript.segments.count))
            let ordered = transcript.segments.sorted { $0.start < $1.start }
            if zip(ordered, ordered.dropFirst()).contains(where: { $0.1.start < $0.0.end }) { overlapCalls += 1 }

            let labels = Set(transcript.segments.compactMap { $0.speaker }.filter { !$0.isEmpty })
            if labels.isEmpty { noSpeakerLabel += 1 }
            if transcript.segments.contains(where: { ($0.speaker ?? "").isEmpty }) && !labels.isEmpty { unknownSpeakerCalls += 1 }
            speakersPerCall[labels.count, default: 0] += 1
            // Calls over 90 min went through the long-recording path (parts, speakers renumbered per part).
            if (transcript.segments.map(\.end).max() ?? 0) > 90 * 60 { longCallSpeakers[labels.count, default: 0] += 1 }
            let generic = labels.filter { $0.hasPrefix("SPEAKER_") }.count
            if !labels.isEmpty {
                if generic == labels.count { labelKinds.generic += 1 }
                else if generic == 0 { labelKinds.named += 1 } else { labelKinds.mixed += 1 }
            }

            let meta = TranscriptMeta.load(workDir: dir, base: base)
            let t0 = Date()
            let statsSection = ConversationStats.section(segments: transcript, languageCode: meta?.dominantLanguage)
            let questionsSection = QuestionsAsked.section(segments: transcript, noteOwner: "Marc Riera", ownerSpeaker: meta?.ownerSpeaker)
            let millis = Date().timeIntervalSince(t0) * 1000
            maxMillis = max(maxMillis, millis)
            if millis > 100 { slowRenders += 1 }
            if millis > 40, let conv = ConversationTurns.prepare(transcript) {
                let t1 = Date()
                _ = ConversationTurns.prepare(transcript)
                let prep = Date().timeIntervalSince(t1) * 1000
                let t2 = Date()
                _ = QuestionsAsked.find(in: transcript)
                let find = Date().timeIntervalSince(t2) * 1000
                let t3 = Date()
                _ = ConversationStats.compute(transcript, languageCode: meta?.dominantLanguage)
                let comp = Date().timeIntervalSince(t3) * 1000
                slowInfo.append(String(format: "%.0f ms total (prepare %.0f, find %.0f, stats %.0f), %d segments, %d turns, longest turn %d segments",
                                       millis, prep, find, comp, transcript.segments.count, conv.turns.count,
                                       conv.turns.map { $0.parts.count }.max() ?? 0))
            }

            for section in [statsSection, questionsSection] where !section.isEmpty {
                structureBad += structureViolations(section)
            }
            numberBad += badNumberCells(statsSection)

            if let result = ConversationStats.compute(transcript, languageCode: meta?.dominantLanguage) {
                withStats += 1
                callMinutes.append(result.callSeconds / 60)
                rowsTotal += result.rows.count
                if result.rows.contains(where: \.isOthers) { othersCalls += 1 }
                if result.rows.count == 1 { singleSpeakerWithTalk += 1 }
                let shareSum = result.rows.reduce(0) { $0 + $1.share }
                if !(abs(shareSum - 1) < 0.001) { shareBad += 1 }
                let percentSum = result.rows.reduce(0) { $0 + Int(($1.share * 100).rounded()) }
                if abs(percentSum - 100) > result.rows.count { percentBad += 1 }
                for row in result.rows {
                    let nums = [row.talkSeconds, row.share, row.longestTurnSeconds]
                        + [row.medianReplySeconds, row.wordsPerMinute, row.fillersPer100].compactMap { $0 }
                    if nums.contains(where: { !$0.isFinite || $0 < 0 }) { numberBad += 1 }
                    if let d = row.medianReplySeconds { delays.append(d); delayRows += 1 }
                    if let w = row.wordsPerMinute {
                        wpmValues.append(w)
                        if w > 400 {
                            wpmOver400 += 1
                            wpmOutliers.append("talk \(Int(row.talkSeconds)) s, \(Int(w)) wpm, others=\(row.isOthers), turns \(row.turns), call \(Int(result.callSeconds)) s")
                        }
                    }
                }
                if !result.callSeconds.isFinite || result.callSeconds < 0 || !result.totalTalkSeconds.isFinite { numberBad += 1 }
                let tableRows = statsSection.split(separator: "\n").filter { $0.hasPrefix("| ") }
                // header + one per speaker; every row has 9 cells (an escaped pipe in a label is not a separator).
                let expectedRows = result.rows.count + 1
                if tableRows.count != expectedRows { cellCountBad += 1 }
                for r in tableRows {
                    let cells = r.replacingOccurrences(of: "\\|", with: "").split(separator: "|", omittingEmptySubsequences: false)
                    if cells.count != 11 { cellCountBad += 1 }   // 9 cells + the two outer empties
                }
            }

            let qs = QuestionsAsked.find(in: transcript)
            if !qs.isEmpty {
                if !questionsSection.isEmpty { withQuestions += 1 }
                if qs.count > QuestionsAsked.maxQuestions { capHits += 1 }
                if !questionsSection.isEmpty, structureViolations(questionsSection) == 0 {
                    // the section's own line count: capped list + at most one "and N more" line
                    let items = questionsSection.split(separator: "\n").filter { $0.hasPrefix("- ") }.count
                    if items > QuestionsAsked.maxQuestions + 1 { structureBad += 1 }
                }
                let perSpeaker = Dictionary(grouping: qs, by: \.speaker).mapValues(\.count)
                questionsSharePerSpeaker.append(Double(perSpeaker.values.max() ?? 0) / Double(qs.count))
                let minutes = max(1, (transcript.segments.map(\.end).max() ?? 0) / 60)
                if Double(qs.count) / minutes > 1 { questionsMoreThanOnePerMinute += 1 }
            }
            questionsPerCall.append(Double(qs.count))
            totalQuestions += qs.count
            answered += qs.filter(\.answered).count
            if labels.count == 1 {
                singleLabelCalls += 1; singleLabelQuestions += qs.count
                singleLabelUnanswered += qs.filter { !$0.answered }.count
            }
            for q in qs {
                let words = ConversationTurns.wordCount(q.text)
                let bucket = words < 20 ? 0 : words < 30 ? 1 : words < 50 ? 2 : 3
                longBuckets[bucket] += 1
                if q.text.count >= QuestionsAsked.maxQuoteCharacters - 1 { cutQuestions += 1 }
                if let first = q.text.first, first.isLowercase { lowercaseStart += 1 }
                let last = q.text.dropLast().split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "’" }).last
                    .map { String($0).lowercased() } ?? ""
                if Self.tagWords.contains(last) { tagEnding[last, default: 0] += 1 }
                let key = "\(Self.tagWords.contains(last) ? "tag" : "plain")/\(bucket)"
                byKind[key, default: (0, 0)].0 += 1
                if q.answered { byKind[key, default: (0, 0)].1 += 1 }
                questionWords[min(words, 12), default: 0] += 1
                // Tag-like: the clause after the last comma is at most 2 words ("..., right?").
                if let comma = q.text.lastIndex(of: ",") {
                    let tail = q.text[q.text.index(after: comma)...]
                    if ConversationTurns.wordCount(String(tail)) <= 2 { shortTailAfterComma += 1 }
                }
                if words == QuestionsAsked.minWords { tagTailQuestions += 1 }
            }
        }

        func hist(_ h: [Int: Int]) -> String { h.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: " ") }
        print("""
        === conversation real-data aggregate (numbers only) ===
        files: \(names.count)  parsed: \(parsed)  unparsable: \(unparsable)  empty-after-sanitise: \(empty)
        calls with no speaker label at all (no section by design): \(noSpeakerLabel)
        calls with a Conversation-statistics section: \(withStats)   with a Questions-asked section: \(withQuestions)
        speakers per call (distinct labels: calls): \(hist(speakersPerCall))
        label kinds (calls): SPEAKER_nn only \(labelKinds.generic), named only \(labelKinds.named), mixed \(labelKinds.mixed)
        calls with some unlabelled segments next to labelled ones: \(unknownSpeakerCalls)
        calls with a folded "Others" row: \(othersCalls)   calls whose table has a single row: \(singleSpeakerWithTalk)
        speakers per call over 90 min (labels: calls): \(hist(longCallSpeakers))
        call length minutes: \(summary(callMinutes))
        segments per call: \(summary(segmentsPerCall))   total segments: \(totalSegments)  blank-text: \(emptyTextSegments)  zero-length: \(zeroLengthSegments)  calls with overlapping segments: \(overlapCalls)
        questions per call (all calls): \(summary(questionsPerCall))   total: \(totalQuestions)
        calls over the \(QuestionsAsked.maxQuestions)-question cap: \(capHits)
        share answered: \(totalQuestions == 0 ? "n/a" : String(format: "%.1f%%", Double(answered) * 100 / Double(totalQuestions)))
        question length in words (12 = 12+): \(hist(questionWords))
        questions with a short tail after a comma (tag-like): \(shortTailAfterComma) of \(totalQuestions)
        calls with more than one question per minute: \(questionsMoreThanOnePerMinute)
        biggest asker's share of a call's questions: \(summary(questionsSharePerSpeaker.map { $0 * 100 }))
        rows with a median reply: \(delayRows) of \(rowsTotal);  median reply seconds: \(summary(delays))
        words/min per row: \(summary(wpmValues))  rows over 400: \(wpmOver400)
        questions by length 4-19 / 20-29 / 30-49 / 50+ words: \(longBuckets)   cut at 200 characters: \(cutQuestions)   starting lowercase: \(lowercaseStart)
        questions whose last word is a common tag (word: count): \(tagEnding.sorted { $0.value > $1.value }.map { "\($0.key):\($0.value)" }.joined(separator: " "))
        single-label calls: \(singleLabelCalls) with \(singleLabelQuestions) questions, \(singleLabelUnanswered) of them "no answer heard"
        questions (count/answered) by kind and length bucket (0: 4-19 words, 1: 20-29, 2: 30-49): \(byKind.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.0)/\($0.value.1)" }.joined(separator: " "))
        renders over 40 ms: \(slowInfo.joined(separator: "; "))
        words/min outlier rows: \(wpmOutliers.joined(separator: "; "))
        renders over 100 ms: \(slowRenders)   slowest render ms: \(String(format: "%.1f", maxMillis))
        structure violations (lines that are not heading/table/list/summary): \(structureBad)
        bad numbers (NaN/inf/negative/text): \(numberBad)   share sums off 100%: \(shareBad)   rounded percent sums off: \(percentBad)   table shape bad: \(cellCountBad)
        === end ===
        """)

        XCTAssertEqual(unparsable, 0, "files that did not parse")
        XCTAssertEqual(structureBad, 0)
        XCTAssertEqual(numberBad, 0)
        XCTAssertEqual(shareBad, 0)
        XCTAssertEqual(cellCountBad, 0)
        XCTAssertEqual(slowRenders, 0)
    }
}
