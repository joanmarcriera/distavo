import XCTest
@testable import DistavoCore

/// `notes.vault_daily_page`: off on decode, for a wrong type and for fresh installs; counts only with a vault.
final class VaultDailyPageConfigTests: XCTestCase {
    private func decode(_ json: String) throws -> Config {
        try JSONDecoder().decode(Config.self, from: json.data(using: .utf8)!)
    }

    func testOffWhenAbsentAndForAWrongType() throws {
        XCTAssertFalse(try decode("{}").notes.vaultDailyPage)
        XCTAssertFalse(try decode(#"{"notes": {"vault_dir": "~/V"}}"#).notes.vaultDailyPage)
        XCTAssertFalse(try decode(#"{"notes": {"vault_dir": "~/V", "vault_daily_page": "yes"}}"#).notes.vaultDailyPage)
        XCTAssertFalse(try decode(#"{"notes": {"vault_daily_page": 1}}"#).notes.vaultDailyPage)
        XCTAssertTrue(try decode(#"{"notes": {"vault_dir": "~/V", "vault_daily_page": true}}"#).notes.vaultDailyPage)
    }

    func testCountsOnlyWhenAVaultIsSet() {
        XCTAssertFalse(NotesConfig(vaultDailyPage: true).wantsVaultDailyPage)
        XCTAssertFalse(NotesConfig(vaultDir: "  ", vaultDailyPage: true).wantsVaultDailyPage)
        XCTAssertFalse(NotesConfig(vaultDir: "~/V").wantsVaultDailyPage)
        XCTAssertTrue(NotesConfig(vaultDir: "~/V", vaultDailyPage: true).wantsVaultDailyPage)
    }

    func testRoundTripsUnderItsJSONNameAndFreshInstallsLeaveItOff() throws {
        var c = Config()
        c.notes = NotesConfig(vaultDir: "~/V", vaultDailyPage: true)
        let data = try JSONEncoder().encode(c)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"vault_daily_page\""))
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data).notes, c.notes)
        for (supported, memory) in [(true, 32 << 30), (false, 8 << 30)] as [(Bool, UInt64)] {
            XCTAssertFalse(Config.recommendedForThisMac(embeddedSupported: supported, memoryBytes: memory).notes.vaultDailyPage)
        }
    }
}
