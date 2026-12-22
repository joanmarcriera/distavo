import XCTest
@testable import DistavoCore

/// The Features overview (docs/features-overview.md): the catalogue of optional features, what it reads from a `Config`,
/// the one edit it makes for a plain on/off feature, and the rules that keep it true (every pane and section it names
/// exists, every boolean key of `Config` is either listed or excluded on purpose).
final class FeatureCatalogTests: XCTestCase {

    // MARK: Helpers

    private static func encode(_ c: Config) throws -> Any {
        let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]
        return try JSONSerialization.jsonObject(with: try e.encode(c))
    }

    /// Every leaf of the encoded config as "a.b.c" -> printed value, and the paths of the boolean leaves.
    private static func leaves(_ c: Config) throws -> (all: [String: String], bools: Set<String>) {
        var all: [String: String] = [:]; var bools = Set<String>()
        func walk(_ v: Any, _ p: String) {
            if let d = v as? [String: Any] { for (k, x) in d { walk(x, p.isEmpty ? k : p + "." + k) } }
            else if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { bools.insert(p); all[p] = n.boolValue ? "true" : "false" }
            else if JSONSerialization.isValidJSONObject([v]), let d = try? JSONSerialization.data(withJSONObject: [v], options: [.sortedKeys]) {
                all[p] = String(decoding: d, as: UTF8.self)
            } else { all[p] = "\(v)" }
        }
        walk(try encode(c), "")
        return (all, bools)
    }

    private static func diff(_ a: Config, _ b: Config) throws -> Set<String> {
        let x = try leaves(a).all, y = try leaves(b).all
        return Set(x.keys).union(y.keys).filter { x[$0] != y[$0] }
    }

    private let fresh = Config.recommendedForThisMac(embeddedSupported: true, memoryBytes: 32 << 30)

    private func settingsSources() throws -> [URL: String] {
        // .../apple/DistavoCore/Tests/DistavoCoreTests/FeatureCatalogTests.swift -> .../apple/Sources/Distavo/Settings
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<4 { url.deleteLastPathComponent() }
        let dir = url.appendingPathComponent("Sources/Distavo/Settings")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil))
        var out: [URL: String] = [:]
        for case let f as URL in files where f.pathExtension == "swift" { out[f] = try String(contentsOf: f, encoding: .utf8) }
        return out
    }

    // MARK: The entries

    func testIdsAreUniqueAndTextIsPlain() {
        let ids = FeatureCatalog.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertGreaterThanOrEqual(ids.count, 40)
        for f in FeatureCatalog.all {
            XCTAssertTrue(f.id.allSatisfy { $0.isLowercase || $0 == "-" || $0.isNumber }, f.id)
            XCTAssertFalse(f.title.isEmpty, f.id)
            XCTAssertLessThanOrEqual(f.title.count, 48, f.id)
            XCTAssertTrue(f.what.hasSuffix("."), "a sentence: \(f.id)")
            XCTAssertLessThanOrEqual(f.what.count, 220, f.id)
            XCTAssertFalse(f.what.contains("\u{2014}") || f.what.contains("**") || f.what.contains("`") || f.what.contains("http"), f.id)
            XCTAssertFalse(f.keys.isEmpty, f.id)
        }
    }

    func testEveryEntryNamesAnEditionAndItsPaneExistsInEachOfThem() {
        for f in FeatureCatalog.all {
            XCTAssertFalse(f.editions.isEmpty, f.id)
            for e in f.editions {
                XCTAssertTrue(SettingsPane.visible(hasUpdates: e == .direct).contains(f.pane), "\(f.id): \(f.pane) is not shown in \(e)")
            }
        }
    }

    func testEveryNamedSectionExistsWhereTheEntryIs() {
        for f in FeatureCatalog.all {
            guard let id = f.anchor else { continue }
            guard let a = SettingsAnchors.anchor(id, in: f.pane) else { XCTFail("\(f.id): \(id) is not a section of \(f.pane)"); continue }
            XCTAssertTrue(f.editions.isSubset(of: a.editions), "\(f.id) is in an edition where section \(id) does not exist")
            if a.needsRecorder { XCTAssertTrue(f.needsRecorder, "\(f.id): section \(id) is missing on a Mac without the recorder") }
        }
    }

    /// The words the entry says Settings shows really are in the Settings sources, so a renamed control cannot leave the
    /// overview pointing at something that is not there.
    func testTheControlEachEntryNamesIsInTheSettingsSources() throws {
        let all = try settingsSources().values.joined(separator: "\n")
        for f in FeatureCatalog.all {
            XCTAssertTrue(all.contains("\"\(f.settingsControl)\""), "\(f.id): \"\(f.settingsControl)\" is not a string in the Settings sources")
        }
    }

    func testLiveAssistInDayModeIsADirectOnlyHelperOfLiveAssist() throws {
        let f = try XCTUnwrap(FeatureCatalog.feature("live-day-mode"))
        XCTAssertEqual(f.editions, [.direct])
        XCTAssertEqual(f.requires, "live-assist")
        XCTAssertTrue(f.needsRecorder)
        XCTAssertEqual(f.switchKey, "live_assist.day_mode")
    }

    func testRequirementsPointAtAnotherEntryOfTheSameEditions() {
        for f in FeatureCatalog.all {
            guard let r = f.requires else { continue }
            guard let parent = FeatureCatalog.feature(r) else { XCTFail("\(f.id) requires unknown \(r)"); continue }
            XCTAssertTrue(f.editions.isSubset(of: parent.editions), f.id)
            XCTAssertEqual(f.pane, parent.pane, f.id)
        }
    }

    // MARK: Boolean keys: none forgotten

    func testEveryBooleanKeyOfConfigIsListedOrExcludedOnPurpose() throws {
        let bools = try Self.leaves(Config()).bools
        let listed = Set(FeatureCatalog.all.flatMap(\.keys))
        let excluded = Set(FeatureCatalog.excludedBooleanKeys.keys)
        XCTAssertFalse(bools.isEmpty)
        let forgotten = bools.subtracting(listed).subtracting(excluded)
        XCTAssertTrue(forgotten.isEmpty, "boolean keys neither in FeatureCatalog.all nor in excludedBooleanKeys: \(forgotten.sorted())")
        XCTAssertTrue(listed.intersection(excluded).isEmpty, "both listed and excluded: \(listed.intersection(excluded).sorted())")
        XCTAssertTrue(excluded.subtracting(bools).isEmpty, "excluded but no longer a boolean key: \(excluded.subtracting(bools).sorted())")
        for (k, why) in FeatureCatalog.excludedBooleanKeys { XCTAssertGreaterThan(why.count, 12, "say why \(k) is excluded") }
    }

    func testEveryKeyAnEntryNamesIsAKeyOfTheEncodedConfig() throws {
        let present = Set(try Self.leaves(Config()).all.keys)
        for f in FeatureCatalog.all {
            for k in f.keys { XCTAssertTrue(present.contains(k), "\(f.id): \(k) is not a key of the encoded config") }
            if let s = f.switchKey { XCTAssertTrue(f.keys.contains(s), f.id) }
        }
    }

    // MARK: The edit

    func testSwitchingAnEntryChangesExactlyItsOneKey() throws {
        var switchable = 0
        for f in FeatureCatalog.all {
            guard let key = f.switchKey else { continue }
            switchable += 1
            for base in [Config(), fresh] {
                let off = try XCTUnwrap(f.switching(false, in: base), f.id)
                let on = try XCTUnwrap(f.switching(true, in: off), f.id)
                XCTAssertEqual(try Self.diff(off, on), [key], "\(f.id) turning on")
                XCTAssertEqual(try Self.diff(base, off).subtracting([key]), [], "\(f.id) turning off touched more than \(key)")
                XCTAssertFalse(f.state(in: off).isOn, f.id)
                XCTAssertTrue(f.state(in: on).isOn, f.id)
                XCTAssertEqual(f.switching(true, in: on), on, "\(f.id): switching on twice is the same config")
            }
        }
        XCTAssertGreaterThanOrEqual(switchable, 25)
    }

    func testAnEntryWithoutASwitchSaysWhyAndNeverEdits() {
        for f in FeatureCatalog.all {
            if f.switchKey == nil {
                XCTAssertNil(f.switching(true, in: Config()), f.id)
                XCTAssertNotNil(f.noSwitchReason, "\(f.id) has no switch and no reason")
                XCTAssertGreaterThan(f.noSwitchReason?.count ?? 0, 15, f.id)
            } else {
                XCTAssertNil(f.noSwitchReason, f.id)
            }
        }
    }

    func testThingsThatNeedMoreThanABooleanAreNeverSwitchedHere() {
        for id in ["voices", "calendar", "scheduled-recording", "obsidian-vault", "day-mode", "live-assist", "record-shortcut",
                   "key-moments-shortcut", "sales-export", "language-packs", "compact-after-note", "on-device-summaries"] {
            let f = FeatureCatalog.feature(id)
            XCTAssertNotNil(f, id)
            XCTAssertNil(f?.switchKey, "\(id) needs a permission, folder, download, consent or shortcut: Settings only")
        }
    }

    func testSettingByIdLeavesAnUnknownOrUnswitchableEntryAlone() {
        let c = Config()
        XCTAssertEqual(FeatureCatalog.setting("no-such-thing", to: true, in: c), c)
        XCTAssertEqual(FeatureCatalog.setting("voices", to: true, in: c), c)
        XCTAssertTrue(FeatureCatalog.setting("conversation-stats", to: true, in: c).notes.conversationStats)
    }

    // MARK: State and detail

    func testDetailsForTheThingsThatAreNotAYesOrNo() {
        var c = Config()
        XCTAssertFalse(FeatureCatalog.feature("language-packs")!.state(in: c).isOn)
        c.transcribe.languagePacks = ["he", "th"]
        let packs = FeatureCatalog.feature("language-packs")!.state(in: c)
        XCTAssertTrue(packs.isOn); XCTAssertEqual(packs.detail, "2 packs")
        c.transcribe.languagePacks = ["he"]
        XCTAssertEqual(FeatureCatalog.feature("language-packs")!.state(in: c).detail, "1 pack")

        // Day mode is allowed per Mac: a config copied from another Mac must not read as "on" here.
        let day = FeatureCatalog.feature("day-mode")!
        XCTAssertFalse(day.state(in: Config(), hardwareID: "HW-1").isOn)
        c.dayMode = DayModeConsent.allowing(c.dayMode, hardwareID: "HW-1")
        XCTAssertTrue(day.state(in: c, hardwareID: "HW-1").isOn)
        XCTAssertEqual(day.state(in: c, hardwareID: "HW-1").detail, "keeps every session")
        let elsewhere = day.state(in: c, hardwareID: "HW-2")
        XCTAssertFalse(elsewhere.isOn); XCTAssertEqual(elsewhere.detail, "allowed on another Mac")
        XCTAssertFalse(day.state(in: c).isOn, "with no hardware id to compare, the permission is not shown as this Mac's (review 2026-12-21)")
        c.dayMode.deleteWithoutMyVoice = true
        XCTAssertEqual(day.state(in: c, hardwareID: "HW-1").detail, "deletes sessions without my voice")

        let vault = FeatureCatalog.feature("obsidian-vault")!
        XCTAssertFalse(vault.state(in: Config()).isOn)
        c.notes.vaultDir = "/Users/someone/Notes/Vault"
        XCTAssertTrue(vault.state(in: c).isOn)
        XCTAssertEqual(vault.state(in: c).detail, "copies to \u{201C}Vault\u{201D}", "a folder name, never the whole path")
    }

    func testAHelperWaitsForItsParentAndSaysSo() {
        var c = Config()
        c.liveAssist.cueCards = true
        let waiting = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config()).first { $0.id == "live-cue-cards" }!
        XCTAssertTrue(waiting.isOn)
        XCTAssertEqual(waiting.waitingFor, "Live assist")
        c.liveAssist.enabled = true
        let ready = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config()).first { $0.id == "live-cue-cards" }!
        XCTAssertNil(ready.waitingFor)
    }

    /// Settings hides or disables a helper while its parent is off; the overview does the same for switching ON, and
    /// never refuses to switch something OFF.
    func testAHelperCannotBeSwitchedOnWhileItsParentIsOffButCanAlwaysBeSwitchedOff() {
        func row(_ id: String, _ c: Config) -> FeatureRow {
            FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config()).first { $0.id == id }!
        }
        var c = Config()
        XCTAssertFalse(row("live-cue-cards", c).switchEnabled, "off and waiting for Live assist")
        XCTAssertFalse(row("spoken-proposals", c).switchEnabled)
        XCTAssertFalse(row("vault-daily-page", c).switchEnabled)
        XCTAssertTrue(row("conversation-stats", c).switchEnabled)
        XCTAssertFalse(row("voices", c).switchEnabled, "no switch at all")
        c.liveAssist.cueCards = true
        XCTAssertTrue(row("live-cue-cards", c).switchEnabled, "on and waiting: it can be switched off")
        c.liveAssist.enabled = true; c.liveAssist.cueCards = false
        XCTAssertTrue(row("live-cue-cards", c).switchEnabled, "the parent is on")
    }

    // MARK: Rows per edition

    func testAppStoreAndSetappNeverListWhatIsOnlyInDirect() {
        let directOnly = ["day-mode", "day-board", "spoken-proposals"]
        for e in [TourEdition.appStore, .setapp] {
            let ids = Set(FeatureCatalog.rows(config: Config(), edition: e, hasRecorder: true, freshInstall: Config()).map(\.id))
            for d in directOnly { XCTAssertFalse(ids.contains(d), "\(d) in \(e)") }
        }
        let store = FeatureCatalog.rows(config: Config(), edition: .appStore, hasRecorder: true, freshInstall: Config())
        XCTAssertFalse(store.contains { $0.id == "voices" }, "voice profiles are not in the App Store edition")
        let words = ["Day Board", "Day board", "day mode", "Day mode", "voiceprint", "remembered voice", "Heard today"]
        for r in store { for w in words { XCTAssertFalse(r.title.contains(w) || r.what.contains(w), "\(r.id) names \(w) in the App Store edition") } }
        let direct = Set(FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: true, freshInstall: Config()).map(\.id))
        for d in directOnly + ["voices"] { XCTAssertTrue(direct.contains(d), d) }
    }

    func testOnAMacWithoutTheRecorderNothingThatNeedsItIsListed() {
        let rows = FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: false, freshInstall: Config())
        XCTAssertFalse(rows.isEmpty)
        for r in rows { XCTAssertFalse(FeatureCatalog.feature(r.id)!.needsRecorder, r.id) }
        let withRecorder = FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: true, freshInstall: Config())
        XCTAssertGreaterThan(withRecorder.count, rows.count)
    }

    func testRowsKeepTheCatalogueOrderAndCarryWhereToFindThem() {
        let rows = FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: true, freshInstall: Config())
        XCTAssertEqual(rows.map(\.id), FeatureCatalog.all.map(\.id))
        let r = rows.first { $0.id == "day-board" }!
        XCTAssertEqual(r.pane, .recording); XCTAssertEqual(r.anchor, "day-board")
        XCTAssertEqual(r.settingsPlace, "Settings > Recording > Day board")
        XCTAssertTrue(r.canSwitch)
        let v = rows.first { $0.id == "voices" }!
        XCTAssertFalse(v.canSwitch); XCTAssertNotNil(v.noSwitchReason)
    }

    // MARK: Changed from a new install

    func testNothingIsChangedWhenTheConfigIsTheBaseline() {
        for base in [Config(), fresh] {
            let rows = FeatureCatalog.rows(config: base, edition: .direct, hasRecorder: true, freshInstall: base)
            XCTAssertTrue(rows.allSatisfy { !$0.changedFromNewInstall })
            XCTAssertEqual(FeatureCatalog.apply(.onlyChanged, to: rows), [])
        }
    }

    func testAnEntryIsChangedExactlyWhenOneOfItsKeysDiffersFromANewInstall() throws {
        var c = fresh
        c.notes.conversationStats = true                       // a switch
        c.transcribe.languagePacks = ["he"]                    // a list
        c.dayMode.allowedMachine = "abc"                       // a string
        c.summarise.applyCorrections = false                   // switched off from a new install's on
        let changedKeys = try Self.diff(c, fresh)
        let rows = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: fresh)
        for r in rows {
            let keys = Set(FeatureCatalog.feature(r.id)!.keys)
            XCTAssertEqual(r.changedFromNewInstall, !keys.isDisjoint(with: changedKeys), r.id)
        }
        let ids = Set(FeatureCatalog.apply(.onlyChanged, to: rows).map(\.id))
        XCTAssertEqual(ids, ["conversation-stats", "language-packs", "day-mode", "apply-corrections"])
    }

    func testAnOldConfigDiffersFromANewInstallWhereNewInstallsHaveSomethingOn() {
        let rows = FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: true, freshInstall: fresh)
        let changed = Set(rows.filter(\.changedFromNewInstall).map(\.id))
        XCTAssertTrue(changed.contains("link-duplicate-calls"))
        XCTAssertTrue(changed.contains("mic-auto-switch"))
        XCTAssertFalse(changed.contains("day-board"))
    }

    // MARK: Counts, filters, search, groups

    func testCountsSayHowManyAreOn() {
        var c = Config()
        c.notes.conversationStats = true; c.notes.questionsAsked = true; c.transcribe.languagePacks = ["he"]
        let rows = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config())
        let n = FeatureCatalog.counts(rows)
        XCTAssertEqual(n.total, rows.count)
        XCTAssertEqual(n.on, rows.filter(\.isOn).count)
        XCTAssertEqual(n.label, "\(n.on) of \(n.total) on")
        XCTAssertGreaterThanOrEqual(n.on, 3)
        XCTAssertEqual(FeatureCatalog.counts([]).label, "0 of 0 on")
    }

    /// L7: a helper whose parent is off does nothing, so "N of M on" does not count it, and "Only what is on" does not list it.
    func testAHelperWhoseParentIsOffIsNotCountedOrListedAsOn() {
        var c = Config()
        c.liveAssist.cueCards = true; 
        let rows = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config())
        let cue = rows.first { $0.id == "live-cue-cards" }!
        XCTAssertTrue(cue.isOn)
        XCTAssertNotNil(cue.waitingFor)
        XCTAssertFalse(cue.isActive)
        XCTAssertFalse(FeatureCatalog.apply(.onlyOn, to: rows).contains { $0.id == "live-cue-cards" })
        XCTAssertEqual(FeatureCatalog.counts(rows).on, rows.filter { $0.isOn && $0.waitingFor == nil }.count)
        c.liveAssist.enabled = true
        let rows2 = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config())
        XCTAssertTrue(rows2.first(where: { $0.id == "live-cue-cards" })!.isActive)
        XCTAssertEqual(FeatureCatalog.counts(rows2).on, FeatureCatalog.counts(rows).on + 2, "the parent and the helper now count")
    }

    /// L7: Day mode is "on" only for the Mac whose id the permission names; with no id to compare it is not shown as on.
    func testDayModeIsOffWhenThisMacCannotBeIdentified() {
        var c = Config()
        c.dayMode = DayModeConsent.allowing(c.dayMode, hardwareID: "HW-1")
        let day = FeatureCatalog.feature("day-mode")!
        XCTAssertTrue(day.state(in: c, hardwareID: "HW-1").isOn)
        XCTAssertFalse(day.state(in: c, hardwareID: nil).isOn)
        XCTAssertFalse(day.state(in: c).isOn)
    }

    func testTheOnlyOnFilter() {
        var c = Config(); c.notes.conversationStats = true
        let rows = FeatureCatalog.rows(config: c, edition: .direct, hasRecorder: true, freshInstall: Config())
        let on = FeatureCatalog.apply(.onlyOn, to: rows)
        XCTAssertTrue(on.allSatisfy(\.isOn))
        XCTAssertTrue(on.contains { $0.id == "conversation-stats" })
        XCTAssertEqual(FeatureCatalog.apply(.all, to: rows), rows)
    }

    func testSearchMatchesTitleSentenceGroupAndPlaceAndNeedsEveryWord() {
        let rows = FeatureCatalog.rows(config: Config(), edition: .direct, hasRecorder: true, freshInstall: Config())
        XCTAssertEqual(FeatureCatalog.filter(rows, query: "   "), rows)
        let cue = FeatureCatalog.filter(rows, query: "cue cards")
        XCTAssertTrue(cue.contains { $0.id == "live-cue-cards" })
        XCTAssertLessThan(cue.count, 5)
        XCTAssertTrue(FeatureCatalog.filter(rows, query: "OBSIDIAN").contains { $0.id == "obsidian-vault" })
        XCTAssertTrue(FeatureCatalog.filter(rows, query: "calendar").contains { $0.id == "calendar" })
        XCTAssertTrue(FeatureCatalog.filter(rows, query: "settings notes").contains { $0.pane == .notes })
        XCTAssertTrue(FeatureCatalog.filter(rows, query: "zzzz nothing").isEmpty)
        XCTAssertTrue(FeatureCatalog.filter(rows, query: "cue zzzz").isEmpty, "every word must match")
    }

    func testGroupsKeepTheirOrderAndNeverComeOutEmpty() {
        let rows = FeatureCatalog.rows(config: Config(), edition: .appStore, hasRecorder: false, freshInstall: Config())
        let groups = FeatureCatalog.grouped(rows)
        XCTAssertTrue(groups.allSatisfy { !$0.rows.isEmpty })
        XCTAssertEqual(groups.map(\.group), FeatureGroup.allCases.filter { g in rows.contains { $0.group == g } })
        XCTAssertEqual(groups.flatMap(\.rows).count, rows.count)
        for g in FeatureGroup.allCases { XCTAssertFalse(g.title.isEmpty) }
    }

    // MARK: The setup journey says the same

    func testTheSetupJourneyAndTheOverviewAgreeAboutTheSixPieces() {
        let mac = SetupMac(appleSilicon: true, recorderAvailable: true)
        let map: [SetupPieceID: String] = [.peoplePages: "people-pages", .voices: "voices", .calendar: "calendar",
                                           .meetingDetection: "meeting-detection", .obsidian: "obsidian-vault", .dayBoard: "day-board"]
        XCTAssertEqual(Set(map.keys), Set(SetupPieceID.allCases), "a new setup piece needs an overview entry")
        var on = Config()
        on.notes.refreshPeoplePages = true; on.transcribe.voiceProfiles = true; on.calendar.enabled = true
        on.meetingDetection.enabled = true; on.notes.vaultDir = "/x/Vault"; on.cockpit.dayBoard = true
        for e in TourEdition.allCases {
            for piece in SetupJourney.pieces(edition: e, mac: mac) {
                let f = FeatureCatalog.feature(map[piece.id]!)!
                XCTAssertTrue(f.editions.contains(e), "\(f.id) missing in \(e)")
                XCTAssertEqual(f.pane, piece.settingsPane, f.id)
                XCTAssertEqual(f.what, piece.what, "\(f.id): one sentence, not two")
                XCTAssertEqual(f.state(in: Config()).isOn, SetupJourney.isOn(piece.id, in: Config()), f.id)
                XCTAssertEqual(f.state(in: on).isOn, SetupJourney.isOn(piece.id, in: on), f.id)
            }
        }
        // ...and an entry that exists in an edition the journey does not ship it in is not claimed for it
        XCTAssertFalse(FeatureCatalog.feature("voices")!.editions.contains(.appStore))
        XCTAssertEqual(FeatureCatalog.feature("day-board")!.editions, [.direct])
    }

    // MARK: The pane itself

    func testTheFeaturesPaneIsInEveryEditionAndFindableByItsWords() {
        for hasUpdates in [true, false] { XCTAssertTrue(SettingsPane.visible(hasUpdates: hasUpdates).contains(.features)) }
        XCTAssertEqual(SettingsPane.features.title, "Features")
        for q in ["overview", "what is on", "optional", "new install", "switch"] {
            XCTAssertTrue(SettingsPane.features.matches(q), q)
        }
    }
}
