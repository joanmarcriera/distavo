import XCTest
@testable import DistavoCore

/// Day mode (docs/day-mode.md): the per-Mac permission, the voice check, the deletion rule in the pipeline and
/// the day log. Synthetic vectors and synthetic names only: no audio, no model.
final class DayModeTests: XCTestCase {
    private let model = "test-model"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let mac = "1B2C3D4E-0000-4000-8000-AABBCCDDEEFF"
    private let otherMac = "99999999-0000-4000-8000-AABBCCDDEEFF"

    /// A unit vector along axis `i` of 8, tilted by `tilt` towards axis 7.
    private func v(_ i: Int, tilt: Float = 0) -> [Float] {
        var out = [Float](repeating: 0, count: 8)
        out[i] = 1; out[7] += tilt
        return out
    }

    /// A fake voice engine: every stretch asked of a speaker gets that speaker's vector.
    private func voices(_ bySpeaker: [String: [Float]]) -> VoiceRecognition.Embed {
        { _, ranges in
            var out: [String: [Float]] = [:]
            for key in ranges.keys {
                if let v = bySpeaker[DayModeVoiceCheck.speaker(ofSampleKey: key)] { out[key] = v }
            }
            return out
        }
    }

    private func tempDir() throws -> URL {
        let dir = TestTemp.root.appendingPathComponent("distavo-daymode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Config and the per-Mac permission

    func testOffForOldConfigsAndFreshInstalls() throws {
        XCTAssertEqual(Config().dayMode, DayModeConfig())
        XCTAssertEqual(Config().dayMode.allowedMachine, "")
        let old = try JSONDecoder().decode(Config.self, from: Data(#"{"note_owner":"Dana Owner"}"#.utf8))
        XCTAssertEqual(old.dayMode, DayModeConfig())
        XCTAssertEqual(Config.recommendedForThisMac().dayMode, DayModeConfig())
        XCTAssertFalse(DayModeConsent.isAllowed(Config.recommendedForThisMac().dayMode, hardwareID: mac))
        XCTAssertFalse(DayModeConfig().deleteWithoutMyVoice, "deleting is off by default (decided 2026-12-06)")
        XCTAssertFalse(old.dayMode.deleteWithoutMyVoice)
        XCTAssertFalse(Config.recommendedForThisMac().dayMode.deleteWithoutMyVoice)
        // A day_mode section that predates the key (or omits it) decodes to off; an explicit true is kept.
        let noKey = try JSONDecoder().decode(Config.self, from: Data(#"{"day_mode":{"allowed_machine":"abc"}}"#.utf8))
        XCTAssertFalse(noKey.dayMode.deleteWithoutMyVoice)
        let explicit = try JSONDecoder().decode(Config.self, from: Data(#"{"day_mode":{"allowed_machine":"abc","delete_without_my_voice":true}}"#.utf8))
        XCTAssertTrue(explicit.dayMode.deleteWithoutMyVoice)
        let kept = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(explicit))
        XCTAssertTrue(kept.dayMode.deleteWithoutMyVoice, "a saved true survives a round trip")
    }

    func testConfigRoundTripAndClamp() throws {
        let json = #"{"day_mode":{"allowed_machine":"abc","allowed_on":"2026-12-03","session_silence_minutes":99,"delete_without_my_voice":false}}"#
        let cfg = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
        XCTAssertEqual(cfg.dayMode.allowedMachine, "abc")
        XCTAssertEqual(cfg.dayMode.sessionSilenceMinutes, 30)
        XCTAssertFalse(cfg.dayMode.deleteWithoutMyVoice)
        let again = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(again.dayMode, cfg.dayMode)
        // A wrong type in one key does not lose the section.
        let odd = try JSONDecoder().decode(Config.self, from: Data(#"{"day_mode":{"allowed_machine":7,"session_silence_minutes":6}}"#.utf8))
        XCTAssertEqual(odd.dayMode.allowedMachine, "")
        XCTAssertEqual(odd.dayMode.sessionSilenceMinutes, 6)
    }

    func testPermissionIsForOneMacOnly() {
        let allowed = DayModeConsent.allowing(DayModeConfig(), hardwareID: mac, today: t0, timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(DayModeConsent.isAllowed(allowed, hardwareID: mac))
        XCTAssertTrue(DayModeConsent.isAllowed(allowed, hardwareID: mac.lowercased()), "the id is compared without case")
        XCTAssertEqual(allowed.allowedOn, "2027-01-15")
        // The same config file on another Mac (copied, synced, migrated): off there, and Settings can say why.
        XCTAssertFalse(DayModeConsent.isAllowed(allowed, hardwareID: otherMac))
        XCTAssertTrue(DayModeConsent.isForAnotherMac(allowed, hardwareID: otherMac))
        XCTAssertFalse(DayModeConsent.isForAnotherMac(allowed, hardwareID: mac))
        // An unreadable hardware id allows nothing and stores nothing.
        XCTAssertFalse(DayModeConsent.isAllowed(allowed, hardwareID: nil))
        XCTAssertFalse(DayModeConsent.isAllowed(allowed, hardwareID: " "))
        XCTAssertEqual(DayModeConsent.allowing(DayModeConfig(), hardwareID: nil), DayModeConfig())
        // The file never holds the hardware id itself.
        XCTAssertFalse(allowed.allowedMachine.localizedCaseInsensitiveContains(mac))
        XCTAssertEqual(allowed.allowedMachine.count, 64)
        let withdrawn = DayModeConsent.withdrawing(allowed)
        XCTAssertFalse(DayModeConsent.isAllowed(withdrawn, hardwareID: mac))
        XCTAssertEqual(withdrawn.allowedOn, "")
    }

    func testSessionSidecarRoundTrip() throws {
        let work = try tempDir()
        XCTAssertNil(DaySession.load(workDir: work, base: "Meeting 2026-12-03 09.00.00"))
        try DaySession(take: 3, dayStarted: t0).save(workDir: work, base: "Meeting 2026-12-03 09.00.00")
        XCTAssertEqual(DaySession.load(workDir: work, base: "Meeting 2026-12-03 09.00.00"), DaySession(take: 3, dayStarted: t0))
        DaySession.remove(workDir: work, base: "Meeting 2026-12-03 09.00.00")
        XCTAssertNil(DaySession.load(workDir: work, base: "Meeting 2026-12-03 09.00.00"))
    }

    func testMenuLengths() {
        XCTAssertEqual(DayModeLength.allCases.map(\.menuTitle), ["For 2 Hours", "For 4 Hours", "For 8 Hours", "For 10 Hours", "Until I Stop"])
        XCTAssertEqual(DayModeLength.eightHours.seconds, 28_800)
        XCTAssertEqual(DayModeLength.tenHours.seconds, 36_000)
        XCTAssertNil(DayModeLength.untilStopped.seconds)
    }

    // MARK: The voice check (pure)

    private let talk = ["SPEAKER_00": 40.0, "SPEAKER_01": 55.0]

    func testPresentWhenOneSpeakerIsTheOwner() {
        let verdict = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: talk,
                                                single: ["SPEAKER_00": v(3), "SPEAKER_01": v(1, tilt: 0.3)])
        guard case .present(let score) = verdict else { return XCTFail("\(verdict)") }
        XCTAssertGreaterThan(score, 0.9)
    }

    func testPresentWinsEvenWhenAnotherSpeakerHasNoSample() {
        let verdict = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: talk, single: ["SPEAKER_01": v(1)])
        guard case .present = verdict else { return XCTFail("\(verdict)") }
    }

    func testAbsentOnlyWhenEverySpeakerIsClearlySomebodyElse() {
        let verdict = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: talk,
                                                single: ["SPEAKER_00": v(3), "SPEAKER_01": v(4, tilt: 0.1)])
        guard case .absent(let best) = verdict else { return XCTFail("\(verdict)") }
        XCTAssertLessThan(best, DayModeVoiceCheck.absentBelow)
    }

    func testUncertainBetweenTheTwoThresholds() {
        // cos = 0.45: neither clearly the owner nor clearly somebody else.
        let between: [Float] = [0, 0.45, 0.893, 0, 0, 0, 0, 0]
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: talk,
                                                 single: ["SPEAKER_00": v(3), "SPEAKER_01": between]),
                       .uncertain(.scoreBetween))
    }

    func testThresholdEdges() {
        func unit(cos: Float) -> [Float] { [0, cos, (1 - cos * cos).squareRoot(), 0, 0, 0, 0, 0] }
        let one = ["SPEAKER_00": 30.0]
        func verdict(_ cos: Float) -> DayModeVoiceCheck.Verdict {
            DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: one, single: ["SPEAKER_00": unit(cos: cos)])
        }
        if case .present = verdict(0.61) {} else { XCTFail("0.61 is the owner") }
        XCTAssertEqual(verdict(0.59), .uncertain(.scoreBetween))
        XCTAssertEqual(verdict(0.31), .uncertain(.scoreBetween))
        if case .absent = verdict(0.29) {} else { XCTFail("0.29 is somebody else") }
    }

    func testUncertainWhenASpeakerHasNoSample() {
        // SPEAKER_01 said a few words: too little for a sample, and it could be the owner.
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 40, "SPEAKER_01": 4],
                                                 single: ["SPEAKER_00": v(3)]),
                       .uncertain(.speakerWithoutSample))
        // Under two seconds is diariser noise and does not block the verdict.
        guard case .absent = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 40, "SPEAKER_01": 1.5],
                                                       single: ["SPEAKER_00": v(3)]) else { return XCTFail() }
    }

    func testUncertainForUnlabelledTalkBadSamplesAndNoSpeakers() {
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["": 30, "SPEAKER_00": 30],
                                                 single: ["SPEAKER_00": v(3)]), .uncertain(.speakerWithoutSample))
        // A sample of another size, or one that is not numbers, is no sample.
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 30],
                                                 single: ["SPEAKER_00": [1, 0, 0]]), .uncertain(.speakerWithoutSample))
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 30],
                                                 single: ["SPEAKER_00": [Float](repeating: .nan, count: 8)]),
                       .uncertain(.speakerWithoutSample))
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 1], single: [:]),
                       .uncertain(.noSpeakers))
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [], talkSeconds: talk, single: ["SPEAKER_00": v(3)]),
                       .uncertain(.ownerVoiceNotRemembered))
        XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [[0, 0, 0]], talkSeconds: talk, single: ["SPEAKER_00": v(3)]),
                       .uncertain(.ownerVoiceNotRemembered))
    }

    func testTheBestOfSeveralOwnerSamplesCounts() {
        // The owner through another microphone: the second sample matches.
        guard case .present = DayModeVoiceCheck.verdict(ownerSamples: [v(1), v(5)], talkSeconds: ["SPEAKER_00": 30],
                                                        single: ["SPEAKER_00": v(5, tilt: 0.2)]) else { return XCTFail() }
    }

    func testActions() {
        XCTAssertEqual(DayModeVoiceCheck.action(for: .present(score: 0.8), deleteEnabled: true), .keep)
        XCTAssertEqual(DayModeVoiceCheck.action(for: .absent(best: 0.1), deleteEnabled: true), .delete(.ownerVoiceAbsent))
        XCTAssertEqual(DayModeVoiceCheck.action(for: nil, deleteEnabled: true), .delete(.noSpeech))
        // Every uncertain reason keeps the session and says why.
        for reason in DayModeVoiceCheck.Reason.allCases {
            guard case .keepFlagged(let note) = DayModeVoiceCheck.action(for: .uncertain(reason), deleteEnabled: true) else {
                return XCTFail("\(reason) must keep the session")
            }
            XCTAssertTrue(note.hasPrefix("Day mode: ") && note.contains("The session was kept"), note)
        }
        // Deleting switched off: nothing is ever deleted, and the note says what would have happened.
        for verdict in [DayModeVoiceCheck.Verdict.absent(best: 0.1), nil] {
            guard case .keepFlagged(let note) = DayModeVoiceCheck.action(for: verdict, deleteEnabled: false) else { return XCTFail() }
            XCTAssertTrue(note.contains("deleting such sessions is switched off"), note)
        }
    }

    // MARK: The whole pipeline

    /// Over `DayModeDisposal.nearWordlessWords` in all, so the word floor stays out of the voice-check tests.
    private var engineResult: [String: Any] {
        let talk = TestTemp.talk + TestTemp.talk
        return ["segments": [
            ["speaker": "SPEAKER_00", "start": 0.0, "end": 20.0, "text": "Hello there, thanks for joining." + talk,
             "words": [["word": "Hello", "start": 0.0, "end": 0.4, "speaker": "SPEAKER_00"]]],
            ["speaker": "SPEAKER_01", "start": 20.0, "end": 45.0, "text": "The pipes are late." + talk,
             "words": [["word": "The", "start": 20.0, "end": 20.2, "speaker": "SPEAKER_01"]]],
        ], "language": "en"]
    }

    fileprivate struct Env {
        var cfg: Config
        var input: URL
        var deps: PipelineDeps
        var work: URL
        var notes: URL
        let base = "demo"
    }

    /// A day session ("demo", with its `.day.json` and two other sidecars), the owner's voice remembered along
    /// axis 1, day mode allowed, voices on.
    private func env(daySession: Bool = true, ownerRemembered: Bool = true, result: [String: Any]? = nil) throws -> Env {
        let root = try tempDir()
        let rec = root.appendingPathComponent("recordings"), work = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: rec, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let input = rec.appendingPathComponent("demo.opus")
        try Data([0, 1, 2, 3]).write(to: input)
        var cfg = Config()
        cfg.recordingsDir = rec.path
        cfg.notesDir = root.appendingPathComponent("notes").path
        cfg.workDir = work.path
        cfg.noteOwner = "Dana Owner"
        cfg.transcribe.voiceProfiles = true
        cfg.dayMode.deleteWithoutMyVoice = true   // off by default since 2026-12-06: the deleting tests switch it on
        cfg.notes.warningsOnTop = true
        if daySession { try DaySession(take: 1, dayStarted: t0).save(workDir: work, base: "demo") }
        try Data("{}".utf8).write(to: work.appendingPathComponent("demo.scratchpad.json"))
        try Data("{}".utf8).write(to: work.appendingPathComponent("demo.bookmarks.json"))
        let transcribed = result ?? engineResult
        var deps = PipelineDeps(
            convertToWav: { _, dest in
                try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data([0]).write(to: dest)
            },
            transcribe: { _, _ in transcribed }, ollamaReachable: { _ in true },
            summarise: { _, _, _, _ in PipelineTests.validNote }, audioDurationSeconds: { _ in 1500 },
            recordingStart: { [t0] _ in t0 })
        let support = root.appendingPathComponent("support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var store = VoiceProfileStore(model: model)
        if ownerRemembered { store.enrol(name: "Dana Owner", sample: v(1), now: t0) }
        store.enrol(name: "Petra Novak", sample: v(2), now: t0)
        try store.save(supportDir: support)
        deps.voiceProfilesDir = support
        deps.voiceModel = model
        deps.dayModeAllowed = { _ in true }
        return Env(cfg: cfg, input: input, deps: deps, work: work, notes: URL(fileURLWithPath: cfg.notesDir))
    }

    private func run(_ e: Env) async -> ProcessResult {
        await Pipeline.processOne(path: e.input, config: e.cfg, deps: e.deps, stableChecks: 1, stableDelay: 0)
    }

    private func workFiles(_ e: Env) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: e.work.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Decided 2026-12-06: with the default config an "absent" session is kept and the note says what would
    /// have been deleted.
    func testADefaultConfigKeepsAnAbsentSessionAndSaysSo() async throws {
        var e = try env()
        e.cfg.dayMode = DayModeConfig()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains(DayModeVoiceCheck.wouldDelete(.ownerVoiceAbsent)), note)
    }

    func testOwnerPresentTheSessionIsAnOrdinaryNote() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(1, tilt: 0.2)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertFalse(note.contains("Day mode"), note)
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
        XCTAssertNotNil(DaySession.load(workDir: e.work, base: "demo"), "the sidecar stays with a kept session")
    }

    func testOwnerAbsentTheSessionIsDeletedAudioAndTranscript() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        e.deps.summarise = { _, _, _, _ in XCTFail("a deleted session is never summarised"); return "" }
        let r = await run(e)
        XCTAssertEqual(r.status, .skipped, r.message)
        XCTAssertEqual(r.dayModeDeleted, .ownerVoiceAbsent)
        XCTAssertEqual(r.message, "day mode: session deleted, your voice was not heard")
        XCTAssertNil(r.notePath); XCTAssertNil(r.transcriptPath)
        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: e.input.path), "the recording is gone")
        XCTAssertEqual(workFiles(e), [DayModeLedger.fileName], "work WAV, transcript and every sidecar are gone")
        XCTAssertTrue(((try? fm.contentsOfDirectory(atPath: e.notes.path)) ?? []).isEmpty, "no note")
        // One line stays: when, how long, why. Nothing of the conversation.
        let ledger = DayModeLedger.load(workDir: e.work)
        XCTAssertEqual(ledger.entries, [.init(start: t0, seconds: 1500, reason: .ownerVoiceAbsent)])
        let raw = try String(contentsOf: DayModeLedger.url(workDir: e.work), encoding: .utf8)
        XCTAssertFalse(raw.contains("pipes") || raw.contains("SPEAKER") || raw.contains("Petra"), raw)
        // Nothing is left pending, processing or failed.
        let state = try DistavoState.Store(stateDir: e.work.appendingPathComponent(".state"), notesDir: e.notes)
        XCTAssertFalse(state.isProcessing("demo")); XCTAssertFalse(state.isDone("demo"))
        XCTAssertFalse(state.failedBases().contains { $0.base == "demo" })
    }

    func testUncertainTheSessionIsKeptAndTheNoteSaysWhy() async throws {
        var e = try env()
        // cos = 0.45 against the owner.
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": [0, 0.45, 0.893, 0, 0, 0, 0, 0]])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        let line = DayModeVoiceCheck.keptNote(.scoreBetween)
        XCTAssertEqual(note.components(separatedBy: line).count - 1, 2, "once in the warnings on top, once in the footer:\n\(note)")
        XCTAssertTrue(note.contains("> - " + line), note)
    }

    func testOwnerVoiceNotRememberedKeepsAndTheEngineIsNotAsked() async throws {
        var e = try env(ownerRemembered: false)
        final class Box: @unchecked Sendable { var keys: [[String]] = [] }
        let box = Box()
        e.deps.voiceEmbeddings = { _, ranges in
            box.keys.append(ranges.keys.sorted())
            return ["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)]
        }
        defer {
            // Only the ordinary naming step asked (it has Petra's voice): once, with plain labels.
            XCTAssertEqual(box.keys, [["SPEAKER_00", "SPEAKER_01"]])
        }
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains(DayModeVoiceCheck.keptNote(.ownerVoiceNotRemembered)), note)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
    }

    func testVoiceProfilesOffOrNoEngineKeeps() async throws {
        var off = try env()
        off.cfg.transcribe.voiceProfiles = false
        off.deps.voiceEmbeddings = { _, _ in XCTFail("off: the engine must not run"); return [:] }
        var r = await run(off)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.voiceProfilesOff)))

        let noEngine = try env()   // voiceEmbeddings nil: an edition without the voice engine
        r = await run(noEngine)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: noEngine.input.path))
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.voiceProfilesOff)))
    }

    func testOwnerWithoutANameKeeps() async throws {
        var e = try env()
        e.cfg.noteOwner = "Me"
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.ownerNotNamed)))
    }

    func testASpeakerTheEngineCouldNotSampleKeeps() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3)])   // nothing for SPEAKER_01
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.speakerWithoutSample)))
    }

    func testNobodySpokeTheSessionIsDeletedNotFailed() async throws {
        var e = try env(result: ["segments": [[String: Any]](), "language": "en"])
        e.deps.voiceEmbeddings = { _, _ in XCTFail("no words: nothing to compare"); return [:] }
        let r = await run(e)
        XCTAssertEqual(r.status, .skipped, r.message)
        XCTAssertEqual(r.dayModeDeleted, .noSpeech)
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertEqual(DayModeLedger.load(workDir: e.work).entries.map(\.reason), [.noSpeech])
    }

    // First real day (4 Dec 2026): with deleting off, a session without words ended "failed: empty transcript".

    /// Decided 2026-12-06: a default config (nothing says delete) keeps a session without words and deletes nothing.
    func testADefaultConfigNeverDeletesASessionWithoutWords() async throws {
        var e = try env(result: ["segments": [[String: Any]](), "language": "en"])
        e.cfg.dayMode = DayModeConfig()   // what a config predating the key, or a fresh install, holds
        XCTAssertFalse(e.cfg.dayMode.deleteWithoutMyVoice)
        e.deps.voiceEmbeddings = { _, _ in XCTFail("no words: nothing to compare"); return [:] }
        let r = await run(e)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
    }

    /// 2026-12-16: sessions of 2 to 12 words each got a note of about 150 invented words.
    func testASessionOfAFewWordsGetsNoNoteUnlessTheOwnerTypedInIt() async throws {
        let few: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "start": 0.0, "end": 3.0, "text": "Yes, coming in a minute."]], "language": "en"]
        var e = try env(result: few)
        e.cfg.dayMode.deleteWithoutMyVoice = false
        e.deps.voiceEmbeddings = voices([:])
        e.deps.summarise = { _, _, _, _ in XCTFail("too few words to summarise"); return "" }
        let r = await run(e)
        XCTAssertEqual(r.status, .tooShort, r.message)
        XCTAssertEqual(r.message, DayModeDisposal.keptWithFewWords)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")

        var typed = try env(result: few)
        typed.cfg.dayMode.deleteWithoutMyVoice = false
        typed.deps.voiceEmbeddings = voices([:])
        try ScratchpadNotes(lines: [.init(offsetSeconds: 1, text: "Ring the plumber")]).save(workDir: typed.work, base: "demo")
        let kept = await run(typed)
        XCTAssertEqual(kept.status, .done, kept.message)

        var ordinary = try env(daySession: false, result: few)
        ordinary.deps.voiceEmbeddings = voices([:])
        let plain = await run(ordinary)
        XCTAssertEqual(plain.status, .done, "only day sessions are set aside")
    }

    // 2026-12-24: empty-room takes transcribed to 19-57 words in about 600 s and 16 of them still became notes.

    /// One speaker, exactly `count` words.
    private func spokenResult(_ count: Int) -> [String: Any] {
        ["segments": [["speaker": "SPEAKER_00", "start": 0.0, "end": 30.0,
                       "text": Array(repeating: "word", count: count).joined(separator: " ")]], "language": "en"]
    }

    /// `count` words over `seconds` of take, deleting off, nothing typed.
    private func wordy(_ count: Int, seconds: Double?, daySession: Bool = true) throws -> Env {
        var e = try env(daySession: daySession, result: spokenResult(count))
        e.cfg.dayMode.deleteWithoutMyVoice = false
        e.deps.voiceEmbeddings = voices([:])
        e.deps.audioDurationSeconds = { _ in seconds }
        return e
    }

    func testTheNearWordlessRuleAtItsBoundaries() {
        XCTAssertEqual(DayModeDisposal.nearWordlessWords, 100)
        XCTAssertEqual(DayModeDisposal.nearWordlessWordsPerMinute, 8)
        XCTAssertTrue(DayModeDisposal.isNearWordless(words: 99, seconds: 752), "7.9 a minute")
        XCTAssertFalse(DayModeDisposal.isNearWordless(words: 100, seconds: 6_000), "100 words are a note")
        XCTAssertFalse(DayModeDisposal.isNearWordless(words: 80, seconds: 600), "8.0 a minute is a note")
        XCTAssertTrue(DayModeDisposal.isNearWordless(words: 79, seconds: 600))
        XCTAssertTrue(DayModeDisposal.isNearWordless(words: 57, seconds: 600), "the worst empty room measured")
        for unknown in [nil, 0, -1, Double.nan, Double.infinity] as [Double?] {
            XCTAssertFalse(DayModeDisposal.isNearWordless(words: 20, seconds: unknown), "\(String(describing: unknown))")
        }
    }

    func testANearWordlessSessionIsSetAsideAndSaysHowManyWordsInHowLong() async throws {
        var e = try wordy(99, seconds: 752)
        e.deps.summarise = { _, _, _, _ in XCTFail("no summary for an empty room"); return "" }
        let r = await run(e)
        XCTAssertEqual(r.status, .tooShort, r.message)
        XCTAssertEqual(r.message, "day mode: 99 words in 752 s, almost no talk; the recording was kept")
        XCTAssertTrue(r.dayModeNoWords, "one log line, no notification")
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertNil(r.notePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
        let state = try DistavoState.Store(stateDir: e.work.appendingPathComponent(".state"), notesDir: e.notes)
        XCTAssertEqual(state.tooShortBases().map(\.reason), [r.message])
        XCTAssertFalse(state.failedBases().contains { $0.base == "demo" }, "not failed")
        XCTAssertFalse(state.isProcessing("demo"))
        // Process now clears the marker; the next pass says the same and still does not fail.
        state.clearTooShort("demo")
        let again = await run(e)
        XCTAssertEqual(again.status, .tooShort, again.message)
    }

    func testEnoughWordsOrEnoughPaceIsANote() async throws {
        for (words, seconds) in [(100, 6_000.0), (80, 600.0)] {
            let r = await run(try wordy(words, seconds: seconds))
            XCTAssertEqual(r.status, .done, "\(words) in \(seconds): \(r.message)")
        }
    }

    func testFewerThanFifteenWordsKeepsItsOwnWording() async throws {
        for seconds in [600.0, 30.0, nil] as [Double?] {
            let r = await run(try wordy(14, seconds: seconds))
            XCTAssertEqual(r.status, .tooShort, r.message)
            XCTAssertEqual(r.message, DayModeDisposal.keptWithFewWords)
        }
    }

    func testAnUnknownDurationLeavesOnlyTheFifteenWordRule() async throws {
        let r = await run(try wordy(30, seconds: nil))
        XCTAssertEqual(r.status, .done, r.message)
    }

    func testQuickNotesOrAKeyMomentStillGiveANearWordlessSessionItsNote() async throws {
        let typed = try wordy(30, seconds: 600)
        try ScratchpadNotes(lines: [.init(offsetSeconds: 1, text: "Ring the plumber")]).save(workDir: typed.work, base: "demo")
        let a = await run(typed)
        XCTAssertEqual(a.status, .done, a.message)

        let marked = try wordy(30, seconds: 600)
        try RecordingBookmarks(marks: [.init(offsetSeconds: 4)]).save(workDir: marked.work, base: "demo")
        let b = await run(marked)
        XCTAssertEqual(b.status, .done, b.message)
    }

    /// Without a `.day.json` nothing changes: the same note, byte for byte, whether the take's length is known
    /// (where the rule would apply) or not.
    func testAnOrdinaryRecordingWithFewWordsIsByteForByteUnaffected() async throws {
        let known = await run(try wordy(30, seconds: 600, daySession: false))
        let unknown = await run(try wordy(30, seconds: nil, daySession: false))
        XCTAssertEqual(known.status, .done, known.message)
        XCTAssertEqual(unknown.status, .done, unknown.message)
        XCTAssertFalse(known.dayModeNoWords)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(known.notePath)),
                       try Data(contentsOf: try XCTUnwrap(unknown.notePath)))
    }

    func testAKeptSessionWithoutWordsIsSetAsideNotFailed() async throws {
        var e = try env(result: ["segments": [[String: Any]](), "language": "en"])
        e.cfg.dayMode.deleteWithoutMyVoice = false
        e.deps.voiceEmbeddings = { _, _ in XCTFail("no words: nothing to compare"); return [:] }
        e.deps.summarise = { _, _, _, _ in XCTFail("no words: nothing to summarise"); return "" }
        let r = await run(e)
        XCTAssertEqual(r.status, .tooShort, r.message)
        XCTAssertTrue(r.dayModeNoWords)
        XCTAssertEqual(r.message, DayModeDisposal.keptWithoutWords)
        XCTAssertEqual(r.dayModeCheck, "Day mode check: no words; kept and marked")
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
        let state = try DistavoState.Store(stateDir: e.work.appendingPathComponent(".state"), notesDir: e.notes)
        XCTAssertFalse(state.failedBases().contains { $0.base == "demo" }, "not failed")
        XCTAssertEqual(state.tooShortBases().map(\.reason), [DayModeDisposal.keptWithoutWords])
        XCTAssertFalse(state.isProcessing("demo"))
        // A second pass (Process now clears the marker) says the same and still does not fail.
        state.clearTooShort("demo")
        let again = await run(e)
        XCTAssertEqual(again.status, .tooShort, again.message)
        XCTAssertEqual(again.dayModeCheck, DayModeVoiceCheck.logKeptEarlier)
        XCTAssertFalse(state.failedBases().contains { $0.base == "demo" })
    }

    func testAnOrdinaryRecordingWithoutWordsStillFails() async throws {
        let e = try env(daySession: false, result: ["segments": [[String: Any]](), "language": "en"])
        let r = await run(e)
        XCTAssertEqual(r.status, .failed, r.message)
        XCTAssertEqual(r.message, "empty transcript")
        XCTAssertFalse(r.dayModeNoWords); XCTAssertNil(r.dayModeCheck)
    }

    // The verdict and its numbers reach the log, and nothing else does.

    func testTheCheckIsReportedWithNumbersOnly() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(1, tilt: 0.2)])
        let present = await run(e)
        let line = try XCTUnwrap(present.dayModeCheck)
        XCTAssertTrue(line.hasPrefix("Day mode check: your voice was heard, best 0."), line)
        XCTAssertTrue(line.hasSuffix("2 speakers, 2 stretches compared; kept"), line)
        for word in ["SPEAKER", "Dana", "Petra", "pipes", "demo"] { XCTAssertFalse(line.contains(word), line) }

        var absent = try env()
        absent.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let deleted = await run(absent)
        XCTAssertEqual(deleted.dayModeCheck,
                       "Day mode check: your voice was not heard, best 0.00, 2 speakers, 2 stretches compared; deleted")

        var ordinary = try env(daySession: false)
        ordinary.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let plain = await run(ordinary)
        XCTAssertNil(plain.dayModeCheck, "an ordinary recording is not checked, so nothing is said")
    }

    func testLogLineWords() {
        typealias C = DayModeVoiceCheck
        XCTAssertEqual(C.logLine(measure: .init(verdict: .uncertain(.speakerWithoutSample), best: 0.25, speakers: 3,
                                                unsampled: 1, stretches: 5),
                                 action: .keepFlagged("x")),
                       "Day mode check: unsure (speakerWithoutSample), best 0.25, 3 speakers, 5 stretches compared, 1 without a sample; kept and marked")
        XCTAssertEqual(C.logLine(measure: .init(verdict: .uncertain(.voiceProfilesOff)), action: .keepFlagged("x")),
                       "Day mode check: unsure (voiceProfilesOff); kept and marked")
        XCTAssertEqual(C.logLine(measure: .init(verdict: .absent(best: 0.1), best: 0.1, speakers: 1, stretches: 1),
                                 action: .keepFlagged("x"), protection: .ownerNotes),
                       "Day mode check: your voice was not heard, best 0.10, 1 speaker, 1 stretch compared; protected (ownerNotes); kept and marked")
        XCTAssertEqual(C.logLine(measure: nil, action: .delete(.noSpeech)), "Day mode check: no words; deleted")
        // The measured verdict is the verdict.
        let m = C.measure(ownerSamples: [v(1)], talkSeconds: ["A": 30, "B": 30, "C": 1], embeddings: ["A": [v(3), v(1, tilt: 0.2)]])
        XCTAssertEqual(m.speakers, 2); XCTAssertEqual(m.unsampled, 1); XCTAssertEqual(m.stretches, 2)
        guard case .present = m.verdict else { return XCTFail("\(m)") }
    }

    func testDeletingSwitchedOffKeepsAnAbsentSessionAndSaysSo() async throws {
        var e = try env()
        e.cfg.dayMode.deleteWithoutMyVoice = false
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains("your voice was not heard in this session. It was kept because deleting such sessions is switched off"), note)
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
    }

    // The three gates: no sidecar, no permission, no seam. Each leaves an ordinary recording alone.

    func testAnOrdinaryRecordingIsNeverTouched() async throws {
        var e = try env(daySession: false)
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertFalse(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8).contains("Day mode"))
    }

    func testWithoutThePermissionADaySessionIsAnOrdinaryRecording() async throws {
        var e = try env()
        e.deps.dayModeAllowed = { _ in false }
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertFalse(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8).contains("Day mode"))
    }

    func testAnEditionWithoutDayModeNeverDeletes() async throws {
        var e = try env()
        e.deps.dayModeAllowed = nil   // App Store and Setapp editions
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertEqual(PipelineDeps.live().dayModeAllowed == nil, true, "the core's own dependencies leave it off")
    }

    func testThePermissionSeamSeesTheConfig() async throws {
        var e = try env()
        let token = DayModeConsent.token(hardwareID: mac)
        e.deps.dayModeAllowed = { [mac] in DayModeConsent.isAllowed($0.dayMode, hardwareID: mac) }
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        var r = await run(e)   // not allowed on this Mac yet
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))

        var allowed = try env()
        allowed.cfg.dayMode.allowedMachine = token
        allowed.deps.dayModeAllowed = e.deps.dayModeAllowed
        allowed.deps.voiceEmbeddings = e.deps.voiceEmbeddings
        r = await run(allowed)
        XCTAssertEqual(r.dayModeDeleted, .ownerVoiceAbsent)
    }

    func testAVariantRunNeverDeletes() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let variant = ProcessVariant(suffix: "turbo-en", transcribe: e.cfg.transcribe)
        let r = await Pipeline.processOne(path: e.input, config: e.cfg, deps: e.deps, stableChecks: 1, stableDelay: 0, variant: variant)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
    }

    // MARK: Disposal and ledger

    func testDisposalLeavesOtherRecordingsAlone() throws {
        let root = try tempDir()
        let rec = root.appendingPathComponent("rec"), work = root.appendingPathComponent("work")
        let fm = FileManager.default
        try fm.createDirectory(at: rec, withIntermediateDirectories: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let source = rec.appendingPathComponent("Call.wav")
        try Data([1]).write(to: source)
        for name in ["Call.wav", "Call.transcript.clean.txt", "Call.day.json", "Call.part-01.json",
                     "Call.v2.wav", "Call.v2.segments.json",      // another recording named "Call.v2"
                     "Call.v3.speakers.json", "Call.v3.scratchpad.json",   // and "Call.v3", still waiting: no work WAV yet
                     "Call.segments.orig.json", "Call.speaker-names.json", "Call.pre-merge-20261203-101500.segments.json",
                     "Call@turbo-en.segments.json",               // a variant run: another base
                     "Caller.wav", "Other.day.json", DayModeLedger.fileName] {
            try Data([1]).write(to: work.appendingPathComponent(name))
        }
        try fm.createDirectory(at: work.appendingPathComponent("Call.folder"), withIntermediateDirectories: true)
        try DayModeDisposal.delete(source: source, base: "Call", workDir: work)
        XCTAssertFalse(fm.fileExists(atPath: source.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: work.path).sorted(),
                       ["Call.folder", "Call.v2.segments.json", "Call.v2.wav", "Call.v3.speakers.json",
                        "Call.v3.scratchpad.json", "Call@turbo-en.segments.json",
                        "Caller.wav", "Other.day.json", DayModeLedger.fileName].sorted())
    }

    func testDisposalStopsWhenTheRecordingCannotBeRemoved() throws {
        let root = try tempDir()
        let locked = root.appendingPathComponent("locked"), work = root.appendingPathComponent("work")
        let fm = FileManager.default
        try fm.createDirectory(at: locked, withIntermediateDirectories: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let source = locked.appendingPathComponent("Call.wav")
        try Data([1]).write(to: source)
        try Data([1]).write(to: work.appendingPathComponent("Call.transcript.clean.txt"))
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        XCTAssertThrowsError(try DayModeDisposal.delete(source: source, base: "Call", workDir: work))
        XCTAssertTrue(fm.fileExists(atPath: work.appendingPathComponent("Call.transcript.clean.txt").path),
                      "nothing else is touched while the audio is still there")
    }

    func testAFailedDeletionIsReportedOnceNotRetriedForEver() async throws {
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": self.v(3), "SPEAKER_01": self.v(4)])
        let fm = FileManager.default
        let folder = e.input.deletingLastPathComponent()
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        let r = await run(e)
        XCTAssertEqual(r.status, .failed, r.message)
        XCTAssertTrue(r.message.contains("day mode could not delete demo.opus"), r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
    }

    func testLedgerKeepsAYearAndFeedsTheDayLog() throws {
        let work = try tempDir(), notes = try tempDir()
        let zone = TimeZone(identifier: "Europe/London")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = zone
        func at(_ day: Int, _ h: Int, _ m: Int, year: Int = 2026) -> Date {
            cal.date(from: DateComponents(year: year, month: 12, day: day, hour: h, minute: m))!
        }
        let now = at(3, 18, 0)
        DayModeLedger.record(.init(start: at(3, 14, 5), seconds: 840, reason: .ownerVoiceAbsent), workDir: work, now: now)
        DayModeLedger.record(.init(start: at(3, 9, 30), seconds: 20, reason: .noSpeech), workDir: work, now: now)
        DayModeLedger.record(.init(start: at(2, 11, 0), seconds: nil, reason: .ownerVoiceAbsent), workDir: work, now: now)
        DayModeLedger.record(.init(start: at(1, 11, 0, year: 2025), seconds: 60, reason: .noSpeech), workDir: work, now: at(1, 12, 0, year: 2025))
        DayModeLedger.record(.init(start: at(3, 17, 0), seconds: 61, reason: .ownerVoiceAbsent), workDir: work, now: now)
        let ledger = DayModeLedger.load(workDir: work)
        XCTAssertEqual(ledger.entries.count, 4, "the entry of a year ago is dropped")
        XCTAssertEqual(ledger.dayLogLines(day: at(3, 0, 0), timeZone: zone),
                       ["- 09:30 · 1 min · deleted: nobody spoke",
                        "- 14:05 · 14 min · deleted: your voice was not heard",
                        "- 17:00 · 1 min · deleted: your voice was not heard"])
        XCTAssertEqual(ledger.dayLogLines(day: at(2, 0, 0), timeZone: zone), ["- 11:00 · deleted: your voice was not heard"])
        XCTAssertTrue(ledger.dayLogLines(day: at(4, 0, 0), timeZone: zone).isEmpty)

        // The day log: a "Day mode" section on a day with deleted sessions, and no trace on any other day.
        let withSection = DayLog.render(day: at(3, 0, 0), notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertTrue(withSection.hasSuffix("\(DayLog.noNotes)\n\n## Day mode\n- 09:30 · 1 min · deleted: nobody spoke\n"
            + "- 14:05 · 14 min · deleted: your voice was not heard\n- 17:00 · 1 min · deleted: your voice was not heard\n"), withSection)
        let without = DayLog.render(day: at(4, 0, 0), notesDir: notes, workDir: work, timeZone: zone)
        XCTAssertFalse(without.contains("Day mode"))
        XCTAssertEqual(without, DayLog.render(day: at(4, 0, 0), notesDir: notes, workDir: try tempDir(), timeZone: zone),
                       "without a ledger entry the log is what it was before day mode")
    }

    func testNoteWarningBulletComesLast() {
        let line = DayModeVoiceCheck.keptNote(.scoreBetween)
        XCTAssertEqual(NoteWarnings.bullets(.init(truncated: true, dayMode: line)).last, line)
        XCTAssertEqual(NoteWarnings.bullets(.init(truncated: true)).count, 1)
    }

    // MARK: Found by the review of 3 Dec 2026

    /// An empty vector = several voices in that stretch (`VoiceConsensus`): the owner may be one of them.
    func testAStretchOfSeveralVoicesNeverCountsAsAbsent() {
        for samples in [[[], v(3)], [v(3), [], v(4)], [[]]] as [[[Float]]] {
            XCTAssertEqual(DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 200],
                                                     embeddings: ["SPEAKER_00": samples]), .uncertain(.speakerWithoutSample))
        }
        guard case .present = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 200],
                                                        embeddings: ["SPEAKER_00": [[], v(1)]]) else { return XCTFail() }
    }

    func testSeveralStretchesPerSpeakerAndOneOfThemIsEnough() {
        // SPEAKER_00 is two people merged by the diariser: a colleague with long turns, the owner with short ones.
        var segments: [TranscriptSegments.Segment] = []
        for i in 0..<6 {
            segments.append(.init(start: Double(i) * 40, end: Double(i) * 40 + 30, text: "long turn" + TestTemp.talk, speaker: "SPEAKER_00"))
            segments.append(.init(start: Double(i) * 40 + 31, end: Double(i) * 40 + 37, text: "short turn", speaker: "SPEAKER_00"))
        }
        segments.append(.init(start: 300, end: 303, text: "yes", speaker: "SPEAKER_01"))   // too little for a sample
        let ranges = DayModeVoiceCheck.sampleRanges(for: segments)
        let keys = ranges.keys.sorted()
        XCTAssertGreaterThanOrEqual(keys.count, 6, "several stretches, not one")
        XCTAssertLessThanOrEqual(keys.count, DayModeVoiceCheck.maxStretches)
        XCTAssertTrue(keys.allSatisfy { DayModeVoiceCheck.speaker(ofSampleKey: $0) == "SPEAKER_00" })
        XCTAssertEqual(DayModeVoiceCheck.speaker(ofSampleKey: "SPEAKER_07"), "SPEAKER_07")
        for r in ranges.values {
            XCTAssertGreaterThanOrEqual(r.reduce(0) { $0 + $1.upperBound - $1.lowerBound }, VoiceSampler.minTotalSeconds)
        }
        // One stretch that is the owner's makes the session theirs, whatever the other stretches are.
        let verdict = DayModeVoiceCheck.verdict(ownerSamples: [v(1)], talkSeconds: ["SPEAKER_00": 200],
                                                embeddings: ["SPEAKER_00": [v(3), v(3), v(1, tilt: 0.2), v(3)]])
        guard case .present = verdict else { return XCTFail("\(verdict)") }
        // A speaker with many turns: never more than the limit.
        let many = (0..<400).map { TranscriptSegments.Segment(start: Double($0) * 12, end: Double($0) * 12 + 11, text: "t" + TestTemp.talk, speaker: "SPEAKER_00") }
        XCTAssertEqual(DayModeVoiceCheck.sampleRanges(for: many).count, DayModeVoiceCheck.maxStretches)
    }

    func testAProtectedSessionIsNeverDeleted() {
        for reason in [DayModeVoiceCheck.Reason.ownerNotes, .longRecording, .channelLabels] {
            for verdict in [DayModeVoiceCheck.Verdict.absent(best: 0.05), nil, .uncertain(.scoreBetween)] {
                guard case .keepFlagged(let note) = DayModeVoiceCheck.action(for: verdict, deleteEnabled: true, protection: reason) else {
                    return XCTFail("\(reason) must keep the session")
                }
                XCTAssertEqual(note, DayModeVoiceCheck.keptNote(reason))
            }
            XCTAssertEqual(DayModeVoiceCheck.action(for: .present(score: 0.9), deleteEnabled: true, protection: reason), .keep)
        }
        XCTAssertEqual(DayModeVoiceCheck.protection(ownerNotes: true, transcribedInParts: true, channelLabelled: true), .ownerNotes)
        XCTAssertEqual(DayModeVoiceCheck.protection(ownerNotes: false, transcribedInParts: true, channelLabelled: true), .longRecording)
        XCTAssertEqual(DayModeVoiceCheck.protection(ownerNotes: false, transcribedInParts: false, channelLabelled: true), .channelLabels)
        XCTAssertNil(DayModeVoiceCheck.protection(ownerNotes: false, transcribedInParts: false, channelLabelled: false))
    }

    func testASessionWithTheOwnersTypedNotesIsKeptThoughTheirVoiceIsAbsent() async throws {
        var e = try env()
        try ScratchpadNotes(lines: [.init(offsetSeconds: 12, text: "Ask about the delivery date")])
            .save(workDir: e.work, base: "demo")
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": v(3), "SPEAKER_01": v(4)])
        let r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertNotNil(ScratchpadNotes.load(workDir: e.work, base: "demo"))
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.ownerNotes)))
    }

    func testASilentSessionWithAKeyMomentIsNotDeleted() async throws {
        var e = try env(result: ["segments": [[String: Any]](), "language": "en"])
        var marks = RecordingBookmarks(source: "demo.opus")
        marks.marks = [.init(offsetSeconds: 30)]
        try marks.save(workDir: e.work, base: "demo")
        e.deps.voiceEmbeddings = voices([:])
        let r = await run(e)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "the recording stays")
        XCTAssertNotNil(RecordingBookmarks.load(workDir: e.work, base: "demo"))
        XCTAssertTrue(DayModeLedger.load(workDir: e.work).entries.isEmpty)
    }

    func testAKeptSessionIsNeverJudgedAgain() async throws {
        // First run: unsure, kept. Then the voices "change" (another diarisation, new samples): still kept.
        var e = try env()
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": v(3), "SPEAKER_01": [0, 0.45, 0.893, 0, 0, 0, 0, 0]])
        var r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        let session = try XCTUnwrap(DaySession.load(workDir: e.work, base: "demo"))
        XCTAssertEqual(session.kept, true)
        XCTAssertEqual(session.keptNote, DayModeVoiceCheck.keptNote(.scoreBetween))
        // "Process now" on the same recording: markers cleared, the pipeline runs again.
        try FileManager.default.removeItem(at: e.work.appendingPathComponent(".state"))
        try FileManager.default.removeItem(at: try XCTUnwrap(r.notePath))
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": v(3), "SPEAKER_01": v(4)])   // now clearly "absent"
        r = await run(e)
        XCTAssertEqual(r.status, .done, r.message)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertTrue(try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
            .contains(DayModeVoiceCheck.keptNote(.scoreBetween)), "the note keeps the line of the first decision")
    }

    func testASessionThatAlreadyHasANoteIsNotDeleted() async throws {
        var e = try env()
        try FileManager.default.createDirectory(at: e.notes, withIntermediateDirectories: true)
        try "# An earlier note\n".write(to: e.notes.appendingPathComponent("demo.md"), atomically: true, encoding: .utf8)
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": v(3), "SPEAKER_01": v(4)])
        let r = await run(e)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
    }

    func testChannelLabelsProtectTheSession() async throws {
        // Stereo labels on: everybody at the microphone is SPEAKER_00, so the voices are not judged for deletion.
        var e = try env()
        e.cfg.transcribe.channelSpeakers = true
        var words: [[String: Any]] = []
        for i in 0..<100 { words.append(["word": "w\(i)", "start": Double(i) * 0.4, "end": Double(i) * 0.4 + 0.3, "speaker": "SPEAKER_00"]) }
        let result: [String: Any] = ["segments": [["speaker": "SPEAKER_00", "start": 0.0, "end": 40.0,
                                                   "text": "A long stretch of talk.", "words": words]], "language": "en"]
        e.deps.transcribe = { _, _ in result }
        // Left loud in the first half, right loud in the second: both sides carry signal.
        let n = 40 * 100
        e.deps.stereoChannels = { _ in
            StereoChannels(left: (0..<n).map { $0 < n / 2 ? 0.2 : 0 }, right: (0..<n).map { $0 < n / 2 ? 0 : 0.2 }, sampleRate: 100)
        }
        e.deps.voiceEmbeddings = voices(["SPEAKER_00": v(3), "SPEAKER_01": v(4)])
        let r = await run(e)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
        XCTAssertEqual(r.status, .done, r.message)
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertTrue(note.contains(DayModeVoiceCheck.keptNote(.channelLabels)), note)
    }
}

private extension DayModeVoiceCheck {
    /// One sample per speaker, as most cases here need.
    static func verdict(ownerSamples: [[Float]], talkSeconds: [String: Double], single: [String: [Float]]) -> Verdict {
        verdict(ownerSamples: ownerSamples, talkSeconds: talkSeconds, embeddings: single.mapValues { [$0] })
    }
}

// MARK: - A day take cut into parts

extension DayModeTests {
    /// The later part "demo" of a cut take "whole", judged with the owner absent and deleting on.
    private func laterPart(takeSeconds: Double, marked: Bool = false, typed: Bool = false,
                           heard: [String: [Float]]? = nil, result: [String: Any]? = nil) async throws -> (ProcessResult, Env) {
        var e = try env(daySession: false, result: result)
        try DaySession(take: 1, dayStarted: t0).save(workDir: e.work, base: "whole")
        if marked {
            var marks = RecordingBookmarks(source: "whole.wav")
            marks.marks = [.init(offsetSeconds: 30)]
            try marks.save(workDir: e.work, base: "whole")
        }
        if typed { try ScratchpadNotes(people: "Anna Example").save(workDir: e.work, base: "whole") }
        try DaySessionParts.write(workDir: e.work, takeBase: "whole", partBases: ["demo"], starts: [t0],
                                  takeStarted: t0, takeSeconds: takeSeconds)
        e.deps.voiceEmbeddings = voices(heard ?? ["SPEAKER_00": v(3), "SPEAKER_01": v(4)])
        return (await run(e), e)
    }

    func testNoPartOfATakeTheOwnerTouchedIsDeleted() async throws {
        for (seconds, marked, typed) in [(1_500.0, true, false), (1_500, false, true), (95 * 60.0, false, false)] {
            let (r, e) = try await laterPart(takeSeconds: seconds, marked: marked, typed: typed)
            XCTAssertNil(r.dayModeDeleted, "\(seconds) \(marked) \(typed)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path), "\(seconds) \(marked) \(typed)")
            XCTAssertNotNil(DaySession.load(workDir: e.work, base: "whole")?.takeProtection, "the first part too")
        }
    }

    func testAProtectedPartWithTheOwnerInItIsAnOrdinaryNote() async throws {
        let (r, _) = try await laterPart(takeSeconds: 1_500, marked: true,
                                         heard: ["SPEAKER_00": v(3), "SPEAKER_01": v(1, tilt: 0.2)])
        XCTAssertEqual(r.status, .done, r.message)
        let note = try String(contentsOf: try XCTUnwrap(r.notePath), encoding: .utf8)
        XCTAssertFalse(note.contains("Day mode"), note)
    }

    func testAProtectedPartWithNoWordsIsSetAsideNotFailed() async throws {
        let (r, e) = try await laterPart(takeSeconds: 1_500, marked: true, heard: [:],
                                         result: ["segments": [[String: Any]](), "language": "en"])
        XCTAssertNotEqual(r.status, .failed, r.message)
        XCTAssertTrue(r.dayModeNoWords)
        XCTAssertNil(r.dayModeDeleted)
        XCTAssertTrue(FileManager.default.fileExists(atPath: e.input.path))
    }

    func testAPartOfAnUntouchedTakeIsStillJudged() async throws {
        let (r, e) = try await laterPart(takeSeconds: 1_500)
        XCTAssertNotNil(r.dayModeDeleted)
        XCTAssertFalse(FileManager.default.fileExists(atPath: e.input.path))
    }
}
