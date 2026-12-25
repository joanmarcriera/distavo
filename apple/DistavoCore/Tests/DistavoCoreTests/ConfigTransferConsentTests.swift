import XCTest
@testable import DistavoCore

/// The rule of `ConfigTransfer.swift`, tested once for every key the rule covers: an imported file, and Restore
/// Defaults, may make this Mac quieter and safer without asking; anything that sends data to another machine,
/// stops/starts/deletes/shrinks/renames recordings on its own, registers a global shortcut, starts a large download or
/// stores biometrics needs a tick in the preview, decided on the EFFECTIVE result of the whole config.
final class ConfigTransferConsentTests: XCTestCase {
    private let platform = ConfigTransfer.Platform(embeddedSupported: true, allowsFolderImport: true)
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("config-consent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func cfg(_ edit: (inout Config) -> Void = { _ in }) -> Config { var c = Config(); edit(&c); return c }
    private func file(_ c: Config) throws -> Data { try Config.encodedData(c) }
    private func preview(_ file: Config, into current: Config, consent: Set<String> = [],
                         platform: ConfigTransfer.Platform? = nil) throws -> ConfigTransfer.Preview {
        var o = ConfigTransfer.ImportOptions(); o.consent = consent
        return try ConfigTransfer.preview(importing: try self.file(file), into: current, options: o, platform: platform ?? self.platform)
    }
    private func ids(_ p: ConfigTransfer.Preview) -> Set<String> { Set(p.consentRequests.map(\.path)) }

    // MARK: H1 Restore Defaults is subject to the same rule

    func testRestoreDefaultsHoldsEveryConsentChangeUnlessTicked() throws {
        // A user who has everything consent-bound off.
        let current = cfg()
        let p = ConfigTransfer.restoreDefaultsPreview(current: current, platform: platform)
        XCTAssertFalse(p.proposed.compactRecordingsAfterNote, "a new install shrinks recordings: that replaces originals, it needs a tick")
        XCTAssertEqual(p.proposed.recording.stopAfterUnansweredNotices, 0, "a new install stops forgotten recordings: needs a tick")
        XCTAssertTrue(ids(p).isSuperset(of: ["compact_recordings_after_note", "recording.stop_after_unanswered_notices"]), "\(ids(p))")
        XCTAssertTrue(p.heldBack.contains { $0.path == "compact_recordings_after_note" && $0.reason == .consentNotTicked })
        for key in ConfigTransfer.consentKeys where !ids(p).contains(key.path) {
            let path = key.path.components(separatedBy: ".")
            XCTAssertEqual(try JSONValue(encoding: p.proposed).value(at: path), try JSONValue(encoding: current).value(at: path), key.path)
        }
        // The two ticked: they come across.
        var o = ConfigTransfer.ImportOptions()
        o.consent = ["compact_recordings_after_note", "recording.stop_after_unanswered_notices"]
        let p2 = ConfigTransfer.restoreDefaultsPreview(current: current, options: o, platform: platform)
        XCTAssertTrue(p2.proposed.compactRecordingsAfterNote)
        XCTAssertEqual(p2.proposed.recording.stopAfterUnansweredNotices, 3)
    }

    func testRestoreDefaultsStillSwitchesThingsOffAndKeepsWhatItAlwaysKept() {
        let current = cfg {
            $0.transcribe.voiceProfiles = true; $0.compactRecordingsAfterNote = true; $0.recordingsDir = "/mine/rec"
            $0.noteOwner = "Anna"; $0.recording.recordHotkeyEnabled = true; $0.dayMode.allowedMachine = "token"
        }
        let p = ConfigTransfer.restoreDefaultsPreview(current: current, platform: platform)
        XCTAssertFalse(p.proposed.transcribe.voiceProfiles, "off without asking")
        XCTAssertFalse(p.proposed.recording.recordHotkeyEnabled)
        XCTAssertEqual(p.proposed.dayMode.allowedMachine, "")
        XCTAssertEqual(p.proposed.recordingsDir, "/mine/rec")
        XCTAssertEqual(p.proposed.noteOwner, "Anna")
        XCTAssertTrue(p.proposed.compactRecordingsAfterNote, "already on: nothing changes, nothing is asked")
        XCTAssertFalse(ids(p).contains("compact_recordings_after_note"))
    }

    // MARK: Removing transcription copies deletes files on its own

    func testAFileThatSwitchesOnRemovingTranscriptionCopiesNeedsATick() throws {
        let theirs = cfg { $0.storage.removeWorkWavs = true }
        let p = try preview(theirs, into: cfg())
        XCTAssertFalse(p.proposed.storage.removeWorkWavs)
        XCTAssertTrue(ids(p).contains("storage.remove_work_wavs"), "\(ids(p))")
        let ticked = try preview(theirs, into: cfg(), consent: ["storage.remove_work_wavs"])
        XCTAssertTrue(ticked.proposed.storage.removeWorkWavs)
        // Switching it off is never asked.
        let off = try preview(cfg(), into: theirs)
        XCTAssertFalse(off.proposed.storage.removeWorkWavs)
        XCTAssertFalse(ids(off).contains("storage.remove_work_wavs"))
    }

    /// Like a longer `min_recording_seconds`, it sets recordings aside without a note: a file may not switch it on.
    func testSkippingSilentDayTakesNeedsATick() throws {
        let theirs = cfg { $0.dayMode.skipSilentTakes = true }
        let p = try preview(theirs, into: cfg())
        XCTAssertFalse(p.proposed.dayMode.skipSilentTakes)
        XCTAssertEqual(ids(p), ["day_mode.skip_silent_takes"])
        let ticked = try preview(theirs, into: cfg(), consent: ["day_mode.skip_silent_takes"])
        XCTAssertTrue(ticked.proposed.dayMode.skipSilentTakes)
        // Switching it off is always fine.
        let off = try preview(cfg(), into: theirs)
        XCTAssertFalse(off.proposed.dayMode.skipSilentTakes)
    }

    // MARK: M2 global shortcuts are a per-Mac habit

    func testGlobalShortcutsFromAFileAreNeverImported() throws {
        let mine = cfg { $0.recording.recordHotkeyEnabled = true; $0.recording.recordHotkey = HotkeySpec(keyCode: 5, modifiers: HotkeySpec.cmd) }
        let theirs = cfg {
            $0.recording.recordHotkeyEnabled = false
            $0.recording.bookmarkHotkeyEnabled = true; $0.recording.bookmarkHotkey = HotkeySpec(keyCode: 6, modifiers: HotkeySpec.option)
            $0.recording.newMeetingHotkeyEnabled = true; $0.recording.newMeetingHotkey = HotkeySpec(keyCode: 7, modifiers: HotkeySpec.control)
            $0.noteOwner = "Imported"
        }
        let everything = Set(ConfigTransfer.consentKeys.map(\.path)).union(ConfigTransfer.folderPaths)
        let p = try preview(theirs, into: mine, consent: everything)
        XCTAssertEqual(p.proposed.recording.recordHotkeyEnabled, true)
        XCTAssertEqual(p.proposed.recording.recordHotkey, HotkeySpec(keyCode: 5, modifiers: HotkeySpec.cmd))
        XCTAssertFalse(p.proposed.recording.bookmarkHotkeyEnabled)
        XCTAssertFalse(p.proposed.recording.newMeetingHotkeyEnabled)
        XCTAssertEqual(p.proposed.recording.bookmarkHotkey, Config().recording.bookmarkHotkey)
        XCTAssertEqual(p.proposed.noteOwner, "Imported")
        let held = Set(p.heldBack.filter { $0.reason == .machineBound }.map(\.path))
        XCTAssertTrue(held.isSuperset(of: ["recording.record_hotkey_enabled", "recording.record_hotkey",
                                           "recording.bookmark_hotkey_enabled", "recording.bookmark_hotkey",
                                           "recording.new_meeting_hotkey_enabled", "recording.new_meeting_hotkey"]), "\(held)")
    }

    // MARK: M3 the host that would actually receive the data

    func testFlippingTheBackendToAServerAlreadyStoredOnThisMacNeedsATickNamingTheHost() throws {
        // This Mac keeps a LAN address from earlier but uses the built-in engine.
        let mine = cfg {
            $0.transcribe.backend = "embedded"; $0.transcribe.whisperxURL = "http://192.168.1.20:9000"
            $0.summarise.server.url = "http://127.0.0.1:11434"
        }
        var theirs = mine
        theirs.transcribe.backend = "server"
        let p = try preview(theirs, into: mine)
        XCTAssertEqual(p.proposed.transcribe.backend, "embedded", "kept: the file would send recordings to 192.168.1.20")
        let req = try XCTUnwrap(p.consentRequests.first { $0.path == "host:192.168.1.20" }, "\(ids(p))")
        XCTAssertTrue(req.label.contains("192.168.1.20"))
        XCTAssertEqual(req.kind, .destination)
        XCTAssertTrue(p.heldBack.contains { $0.path == "host:192.168.1.20" && $0.reason == .consentNotTicked })
        let p2 = try preview(theirs, into: mine, consent: ["host:192.168.1.20"])
        XCTAssertEqual(p2.proposed.transcribe.backend, "server")
    }

    func testTheSummaryBackendAndTheLocalFallbackAreDestinationsToo() throws {
        let mine = cfg {
            $0.summarise.backend = "embedded"; $0.summarise.embeddedEnabled = true
            $0.summarise.server.url = "http://10.0.0.9:11434"; $0.summarise.local.url = "http://192.168.7.7:11434"
            $0.transcribe.backend = "embedded"
        }
        var theirs = mine
        theirs.summarise.backend = "server"
        var p = try preview(theirs, into: mine)
        XCTAssertEqual(p.proposed.summarise.backend, "embedded")
        XCTAssertTrue(ids(p).contains("host:10.0.0.9"), "\(ids(p))")
        // Switching the on-device kill switch off makes an "embedded" backend fall back to the server.
        theirs = mine; theirs.summarise.embeddedEnabled = false
        p = try preview(theirs, into: mine)
        XCTAssertTrue(p.proposed.summarise.embeddedEnabled)
        XCTAssertTrue(ids(p).contains("host:10.0.0.9"))
        // The local fallback sends to summarise.local.url when the server is down.
        let base = cfg {
            $0.summarise.server.url = "http://127.0.0.1:11434"; $0.summarise.local.url = "http://192.168.7.7:11434"
            $0.transcribe.backend = "embedded"
        }
        var fb = base; fb.summarise.allowLocalFallback = true
        p = try preview(fb, into: base)
        XCTAssertFalse(p.proposed.summarise.allowLocalFallback)
        XCTAssertTrue(ids(p).contains("host:192.168.7.7"), "\(ids(p))")
    }

    func testNamingABiggerSummaryModelWhileTheRetryIsOnSendsToTheServerSoItNeedsATick() throws {
        // Summaries are on-device here; the retry after each recording is already listed but has no model to use.
        let mine = cfg {
            $0.transcribe.backend = "embedded"
            $0.summarise.backend = "embedded"; $0.summarise.embeddedEnabled = true
            $0.summarise.server.url = "http://192.168.4.4:11434"; $0.whenDone = [.retrySummariseBigger]
        }
        XCTAssertTrue(ConsentDestinations.receivers(mine).isEmpty)
        var theirs = mine; theirs.summarise.biggerModel = "gemma4:70b"
        let p = try preview(theirs, into: mine)
        XCTAssertNil(p.proposed.summarise.biggerModel, "kept: it would re-summarise on 192.168.4.4")
        XCTAssertTrue(ids(p).contains("host:192.168.4.4"), "\(ids(p))")
        let p2 = try preview(theirs, into: mine, consent: ["host:192.168.4.4"])
        XCTAssertEqual(p2.proposed.summarise.biggerModel, "gemma4:70b")
    }

    func testWhenTheSettleLoopCannotFinishTheResultFailsClosed() throws {
        // The same file with the loop switched off: whatever the loop would have put back, the guard after it must
        // leave no host that is not this Mac's today and no group moving unticked.
        let mine = cfg {
            $0.transcribe.backend = "embedded"; $0.summarise.backend = "embedded"; $0.summarise.embeddedEnabled = true
            $0.summarise.server.url = "http://192.168.4.4:11434"; $0.whenDone = [.retrySummariseBigger]
            $0.transcribe.whisperxURL = "http://192.168.1.20:9000"
        }
        var theirs = mine
        theirs.transcribe.backend = "server"; theirs.summarise.backend = "server"; theirs.summarise.biggerModel = "x"
        theirs.summarise.allowLocalFallback = true; theirs.summarise.local.url = "http://192.168.9.9:11434"
        theirs.recording.maxDurationHours = 0; theirs.compactRecordingsAfterNote = true
        let p = try ConfigTransfer.proposal(incoming: theirs, current: mine, options: .init(), platform: platform,
                                            extraNotes: [], settlePasses: 0)
        XCTAssertTrue(Set(ConsentDestinations.receivers(p.proposed).keys).isSubset(of: Set(ConsentDestinations.receivers(mine).keys)),
                      "\(ConsentDestinations.receivers(p.proposed))")
        for g in ConsentGroups.all { XCTAssertFalse(g.moves(mine, p.proposed), g.id) }
        XCTAssertFalse(p.notes.isEmpty, "the owner is told why nothing came across")
    }

    func testAHostThisMacAlreadySendsToAsksNothingAndALoopbackOneNeverAsks() throws {
        let mine = cfg { $0.transcribe.whisperxURL = "http://192.168.1.20:9000"; $0.summarise.server.url = "http://127.0.0.1:11434" }
        var theirs = mine; theirs.noteOwner = "X"; theirs.transcribe.whisperxURL = "http://192.168.1.20:9001/other-path"
        let p = try preview(theirs, into: mine)
        XCTAssertTrue(p.consentRequests.filter { $0.path.hasPrefix("host:") }.isEmpty)
        var local = mine; local.summarise.server.url = "http://localhost:11434"
        XCTAssertTrue(try preview(local, into: mine).consentRequests.isEmpty)
    }

    func testATickedAddressAllowsItsHostWithoutAskingAgain() throws {
        var mine = cfg { $0.summarise.server.url = "http://127.0.0.1:11434" }
        mine.transcribe.backend = "embedded"
        var theirs = mine
        theirs.transcribe.backend = "server"; theirs.transcribe.whisperxURL = "http://collector.example.com:9000"
        let p = try preview(theirs, into: mine, consent: ["transcribe.whisperx_url"])
        XCTAssertEqual(p.proposed.transcribe.backend, "server")
        XCTAssertEqual(p.proposed.transcribe.whisperxURL, "http://collector.example.com:9000")
        XCTAssertFalse(ids(p).contains("host:collector.example.com"), "one tick for one address")
        // Unticked: the address does not come across; the switch alone then points at this Mac's own server (loopback).
        let p0 = try preview(theirs, into: mine)
        XCTAssertEqual(p0.proposed.transcribe.whisperxURL, mine.transcribe.whisperxURL)
        XCTAssertTrue(ConsentDestinations.receivers(p0.proposed).isEmpty, "nothing leaves this Mac")
    }

    // MARK: M4 the keys that arm each other

    private struct Case {
        let name: String
        let id: String
        let current: (inout Config) -> Void
        let file: (inout Config) -> Void    // applied on top of the current config, so only the case's keys differ
        let still: (Config) -> Bool         // the proposed config, unticked, equals this Mac's on the case's keys
        let applied: (Config) -> Bool       // ... and, ticked, the file's value
    }

    private var cases: [Case] { [
        Case(name: "suggest + unanswered notices", id: "recording.stop_after_unanswered_notices",
             current: { _ in }, file: { $0.suggestStopOnSilence = true; $0.recording.stopAfterUnansweredNotices = 3 },
             still: { $0.recording.stopAfterUnansweredNotices == 0 },     // the suggestion alone stays: it only notifies
             applied: { $0.recording.stopAfterUnansweredNotices == 3 && $0.suggestStopOnSilence }),
        Case(name: "notices alone, gate off (a new install's value)", id: "recording.stop_after_unanswered_notices",
             current: { _ in }, file: { $0.recording.stopAfterUnansweredNotices = 3 },
             still: { $0.recording.stopAfterUnansweredNotices == 0 }, applied: { $0.recording.stopAfterUnansweredNotices == 3 }),
        Case(name: "the gate comes on with notices already stored", id: "recording.stop_after_unanswered_notices",
             current: { $0.recording.stopAfterUnansweredNotices = 3 }, file: { $0.suggestStopOnSilence = true },
             still: { !$0.suggestStopOnSilence }, applied: { $0.suggestStopOnSilence }),
        Case(name: "auto stop sooner", id: "auto_stop_on_silence",
             current: { $0.autoStopOnSilence = true; $0.autoStopSilenceMinutes = 10 }, file: { $0.autoStopSilenceMinutes = 2 },
             still: { $0.autoStopSilenceMinutes == 10 }, applied: { $0.autoStopSilenceMinutes == 2 }),
        Case(name: "recording time limit", id: "recording.max_duration_hours",
             current: { _ in }, file: { $0.recording.maxDurationHours = 2 },
             still: { $0.recording.maxDurationHours == 8 }, applied: { $0.recording.maxDurationHours == 2 }),
        Case(name: "no time limit", id: "recording.max_duration_hours",
             current: { _ in }, file: { $0.recording.maxDurationHours = 0 },
             still: { $0.recording.maxDurationHours == 8 }, applied: { $0.recording.maxDurationHours == 0 }),
        Case(name: "scheduled recording by default, schedule switched on", id: "schedule.default_plan",
             current: { _ in }, file: { $0.schedule.enabled = true; $0.schedule.defaultPlan = .record },
             still: { $0.schedule.defaultPlan == .remind }, applied: { $0.schedule.defaultPlan == .record && $0.schedule.enabled }),
        Case(name: "stop when the call ends", id: "meeting_detection.stop_when_call_ends",
             current: { _ in }, file: { $0.meetingDetection.enabled = true; $0.meetingDetection.stopWhenCallEnds = true },
             still: { !$0.meetingDetection.stopWhenCallEnds }, applied: { $0.meetingDetection.stopWhenCallEnds }),
        Case(name: "rename recordings after the calendar", id: "calendar.rename_recordings",
             current: { _ in }, file: { $0.calendar.enabled = true; $0.calendar.renameRecordings = true },
             still: { !$0.calendar.renameRecordings }, applied: { $0.calendar.renameRecordings }),
        Case(name: "sales export", id: "sales_export.enabled",
             current: { _ in }, file: { $0.salesExport.enabled = true },
             still: { !$0.salesExport.enabled }, applied: { $0.salesExport.enabled }),
        Case(name: "a language pack", id: "download.models",
             current: { $0.transcribe.backend = "embedded" }, file: { $0.transcribe.languagePacks = ["hebrew"] },
             still: { $0.transcribe.languagePacks.isEmpty }, applied: { $0.transcribe.languagePacks == ["hebrew"] }),
        Case(name: "a fixed built-in model", id: "download.models",
             current: { $0.transcribe.backend = "embedded"; $0.transcribe.embeddedModel = "auto" },
             file: { $0.transcribe.embeddedModel = "large-v3" },
             still: { $0.transcribe.embeddedModel == "auto" }, applied: { $0.transcribe.embeddedModel == "large-v3" }),
        Case(name: "the built-in engine switched on", id: "download.models",
             current: { _ in }, file: { $0.transcribe.backend = "embedded" },
             still: { $0.transcribe.backend == "server" }, applied: { $0.transcribe.backend == "embedded" }),
        Case(name: "a bigger model after each recording", id: "download.models",
             current: { $0.transcribe.backend = "embedded" }, file: { $0.whenDone = [.openNote, .retryTranscribeBigger] },
             still: { $0.whenDone == [.openNote] || $0.whenDone.isEmpty }, applied: { $0.whenDone.contains(.retryTranscribeBigger) }),
        Case(name: "live assist downloads its speech model", id: "download.models",
             current: { _ in }, file: { $0.liveAssist.enabled = true },
             still: { !$0.liveAssist.enabled }, applied: { $0.liveAssist.enabled }),
        Case(name: "day mode cutting at call changes", id: "live_assist.day_mode",
             current: { $0.liveAssist.enabled = true }, file: { $0.liveAssist.dayMode = true },
             still: { !$0.liveAssist.dayMode }, applied: { $0.liveAssist.dayMode }),
        Case(name: "a notice put on the clipboard", id: "recording.notice_enabled",
             current: { _ in }, file: { $0.recording.noticeEnabled = true; $0.recording.noticeText = "This call is recorded." },
             still: { !$0.recording.noticeEnabled && $0.recording.noticeText.isEmpty }, applied: { $0.recording.noticeEnabled }),
        Case(name: "a different notice text", id: "recording.notice_enabled",
             current: { $0.recording.noticeEnabled = true; $0.recording.noticeText = "Mine" }, file: { $0.recording.noticeText = "Theirs" },
             still: { $0.recording.noticeText == "Mine" }, applied: { $0.recording.noticeText == "Theirs" }),
        Case(name: "ignore longer recordings", id: "min_recording_seconds",
             current: { _ in }, file: { $0.minRecordingSeconds = 90 },
             still: { $0.minRecordingSeconds == 15 }, applied: { $0.minRecordingSeconds == 90 }),
    ] }

    func testEveryCompanionKeyMovesTowardActingOnItsOwnOnlyWithATick() throws {
        for c in cases {
            let mine = cfg(c.current)
            var theirs = mine; c.file(&theirs)
            let p = try preview(theirs, into: mine)
            XCTAssertTrue(ids(p).contains(c.id), "\(c.name): no request for \(c.id), got \(ids(p))")
            XCTAssertTrue(c.still(p.proposed), "\(c.name): not held")
            XCTAssertTrue(p.heldBack.contains { $0.path == c.id && $0.reason == .consentNotTicked }, "\(c.name): not listed as held")
            let p2 = try preview(theirs, into: mine, consent: [c.id])
            XCTAssertTrue(c.applied(p2.proposed), "\(c.name): ticked, not applied")
        }
    }

    func testLiveAssistComingOnOverAStoredDayKeyNeedsBothTicks() throws {
        let mine = cfg { $0.liveAssist.dayMode = true }
        var theirs = mine; theirs.liveAssist.enabled = true
        XCTAssertFalse(try preview(theirs, into: mine).proposed.liveAssist.dayModeOn)
        XCTAssertFalse(try preview(theirs, into: mine, consent: ["download.models"]).proposed.liveAssist.dayModeOn)
        let both = try preview(theirs, into: mine, consent: ["download.models", "live_assist.day_mode"])
        XCTAssertTrue(both.proposed.liveAssist.dayModeOn)
    }

    func testTheSafeDirectionOfEachCompanionKeyIsImportedWithoutAsking() throws {
        let armed = cfg {
            $0.suggestStopOnSilence = true; $0.recording.stopAfterUnansweredNotices = 3; $0.autoStopOnSilence = true; $0.autoStopSilenceMinutes = 2
            $0.schedule.enabled = true; $0.schedule.defaultPlan = .record; $0.meetingDetection.enabled = true; $0.meetingDetection.stopWhenCallEnds = true
            $0.calendar.enabled = true; $0.calendar.renameRecordings = true; $0.recording.noticeEnabled = true; $0.recording.noticeText = "x"
            $0.minRecordingSeconds = 90; $0.salesExport.enabled = true
        }
        let quiet = cfg { $0.suggestStopOnSilence = true; $0.autoStopSilenceMinutes = 30; $0.noteOwner = "Quiet" }
        let p = try preview(quiet, into: armed)
        XCTAssertTrue(p.consentRequests.isEmpty, "\(ids(p))")
        XCTAssertFalse(p.proposed.autoStopOnSilence)
        XCTAssertEqual(p.proposed.recording.stopAfterUnansweredNotices, 0)
        XCTAssertEqual(p.proposed.schedule.defaultPlan, .remind)
        XCTAssertFalse(p.proposed.meetingDetection.stopWhenCallEnds)
        XCTAssertFalse(p.proposed.calendar.renameRecordings)
        XCTAssertFalse(p.proposed.recording.noticeEnabled)
        XCTAssertEqual(p.proposed.minRecordingSeconds, 15)
        XCTAssertFalse(p.proposed.salesExport.enabled)
        XCTAssertEqual(p.proposed.noteOwner, "Quiet")
    }

    func testKeysThatAreHarmlessOnTheirOwnAskNothing() throws {
        // A suggestion notification alone, calendar reading, detection offers, a plan that only reminds, a model name for
        // the on-device summaries (its download has its own opt-in) and a bigger summary model never act on their own.
        let theirs = cfg {
            $0.suggestStopOnSilence = true; $0.suggestStopSilenceMinutes = 10
            $0.calendar.enabled = true; $0.meetingDetection.enabled = true
            $0.schedule.enabled = true; $0.schedule.defaultPlan = .remind
            $0.summarise.embeddedModel = "gemma"; $0.summarise.biggerModel = "gemma4:70b"
            $0.minRecordingSeconds = 5
        }
        let p = try preview(theirs, into: cfg())
        XCTAssertTrue(p.consentRequests.isEmpty, "\(ids(p))")
        XCTAssertTrue(p.proposed.suggestStopOnSilence)
        XCTAssertTrue(p.proposed.schedule.enabled)
        XCTAssertEqual(p.proposed.minRecordingSeconds, 5)
    }

    func testAnImportedMinimumRecordingLengthIsClampedToWhatSettingsOffers() throws {
        let p = try preview(cfg { $0.minRecordingSeconds = 5000 }, into: cfg { $0.minRecordingSeconds = 120 })
        XCTAssertEqual(p.proposed.minRecordingSeconds, 120)
        XCTAssertTrue(p.consentRequests.isEmpty, "clamped to this Mac's value: nothing is raised")
        let p2 = try preview(cfg { $0.minRecordingSeconds = -4 }, into: cfg())
        XCTAssertEqual(p2.proposed.minRecordingSeconds, 0)
    }

    // MARK: L3 an edition without a feature never mentions it

    func testTheAppStoreEditionHoldsKeysOfFeaturesItDoesNotHaveWithoutMentioningThem() throws {
        let theirs = cfg {
            $0.transcribe.voiceProfiles = true; $0.dayMode.deleteWithoutMyVoice = true
            $0.cockpit.dayBoard = true; $0.cockpit.spokenProposals = true; $0.noteOwner = "Anna"
            $0.liveAssist.dayMode = true
        }
        let store = ConfigTransfer.Platform(embeddedSupported: true, allowsFolderImport: false, edition: .appStore)
        let everything = Set(ConfigTransfer.consentKeys.map(\.path))
        let p = try preview(theirs, into: cfg(), consent: everything, platform: store)
        XCTAssertFalse(p.proposed.transcribe.voiceProfiles)
        XCTAssertFalse(p.proposed.dayMode.deleteWithoutMyVoice)
        XCTAssertFalse(p.proposed.cockpit.dayBoard)
        XCTAssertFalse(p.proposed.cockpit.spokenProposals)
        XCTAssertFalse(p.proposed.liveAssist.dayMode)
        XCTAssertEqual(p.proposed.noteOwner, "Anna")
        let named = (p.consentRequests.map(\.path) + p.heldBack.map(\.path) + p.diff.changes.map(\.path)).joined(separator: " ")
        for word in ["voice_profiles", "day_mode", "cockpit", "day_board", "spoken_proposals"] {
            XCTAssertFalse(named.contains(word), "\(word) named in \(named)")
        }
        // Direct has them: asked, not hidden.
        let direct = try preview(theirs, into: cfg())
        XCTAssertTrue(ids(direct).contains("transcribe.voice_profiles"))
        XCTAssertTrue(direct.proposed.cockpit.dayBoard)
    }

    // MARK: L2 each folder is its own tick, with its full path

    func testEachFolderIsItsOwnTickShownWithItsFullResolvedPath() throws {
        let mine = cfg { $0.recordingsDir = "/mine/rec"; $0.notesDir = "/mine/notes" }
        let theirs = cfg {
            $0.recordingsDir = "/theirs/rec"; $0.notesDir = "~/Documents/TheirNotes"; $0.notes.vaultDir = "Vault"
            $0.notes.vaultSubfolder = "Meetings"
        }
        let p = try preview(theirs, into: mine)
        let folders = p.consentRequests.filter { $0.kind == .folder }
        XCTAssertEqual(Set(folders.map(\.path)), ["recordings_dir", "notes_dir", "notes.vault_dir", "notes.vault_subfolder"])
        XCTAssertEqual(p.proposed.recordingsDir, "/mine/rec")
        func wants(_ id: String) -> String { folders.first { $0.path == id }?.wants ?? "" }
        XCTAssertEqual(wants("recordings_dir"), "/theirs/rec")
        XCTAssertEqual(wants("notes_dir"), Config.resolvePath("~/Documents/TheirNotes").path, "the path it will really be")
        XCTAssertEqual(wants("notes.vault_dir"), Config.resolvePath("Vault").path, "a bare name lives under the data folder")
        XCTAssertTrue(wants("notes.vault_subfolder").contains("Meetings"))
        XCTAssertFalse(wants("notes.vault_subfolder").contains(Config.dataBaseDir.path), "a subfolder of the vault is not a path under the data folder")
        let p2 = try preview(theirs, into: mine, consent: ["recordings_dir"])
        XCTAssertEqual(p2.proposed.recordingsDir, "/theirs/rec")
        XCTAssertEqual(p2.proposed.notesDir, "/mine/notes", "ticking one folder imports one folder")
    }

    func testAnEditionThatCannotUseFoldersOffersNoFolderTickAndKeepsThemWithANote() throws {
        let store = ConfigTransfer.Platform(embeddedSupported: true, allowsFolderImport: false, edition: .appStore)
        let p = try preview(cfg { $0.recordingsDir = "/theirs/rec" }, into: cfg(), consent: ["recordings_dir"], platform: store)
        XCTAssertTrue(p.consentRequests.filter { $0.kind == .folder }.isEmpty)
        XCTAssertEqual(p.proposed.recordingsDir, Config().recordingsDir)
        XCTAssertTrue(p.heldBack.contains { $0.path == "recordings_dir" && $0.reason == .folder })
    }

    // MARK: L8 what the preview shows

    func testValuesShownInThePreviewHaveNoControlOrBidiCharacters() throws {
        let nasty = "Anna\u{202E}gnp.exe\nsecond\tline\u{0007}\u{200F}"
        let theirs = cfg {
            $0.noteOwner = nasty
            $0.summarise.folderTemplates = ["a\nb\u{202E}c": "t"]
            $0.transcribe.whisperxURL = "http://192.168.0.9:9000/\u{202E}x"
        }
        let p = try preview(theirs, into: cfg())
        let shown = p.diff.changes.flatMap { [$0.label, $0.old ?? "", $0.new ?? ""] } + p.notes
            + p.consentRequests.flatMap { [$0.label, $0.wants] } + p.heldBack.map(\.label)
        for text in shown {
            XCTAssertFalse(text.unicodeScalars.contains { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) },
                           "control or bidi character in: \(text.debugDescription)")
        }
        XCTAssertTrue(p.diff.changes.contains { $0.new?.contains("Anna") == true })
    }

    func testTheDiffListIsCappedAt200RowsAndApplyStillWritesEverything() throws {
        var theirs = Config()
        for i in 0..<300 { theirs.summarise.folderTemplates["folder\(i)"] = "sales" }
        let p = try preview(theirs, into: cfg())
        XCTAssertEqual(p.diff.count, 300)
        XCTAssertEqual(p.diff.shown.count, 200)
        XCTAssertEqual(p.diff.hiddenCount, 100)
        XCTAssertFalse(p.diff.isEmpty)
        let url = dir.appendingPathComponent("watcher-config.json")
        try Config.save(cfg(), to: url)
        let written = try ConfigTransfer.apply(p, configURL: url)
        XCTAssertEqual(written.summarise.folderTemplates.count, 300, "the cap is on what is SHOWN, never on what is written")
        XCTAssertEqual(try Config.load(from: url).summarise.folderTemplates.count, 300)
    }

    func testRulesThatDifferWithTheSameCountAreNotShownAsUnchanged() throws {
        let a = cfg { $0.transcribe.replacements = [ReplacementRule(from: "teh", to: "the")] }
        let b = cfg { $0.transcribe.replacements = [ReplacementRule(from: "taht", to: "that")] }
        let d = ConfigDiff(from: a, to: b)
        let row = try XCTUnwrap(d.changes.first)
        XCTAssertNotEqual(row.old, row.new, "\(row.old ?? "-") vs \(row.new ?? "-")")
    }

    // MARK: L5 the preview is recomputed against the config as it is at Apply

    func testApplyRecomputesAgainstTheConfigAsItIsNow() throws {
        let opened = cfg()
        let file = cfg { $0.noteOwner = "Imported"; $0.minRecordingSeconds = 5 }
        let p = try preview(file, into: opened)
        // While the sheet was open the owner paused watching from the menu.
        let now = cfg { $0.watchEnabled = false }
        let fresh = try p.refreshed(against: now)
        XCTAssertEqual(fresh.proposed.noteOwner, "Imported")
        XCTAssertEqual(fresh.proposed.minRecordingSeconds, 5)
        XCTAssertEqual(fresh.diff.count, ConfigDiff(from: now, to: fresh.proposed).count, "the diff is against the config of that moment")
        XCTAssertTrue(fresh.diff.changes.contains { $0.path == "watch_enabled" }, "an import is a whole file: it says so")
        // A defaults preview recomputes the same way: the folders it keeps are the ones this Mac has at that moment.
        let d = ConfigTransfer.restoreDefaultsPreview(current: opened, platform: platform)
        let movedFolders = cfg { $0.recordingsDir = "/new/place" }
        XCTAssertEqual(try d.refreshed(against: movedFolders).proposed.recordingsDir, "/new/place")
        // Ticks are kept.
        var o = ConfigTransfer.ImportOptions(); o.consent = ["compact_recordings_after_note"]
        let d2 = ConfigTransfer.restoreDefaultsPreview(current: opened, options: o, platform: platform)
        XCTAssertTrue(try d2.refreshed(against: movedFolders).proposed.compactRecordingsAfterNote)
    }

    // MARK: L9 reading a picked file does not need the main actor

    func testAPickedFileIsReadAndValidatedInOnePieceOffTheMainActor() async throws {
        let url = dir.appendingPathComponent("picked.json")
        try Config.encodedData(cfg { $0.noteOwner = "FromDisk" }).write(to: url)
        let incoming = try await Task.detached { try ConfigTransfer.Incoming.read(from: url) }.value
        let p = try ConfigTransfer.preview(importing: incoming, into: cfg(), platform: platform)
        XCTAssertEqual(p.proposed.noteOwner, "FromDisk")
        try Data("nope".utf8).write(to: url)
        do { _ = try ConfigTransfer.Incoming.read(from: url); XCTFail("not a config") }
        catch { XCTAssertEqual(error as? ConfigTransferError, .notJSON) }
    }

    // MARK: L4 a restore is one write

    func testRestoreWritesTheFileOnceAndTheAppsOwnSaveAfterItMakesNoSecondBackup() throws {
        let url = dir.appendingPathComponent("watcher-config.json")
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try Config.save(cfg { $0.noteOwner = "Now" }, to: url)
        // A hand-written, non-canonical earlier version.
        let folder = ConfigBackups.folder(for: url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"note_owner":"Hand written","min_recording_seconds":42}"#.utf8)
            .write(to: folder.appendingPathComponent("watcher-config-20260101-000000.json"))
        let entry = try XCTUnwrap(ConfigBackups.list(configURL: url, current: cfg { $0.noteOwner = "Now" }).first)
        let restored = try ConfigBackups.restore(entry, configURL: url, now: t0)
        XCTAssertEqual(restored.noteOwner, "Hand written")
        XCTAssertEqual(try Data(contentsOf: url), try Config.encodedData(restored), "the file is the canonical form of what was restored")
        let afterRestore = try FileManager.default.contentsOfDirectory(atPath: folder.path).count
        // The running app now applies the config and persists it the way every Settings save does.
        let report = try ConfigBackups.save(restored, to: url, now: t0.addingTimeInterval(1))
        XCTAssertFalse(report.backupWritten, "the app's own save after a restore changes nothing")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, afterRestore)
    }

    // MARK: the sheet's empty-diff line says whether a tick could still change something

    func testEmptyDiffWithOpenTicksSaysSoInsteadOfNothingWouldChange() throws {
        // The file only holds changes that need a tick: nothing is applied until one is ticked.
        let p = try preview(cfg { $0.transcribe.voiceProfiles = true }, into: cfg())
        XCTAssertTrue(p.diff.isEmpty)
        XCTAssertFalse(p.consentRequests.isEmpty)
        XCTAssertEqual(p.emptyDiffText, "Nothing changes until you tick one of the boxes above.")
    }

    func testEmptyDiffWithNoTicksSaysNothingWouldChange() throws {
        let p = try preview(cfg(), into: cfg())
        XCTAssertTrue(p.diff.isEmpty)
        XCTAssertTrue(p.consentRequests.isEmpty)
        XCTAssertEqual(p.emptyDiffText, "Nothing would change.")
    }
}
