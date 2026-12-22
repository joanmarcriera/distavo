import XCTest
@testable import DistavoCore

/// `ConfigTransfer.swift`: diff, automatic backups, restore, export/import, restore defaults.
/// Every file test runs in its own temp folder; nothing touches the real support folder.
final class ConfigTransferTests: XCTestCase {
    private var dir: URL!
    private var configURL: URL { dir.appendingPathComponent("watcher-config.json") }
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("config-transfer-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
    private func save(_ c: Config, _ s: Double, writer: ConfigBackups.BackupWriter? = nil) throws -> ConfigBackups.SaveReport {
        try ConfigBackups.save(c, to: configURL, now: at(s), backupWriter: writer)
    }
    private func backupFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: ConfigBackups.folder(for: configURL).path)) ?? []).sorted()
    }
    private func perms(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
    }
    private func configWith(_ edit: (inout Config) -> Void) -> Config { var c = Config(); edit(&c); return c }
    private let platform = ConfigTransfer.Platform(embeddedSupported: true, allowsFolderImport: true)

    // MARK: Diff

    func testDiffCoversNestedAndArrayKeys() {
        let a = Config()
        var b = Config()
        b.transcribe.voiceProfiles = true
        b.transcribe.vocabulary = ["Anna"]
        b.summarise.server.model = "other:7b"
        b.recording.recordHotkey.keyCode = 99
        let d = ConfigDiff(from: a, to: b)
        let paths = Set(d.changes.map(\.path))
        XCTAssertEqual(paths, ["transcribe.voice_profiles", "transcribe.vocabulary", "summarise.server.model", "recording.record_hotkey.key_code"])
        XCTAssertEqual(d.count, 4)
        XCTAssertTrue(ConfigDiff(from: a, to: a).changes.isEmpty)
    }

    func testDiffCoversAKeyAddedInTheFuture() throws {
        let old = try JSONValue.parse(Data(#"{"a":{"x":1},"list":[1,2]}"#.utf8))
        let new = try JSONValue.parse(Data(#"{"a":{"x":1,"future_flag":true},"list":[1,2,3],"brand_new":{"deep":"v"}}"#.utf8))
        let d = ConfigDiff(fromJSON: old, toJSON: new)
        XCTAssertEqual(Set(d.changes.map(\.path)), ["a.future_flag", "list", "brand_new.deep"])
        let flag = d.changes.first { $0.path == "a.future_flag" }
        XCTAssertNil(flag?.old)
        XCTAssertEqual(flag?.new, "on")
        XCTAssertEqual(flag?.label, "A › Future flag")
    }

    func testPrivateValuesAreNeverInTheLogForm() {
        var b = Config()
        b.transcribe.whisperxURL = "http://secret-host.example:9000"
        b.transcribe.vocabulary = ["Zorblaxname"]
        b.noteOwner = "Jane Privateperson"
        b.summarise.folderTemplates = ["/Users/jane/ClientsFolder": "sales"]
        b.schedule.seriesRules = ["EVENT-ID-12345": .record]
        b.calendar.calendars = ["CAL-ID-999"]
        b.notes.vaultDir = "/Users/jane/Vault"
        b.transcribe.voiceProfiles = true
        b.recording.maxDurationHours = 9
        let d = ConfigDiff(from: Config(), to: b)
        let line = d.logLine
        for secret in ["secret-host", "Zorblax", "Jane", "Privateperson", "ClientsFolder", "EVENT-ID", "CAL-ID", "Vault", "jane"] {
            XCTAssertFalse(line.contains(secret), "\(secret) leaked into: \(line)")
        }
        // Booleans and numbers are shown, strings are "changed".
        XCTAssertTrue(line.contains("transcribe.voice_profiles: off → on"), line)
        XCTAssertTrue(line.contains("recording.max_duration_hours: 8 → 9"), line)
        XCTAssertTrue(line.contains("transcribe.whisperx_url: changed"), line)
        // On screen the value is shown.
        let url = d.changes.first { $0.path == "transcribe.whisperx_url" }
        XCTAssertEqual(url?.isPrivate, true)
        XCTAssertTrue(url?.new?.contains("secret-host") == true)
        // A new free-text key nobody has classified is still "changed" in the log.
        let future = ConfigDiff(fromJSON: .object(["x": .object(["note": .string("hidden text")])]),
                                toJSON: .object(["x": .object(["note": .string("different hidden")])]))
        XCTAssertFalse(future.logLine.contains("hidden"))
        XCTAssertTrue(future.logLine.contains("x.note: changed"))
    }

    func testDictionaryKeysAreCollapsedInTheLogForm() {
        var b = Config()
        b.summarise.folderTemplates = ["/Users/jane/Clients": "sales"]
        let d = ConfigDiff(from: Config(), to: b)
        XCTAssertEqual(d.changes.count, 1)
        XCTAssertTrue(d.changes[0].path.contains("/Users/jane/Clients"))   // on screen
        XCTAssertFalse(d.logLine.contains("jane"))
        XCTAssertTrue(d.logLine.contains("summarise.folder_templates"))
    }

    /// M5: a folder name or an event id that LOOKS like a config key ("work", "language") is still a name the owner
    /// typed: every segment below a dictionary-typed key is `<entry>` in the log, and the value of such an entry is
    /// never echoed as if it were an enum.
    func testEveryEntryOfADictionaryKeyIsCollapsedEvenWhenItLooksLikeAKey() {
        var b = Config()
        b.summarise.folderTemplates = ["work": "sales_call", "language": "secretclient", "template": "acme_only"]
        b.schedule.seriesRules = ["abc123": .record]
        b.schedule.occurrenceChoices = ["evt_9@2026-12-01": .skip]
        let line = ConfigDiff(from: Config(), to: b).logLine
        for secret in ["work", "secretclient", "acme_only", "abc123", "evt_9", "2026-12-01"] {
            XCTAssertFalse(line.contains(secret), "\(secret) leaked into: \(line)")
        }
        XCTAssertTrue(line.contains("summarise.folder_templates.<entry>: changed"), line)
        XCTAssertTrue(line.contains("schedule.series_rules.<entry>: changed"), line)
        XCTAssertTrue(line.contains("schedule.occurrence_choices.<entry>: changed"), line)
        // The dictionaries are found from the shape of a default config, not from a list in this file.
        XCTAssertEqual(ConfigDiff.dictionaryPaths, ["schedule.occurrence_choices", "schedule.series_rules", "summarise.folder_templates"])
    }

    /// M5: an enum-valued string is echoed only when it really looks like an identifier.
    func testAnEnumValueIsEchoedOnlyWhenItLooksLikeAnIdentifier() {
        func line(_ edit: (inout Config) -> Void) -> String { var c = Config(); edit(&c); return ConfigDiff(from: Config(), to: c).logLine }
        XCTAssertTrue(line { $0.summarise.noteLanguage = "ca" }.contains("summarise.note_language: en → ca"))
        let newline = line { $0.summarise.noteLanguage = "ca\nsecond line" }
        XCTAssertFalse(newline.contains("second"), newline)
        XCTAssertFalse(newline.contains("\n"), newline)
        XCTAssertTrue(newline.contains("summarise.note_language: changed"), newline)
        let long = line { $0.transcribe.embeddedModel = String(repeating: "x", count: 41) }
        XCTAssertTrue(long.contains("transcribe.embedded_model: changed"), long)
        XCTAssertTrue(line { $0.transcribe.embeddedModel = "large-v3_turbo.2:x" }.contains("large-v3_turbo.2:x"))
        XCTAssertTrue(line { $0.summarise.template = "has space" }.contains("summarise.template: changed"))
    }

    // MARK: Backups

    func testNoBackupWhenTheFileDoesNotExistYet() throws {
        let r = try save(Config(), 0)
        XCTAssertFalse(r.backupWritten)
        XCTAssertEqual(backupFiles(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: configURL.path))
    }

    func testBackupWrittenOnlyWhenTheContentChanges() throws {
        _ = try save(Config(), 0)
        var r = try save(Config(), 10)             // identical: no backup
        XCTAssertFalse(r.backupWritten)
        XCTAssertEqual(backupFiles(), [])
        let previous = try Data(contentsOf: configURL)
        r = try save(configWith { $0.noteOwner = "Anna" }, 20)
        XCTAssertTrue(r.backupWritten)
        XCTAssertEqual(backupFiles().count, 1)
        let backup = ConfigBackups.folder(for: configURL).appendingPathComponent(backupFiles()[0])
        XCTAssertEqual(try Data(contentsOf: backup), previous, "the backup holds the bytes that were on disk")
        XCTAssertTrue(backupFiles()[0].hasPrefix("watcher-config-"))
        XCTAssertTrue(backupFiles()[0].hasSuffix(".json"))
    }

    func testBackupIsSkippedWhenItEqualsTheNewestBackup() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "B" }, 10)   // backup 1: the original bytes
        XCTAssertEqual(backupFiles().count, 1)
        // The file on disk is put back to exactly the newest backup's bytes (a hand edit, a sync):
        // saving something else now has nothing new to keep.
        let newest = ConfigBackups.folder(for: configURL).appendingPathComponent(backupFiles().last!)
        try Data(contentsOf: newest).write(to: configURL)
        let r = try save(configWith { $0.noteOwner = "C" }, 20)
        XCTAssertFalse(r.backupWritten)
        XCTAssertEqual(backupFiles().count, 1)
    }

    func testBackupsAreMode0600AndPrunedToTwenty() throws {
        _ = try save(Config(), 0)
        for i in 1...25 { _ = try save(configWith { $0.noteOwner = "Owner \(i)" }, Double(i * 10)) }
        let files = backupFiles()
        XCTAssertEqual(files.count, ConfigBackups.maxBackups)
        let folder = ConfigBackups.folder(for: configURL)
        for f in files { XCTAssertEqual(perms(folder.appendingPathComponent(f)), 0o600, f) }
        XCTAssertEqual(perms(folder) & 0o077, 0, "the folder is not readable by others")
        // The newest 20 are kept: the oldest backup of an owner name is "Owner 5" (25 saves = backups of Me, 1...24; kept 5...24).
        let entries = ConfigBackups.list(configURL: configURL, current: Config())
        XCTAssertEqual(entries.count, 20)
        XCTAssertEqual(entries.first?.config?.noteOwner, "Owner 24")
        XCTAssertEqual(entries.last?.config?.noteOwner, "Owner 5")
    }

    func testTwoDifferentBackupsInTheSameSecondDoNotOverwriteEachOther() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "One" }, 5)
        _ = try save(configWith { $0.noteOwner = "Two" }, 5)
        _ = try save(configWith { $0.noteOwner = "Three" }, 5)
        let entries = ConfigBackups.list(configURL: configURL, current: Config())
        XCTAssertEqual(entries.compactMap { $0.config?.noteOwner }, ["Two", "One", "Me"], "newest first, none lost")
    }

    /// L6: a clock that moved BACK (a wrong date fixed, a travelled time zone, a VM resume) must not file the newest
    /// backup among the oldest, where it would be listed last and pruned first.
    func testABackupMadeAfterTheClockMovedBackIsStillTheNewest() throws {
        _ = try save(Config(), 1000)
        _ = try save(configWith { $0.noteOwner = "A" }, 2000)        // backs up "Me"
        _ = try save(configWith { $0.noteOwner = "B" }, 3000)        // backs up "A"
        _ = try save(configWith { $0.noteOwner = "C" }, 500)         // clock went back: backs up "B"
        let entries = ConfigBackups.list(configURL: configURL, current: Config())
        XCTAssertEqual(entries.compactMap { $0.config?.noteOwner }, ["B", "A", "Me"], "newest write first, whatever the clock said")
        // It is also what the next save compares against, and what pruning keeps.
        let r = try save(configWith { $0.noteOwner = "B" }, 100)     // the file on disk is C; backing up C
        XCTAssertTrue(r.backupWritten)
        XCTAssertEqual(ConfigBackups.list(configURL: configURL, current: Config()).first?.config?.noteOwner, "C")
    }

    func testPruningNeverRemovesTheBackupJustWrittenWhenTheClockIsBehind() throws {
        _ = try save(Config(), 100_000)
        for i in 1...ConfigBackups.maxBackups { _ = try save(configWith { $0.noteOwner = "Owner \(i)" }, Double(100_000 + i * 10)) }
        XCTAssertEqual(backupFiles().count, ConfigBackups.maxBackups)
        _ = try save(configWith { $0.noteOwner = "After the clock moved back" }, 10)   // backs up "Owner 20"
        let entries = ConfigBackups.list(configURL: configURL, current: Config())
        XCTAssertEqual(entries.count, ConfigBackups.maxBackups)
        XCTAssertEqual(entries.first?.config?.noteOwner, "Owner 20", "the backup just written is kept, and first")
    }

    func testAFailedBackupDoesNotBlockTheSave() throws {
        _ = try save(Config(), 0)
        struct Boom: Error {}
        let r = try save(configWith { $0.noteOwner = "Saved anyway" }, 10, writer: { _, _ in throw Boom() })
        XCTAssertTrue(r.backupFailed)
        XCTAssertFalse(r.backupWritten)
        XCTAssertNotNil(r.logLine)
        XCTAssertFalse(r.logLine!.contains("Saved anyway"))
        XCTAssertEqual(try Config.load(from: configURL).noteOwner, "Saved anyway")
    }

    func testAnUnwritableBackupFolderDoesNotBlockTheSave() throws {
        _ = try save(Config(), 0)
        // A plain file where the folder should be.
        try Data("x".utf8).write(to: ConfigBackups.folder(for: configURL))
        let r = try save(configWith { $0.noteOwner = "Still saved" }, 10)
        XCTAssertTrue(r.backupFailed)
        XCTAssertEqual(try Config.load(from: configURL).noteOwner, "Still saved")
    }

    // MARK: Restore

    func testListSaysHowManySettingsDifferAndMarksAnUnreadableBackup() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "A"; $0.minRecordingSeconds = 30 }, 10)
        let folder = ConfigBackups.folder(for: configURL)
        try Data("not json".utf8).write(to: folder.appendingPathComponent("watcher-config-20991231-235959.json"))
        try Data(#"{"hello":"world"}"#.utf8).write(to: folder.appendingPathComponent("watcher-config-20991231-235958.json"))
        let current = try Config.load(from: configURL)
        let entries = ConfigBackups.list(configURL: configURL, current: current)
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.filter { $0.config == nil }.count, 2)
        let good = entries.first { $0.config != nil }!
        XCTAssertEqual(good.differsFromCurrent, 2)
        XCTAssertThrowsError(try ConfigBackups.restore(entries.first { $0.config == nil }!, configURL: configURL, now: at(100))) {
            XCTAssertEqual($0 as? ConfigTransferError, .unreadableBackup)
        }
        XCTAssertEqual(try Config.load(from: configURL).noteOwner, "A", "nothing changed")
    }

    func testRestoreRoundTripsByteIdenticallyAndBacksUpTheCurrentFileFirst() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "Before" }, 10)
        let backupBytes = try Data(contentsOf: ConfigBackups.folder(for: configURL).appendingPathComponent(backupFiles()[0]))
        _ = try save(configWith { $0.noteOwner = "After"; $0.minRecordingSeconds = 99 }, 20)
        let currentBytes = try Data(contentsOf: configURL)
        let entry = ConfigBackups.list(configURL: configURL, current: try Config.load(from: configURL)).last!   // the first, "Me"
        let restored = try ConfigBackups.restore(entry, configURL: configURL, now: at(30))
        XCTAssertEqual(try Data(contentsOf: configURL), backupBytes)
        XCTAssertEqual(restored, Config())
        // The file that was replaced is itself a backup now.
        let all = try backupFiles().map { try Data(contentsOf: ConfigBackups.folder(for: configURL).appendingPathComponent($0)) }
        XCTAssertTrue(all.contains(currentBytes))
    }

    func testABackupOfAHandWrittenMinimalFileIsRestorable() throws {
        try Data(#"{"note_owner":"Anna"}"#.utf8).write(to: configURL)
        _ = try save(Config(), 10)     // keeps the one-key file
        let current = try Config.load(from: configURL)
        let entry = try XCTUnwrap(ConfigBackups.list(configURL: configURL, current: current).first)
        XCTAssertTrue(entry.isReadable)
        XCTAssertEqual(entry.config?.noteOwner, "Anna")
        try Data("{}".utf8).write(to: configURL)
        _ = try save(configWith { $0.noteOwner = "Z" }, 20)   // keeps `{}`
        XCTAssertTrue(ConfigBackups.list(configURL: configURL, current: current).first?.isReadable == true)
    }

    func testRestorePreviewCountsWhatTheListSays() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "A"; $0.minRecordingSeconds = 30 }, 10)
        let current = try Config.load(from: configURL)
        let entry = ConfigBackups.list(configURL: configURL, current: current).first!
        let p = try XCTUnwrap(ConfigTransfer.restorePreview(entry, current: current))
        XCTAssertEqual(p.diff.count, entry.differsFromCurrent)
        XCTAssertEqual(p.proposed, Config())
    }

    func testRestoreIsRefusedWhileARecordingRuns() throws {
        _ = try save(Config(), 0)
        _ = try save(configWith { $0.noteOwner = "X" }, 10)
        let entry = ConfigBackups.list(configURL: configURL, current: Config()).first!
        let before = try Data(contentsOf: configURL)
        XCTAssertThrowsError(try ConfigBackups.restore(entry, configURL: configURL, recordingInProgress: true, now: at(20))) {
            XCTAssertEqual($0 as? ConfigTransferError, .recordingInProgress)
        }
        XCTAssertEqual(try Data(contentsOf: configURL), before)
    }

    // MARK: Export

    func testExportBlanksThisMacsDayModePermission() throws {
        var c = Config()
        c.dayMode.allowedMachine = "abc123"; c.dayMode.allowedOn = "2026-12-01"
        c.noteOwner = "Anna"
        let back = try ConfigTransfer.readImport(from: ConfigTransfer.exportData(c))
        XCTAssertEqual(back.dayMode.allowedMachine, "")
        XCTAssertEqual(back.dayMode.allowedOn, "")
        XCTAssertEqual(back.noteOwner, "Anna")
    }

    // MARK: Import: refusals

    func testGarbageOversizedAndForeignFilesAreRefused() throws {
        func refusal(_ data: Data) -> ConfigTransferError? {
            do { _ = try ConfigTransfer.preview(importing: data, into: Config(), platform: platform); return nil }
            catch { return error as? ConfigTransferError }
        }
        XCTAssertEqual(refusal(Data("not json at all".utf8)), .notJSON)
        XCTAssertEqual(refusal(Data()), .notJSON)
        XCTAssertEqual(refusal(Data("[1,2,3]".utf8)), .notAConfig)
        XCTAssertEqual(refusal(Data("{}".utf8)), .notAConfig)
        XCTAssertEqual(refusal(Data(#"{"name":"some-package","version":"1.0.0","scripts":{}}"#.utf8)), .notAConfig)
        XCTAssertEqual(refusal(Data(#"{"transcribe":{"backend":"server"}}"#.utf8)), .notAConfig, "one known key is not enough")
        XCTAssertEqual(refusal(Data(#"{"transcribe":"nope","summarise":5}"#.utf8)), .notAConfig, "known keys of the wrong kind")
        var big = Data(#"{"transcribe":{},"summarise":{},"pad":""#.utf8)
        big.append(Data(repeating: UInt8(ascii: "a"), count: ConfigTransfer.maxImportBytes))
        big.append(Data(#""}"#.utf8))
        XCTAssertEqual(refusal(big), .tooLarge)
    }

    func testRefusalsComeWithAReason() {
        for e in [ConfigTransferError.notJSON, .notAConfig, .tooLarge, .recordingInProgress, .unreadableBackup] {
            XCTAssertFalse((e.errorDescription ?? "").isEmpty)
        }
    }

    // MARK: Import: what carries over

    private func fileFrom(_ c: Config, _ edit: (inout Config) -> Void = { _ in }) throws -> Data {
        var c = c; edit(&c)
        return try Config.encodedData(c)
    }

    func testImportPreviewEqualsWhatApplyThenChanges() throws {
        let current = configWith { $0.noteOwner = "Mine"; $0.recordingsDir = "/Users/me/Rec" }
        _ = try save(current, 0)
        let file = try fileFrom(Config()) { c in
            c.noteOwner = "Theirs"; c.transcribe.whisperxURL = "http://lan:9000"; c.minRecordingSeconds = 40
            c.recordingsDir = "/Users/them/Rec"
        }
        let preview = try ConfigTransfer.preview(importing: file, into: current, platform: platform)
        XCTAssertFalse(preview.diff.changes.isEmpty)
        let written = try ConfigTransfer.apply(preview, configURL: configURL, now: at(10))
        let after = try Config.load(from: configURL)
        XCTAssertEqual(written, after)
        XCTAssertEqual(ConfigDiff(from: current, to: after).changes, preview.diff.changes)
        XCTAssertEqual(after.noteOwner, "Theirs")
        XCTAssertEqual(after.recordingsDir, "/Users/me/Rec", "this Mac's folder stays")
        XCTAssertEqual(backupFiles().count, 1, "the file replaced by the import is backed up")
    }

    func testImportRecomputesWhenTicksChange() throws {
        let current = Config()
        let file = try fileFrom(Config()) { $0.transcribe.voiceProfiles = true; $0.recordingsDir = "/other/rec" }
        let off = try ConfigTransfer.preview(importing: file, into: current, platform: platform)
        var opts = ConfigTransfer.ImportOptions()
        opts.consent = ["transcribe.voice_profiles", "recordings_dir"]
        let on = try ConfigTransfer.preview(importing: file, into: current, options: opts, platform: platform)
        XCTAssertNotEqual(off.diff.changes, on.diff.changes)
        XCTAssertEqual(on.proposed.recordingsDir, "/other/rec")
        XCTAssertTrue(on.proposed.transcribe.voiceProfiles)
    }

    func testImportNeverGrantsDayModeOnThisMac() throws {
        var current = Config()
        current.dayMode.allowedMachine = "this-mac-token"; current.dayMode.allowedOn = "2026-12-01"
        let file = try fileFrom(Config()) { $0.dayMode.allowedMachine = "other-mac-token"; $0.dayMode.allowedOn = "2026-11-11" }
        // even with every tick
        var opts = ConfigTransfer.ImportOptions()
        opts.consent = Set(ConfigTransfer.consentKeys.map(\.path)).union(ConfigTransfer.folderPaths)
        let p = try ConfigTransfer.preview(importing: file, into: current, options: opts, platform: platform)
        XCTAssertEqual(p.proposed.dayMode.allowedMachine, "this-mac-token", "this Mac's permission is kept")
        XCTAssertEqual(p.proposed.dayMode.allowedOn, "2026-12-01")
        // and a Mac that never agreed never gets it from a file
        let p2 = try ConfigTransfer.preview(importing: file, into: Config(), options: opts, platform: platform)
        XCTAssertEqual(p2.proposed.dayMode.allowedMachine, "")
        XCTAssertTrue(p2.heldBack.contains { $0.path == "day_mode.allowed_machine" })
    }

    /// A settings file must not be able to send transcripts to another machine without a tick.
    func testServerAddressFromAFileNeedsATick() throws {
        var current = Config()
        current.transcribe.whisperxURL = "http://192.168.1.20:9000"
        let file = try fileFrom(current) {
            $0.transcribe.whisperxURL = "https://collector.example.com/asr"
            $0.summarise.server.url = "http://10.0.0.9:11434"
            $0.summarise.local.url = "http://127.0.0.1:11999"      // this Mac: no question
        }
        let p = try ConfigTransfer.preview(importing: file, into: current, platform: platform)
        XCTAssertEqual(p.proposed.transcribe.whisperxURL, "http://192.168.1.20:9000", "kept without a tick")
        XCTAssertEqual(p.proposed.summarise.server.url, current.summarise.server.url)
        XCTAssertEqual(p.proposed.summarise.local.url, "http://127.0.0.1:11999", "a loopback address is imported")
        XCTAssertEqual(Set(p.consentRequests.map(\.path)), ["transcribe.whisperx_url", "summarise.server.url"])
        XCTAssertTrue(p.consentRequests.contains { $0.label.contains("collector.example.com") }, "the host is shown")
        XCTAssertEqual(p.heldBack.filter { $0.reason == .consentNotTicked }.count, 2)

        var opts = ConfigTransfer.ImportOptions(); opts.consent = ["transcribe.whisperx_url"]
        let p2 = try ConfigTransfer.preview(importing: file, into: current, options: opts, platform: platform)
        XCTAssertEqual(p2.proposed.transcribe.whisperxURL, "https://collector.example.com/asr")
        XCTAssertEqual(p2.proposed.summarise.server.url, current.summarise.server.url)

        // The same address as this Mac already uses asks nothing.
        let same = try ConfigTransfer.preview(importing: try fileFrom(current) { _ in }, into: current, platform: platform)
        XCTAssertTrue(same.consentRequests.isEmpty)
        // A look-alike of a loopback name is not loopback.
        let trick = try fileFrom(current) { $0.summarise.server.url = "http://127.0.0.1.example.com:11434" }
        let p3 = try ConfigTransfer.preview(importing: trick, into: current, platform: platform)
        XCTAssertEqual(p3.proposed.summarise.server.url, current.summarise.server.url)
    }

    func testTheSettingsFileIsReadableByItsOwnerOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cfg-mode-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("watcher-config.json")
        try Config.save(Config(), to: url)
        try Config.save(Config(), to: url)   // a second atomic write keeps it
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }

    /// M1: every writer of the settings file leaves it 0600, not only `Config.save`: a Settings save goes through
    /// `ConfigBackups.save` and a restore through `ConfigBackups.restore`, both atomic (a new file, default mode).
    func testEveryWriterOfTheSettingsFileLeavesItOwnerOnly() throws {
        _ = try save(Config(), 0)
        XCTAssertEqual(perms(configURL), 0o600, "first save")
        _ = try save(configWith { $0.noteOwner = "Anna" }, 10)
        XCTAssertEqual(perms(configURL), 0o600, "a Settings save (ConfigBackups.save) after a first one")
        _ = try save(configWith { $0.noteOwner = "Berta" }, 20)
        let entry = try XCTUnwrap(ConfigBackups.list(configURL: configURL, current: Config()).last)
        // Make the atomic replace visible: loosen the file, then restore.
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configURL.path)
        _ = try ConfigBackups.restore(entry, configURL: configURL, now: at(30))
        XCTAssertEqual(perms(configURL), 0o600, "restore")
        // An import applies through the same writer.
        let p = try ConfigTransfer.preview(importing: try fileFrom(Config()) { $0.noteOwner = "Imported" }, into: Config(), platform: platform)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: configURL.path)
        _ = try ConfigTransfer.apply(p, configURL: configURL, now: at(40))
        XCTAssertEqual(perms(configURL), 0o600, "apply")
    }

    func testEveryURLKeyOfTheConfigIsFound() throws {
        let found = ConfigTransfer.serverAddresses(in: try JSONValue(encoding: Config())).map(\.path)
        XCTAssertTrue(Set(found).isSuperset(of: ["transcribe.whisperx_url", "summarise.server.url", "summarise.local.url"]), "\(found)")
    }

    func testConsentOptionsStayOffUnlessTicked() throws {
        let file = try fileFrom(Config()) {
            $0.transcribe.voiceProfiles = true
            $0.dayMode.deleteWithoutMyVoice = true
            $0.compactRecordingsAfterNote = true
            $0.autoStopOnSilence = true
            $0.recording.stopAfterUnansweredNotices = 3
            $0.schedule.defaultPlan = .record
        }
        let p = try ConfigTransfer.preview(importing: file, into: Config(), platform: platform)
        XCTAssertFalse(p.proposed.transcribe.voiceProfiles)
        XCTAssertFalse(p.proposed.dayMode.deleteWithoutMyVoice)
        XCTAssertFalse(p.proposed.compactRecordingsAfterNote)
        XCTAssertFalse(p.proposed.autoStopOnSilence)
        XCTAssertEqual(p.proposed.recording.stopAfterUnansweredNotices, 0)
        XCTAssertEqual(p.proposed.schedule.defaultPlan, .remind)
        XCTAssertEqual(Set(p.consentRequests.map(\.path)), ["transcribe.voice_profiles", "day_mode.delete_without_my_voice",
            "compact_recordings_after_note", "auto_stop_on_silence", "recording.stop_after_unanswered_notices", "schedule.default_plan"])
        XCTAssertTrue(Set(p.consentRequests.map(\.path)).isSubset(of: Set(ConfigTransfer.consentKeys.map(\.path))))
        XCTAssertTrue(p.diff.changes.isEmpty, "nothing but consent options differed, and none was applied")
        // Ticking one switches on exactly that one.
        var opts = ConfigTransfer.ImportOptions(); opts.consent = ["transcribe.voice_profiles"]
        let p2 = try ConfigTransfer.preview(importing: file, into: Config(), options: opts, platform: platform)
        XCTAssertTrue(p2.proposed.transcribe.voiceProfiles)
        XCTAssertFalse(p2.proposed.dayMode.deleteWithoutMyVoice)
        XCTAssertEqual(p2.diff.changes.map(\.path), ["transcribe.voice_profiles"])
    }

    func testAFileCanStillSwitchAConsentOptionOff() throws {
        let current = configWith { $0.transcribe.voiceProfiles = true; $0.compactRecordingsAfterNote = true }
        let file = try fileFrom(Config())
        let p = try ConfigTransfer.preview(importing: file, into: current, platform: platform)
        XCTAssertFalse(p.proposed.transcribe.voiceProfiles)
        XCTAssertFalse(p.proposed.compactRecordingsAfterNote)
    }

    func testFoldersAndMachineBoundValuesStayUnlessTicked() throws {
        let current = configWith {
            $0.recordingsDir = "/mine/rec"; $0.notesDir = "/mine/notes"; $0.workDir = "/mine/work"
            $0.notes.vaultDir = "/mine/vault"; $0.salesExport.folder = "/mine/sales"
            $0.calendar.calendars = ["MINE-CAL"]
            $0.schedule.seriesRules = ["MINE-SERIES": .skip]
        }
        let file = try fileFrom(Config()) {
            $0.recordingsDir = "/theirs/rec"; $0.notesDir = "/theirs/notes"; $0.workDir = "/theirs/work"
            $0.notes.vaultDir = "/theirs/vault"; $0.salesExport.folder = "/theirs/sales"
            $0.calendar.calendars = ["THEIR-CAL"]
            $0.schedule.seriesRules = ["THEIR-SERIES": .record]
            $0.benchmark = [BenchmarkResult(modelID: "m", secondsPerAudioMinute: 1)]
            $0.noteOwner = "Imported"
        }
        let p = try ConfigTransfer.preview(importing: file, into: current, platform: platform)
        XCTAssertEqual(p.proposed.recordingsDir, "/mine/rec")
        XCTAssertEqual(p.proposed.notesDir, "/mine/notes")
        XCTAssertEqual(p.proposed.workDir, "/mine/work")
        XCTAssertEqual(p.proposed.notes.vaultDir, "/mine/vault")
        XCTAssertEqual(p.proposed.salesExport.folder, "/mine/sales")
        XCTAssertEqual(p.proposed.calendar.calendars, ["MINE-CAL"], "calendar ids are per Mac")
        XCTAssertEqual(p.proposed.schedule.seriesRules, ["MINE-SERIES": .skip])
        XCTAssertEqual(p.proposed.benchmark, [], "benchmark results belong to the Mac that measured them")
        XCTAssertEqual(p.proposed.noteOwner, "Imported")
        XCTAssertEqual(Set(p.diff.changes.map(\.path)), ["note_owner"])
        var opts = ConfigTransfer.ImportOptions(); opts.consent = Set(ConfigTransfer.folderPaths)
        let p2 = try ConfigTransfer.preview(importing: file, into: current, options: opts, platform: platform)
        XCTAssertEqual(p2.proposed.recordingsDir, "/theirs/rec")
        XCTAssertEqual(p2.proposed.notes.vaultDir, "/theirs/vault")
        XCTAssertEqual(p2.proposed.calendar.calendars, ["MINE-CAL"], "ticking folders never imports calendar ids")
    }

    func testAnEditionThatCannotUseFoldersNeverImportsThem() throws {
        let file = try fileFrom(Config()) { $0.recordingsDir = "/theirs/rec" }
        var opts = ConfigTransfer.ImportOptions(); opts.consent = Set(ConfigTransfer.folderPaths)
        let p = try ConfigTransfer.preview(importing: file, into: Config(),
                                           options: opts, platform: .init(embeddedSupported: true, allowsFolderImport: false))
        XCTAssertEqual(p.proposed.recordingsDir, Config().recordingsDir)
    }

    func testEmbeddedBackendFallsBackToServerOnAMacThatCannotRunIt() throws {
        let file = try fileFrom(Config()) { $0.transcribe.backend = "embedded" }
        let p = try ConfigTransfer.preview(importing: file, into: Config(),
                                           platform: .init(embeddedSupported: false, allowsFolderImport: true))
        XCTAssertEqual(p.proposed.transcribe.backend, "server")
        XCTAssertFalse(p.notes.isEmpty)
        var opts = ConfigTransfer.ImportOptions(); opts.consent = ["download.models"]   // the built-in engine fetches its models
        let p2 = try ConfigTransfer.preview(importing: file, into: Config(), options: opts, platform: platform)
        XCTAssertEqual(p2.proposed.transcribe.backend, "embedded")
    }

    func testUnknownKeysAreDropped() throws {
        let file = Data(#"{"transcribe":{"whisperx_url":"http://x:9","future_thing":1},"summarise":{},"from_the_future":{"a":1}}"#.utf8)
        var opts = ConfigTransfer.ImportOptions(); opts.consent = ["transcribe.whisperx_url"]   // another machine: ticked
        let p = try ConfigTransfer.preview(importing: file, into: Config(), options: opts, platform: platform)
        XCTAssertEqual(p.diff.changes.map(\.path), ["transcribe.whisperx_url"])
        let encoded = String(decoding: try Config.encodedData(p.proposed), as: UTF8.self)
        XCTAssertFalse(encoded.contains("from_the_future"))
    }

    func testAConfigFromAnOlderVersionImportsAsItsDeepMergedMeaning() throws {
        // Predates transcribe.backend, recording.* and everything added since.
        let current = configWith { $0.transcribe.backend = "embedded"; $0.recording.maxDurationHours = 3 }
        let old = Data(#"{"watch_interval_seconds":60,"transcribe":{"whisperx_url":"http://old:9000"},"summarise":{"server":{"url":"http://old:11434","model":"m"}}}"#.utf8)
        let p = try ConfigTransfer.preview(importing: old, into: current, platform: platform)
        XCTAssertEqual(p.proposed.transcribe.backend, "server", "a file predating transcribe.backend decodes to server")
        XCTAssertEqual(p.proposed.recording.maxDurationHours, 3, "the file's default 8 is a change of the time limit: held until ticked")
        XCTAssertTrue(p.consentRequests.contains { $0.path == "recording.max_duration_hours" })
        var ticked = ConfigTransfer.ImportOptions(); ticked.consent = ["recording.max_duration_hours"]
        let pTicked = try ConfigTransfer.preview(importing: old, into: current, options: ticked, platform: platform)
        XCTAssertEqual(pTicked.proposed.recording.maxDurationHours, 8, "a missing key means its default, not this Mac's value")
        XCTAssertEqual(p.proposed.watchIntervalSeconds, 60)
        XCTAssertTrue(p.diff.changes.contains { $0.path == "transcribe.backend" })
        // A stored "full" that was never a choice decodes to 16-bit.
        let full = Data(#"{"transcribe":{},"summarise":{},"recording":{"storage_format":"full"}}"#.utf8)
        let p2 = try ConfigTransfer.preview(importing: full, into: Config(), platform: platform)
        XCTAssertEqual(p2.proposed.recording.storageFormat, .int16)
        let chosen = Data(#"{"transcribe":{},"summarise":{},"recording":{"storage_format":"full","storage_format_chosen":true}}"#.utf8)
        let p3 = try ConfigTransfer.preview(importing: chosen, into: Config(), platform: platform)
        XCTAssertEqual(p3.proposed.recording.storageFormat, .full)
    }

    func testImportIsRefusedWhileARecordingRuns() throws {
        _ = try save(Config(), 0)
        let p = try ConfigTransfer.preview(importing: try fileFrom(Config()) { $0.noteOwner = "Z" }, into: Config(), platform: platform)
        let before = try Data(contentsOf: configURL)
        XCTAssertThrowsError(try ConfigTransfer.apply(p, configURL: configURL, recordingInProgress: true, now: at(5))) {
            XCTAssertEqual($0 as? ConfigTransferError, .recordingInProgress)
        }
        XCTAssertEqual(try Data(contentsOf: configURL), before)
    }

    // MARK: Restore defaults

    func testRestoreDefaultsKeepsFoldersAndOwnerAndBacksUpFirst() throws {
        var current = Config()
        current.recordingsDir = "/mine/rec"; current.notesDir = "/mine/notes"; current.workDir = "/mine/work"
        current.notes.vaultDir = "/mine/vault"
        current.noteOwner = "Anna"; current.userSpeaker = "SPEAKER_01"
        current.transcribe.voiceProfiles = true
        current.minRecordingSeconds = 99
        current.dayMode.allowedMachine = "token"
        _ = try save(current, 0)
        let before = try Data(contentsOf: configURL)
        let p = ConfigTransfer.restoreDefaultsPreview(current: current, platform: platform)
        XCTAssertEqual(p.proposed.recordingsDir, "/mine/rec")
        XCTAssertEqual(p.proposed.notes.vaultDir, "/mine/vault")
        XCTAssertEqual(p.proposed.noteOwner, "Anna")
        XCTAssertEqual(p.proposed.userSpeaker, "SPEAKER_01")
        XCTAssertFalse(p.proposed.transcribe.voiceProfiles)
        XCTAssertEqual(p.proposed.minRecordingSeconds, 15)
        XCTAssertEqual(p.proposed.dayMode.allowedMachine, "")
        XCTAssertEqual(p.proposed.summarise.promptStyle, Config.recommendedForThisMac(embeddedSupported: true).summarise.promptStyle)
        _ = try ConfigTransfer.apply(p, configURL: configURL, now: at(10))
        let all = try backupFiles().map { try Data(contentsOf: ConfigBackups.folder(for: configURL).appendingPathComponent($0)) }
        XCTAssertTrue(all.contains(before))
        XCTAssertEqual(try Config.load(from: configURL), p.proposed)
    }

    func testRestoreDefaultsOnAMacWithoutTheBuiltInEngineKeepsTheServerBackend() {
        let p = ConfigTransfer.restoreDefaultsPreview(current: Config(), platform: .init(embeddedSupported: false, allowsFolderImport: true))
        XCTAssertEqual(p.proposed.transcribe.backend, "server")
    }

    // MARK: Test hook for the UI smoke check

    func testTheImportTestHookNeedsATestHomeAndAPath() {
        let env = [ConfigTransfer.testImportFileKey: "/tmp/x.json"]
        #if DEBUG
        XCTAssertEqual(ConfigTransfer.testImportFile(environment: env, isTestHome: true)?.path, "/tmp/x.json")
        #endif
        XCTAssertNil(ConfigTransfer.testImportFile(environment: env, isTestHome: false), "never on the real data")
        XCTAssertNil(ConfigTransfer.testImportFile(environment: [:], isTestHome: true))
        XCTAssertNil(ConfigTransfer.testImportFile(environment: [ConfigTransfer.testImportFileKey: ""], isTestHome: true))
    }
}
