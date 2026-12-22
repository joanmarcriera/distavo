import XCTest
@testable import DistavoCore

/// The tour teaches and points (docs/app-tour.md, "What a step teaches"): every step of the full tour and of 1.25.0 lists
/// what you can do there, a Settings step names the section it lands on, and a step about a thing that is not a Settings
/// control carries a small example made from the app's own helpers.
final class TourTeachesTests: XCTestCase {

    private var taught: [TourStep] { TourCatalog.steps.filter { $0.inFullTour || $0.since == "1.25.0" } }

    // MARK: Points

    func testEveryFullTourAndRelease125StepListsTwoToFourPointsInEveryEdition() {
        XCTAssertFalse(taught.isEmpty)
        for s in taught {
            for e in s.editions {
                let n = s.points(for: e).count
                XCTAssertTrue((2...4).contains(n), "\(s.id) in \(e): \(n) points")
            }
        }
    }

    func testPointsArePlainAndShort() {
        for s in TourCatalog.steps {
            for e in s.editions {
                for p in s.points(for: e) {
                    XCTAssertFalse(p.isEmpty, s.id)
                    XCTAssertLessThanOrEqual(p.count, 120, "\(s.id): \(p)")
                    XCTAssertFalse(p.contains("http") || p.contains("\u{2014}"), "\(s.id): \(p)")
                    XCTAssertFalse(p.contains("**") || p.contains("`") || p.contains("]("), "markdown in \(s.id)")
                    XCTAssertFalse(p.hasPrefix("#") || p.hasPrefix("- ") || p.hasPrefix("* ") || p.hasPrefix("\u{2022}"), "bullet in \(s.id)")
                    XCTAssertTrue(p.last == "." || p.last == "\u{2026}", "a point is a sentence: \(s.id): \(p)")
                }
            }
        }
    }

    func testPointsAreNotRepeatedWithinAStep() {
        for s in TourCatalog.steps {
            for e in s.editions {
                let p = s.points(for: e)
                XCTAssertEqual(Set(p).count, p.count, s.id)
            }
        }
    }

    /// A menu item quoted in a point is written as the menu writes it: with its ellipsis (as the body test does).
    func testMenuNamesInPointsCarryTheirEllipsis() {
        let stems = ["Processing Queue", "Process a recording with", "Meeting Brief", "Merge People", "Name Voices",
                     "Open Action Items", "Today's Meetings", "Quick Notes", "Take the Tour", "What's New in This Version",
                     "Set Up Distavo", "Name This Speaker", "Open Transcript", "Rename Speakers", "Regenerate"]
        for s in TourCatalog.steps {
            for e in s.editions {
                for p in s.points(for: e) {
                    for stem in stems {
                        var from = p.startIndex
                        while let r = p.range(of: stem, range: from..<p.endIndex) {
                            let after = p[r.upperBound...]
                            XCTAssertTrue(after.hasPrefix("\u{2026}"), "\(stem) in \(s.id): \(p)")
                            from = r.upperBound
                        }
                    }
                }
            }
        }
    }

    func testPointsNeverNameAThingTheirEditionLacks() {
        let forbiddenInAppStore = ["Name Voices", "Remember this voice", "Recognise", "voiceprint", "Day mode", "Day Board",
                                   "Day board", "Heard today", "remembered voice"]
        for s in TourCatalog.steps {
            for p in s.points(for: .appStore) { for w in forbiddenInAppStore { XCTAssertFalse(p.contains(w), "\(s.id): \(p)") } }
            for e in [TourEdition.appStore, .setapp] {
                for p in s.points(for: e) { XCTAssertFalse(p.contains("Day Board") || p.contains("Day board"), "\(s.id) in \(e): \(p)") }
            }
        }
    }

    func testPointsOfAStepForAnEditionItDoesNotShipAreEmptyNotLeaked() {
        let board = TourCatalog.steps.first { $0.id == "day-board" }!
        XCTAssertTrue(board.points(for: .appStore).isEmpty)
        XCTAssertFalse(board.points(for: .direct).isEmpty)
    }

    func testTheSpeakerStepCarriesTheNamingFactsInEveryEditionAndTheVoicePointOnlyWhereVoicesExist() throws {
        let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == "speaker-colours" })
        for e in TourEdition.allCases {
            let text = s.points(for: e).joined(separator: " ")
            XCTAssertTrue(text.contains("one colour in every meeting"), "\(e)")
            XCTAssertTrue(text.contains("Name This Speaker\u{2026}") && text.contains("This Is Me") && text.contains("Rename\u{2026}"), "\(e)")
            XCTAssertTrue(text.contains("Note owner") && text.contains("Settings > Notes"), "\(e): This Is Me uses the note owner name")
            XCTAssertTrue(text.contains("empty"), "\(e): and is left out while it is empty")
        }
        XCTAssertTrue(s.points(for: .direct).joined().contains("Remember this voice"))
        XCTAssertTrue(s.points(for: .setapp).joined().contains("Remember this voice"))
        XCTAssertFalse(s.points(for: .appStore).joined().contains("Remember this voice"))
        XCTAssertFalse(s.points(for: .appStore).joined().lowercased().contains("voice"), "the App Store edition has no voice profiles")
    }

    // MARK: Anchors (Show Me lands ON the thing)

    func testASettingsActionDefaultsToNoAnchor() {
        XCTAssertEqual(TourAction.settings(.notes), TourAction.settings(.notes, anchor: nil))
        XCTAssertNotEqual(TourAction.settings(.notes), TourAction.settings(.notes, anchor: "obsidian"))
    }

    func testEverySettingsStepNamesAnAnchorThatExistsInThatPaneExceptTheGeneralOne() {
        for s in TourCatalog.steps {
            guard case .settings(let pane, let anchor) = s.action else { continue }
            if s.id == "more" { XCTAssertNil(anchor, "a pointer to two panes names no section"); continue }
            if s.id == "features-overview" { XCTAssertNil(anchor, "the Features pane is one list, it has no sections"); continue }
            let id = try? XCTUnwrap(anchor, "\(s.id) lands on a pane, not a section")
            guard let id else { continue }
            XCTAssertNotNil(SettingsAnchors.anchor(id, in: pane), "\(s.id): \(id) is not a section of \(pane)")
        }
    }

    func testAnAnchorIsEverywhereItsStepIs() {
        for s in TourCatalog.steps {
            guard case .settings(let pane, let id?) = s.action, let a = SettingsAnchors.anchor(id, in: pane) else { continue }
            XCTAssertTrue(s.editions.isSubset(of: a.editions), "\(s.id) is in an edition where \(id) does not exist")
            if a.needsRecorder { XCTAssertTrue(s.needsRecorder, "\(s.id): \(id) is missing on a Mac without the recorder") }
        }
    }

    func testAnchorIdsAreUniqueAndEachSectionHasAFixedTitle() {
        let ids = SettingsAnchors.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        for a in SettingsAnchors.all {
            XCTAssertFalse(a.title.isEmpty, a.id)
            XCTAssertTrue(a.id.allSatisfy { $0.isLowercase || $0 == "-" }, a.id)
            XCTAssertTrue(a.editions.contains { SettingsPane.visible(hasUpdates: $0 == .direct).contains(a.pane) }, a.id)
        }
    }

    func testTheAnchorsAreExactlyTheSectionsTheSettingsSourcesMark() throws {
        // .../apple/DistavoCore/Tests/DistavoCoreTests/TourTeachesTests.swift -> .../apple/Sources/Distavo/Settings
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let settings = url.appendingPathComponent("Sources/Distavo/Settings")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: settings, includingPropertiesForKeys: nil))
        var found = Set<String>()
        let regex = try NSRegularExpression(pattern: #"TourSection\("([^"]+)", anchor: "([^"]+)""#)
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for m in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                found.insert("\(text[Range(m.range(at: 2), in: text)!])|\(text[Range(m.range(at: 1), in: text)!])")
            }
        }
        XCTAssertFalse(found.isEmpty, "the settings sources mark no section")
        XCTAssertEqual(found, Set(SettingsAnchors.all.map { "\($0.id)|\($0.title)" }),
                       "registry (id|title) and the TourSection(...) calls of the Settings sources must match")
    }

    /// The registry's flags match how each section is gated in the Settings sources, as far as text can tell: a section
    /// whose `TourSection(` is directly under `if MeetingCaptureController.isSupported {` (or whose whole file is) needs
    /// the recorder, and a file that opens with `#if EDITION_DIRECT` is Direct only. It cannot see a gate made with
    /// anything else (a computed property, a condition several lines above, a parent view's `if` in another file, the
    /// section's own struct being called under a gate in a pane: that last one IS checked, by struct name), so a new kind
    /// of gate needs this test taught about it.
    func testEachAnchorsFlagsMatchHowItsSectionIsGatedInTheSettingsSources() throws {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let settings = url.appendingPathComponent("Sources/Distavo/Settings")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: settings, includingPropertiesForKeys: nil))
        var texts: [URL: String] = [:]
        for case let file as URL in files where file.pathExtension == "swift" { texts[file] = try String(contentsOf: file, encoding: .utf8) }
        let panes = texts.filter { $0.key.deletingLastPathComponent().lastPathComponent == "Panes" }.map(\.value)
        let structName = try NSRegularExpression(pattern: #"struct (\w+)\s*:\s*View"#)
        var checked = 0
        for a in SettingsAnchors.all {
            let needle = "TourSection(\"\(a.title)\", anchor: \"\(a.id)\""
            let (_, text) = try XCTUnwrap(texts.first { $0.value.contains(needle) }, a.id)
            let lines = text.components(separatedBy: "\n")
            let at = try XCTUnwrap(lines.firstIndex { $0.contains(needle) })
            let above = lines[max(0, at - 3)..<at].joined(separator: "\n")
            var gated = above.contains("MeetingCaptureController.isSupported")
            if !gated, let m = structName.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
                let name = String(text[Range(m.range(at: 1), in: text)!])
                gated = panes.contains { $0.components(separatedBy: "\n").contains { $0.contains("MeetingCaptureController.isSupported") && $0.contains("\(name)(") } }
            }
            XCTAssertEqual(a.needsRecorder, gated, "\(a.id): needsRecorder must say whether the section is drawn only with the recorder")
            let head = lines.first { !$0.hasPrefix("//") && !$0.hasPrefix("import") && !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
            let directOnly = head.hasPrefix("#if EDITION_DIRECT")
            XCTAssertEqual(a.editions == [.direct], directOnly, "\(a.id): editions must match the file's whole-file edition guard")
            checked += 1
        }
        XCTAssertEqual(checked, SettingsAnchors.all.count)
    }

    func testSettingsStepsOf125NameTheirSection() throws {
        let want = ["day-board": "day-board", "heard-today": "day-board", "obsidian-days": "obsidian"]
        for (step, anchor) in want {
            let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == step })
            guard case .settings(_, let got) = s.action else { return XCTFail(step) }
            XCTAssertEqual(got, anchor, step)
        }
    }

    // MARK: Illustrations

    func testTheSpeakerAndDayBoardStepsCarryAnIllustrationTheOthersDoNot() {
        for s in TourCatalog.steps {
            switch s.id {
            case "speaker-colours": XCTAssertEqual(s.illustration, .speakerNaming, s.id)
            case "day-board": XCTAssertEqual(s.illustration, .dayBoard, s.id)
            default: XCTAssertEqual(s.illustration, .none, s.id)
            }
        }
    }

    func testTheSpeakerExampleUsesTheRealColourHelperAndInventedPeople() {
        let ex = TourExamples.speakerNaming
        XCTAssertEqual(ex.badge, "Example")
        XCTAssertEqual(ex.lines.map(\.speaker), ["Anna", "Joan", "SPEAKER_02"])
        let want = SpeakerColours.indexes(labels: ex.lines.map(\.speaker))
        XCTAssertEqual(ex.lines.map(\.colourIndex), ex.lines.map { want[$0.speaker]! })
        XCTAssertEqual(Set(ex.lines.map(\.colourIndex)).count, 3, "three people, three colours")
        XCTAssertEqual(ex.lines[0].colourIndex, SpeakerBands.stableColourIndex("Anna"))
        XCTAssertEqual(ex.lines[1].colourIndex, SpeakerBands.stableColourIndex("Joan"))
        XCTAssertFalse(VoiceRecognition.isLabel("Anna"))
        XCTAssertTrue(VoiceRecognition.isLabel("SPEAKER_02"))
    }

    func testTheExampleMenuIsWhatTheRealRightClickOffersForTheUnnamedSpeaker() {
        let ex = TourExamples.speakerNaming
        let plan = SpeakerNaming.plan(label: ex.callout.label, noteOwner: ex.noteOwner, voiceProfilesOn: false)
        XCTAssertEqual(ex.callout.label, "SPEAKER_02")
        XCTAssertEqual(ex.callout.menu, plan.items.map(\.menuTitle))
        XCTAssertEqual(ex.callout.menu, ["Name This Speaker\u{2026}", "This Is Me"])
        XCTAssertEqual(ex.namedMenu, SpeakerNaming.plan(label: "Joan", noteOwner: ex.noteOwner, voiceProfilesOn: false).items.map(\.menuTitle))
        XCTAssertEqual(ex.namedMenu, ["Rename\u{2026}"])
    }

    func testTheMenuTitlesAreTheOnesTheTranscriptWindowShows() {
        XCTAssertEqual(SpeakerNaming.Item.nameThisSpeaker.menuTitle, "Name This Speaker\u{2026}")
        XCTAssertEqual(SpeakerNaming.Item.thisIsMe.menuTitle, "This Is Me")
        XCTAssertEqual(SpeakerNaming.Item.rename.menuTitle, "Rename\u{2026}")
    }

    func testTheExampleLinesHoldNoRealDataAndAreShort() {
        for line in TourExamples.speakerNaming.lines {
            XCTAssertLessThanOrEqual(line.text.count, 80)
            XCTAssertFalse(line.text.contains("@") || line.text.contains("http"))
        }
        XCTAssertEqual(TourExamples.dayBoard.badge, "Example")
        XCTAssertFalse(TourExamples.dayBoard.sessions.isEmpty)
        XCTAssertFalse(TourExamples.dayBoard.tasks.isEmpty)
        XCTAssertFalse(TourExamples.dayBoard.objectives.isEmpty)
    }

    // MARK: The planner is untouched

    func testThePlannerStillPicksTheSameStepsAsBefore() {
        let p = TourPlanner.plan(current: "1.25.0", lastSeen: "1.24.0", onboarded: true, showAfterUpdates: true, edition: .direct)
        XCTAssertEqual(p, .whatsNew(TourCatalog.whatsNewSteps(after: TourVersion("1.24.0")!, upTo: TourVersion("1.25.0")!, edition: .direct)))
    }
}

/// What the Show Me button says it will open, so nobody is surprised by a window that appears.
final class TourShowMeCaptionTests: XCTestCase {
    func testASettingsStepNamesThePaneAndTheSection() {
        XCTAssertEqual(TourAction.settings(.recording, anchor: "day-board").caption, "Opens Settings > Recording and points at Day board.")
        XCTAssertEqual(TourAction.settings(.notes, anchor: "obsidian").caption, "Opens Settings > Notes and points at Obsidian & frontmatter.")
        XCTAssertEqual(TourAction.settings(.recording).caption, "Opens Settings > Recording.")
    }
    func testOtherActionsSayWhichWindowOrFolder() {
        XCTAssertEqual(TourAction.notes.caption, "Opens the Notes window.")
        XCTAssertEqual(TourAction.setup.caption, "Opens Set Up Distavo\u{2026}")
        XCTAssertNil(TourAction.none.caption)
        for a in [TourAction.queue, .voices, .todaysMeetings, .recordingsFolder, .notesFolder] {
            XCTAssertFalse((a.caption ?? "").isEmpty, "\(a)")
        }
    }
    func testNoStepCaptionNamesASectionThatIsMissing() {
        for s in TourCatalog.steps {
            if case .settings(_, let id?) = s.action { XCTAssertEqual(s.action.caption?.contains(SettingsAnchors.all.first { $0.id == id }!.title), true, s.id) }
        }
    }
}

/// The speaker-colours step opens a transcript, not the Notes window, and says what it does when there is none.
final class TourTranscriptShowMeTests: XCTestCase {
    func testTheSpeakerStepOpensATranscript() throws {
        let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == "speaker-colours" })
        XCTAssertEqual(s.action, .transcript)
        XCTAssertEqual(TourAction.transcript.caption, "Opens the transcript of one of your newest notes.")
        XCTAssertTrue(s.body.contains("Show Me opens a transcript"), s.body)
        XCTAssertTrue(s.body.contains("Notes instead"), "what happens with no transcript yet: \(s.body)")
        XCTAssertFalse(s.body.contains("select a note"), "the old two-step route is gone")
    }
}
