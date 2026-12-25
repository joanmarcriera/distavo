import XCTest
@testable import DistavoCore

/// App tour (docs/app-tour.md): the planner's table, version parsing and the catalogue's invariants.
/// Fixed version strings everywhere except `testProjectVersionParses`, which reads project.yml.
final class AppTourTests: XCTestCase {

    // MARK: Version parsing

    func testVersionParsesThreeParts() {
        let v = TourVersion("1.24.0")
        XCTAssertEqual([v?.major, v?.minor, v?.patch], [1, 24, 0])
    }

    func testVersionTwoPartsEqualsPaddedThreeParts() {
        XCTAssertEqual(TourVersion("1.24"), TourVersion("1.24.0"))
        XCTAssertEqual(TourVersion("2"), TourVersion("2.0.0"))
    }

    func testVersionComparesNumericallyNotAsText() {
        XCTAssertTrue(TourVersion("1.9.0")! < TourVersion("1.10.0")!)
        XCTAssertTrue(TourVersion("1.2.9")! < TourVersion("1.2.10")!)
        XCTAssertTrue(TourVersion("1.24.10")! > TourVersion("1.24.2")!)
    }

    func testGarbageVersionsAreNil() {
        for s in ["", "abc", "1.x.0", "1..0", "1.2.3.4", "-1.0.0", "1.2.3-beta", "v1.2", " ", "1.2.", ".1"] {
            XCTAssertNil(TourVersion(s), "\(s)")
        }
        XCTAssertNil(TourVersion(nil))
    }

    func testVersionTrimsWhitespace() {
        XCTAssertEqual(TourVersion(" 1.24.0\n"), TourVersion("1.24.0"))
    }

    func testProjectVersionParses() throws {
        // .../apple/DistavoCore/Tests/DistavoCoreTests/AppTourTests.swift -> .../apple/project.yml
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let yml = try String(contentsOf: url.appendingPathComponent("project.yml"), encoding: .utf8)
        let line = try XCTUnwrap(yml.split(separator: "\n").first { $0.contains("MARKETING_VERSION") })
        let value = line.split(separator: ":").last.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \"")) }
        XCTAssertNotNil(TourVersion(value), "MARKETING_VERSION line: \(line)")
    }

    // MARK: Planner table

    private func ids(_ plan: TourPlan) -> [String] {
        switch plan {
        case .full(let s), .whatsNew(let s): return s.map(\.id)
        case .nothing: return []
        }
    }

    private func plan(_ current: String?, lastSeen: String?, onboarded: Bool = true, showAfter: Bool = true,
                      edition: TourEdition = .direct) -> TourPlan {
        TourPlanner.plan(current: current, lastSeen: lastSeen, onboarded: onboarded,
                         showAfterUpdates: showAfter, edition: edition)
    }

    func testNewUserGetsTheFullTourInEveryEdition() {
        for e in TourEdition.allCases {
            let p = plan("1.24.0", lastSeen: nil, onboarded: false, edition: e)
            XCTAssertEqual(p, .full(TourCatalog.fullTour(edition: e)), "\(e)")
            XCTAssertFalse(ids(p).isEmpty, "\(e)")
        }
    }

    func testNewUserGetsTheFullTourEvenWhenAutomaticWhatsNewIsOff() {
        XCTAssertEqual(plan("1.24.0", lastSeen: nil, onboarded: false, showAfter: false),
                       .full(TourCatalog.fullTour(edition: .direct)))
    }

    func testNewUserGetsTheFullTourWhateverTheVersionsSay() {
        XCTAssertEqual(plan("garbage", lastSeen: "9.9.9", onboarded: false),
                       .full(TourCatalog.fullTour(edition: .direct)))
    }

    func testPreTourUserSeesOnlyTheCurrentVersionsChanges() {
        let p = plan("1.24.0", lastSeen: nil)
        guard case .whatsNew(let steps) = p else { return XCTFail("\(p)") }
        XCTAssertFalse(steps.isEmpty)
        XCTAssertTrue(steps.allSatisfy { $0.since != nil && TourVersion($0.since)?.minor == 24 })
    }

    func testPreTourUserOnTheBaselineReleaseOrBelowGetsNothing() {
        XCTAssertEqual(plan(TourCatalog.firstTourBaseline, lastSeen: nil), .nothing)
        XCTAssertEqual(plan("1.22.0", lastSeen: nil), .nothing)
    }

    func testBaselineIsTheReleaseBeforeTheFirstWhatsNew() {
        let oldest = TourCatalog.steps.compactMap { TourVersion($0.since) }.min()!
        XCTAssertTrue(TourVersion(TourCatalog.firstTourBaseline)! < oldest)
    }

    // A synthetic catalogue with steps for two releases.
    private func step(_ id: String, since: String?, full: Bool = false, editions: Set<TourEdition> = Set(TourEdition.allCases),
                      recorder: Bool = false) -> TourStep {
        TourStep(id: id, title: id, body: id, symbol: "star", since: since, editions: editions, inFullTour: full,
                 needsRecorder: recorder)
    }

    func testPreTourUserSkippingAReleaseSeesBothReleases() {
        let cat = [step("a", since: "1.24.0"), step("b", since: "1.25.0"), step("c", since: "1.26.0"), step("basic", since: nil, full: true)]
        let p = TourPlanner.plan(current: "1.25.0", lastSeen: nil, onboarded: true, showAfterUpdates: true,
                                 edition: .direct, catalogue: cat)
        XCTAssertEqual(ids(p), ["a", "b"])
        // Already on 1.24 with the tour: only the new release.
        let q = TourPlanner.plan(current: "1.25.0", lastSeen: "1.24.0", onboarded: true, showAfterUpdates: true,
                                 edition: .direct, catalogue: cat)
        XCTAssertEqual(ids(q), ["b"])
    }

    func testPreTourUserOnAPatchOfTheNextMinorSeesIt() {
        XCTAssertEqual(plan("1.24.3", lastSeen: nil), plan("1.24.0", lastSeen: nil))
        XCTAssertFalse(ids(plan("1.24.3", lastSeen: nil)).isEmpty)
    }

    func testPreTourUserWhoOptedOutSeesNothing() {
        XCTAssertEqual(plan("1.25.0", lastSeen: nil, showAfter: false), .nothing)
    }

    // MARK: Recorder availability (macOS 14.0 to 14.3 has no built-in recorder)

    func testStepsNeedingTheRecorderAreFlagged() {
        let flagged = Set(TourCatalog.steps.filter(\.needsRecorder).map(\.id))
        XCTAssertEqual(flagged, ["record", "schedule", "live-assist", "live-coach", "recording-notice", "day-mode", "day-map", "ask-later", "two-meetings", "mic-silent", "new-meeting-mark", "recording-size", "convert-16bit", "template-auto", "live-day-mode", "live-find", "empty-rooms"])
    }

    func testNoRecorderLeavesRecorderStepsOutOfEveryTour() {
        for e in TourEdition.allCases {
            let tour = TourPlanner.plan(current: "1.24.0", lastSeen: nil, onboarded: false, showAfterUpdates: true,
                                        edition: e, recorderAvailable: false)
            guard case .full(let full) = tour else { return XCTFail("\(tour)") }
            XCTAssertTrue(full.allSatisfy { !$0.needsRecorder }, "\(e)")
            XCTAssertFalse(full.contains { $0.id == "record" })
            XCTAssertTrue((6...12).contains(full.count), "\(e): \(full.count)")
            XCTAssertEqual(full.last?.id, "more")
            let news = TourPlanner.plan(current: "1.24.0", lastSeen: "1.23.0", onboarded: true, showAfterUpdates: true,
                                        edition: e, recorderAvailable: false)
            guard case .whatsNew(let steps) = news else { return XCTFail("\(news)") }
            XCTAssertEqual(Set(steps.map(\.id)), Set(["note-sections", "tour-help"] + (e == .appStore ? [] : ["voices-agree"])), "\(e)")
            XCTAssertTrue(TourPlanner.onDemandFull(edition: e, recorderAvailable: false).allSatisfy { !$0.needsRecorder })
            XCTAssertTrue(TourPlanner.onDemandWhatsNew(current: "1.24.0", edition: e, recorderAvailable: false).allSatisfy { !$0.needsRecorder })
        }
    }

    func testRecorderAvailableKeepsThem() {
        let full = TourCatalog.fullTour(edition: .direct, recorderAvailable: true)
        XCTAssertTrue(full.contains { $0.id == "record" })
        XCTAssertEqual(TourCatalog.fullTour(edition: .direct), full)
    }

    func testOnlyRecorderStepsInAReleaseLeavesNothingToShowWithoutOne() {
        let cat = [step("r", since: "1.24.0", recorder: true)]
        XCTAssertEqual(TourPlanner.plan(current: "1.24.0", lastSeen: "1.23.0", onboarded: true, showAfterUpdates: true,
                                        edition: .direct, recorderAvailable: false, catalogue: cat), .nothing)
        XCTAssertTrue(TourPlanner.onDemandWhatsNew(current: "1.24.0", edition: .direct, recorderAvailable: false, catalogue: cat).isEmpty)
        XCTAssertEqual(TourPlanner.onDemandWhatsNew(current: "1.24.0", edition: .direct, recorderAvailable: true, catalogue: cat).count, 1)
    }

    // MARK: Wording the owner reviewed

    func testRenameSheetControlIsNamedAsOnTheSheet() {
        let voices = TourCatalog.steps.first { $0.id == "voices" }!
        XCTAssertTrue(voices.body.contains("Recognise them automatically next time"))
        XCTAssertFalse(voices.body.contains("Remember this voice"))
    }

    func testDayModeSaysWhenASessionIsDeleted() {
        let day = TourCatalog.steps.first { $0.id == "day-mode" }!
        XCTAssertTrue(day.body.contains("Every session is kept unless you switch on deleting"))
        XCTAssertTrue(day.body.contains("Recognise remembered voices on and your own voice remembered"))
    }

    func testMoreStepDoesNotClaimEachReleaseIsExplained() {
        let more = TourCatalog.steps.first { $0.id == "more" }!
        XCTAssertTrue(more.body.contains("what the current release added"))
        XCTAssertFalse(more.body.contains("each release"))
        // Written for every Mac: it names no feature that needs the recorder or a Direct-only one.
        XCTAssertFalse(more.needsRecorder)
        for word in ["scheduled", "Scheduled", "Live", "live", "Day mode", "Ask Me Later"] { XCTAssertFalse(more.body.contains(word), word) }
    }

    func testOnDeviceSummariesAreNamedAsAMacOS26Option() {
        let engines = TourCatalog.steps.first { $0.id == "engines" }!
        XCTAssertTrue(engines.body.contains("on macOS 26 you can also switch on on-device summaries (preview)"))
        XCTAssertFalse(TourCatalog.steps.first { $0.id == "welcome" }!.body.contains("Apple"))
    }

    func testLiveAssistNamesItsRequirements() {
        let live = TourCatalog.steps.first { $0.id == "live-assist" }!
        XCTAssertTrue(live.body.contains("Apple silicon"))
        XCTAssertTrue(live.body.contains("Fast model already downloaded"))
        XCTAssertTrue(live.body.contains("English"))
    }

    /// A menu item quoted in a step is written as the menu writes it: with its ellipsis.
    func testMenuNamesCarryTheirEllipsis() throws {
        let stems = ["Processing Queue", "Process a recording with", "Meeting Brief", "Merge People", "Name Voices",
                     "Open Action Items", "Today's Meetings", "Quick Notes", "Take the Tour", "What's New in This Version",
                     "Set Up Distavo", "Name This Speaker"]
        for s in TourCatalog.steps {
            for stem in stems {
                var from = s.body.startIndex
                while let r = s.body.range(of: stem, range: from..<s.body.endIndex) {
                    XCTAssertTrue(s.body[r.upperBound...].hasPrefix("\u{2026}"), "\(stem) in \(s.id)")
                    from = r.upperBound
                }
            }
            XCTAssertFalse(s.body.contains("Notes in the menu"), s.id)
            XCTAssertFalse(s.body.contains("Menu"), "wrong menu name in \(s.id)")
        }
    }

    func testGarbageLastSeenIsTreatedLikeNoneStored() {
        XCTAssertEqual(plan("1.24.0", lastSeen: "oops"), plan("1.24.0", lastSeen: nil))
    }

    func testUpgradeOverOneVersionListsTheNewStepsOnly() {
        let p = plan("1.24.0", lastSeen: "1.23.0")
        guard case .whatsNew(let steps) = p else { return XCTFail("\(p)") }
        let low = TourVersion("1.23.0")!, high = TourVersion("1.24.0")!
        XCTAssertTrue(steps.allSatisfy { s in TourVersion(s.since).map { $0 > low && $0 <= high } ?? false })
        XCTAssertTrue(steps.contains { $0.id == "schedule" })
    }

    func testUpgradeOverSeveralVersionsListsEveryVersionInBetween() {
        let p = plan("1.24.0", lastSeen: "1.20.5")
        let expected = TourCatalog.whatsNewSteps(after: TourVersion("1.20.5")!, upTo: TourVersion("1.24.0")!, edition: .direct)
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(p, .whatsNew(expected))
    }

    func testWhatsNewStepsRespectBothEnds() {
        // Catalogue steps are 1.24.0 to 1.27.0: a window that ends before them, or starts after them, holds none.
        XCTAssertTrue(TourCatalog.whatsNewSteps(after: TourVersion("1.20.0")!, upTo: TourVersion("1.23.9")!, edition: .direct).isEmpty)
        XCTAssertTrue(TourCatalog.whatsNewSteps(after: TourVersion("1.27.0")!, upTo: TourVersion("1.30.0")!, edition: .direct).isEmpty)
        // Starting at 1.24.0 holds the 1.25.0 steps only; ending at 1.24.0 holds the 1.24.0 ones only.
        XCTAssertTrue(TourCatalog.whatsNewSteps(after: TourVersion("1.24.0")!, upTo: TourVersion("1.25.0")!, edition: .direct)
            .allSatisfy { $0.since == "1.25.0" })
        XCTAssertTrue(TourCatalog.whatsNewSteps(after: TourVersion("1.20.0")!, upTo: TourVersion("1.24.0")!, edition: .direct)
            .allSatisfy { $0.since == "1.24.0" })
    }

    func testLiveAssistInDayModeIsADirectOnlyStepOf126() throws {
        let after = TourVersion("1.25.0")!, upTo = TourVersion("1.26.0")!
        let step = try XCTUnwrap(TourCatalog.whatsNewSteps(after: after, upTo: upTo, edition: .direct)
            .first { $0.id == "live-day-mode" })
        XCTAssertTrue(step.needsRecorder)
        for edition in [TourEdition.appStore, .setapp] {
            XCTAssertFalse(TourCatalog.whatsNewSteps(after: after, upTo: upTo, edition: edition).contains { $0.id == "live-day-mode" })
        }
    }

    func testSameVersionAndDowngradeAreNothing() {
        XCTAssertEqual(plan("1.24.0", lastSeen: "1.24.0"), .nothing)
        XCTAssertEqual(plan("1.24.0", lastSeen: "1.24"), .nothing)
        XCTAssertEqual(plan("1.24.0", lastSeen: "1.25.0"), .nothing)
        XCTAssertEqual(plan("1.9.0", lastSeen: "1.10.0"), .nothing)
    }

    func testUpgradeWithNoStepsInBetweenIsNothing() {
        XCTAssertEqual(plan("1.30.0", lastSeen: "1.27.0"), .nothing)
    }

    func testOptingOutSuppressesOnlyTheAutomaticWhatsNew() {
        XCTAssertEqual(plan("1.24.0", lastSeen: "1.23.0", showAfter: false), .nothing)
        XCTAssertEqual(plan("1.24.0", lastSeen: nil, showAfter: false), .nothing)
        // The Help menu items are not affected.
        XCTAssertFalse(TourPlanner.onDemandFull(edition: .direct).isEmpty)
        XCTAssertFalse(TourPlanner.onDemandWhatsNew(current: "1.24.0", edition: .direct).isEmpty)
    }

    func testGarbageCurrentVersionGivesNoAutomaticWhatsNew() {
        XCTAssertEqual(plan("garbage", lastSeen: "1.23.0"), .nothing)
        XCTAssertEqual(plan(nil, lastSeen: nil), .nothing)
    }

    func testEditionsGetOnlyTheirOwnSteps() {
        let direct = ids(plan("1.24.0", lastSeen: "1.23.0", edition: .direct))
        let store = ids(plan("1.24.0", lastSeen: "1.23.0", edition: .appStore))
        let setapp = ids(plan("1.24.0", lastSeen: "1.23.0", edition: .setapp))
        XCTAssertTrue(direct.contains("day-mode"))
        XCTAssertFalse(store.contains("day-mode"))
        XCTAssertFalse(setapp.contains("day-mode"))
        XCTAssertTrue(store.contains("schedule") && setapp.contains("schedule"))
    }

    func testPlannerResultsHaveNoStepsForAnotherEdition() {
        for e in TourEdition.allCases {
            for p in [plan("1.24.0", lastSeen: nil, onboarded: false, edition: e),
                      plan("1.24.0", lastSeen: "1.0.0", edition: e)] {
                switch p {
                case .full(let s), .whatsNew(let s): XCTAssertTrue(s.allSatisfy { $0.editions.contains(e) })
                case .nothing: break
                }
            }
        }
    }

    // MARK: On demand

    func testOnDemandFullIsTheFullTour() {
        for e in TourEdition.allCases { XCTAssertEqual(TourPlanner.onDemandFull(edition: e), TourCatalog.fullTour(edition: e)) }
    }

    func testOnDemandWhatsNewIsTheCurrentVersionsSteps() {
        let steps = TourPlanner.onDemandWhatsNew(current: "1.24.0", edition: .direct)
        XCTAssertFalse(steps.isEmpty)
        XCTAssertTrue(steps.allSatisfy { $0.since == "1.24.0" })
    }

    func testOnDemandWhatsNewFallsBackToTheNewestVersionWithSteps() {
        let newest = TourCatalog.steps.compactMap { TourVersion($0.since) }.max()!
        let steps = TourPlanner.onDemandWhatsNew(current: "9.0.0", edition: .direct)
        XCTAssertFalse(steps.isEmpty)
        XCTAssertTrue(steps.allSatisfy { TourVersion($0.since) == newest })
        XCTAssertEqual(steps, TourPlanner.onDemandWhatsNew(current: "garbage", edition: .direct))
    }

    // MARK: Catalogue invariants

    func testIdsAreUniqueAndSinceParses() {
        let all = TourCatalog.steps
        XCTAssertFalse(all.isEmpty)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for s in all where s.since != nil { XCTAssertNotNil(TourVersion(s.since), s.id) }
    }

    func testTextLengths() {
        for s in TourCatalog.steps {
            XCTAssertLessThanOrEqual(s.title.count, 40, s.id)
            XCTAssertLessThanOrEqual(s.body.count, 450, s.id)
            XCTAssertFalse(s.title.isEmpty || s.body.isEmpty || s.symbol.isEmpty, s.id)
        }
    }

    func testTextIsPlain() {
        for s in TourCatalog.steps {
            for text in [s.title, s.body] {
                XCTAssertFalse(text.contains("http"), s.id)
                XCTAssertFalse(text.contains("\u{2014}"), "em dash in \(s.id)")
                XCTAssertFalse(text.contains("**") || text.contains("`") || text.contains("]("), "markdown in \(s.id)")
                for line in text.split(separator: "\n") {
                    XCTAssertFalse(line.hasPrefix("#") || line.hasPrefix("- ") || line.hasPrefix("* "), "markdown in \(s.id)")
                }
            }
        }
    }

    func testEveryStepIsInAtLeastOneEdition() {
        for s in TourCatalog.steps { XCTAssertFalse(s.editions.isEmpty, s.id) }
    }

    func testDirectOnlyStepsAreAbsentElsewhere() {
        let dayMode = TourCatalog.steps.first { $0.id == "day-mode" }
        XCTAssertEqual(dayMode?.editions, [.direct])
        for e in [TourEdition.appStore, .setapp] {
            XCTAssertFalse(TourCatalog.fullTour(edition: e).contains { $0.id == "day-mode" })
        }
    }

    func testVoicesAreAbsentFromTheAppStore() {
        let voices = TourCatalog.steps.filter { $0.id.hasPrefix("voices") }
        XCTAssertFalse(voices.isEmpty)
        for s in voices { XCTAssertFalse(s.editions.contains(.appStore), s.id) }
        XCTAssertTrue(TourCatalog.steps.filter { $0.action == .voices }.allSatisfy { !$0.editions.contains(.appStore) })
        XCTAssertFalse(TourCatalog.fullTour(edition: .appStore).contains { $0.id.hasPrefix("voices") })
        XCTAssertTrue(TourCatalog.fullTour(edition: .direct).contains { $0.id.hasPrefix("voices") })
    }

    func testStepsNeverNameAThingTheirEditionLacks() {
        for s in TourCatalog.steps where !s.editions.subtracting([.direct]).isEmpty {
            XCTAssertFalse(s.body.contains("Day mode") || s.body.contains("Record the Day"), s.id)
        }
        for s in TourCatalog.steps where s.editions.contains(.appStore) {
            XCTAssertFalse(s.body.contains("Name Voices") || s.body.contains("Remember this voice")
                           || s.body.contains("Recognise them automatically next time")
                           || s.body.contains("Recognise remembered voices"), s.id)
        }
    }

    func testSettingsActionsPointAtPanesVisibleInTheEditionsOfTheStep() {
        for s in TourCatalog.steps {
            guard case .settings(let pane, _) = s.action else { continue }
            for e in s.editions {
                XCTAssertTrue(SettingsPane.visible(hasUpdates: e == .direct).contains(pane), "\(s.id) in \(e)")
            }
        }
    }

    func testFullTourSizeInEveryEdition() {
        for e in TourEdition.allCases {
            let n = TourCatalog.fullTour(edition: e).count
            XCTAssertTrue((6...12).contains(n), "\(e): \(n)")
        }
    }

    func testFullTourStartsWithWelcomeAndEndsWithMore() {
        for e in TourEdition.allCases {
            let tour = TourCatalog.fullTour(edition: e)
            XCTAssertEqual(tour.first?.id, "welcome")
            XCTAssertEqual(tour.last?.id, "more")
        }
    }

    func testWhatsNewStepsStayOutOfTheFullTour() {
        let news = TourCatalog.steps.filter { $0.since != nil }
        XCTAssertFalse(news.isEmpty)
        XCTAssertTrue(news.allSatisfy { !$0.inFullTour })
        XCTAssertTrue(TourCatalog.steps.filter(\.inFullTour).allSatisfy { $0.since == nil })
    }

    func testEveryNewOptionOfTheReleaseHasAStep() {
        let ids = Set(TourCatalog.steps.map(\.id))
        for id in ["schedule", "live-assist", "note-sections", "ask-later", "two-meetings", "day-mode", "recording-notice"] {
            XCTAssertTrue(ids.contains(id), id)
        }
    }

    func testTheLossyConversionStepIsNotInTheAppStoreEdition() throws {
        let step = try XCTUnwrap(TourCatalog.steps.first { $0.id == "convert-16bit" })
        XCTAssertFalse(step.editions.contains(.appStore), "the button is compiled out of that edition until the Bin is proved sandboxed")
        XCTAssertTrue(step.editions.contains(.direct) && step.editions.contains(.setapp))
        XCTAssertFalse(ids(plan("1.24.0", lastSeen: "1.23.0", edition: .appStore)).contains("convert-16bit"))
        XCTAssertTrue(ids(plan("1.24.0", lastSeen: "1.23.0", edition: .direct)).contains("convert-16bit"))
    }

    // MARK: 1.25.0

    private func steps125(_ e: TourEdition) -> [TourStep] {
        TourCatalog.whatsNewSteps(after: TourVersion("1.24.0")!, upTo: TourVersion("1.25.0")!, edition: e)
    }

    func testRelease125HasItsFiveStepsInTheRightEditions() {
        let all = TourCatalog.steps.filter { $0.since == "1.25.0" }
        XCTAssertEqual(Set(all.map(\.id)), ["day-board", "heard-today", "speaker-colours", "obsidian-days", "setup-journey"])
        XCTAssertTrue(all.allSatisfy { !$0.inFullTour })
        XCTAssertEqual(Set(steps125(.direct).map(\.id)), Set(all.map(\.id)))
        for e in [TourEdition.appStore, .setapp] {
            XCTAssertEqual(Set(steps125(e).map(\.id)), ["speaker-colours", "obsidian-days", "setup-journey"], "\(e)")
        }
    }

    func testDayBoardStepsAreDirectOnlyAndNameTheExactSettingsPlace() throws {
        let board = try XCTUnwrap(TourCatalog.steps.first { $0.id == "day-board" })
        let heard = try XCTUnwrap(TourCatalog.steps.first { $0.id == "heard-today" })
        for s in [board, heard] {
            XCTAssertEqual(s.editions, [.direct], s.id)
            XCTAssertEqual(s.action, .settings(.recording, anchor: "day-board"), s.id)
            XCTAssertTrue(s.body.contains("Settings > Recording > Day board"), s.id)
            XCTAssertTrue(s.body.contains("Off until") || s.body.contains("off until"), "says it is off by default: \(s.id)")
        }
        XCTAssertTrue(board.body.contains("Show the Day Board window"))
        XCTAssertTrue(heard.body.contains("Offer ticks and a plan from what I said"))
        XCTAssertTrue(heard.body.contains("without your click") || heard.body.contains("nothing is ticked"))
    }

    func testTheObsidianDayPageStepNamesTheToggleAndSection() throws {
        let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == "obsidian-days" })
        XCTAssertTrue(s.body.contains("Keep a page for each day in the vault"))
        XCTAssertTrue(s.body.contains("Settings > Notes"))
        XCTAssertTrue(s.body.contains("Obsidian & frontmatter"))
        XCTAssertEqual(s.action, .settings(.notes, anchor: "obsidian"))
    }

    func testTheSpeakerStepNamesTheContextMenuItemsAndTheOwnerNameSetting() throws {
        // The menu items and the owner-name rule moved from the paragraph into the step's points (`TourTeachesTests`
        // checks them per edition); the paragraph now says where to click.
        let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == "speaker-colours" })
        let text = s.body + " " + s.points(for: .direct).joined(separator: " ")
        XCTAssertTrue(text.contains("Name This Speaker\u{2026}") && text.contains("This Is Me"))
        XCTAssertTrue(text.contains("Note owner") && text.contains("Settings > Notes"), "This Is Me uses the note owner name")
        XCTAssertTrue(text.contains("left out while that is empty"), "SpeakerNaming.plan leaves it out for an empty owner")
        XCTAssertEqual(SpeakerNaming.plan(label: "SPEAKER_00", noteOwner: "", voiceProfilesOn: false).items, [.nameThisSpeaker])
        XCTAssertFalse(s.body.lowercased().contains("voiceprint"), "the App Store edition has this step")
        XCTAssertFalse(s.points(for: .appStore).joined().lowercased().contains("voiceprint"))
    }

    func testTheSetupStepOpensTheJourneyAndNamesTheHelpItem() throws {
        let s = try XCTUnwrap(TourCatalog.steps.first { $0.id == "setup-journey" })
        XCTAssertEqual(s.action, .setup)
        XCTAssertTrue(s.body.contains("Help > Set Up Distavo\u{2026}"))
        XCTAssertTrue(s.body.contains("nothing is on until you tick it"))
    }

    func testUpgradeFrom124ShowsOnlyThe125Steps() {
        let p = plan("1.25.0", lastSeen: "1.24.0")
        XCTAssertEqual(Set(ids(p)), ["day-board", "heard-today", "speaker-colours", "obsidian-days", "setup-journey"])
        XCTAssertEqual(Set(ids(plan("1.25.0", lastSeen: "1.24.0", edition: .appStore))), ["speaker-colours", "obsidian-days", "setup-journey"])
    }

    func testUpgradeFrom123ShowsBoth124And125Steps() {
        let got = Set(ids(plan("1.25.0", lastSeen: "1.23.0")))
        XCTAssertTrue(got.contains("schedule") && got.contains("day-board"))
    }

    func testOnDemandWhatsNewOf125IsTheNewSteps() {
        let direct = TourPlanner.onDemandWhatsNew(current: "1.25.0", edition: .direct)
        XCTAssertTrue(direct.allSatisfy { $0.since == "1.25.0" })
        XCTAssertEqual(direct.count, 5)
    }

    func testTheFullTourDoesNotGrowWithRelease125() {
        for e in TourEdition.allCases { XCTAssertTrue(TourCatalog.fullTour(edition: e).allSatisfy { $0.since == nil }, "\(e)") }
    }

    func testTheAppStoreEditionNeverGetsAStepNamingDirectOnlyThings() {
        for s in steps125(.appStore) {
            XCTAssertFalse(s.body.contains("Day Board") || s.body.contains("Day board") || s.body.contains("Heard today"), s.id)
        }
    }
}
