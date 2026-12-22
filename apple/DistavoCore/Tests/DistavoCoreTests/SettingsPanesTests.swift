import XCTest
@testable import DistavoCore

/// Pane visibility per edition, sidebar search and remembered-selection resolution
/// (Vikunja #2957).
final class SettingsPanesTests: XCTestCase {
    func testUpdatesPaneOnlyWhereUpdaterExists() {
        XCTAssertTrue(SettingsPane.visible(hasUpdates: true).contains(.updates))
        XCTAssertFalse(SettingsPane.visible(hasUpdates: false).contains(.updates))
    }

    func testOtherPanesAlwaysVisibleAndOrdered() {
        let expected: [SettingsPane] = [.general, .features, .recording, .transcription, .notes, .summaries, .connections, .about]
        XCTAssertEqual(SettingsPane.visible(hasUpdates: false), expected)
        XCTAssertEqual(SettingsPane.visible(hasUpdates: true).last, .about)
    }

    func testEveryPaneHasTitleSymbolAndKeywords() {
        for p in SettingsPane.allCases {
            XCTAssertFalse(p.title.isEmpty)
            XCTAssertFalse(p.symbolName.isEmpty)
            XCTAssertFalse(p.keywords.isEmpty, "\(p) has no search keywords")
        }
    }

    func testRecordingFormatAndDiskSettingsAreFindable() {
        // Vikunja #6670: the recording format picker and the disk-space lines live in Recording.
        let all = SettingsPane.visible(hasUpdates: true)
        for q in ["format", "size", "disk", "16-bit"] {
            XCTAssertTrue(SettingsPane.filter(all, query: q).contains(.recording), "\(q) should find Recording")
        }
    }

    func testBlankQueryKeepsAll() {
        let all = SettingsPane.visible(hasUpdates: true)
        XCTAssertEqual(SettingsPane.filter(all, query: "  "), all)
    }

    func testSearchFindsByTitleKeywordAndFoldsCase() {
        let all = SettingsPane.visible(hasUpdates: true)
        XCTAssertTrue(SettingsPane.filter(all, query: "NOTES").contains(.notes))
        XCTAssertTrue(SettingsPane.filter(all, query: "ollama").contains(.summaries))
        XCTAssertEqual(SettingsPane.filter(all, query: "note owner"), [.notes])
        XCTAssertTrue(SettingsPane.filter(all, query: "catalan").contains(.transcription))
        XCTAssertTrue(SettingsPane.filter(all, query: "zzzz").isEmpty)
    }

    /// The Scheduled recording section is found by its own words (it lives in the Recording pane).
    func testScheduledRecordingIsSearchable() {
        let all = SettingsPane.visible(hasUpdates: true)
        for q in ["digest", "scheduled recording", "overrun", "auto-record", "today's meetings"] {
            XCTAssertTrue(SettingsPane.filter(all, query: q).contains(.recording), q)
        }
    }

    func testSearchNeverResurrectsHiddenPane() {
        let noUpdates = SettingsPane.visible(hasUpdates: false)
        XCTAssertTrue(SettingsPane.filter(noUpdates, query: "sparkle").isEmpty)
    }

    func testResolveRememberedPane() {
        let v = SettingsPane.visible(hasUpdates: false)
        XCTAssertEqual(SettingsPane.resolve(stored: "notes", among: v), .notes)
        XCTAssertEqual(SettingsPane.resolve(stored: "updates", among: v), .general, "hidden pane falls back")
        XCTAssertEqual(SettingsPane.resolve(stored: "bogus", among: v), .general)
        XCTAssertEqual(SettingsPane.resolve(stored: nil, among: v), .general)
    }

    func testEffectiveSelectionFollowsFilter() {
        XCTAssertEqual(SettingsPane.effectiveSelection(current: .notes, filtered: [.general, .notes]), .notes)
        XCTAssertEqual(SettingsPane.effectiveSelection(current: .about, filtered: [.summaries, .notes]), .summaries)
        XCTAssertNil(SettingsPane.effectiveSelection(current: .about, filtered: []))
    }
}
