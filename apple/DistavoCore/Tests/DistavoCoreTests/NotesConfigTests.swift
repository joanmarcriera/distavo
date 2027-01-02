import XCTest
@testable import DistavoCore

/// Migration for the #2954 `notes` config section: a config predating it decodes to
/// everything OFF / empty, wrong types fall back instead of failing the config, and the
/// keys round-trip under their JSON names.
final class NotesConfigTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: json.data(using: .utf8)!)
    }

    func testConfigPredatingTheSectionDecodesToAllOff() throws {
        for json in ["{}", #"{"summarise": {"backend": "local"}}"#, #"{"notes_dir": "~/n"}"#] {
            let n = try decode(json).notes
            XCTAssertEqual(n, NotesConfig())
            XCTAssertFalse(n.frontmatter); XCTAssertFalse(n.autoTitle); XCTAssertFalse(n.autoTags)
            XCTAssertEqual(n.trackedTerms, []); XCTAssertEqual(n.vaultDir, ""); XCTAssertEqual(n.vaultSubfolder, "")
            XCTAssertFalse(n.hasVault); XCTAssertFalse(n.asksModelForMetadata)
        }
    }

    func testPartialSectionKeepsTheRestOff() throws {
        let n = try decode(#"{"notes": {"frontmatter": true}}"#).notes
        XCTAssertTrue(n.frontmatter)
        XCTAssertFalse(n.autoTitle); XCTAssertEqual(n.vaultDir, "")
    }

    func testWrongTypesFallBackInsteadOfFailingTheConfig() throws {
        let cfg = try decode(#"{"note_owner": "Ann", "notes": {"frontmatter": "yes", "auto_title": 3, "tracked_terms": "x", "vault_dir": 7, "vault_subfolder": []}}"#)
        XCTAssertEqual(cfg.noteOwner, "Ann")
        XCTAssertEqual(cfg.notes, NotesConfig())
        // A wholly wrong-typed section is also just "off".
        XCTAssertEqual(try decode(#"{"notes": "on"}"#).notes, NotesConfig())
        // Bad list entries are dropped, good ones kept.
        XCTAssertEqual(try decode(#"{"notes": {"tracked_terms": ["GDPR", 5, "Slurm"]}}"#).notes.trackedTerms, ["GDPR", "Slurm"])
    }

    func testKeysRoundTripWithTheirJSONNames() throws {
        var c = Config()
        c.notes = NotesConfig(frontmatter: true, autoTitle: true, autoTags: true,
                              trackedTerms: ["GDPR", "pricing"], vaultDir: "~/Vault", vaultSubfolder: "Meetings")
        let data = try JSONEncoder().encode(c)
        let text = String(decoding: data, as: UTF8.self)
        for key in ["\"frontmatter\"", "\"auto_title\"", "\"auto_tags\"", "\"tracked_terms\"", "\"vault_dir\"", "\"vault_subfolder\""] {
            XCTAssertTrue(text.contains(key), key)
        }
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data).notes, c.notes)
    }

    /// Everything is off on a fresh install except the duplicate-call link (review B, `LinkDuplicateCallsConfigTests`).
    func testFreshInstallRecommendationLeavesEverythingOffExceptDuplicateCallLinkingAndWarnings() {
        for (supported, memory) in [(true, 32 << 30), (false, 8 << 30)] as [(Bool, UInt64)] {
            var expected = NotesConfig()
            expected.linkDuplicateCalls = true
            expected.warningsOnTop = true   // D082, drive 2026-11-23
            expected.factsAtEnd = true
            XCTAssertEqual(Config.recommendedForThisMac(embeddedSupported: supported, memoryBytes: memory).notes, expected)
        }
    }

    func testTermsAreNormalised() {
        XCTAssertEqual(NotesConfig(trackedTerms: [" GDPR ", "gdpr", "a, b", ""]).terms, ["GDPR", "a", "b"])
    }
}

final class RefreshPeoplePagesConfigTests: XCTestCase {
    func testOffForAnOldConfigAndForAFreshInstall() throws {
        let old = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"frontmatter":true}"#.utf8))
        XCTAssertFalse(old.refreshPeoplePages)
        XCTAssertFalse(Config.recommendedForThisMac().notes.refreshPeoplePages)
        XCTAssertFalse(try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"refresh_people_pages":"yes"}"#.utf8)).refreshPeoplePages)
    }
    func testRoundTrips() throws {
        let data = try JSONEncoder().encode(NotesConfig(refreshPeoplePages: true))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"refresh_people_pages\":true"))
        XCTAssertTrue(try JSONDecoder().decode(NotesConfig.self, from: data).refreshPeoplePages)
    }
}
