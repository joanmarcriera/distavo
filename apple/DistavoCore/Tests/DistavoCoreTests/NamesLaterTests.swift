import XCTest
@testable import DistavoCore

/// The pure half of the app-side work for "Ask me later" (#4020) and the participants question for dropped
/// files (#4012): the two options, the sidecar listing, the reminder schedule and the late-answer plan.
final class NamesLaterTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    var dir: URL!

    override func setUpWithError() throws {
        dir = TestTemp.root.appendingPathComponent("nameslater-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: The two options are inert until switched on

    func testAskLaterIsOffForOldConfigsAndFreshInstalls() throws {
        let old = try JSONDecoder().decode(RecordingOptions.self, from: Data(#"{"mic_auto_switch": true}"#.utf8))
        XCTAssertFalse(old.askLater)
        XCTAssertFalse(RecordingOptions().askLater)
        XCTAssertFalse(Config.recommendedForThisMac().recording.askLater)
        var on = RecordingOptions(); on.askLater = true
        let data = try JSONEncoder().encode(on)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""ask_later":true"#))
        XCTAssertTrue(try JSONDecoder().decode(RecordingOptions.self, from: data).askLater)
        XCTAssertFalse(try JSONDecoder().decode(RecordingOptions.self, from: Data(#"{"ask_later": "yes"}"#.utf8)).askLater)
    }

    func testDroppedFileQuestionIsOffForOldConfigsAndFreshInstalls() throws {
        let old = try JSONDecoder().decode(NotesConfig.self, from: Data(#"{"frontmatter": true}"#.utf8))
        XCTAssertFalse(old.askParticipantsForDroppedFiles)
        XCTAssertFalse(NotesConfig().askParticipantsForDroppedFiles)
        XCTAssertFalse(Config.recommendedForThisMac().notes.askParticipantsForDroppedFiles)
        var on = NotesConfig(); on.askParticipantsForDroppedFiles = true
        let data = try JSONEncoder().encode(on)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""ask_participants_for_dropped_files":true"#))
        XCTAssertTrue(try JSONDecoder().decode(NotesConfig.self, from: data).askParticipantsForDroppedFiles)
        XCTAssertFalse(try JSONDecoder().decode(
            NotesConfig.self, from: Data(#"{"ask_participants_for_dropped_files": 1}"#.utf8)).askParticipantsForDroppedFiles)
    }

    // MARK: Choices

    func testEveryChoiceInTheMenuStartsAnEntryThatRemindsWhenItSays() {
        // The pop-up's first row is what a bare press of the button gives; each choice schedules what its title says.
        let dues = AskLaterChoice.menu.map { AskLaterPolicy.start(base: "a", choice: $0, now: t0, meetingStart: t0).due }
        XCTAssertEqual(dues, [t0.addingTimeInterval(15 * 60), t0.addingTimeInterval(5 * 60),
                              t0.addingTimeInterval(3600), nil])
        for choice in AskLaterChoice.menu {
            let e = AskLaterPolicy.start(base: "a", choice: choice, now: t0)
            XCTAssertEqual(e.created, t0)
            XCTAssertEqual(e.afterNextCall, choice == .afterNextCall)
        }
    }

    // MARK: Sidecars follow a rename

    func testListingTakesTheBaseFromTheFileNameSoARenameIsFollowed() throws {
        try AskLaterPolicy.save(AskLaterPolicy.start(base: "Meeting_old", choice: .minutes(15), now: t0), workDir: dir)
        // `CalendarMatch.moveSidecars` renames `<oldBase>.*` by prefix; the JSON inside keeps the old base.
        try FileManager.default.moveItem(at: AskLaterPolicy.fileURL(workDir: dir, base: "Meeting_old"),
                                         to: AskLaterPolicy.fileURL(workDir: dir, base: "Weekly sync"))
        let all = AskLaterPolicy.loadAll(workDir: dir)
        XCTAssertEqual(all.map(\.base), ["Weekly sync"])
    }

    func testListingIgnoresOtherFilesAndBrokenOnes() throws {
        try AskLaterPolicy.save(AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0), workDir: dir)
        try Data("{}".utf8).write(to: dir.appendingPathComponent("b.speakers.json"))
        try Data("not json".utf8).write(to: dir.appendingPathComponent("c.ask-later.json"))
        XCTAssertEqual(AskLaterPolicy.loadAll(workDir: dir).map(\.base), ["a"])
        XCTAssertEqual(AskLaterPolicy.loadAll(workDir: dir.appendingPathComponent("nope")), [])
    }

    func testAnEntryWithoutTheNewFieldsStillDecodes() throws {
        let json = #"{"base":"x","due":"2027-01-15T08:00:00Z","reminded":1,"afterNextCall":false}"#
        try Data(json.utf8).write(to: AskLaterPolicy.fileURL(workDir: dir, base: "x"))
        let e = try XCTUnwrap(AskLaterPolicy.load(workDir: dir, base: "x"))
        XCTAssertNil(e.meetingStart)
        XCTAssertEqual(e.reminded, 1)
    }

    // MARK: Schedule

    func testNextWakeIsTheEarliestDueAndNilWhenNothingIsTimed() {
        let a = AskLaterPolicy.start(base: "a", choice: .minutes(60), now: t0)
        let b = AskLaterPolicy.start(base: "b", choice: .minutes(5), now: t0)
        let c = AskLaterPolicy.start(base: "c", choice: .afterNextCall, now: t0)
        XCTAssertEqual(AskLaterPolicy.nextWake([a, b, c], now: t0), t0.addingTimeInterval(300))
        // Waiting for a call: the timer wakes once, when the wait is long enough to become a timed reminder.
        XCTAssertEqual(AskLaterPolicy.nextWake([c], now: t0), t0.addingTimeInterval(AskLaterPolicy.nextCallPatience + 1))
        XCTAssertNil(AskLaterPolicy.nextWake([], now: t0), "nothing pending: no timer at all")
        // An entry whose reminders are used up needs no timer either.
        var spent = AskLaterPolicy.start(base: "d", choice: .minutes(5), now: t0)
        spent = AskLaterPolicy.reminded(AskLaterPolicy.reminded(spent, now: t0), now: t0)
        XCTAssertNil(AskLaterPolicy.nextWake([spent], now: t0))
    }

    func testAPastDueEntryWakesNow() {
        let a = AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)
        XCTAssertEqual(AskLaterPolicy.nextWake([a], now: t0.addingTimeInterval(3600)), t0.addingTimeInterval(3600))
    }

    func testNothingIsDueWhileTheOwnerIsBusyAndNothingIsCountedThen() {
        let a = AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)
        let later = t0.addingTimeInterval(600)
        XCTAssertEqual(AskLaterPolicy.dueNow([a], now: later, ownerBusy: true), [])
        XCTAssertEqual(AskLaterPolicy.dueNow([a], now: later, ownerBusy: false), ["a"])
        XCTAssertEqual(AskLaterPolicy.dueNow([a], now: t0.addingTimeInterval(60), ownerBusy: false), [])
    }

    func testOnlyEntriesWaitingForACallBecomeDueWhenOneEnds() {
        let timed = AskLaterPolicy.start(base: "t", choice: .minutes(60), now: t0)
        let call = AskLaterPolicy.start(base: "c", choice: .afterNextCall, now: t0)
        let out = AskLaterPolicy.nextCallEnded([timed, call], now: t0.addingTimeInterval(100))
        XCTAssertEqual(out.first { $0.base == "t" }, timed)
        XCTAssertEqual(out.first { $0.base == "c" }?.due, t0.addingTimeInterval(100))
    }

    func spentEntry(_ base: String, meeting: TimeInterval) -> AskLaterEntry {
        var e = AskLaterPolicy.start(base: base, choice: .minutes(5), now: t0, meetingStart: t0.addingTimeInterval(meeting))
        e = AskLaterPolicy.reminded(AskLaterPolicy.reminded(e, now: t0), now: t0)
        return e
    }

    func testSpentEntriesAreListedOldestMeetingFirstForTheMenu() {
        let live = AskLaterPolicy.start(base: "live", choice: .minutes(5), now: t0)
        let spent = AskLaterPolicy.spent([spentEntry("new", meeting: 600), live, spentEntry("old", meeting: -600)], now: t0)
        XCTAssertEqual(spent.map(\.base), ["old", "new"], "the menu item opens the oldest first; a live entry is not listed")
        XCTAssertEqual(AskLaterPolicy.menuTitle(count: 1), "1 meeting needs names…")
        XCTAssertEqual(AskLaterPolicy.menuTitle(count: 3), "3 meetings need names…")
    }

    // MARK: Reminder lifecycle (what the app's one-shot timer does on each wake)

    func testTheWholeReminderLifecycle() {
        var entries = [AskLaterPolicy.start(base: "a", choice: .minutes(15), now: t0, meetingStart: t0)]
        func tick(_ at: TimeInterval, busy: Bool = false, canPresent: Bool = true) -> AskLaterPolicy.Tick {
            let r = AskLaterPolicy.tick(entries, now: t0.addingTimeInterval(at), ownerBusy: busy, canPresent: canPresent)
            for u in r.updated { entries = entries.map { $0.base == u.base ? u : $0 } }
            return r
        }
        XCTAssertEqual(tick(14 * 60).remind, [], "not due yet")
        // Due, but the owner is in a call: postponed, nothing counted, the timer looks again in 30 s.
        XCTAssertEqual(tick(15 * 60, busy: true).remind, [])
        XCTAssertEqual(entries[0].reminded, 0)
        XCTAssertEqual(AskLaterPolicy.retryDelay(ownerBusy: true, canPresent: true), 30)
        // Notifications are off: it could not be presented, so it is not counted and not lost.
        XCTAssertEqual(tick(16 * 60, canPresent: false).remind, [])
        XCTAssertEqual(entries[0].reminded, 0)
        XCTAssertEqual(AskLaterPolicy.retryDelay(ownerBusy: false, canPresent: false), 600)
        // First reminder, counted; the repeat comes 30 minutes later.
        XCTAssertEqual(tick(17 * 60).remind, ["a"])
        XCTAssertEqual(entries[0].reminded, 1)
        XCTAssertEqual(tick(18 * 60).remind, [], "not twice in a row")
        XCTAssertEqual(tick(17 * 60 + AskLaterPolicy.repeatInterval).remind, ["a"])
        // Spent: kept (not deleted), listed for the menu, and the timer has nothing to wake for.
        XCTAssertEqual(entries[0].reminded, 2)
        let late = t0.addingTimeInterval(86_400)
        XCTAssertEqual(AskLaterPolicy.spent(entries, now: late).map(\.base), ["a"])
        XCTAssertNil(AskLaterPolicy.nextWake(entries, now: late))
        XCTAssertEqual(AskLaterPolicy.tick(entries, now: late, ownerBusy: false, canPresent: true).remind, [])
    }

    func testAnEntryLongOverdueAtLaunchIsRemindedOnceAndNotLost() {
        let entries = [AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)]
        let launch = t0.addingTimeInterval(3 * 86_400)
        XCTAssertEqual(AskLaterPolicy.nextWake(entries, now: launch), launch, "wakes now")
        let r = AskLaterPolicy.tick(entries, now: launch, ownerBusy: false, canPresent: true)
        XCTAssertEqual(r.remind, ["a"])
        XCTAssertEqual(r.updated.first?.reminded, 1)
    }

    func testAtLaunchAMissingRecordingIsDroppedAndAnOldNextCallBecomesTimed() {
        let gone = AskLaterPolicy.start(base: "gone", choice: .minutes(5), now: t0)
        let waiting = AskLaterPolicy.start(base: "waiting", choice: .afterNextCall, now: t0)
        let fresh = AskLaterPolicy.start(base: "fresh", choice: .afterNextCall, now: t0.addingTimeInterval(80_000))
        let now = t0.addingTimeInterval(90_000)   // 25 h after `waiting`, 2.8 h after `fresh`
        let out = AskLaterPolicy.launchCleanup([gone, waiting, fresh], now: now,
                                               recordingBases: ["waiting", "fresh", "other recording"])
        XCTAssertEqual(out.remove, ["gone"])
        XCTAssertEqual(out.save.map(\.base), ["waiting"])
        XCTAssertEqual(out.save.first?.due, now)
    }

    func testAnEmptyOrUnreadableRecordingsListingRemovesNothing() {
        let a = AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)
        // An unmounted volume, a sync folder not materialised yet: the listing proves nothing about the entry.
        XCTAssertEqual(AskLaterPolicy.launchCleanup([a], now: t0, recordingBases: nil).remove, [])
        XCTAssertEqual(AskLaterPolicy.launchCleanup([a], now: t0, recordingBases: []).remove, [])
        XCTAssertEqual(AskLaterPolicy.launchCleanup([a], now: t0, recordingBases: ["b"]).remove, ["a"])
    }

    func testAnOldNextCallIsTimedOnTheWakeAndRemindedThen() {
        let waiting = AskLaterPolicy.start(base: "w", choice: .afterNextCall, now: t0)
        let later = t0.addingTimeInterval(AskLaterPolicy.nextCallPatience + 60)
        let r = AskLaterPolicy.tick([waiting], now: later, ownerBusy: false, canPresent: true)
        XCTAssertEqual(r.remind, ["w"])
        XCTAssertEqual(r.updated.first?.reminded, 1)
        // Before that it is left alone.
        let early = AskLaterPolicy.tick([waiting], now: t0.addingTimeInterval(3600), ownerBusy: false, canPresent: true)
        XCTAssertEqual(early, AskLaterPolicy.Tick(updated: [], remind: []))
    }

    func testAReminderCountedInMemoryAfterASaveFailureIsNotPostedAgainAtOnce() {
        let disk = [AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)]
        let now = t0.addingTimeInterval(600)
        let first = AskLaterPolicy.tick(disk, now: now, ownerBusy: false, canPresent: true)
        XCTAssertEqual(first.remind, ["a"])
        // The save failed: the counted entry is kept in memory and wins over the stale one on disk.
        let memory = ["a": first.updated[0]]
        let seen = AskLaterPolicy.applying(memory: memory, to: disk)
        XCTAssertEqual(seen[0].reminded, 1)
        XCTAssertEqual(AskLaterPolicy.tick(seen, now: now.addingTimeInterval(1), ownerBusy: false, canPresent: true).remind, [])
        XCTAssertEqual(AskLaterPolicy.minimumWakeGap, 30)
    }

    func testALateAnswerThatCouldNotRunIsRetriedThenReported() {
        XCTAssertEqual(RegenerateRetry.next(skipped: false, attempt: 1), .done)
        XCTAssertEqual(RegenerateRetry.next(skipped: true, attempt: 1), .retry(after: 30))
        XCTAssertEqual(RegenerateRetry.next(skipped: true, attempt: RegenerateRetry.maxAttempts - 1), .retry(after: 30))
        XCTAssertEqual(RegenerateRetry.next(skipped: true, attempt: RegenerateRetry.maxAttempts), .giveUp)
        XCTAssertTrue(RegenerateRetry.giveUpNotice.body.contains("Regenerate the note"))
    }

    // MARK: A named owner ("Marc (Marc, me): role")

    let marcLine = "Marc (Marc, me): Lead engineer. Other participants: Anna, Pere"

    func testTheRoleIsFoundForTheDefaultAndForANamedOwner() {
        XCTAssertEqual(SpeakerSuggestions.role(in: "The note owner (me): candidate. Other participants: Anna"), "candidate")
        XCTAssertEqual(SpeakerSuggestions.role(in: marcLine), "Lead engineer")
        XCTAssertEqual(SpeakerSuggestions.others(in: marcLine), "Anna, Pere")
        XCTAssertNil(SpeakerSuggestions.role(in: "Other participants: Anna (me too)"))
    }

    func testTheOrdinarySheetRecallsTheLastRoleOfANamedOwner() {
        let s = SpeakerSuggestions.make(history: [SpeakerHints(participants: marcLine)], calendarOthers: "")
        XCTAssertEqual(s.role, "Lead engineer")
        XCTAssertEqual(s.roleOrigin, .lastUsed)
    }

    func testALateSaveOfTheTermsAloneKeepsANamedOwnersLine() {
        let saved = SpeakerHints(count: nil, participants: marcLine, terms: nil)
        // The form opens with what the line holds ...
        let role = SpeakerSuggestions.role(in: saved.participants) ?? ""
        let others = SpeakerSuggestions.others(in: saved.participants)
        // ... the owner edits only the terms: nothing in the participants fields changed.
        XCTAssertFalse(LateAnswer.participantsEdited(openedRole: role, openedOthers: others, openedInPerson: false,
                                                     role: role, others: others, inPerson: false))
        let answer = SpeakerHints(count: nil, participants: nil, terms: ["Entra ID"])   // nil: the line is not rebuilt
        let merged = LateAnswer.merged(existing: saved, answer: answer)
        XCTAssertEqual(merged.participants, marcLine)
        XCTAssertEqual(merged.terms, ["Entra ID"])
        // Adding a person IS an edit.
        XCTAssertTrue(LateAnswer.participantsEdited(openedRole: role, openedOthers: others, openedInPerson: false,
                                                    role: role, others: others + ", Joan", inPerson: false))
        XCTAssertTrue(LateAnswer.participantsEdited(openedRole: role, openedOthers: others, openedInPerson: false,
                                                    role: role, others: others, inPerson: true))
        // Whitespace is not an edit.
        XCTAssertFalse(LateAnswer.participantsEdited(openedRole: role, openedOthers: others, openedInPerson: false,
                                                     role: " \(role) ", others: others + " ", inPerson: false))
    }

    func testOnlyACallSomebodyEndedArmsTheNextCall() {
        typealias K = AskLaterPolicy.StopKind
        XCTAssertEqual([K.manual, .callEnded, .silence, .durationCap, .quitting, .daySession].map(AskLaterPolicy.countsAsNextCall),
                       [true, true, false, false, false, false])
    }

    func testReminderTextNamesTheMeetingTime() {
        let tz = TimeZone(identifier: "Europe/London")!
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 14, minute: 30))!
        var e = AskLaterPolicy.start(base: "a", choice: .minutes(5), now: t0)
        e.meetingStart = start
        XCTAssertEqual(AskLaterPolicy.reminderText(e, timeZone: tz).title, "Who was in your 14:30 meeting?")
        e.meetingStart = nil
        XCTAssertEqual(AskLaterPolicy.reminderText(e, timeZone: tz).title, "Who was in your recent meeting?")
    }

    // MARK: The late answer

    func hints(_ participants: String?, terms: [String]? = nil, count: Int? = nil) -> SpeakerHints {
        SpeakerHints(count: count, participants: participants, terms: terms)
    }

    let anna = "Other participants: Anna"

    func plan(_ b: SpeakerHints?, _ a: SpeakerHints?, lb: LanguageOverride? = nil, la: LanguageOverride? = nil,
              note: Bool = true, started: Date? = nil) -> LateAnswer.Plan {
        LateAnswer.plan(before: b, after: a, languageBefore: lb, languageAfter: la, noteExists: note,
                        processingStartedAt: started, answeredAt: t0)
    }

    func testAnAnswerThatChangesNothingDoesNothing() {
        XCTAssertEqual(plan(nil, nil), .nothing)
        XCTAssertEqual(plan(hints(anna), hints(anna)), .nothing)
        // A count or a spoken language alone cannot be applied without transcribing again.
        XCTAssertEqual(plan(nil, hints(nil, count: 3)), .nothing)
        XCTAssertEqual(plan(nil, nil, lb: nil, la: LanguageOverride(code: "ca")), .nothing)
    }

    func testANoteThatExistsIsRegeneratedForNewPeopleTermsNoteLanguageOrTemplate() {
        XCTAssertEqual(plan(nil, hints(anna)), .regenerate)
        XCTAssertEqual(plan(hints(anna), hints("Other participants: Anna, Pere")), .regenerate)
        XCTAssertEqual(plan(nil, hints(nil, terms: ["Entra ID"])), .regenerate)
        // The form shows the note language and the template, and Pipeline.regenerate reads them.
        XCTAssertEqual(plan(hints(anna), hints(anna), la: LanguageOverride(noteLanguage: "ca")), .regenerate)
        XCTAssertEqual(plan(hints(anna), hints(anna), lb: LanguageOverride(template: "auto"),
                            la: LanguageOverride(template: "sales_call")), .regenerate)
        XCTAssertEqual(plan(hints(anna), hints(anna), lb: LanguageOverride(noteLanguage: "ca"),
                            la: LanguageOverride(noteLanguage: "ca")), .nothing)
    }

    func testARecordingThatHasNotStartedUsesTheSavedAnswer() {
        XCTAssertEqual(plan(nil, hints(anna), note: false, started: nil), .saveOnly,
                       "a scan busy with another file is not this recording processing")
    }

    func testARecordingThatStartedAfterTheAnswerReadItAndIsNotRegenerated() {
        XCTAssertEqual(plan(nil, hints(anna), note: false, started: t0.addingTimeInterval(5)), .saveOnly)
    }

    func testARecordingProcessedBeforeTheAnswerIsRegeneratedWhenItsNoteAppears() {
        // The pipeline reads the sheet once, just after it starts: an answer saved later can be missed.
        XCTAssertEqual(plan(nil, hints(anna), note: false, started: t0.addingTimeInterval(-60)), .regenerateWhenNoteExists)
    }

    func testTheMarkerOfAProcessingRecordingHasATime() throws {
        let notes = dir.appendingPathComponent("notes")
        let store = try DistavoState.Store(stateDir: dir.appendingPathComponent(".state"), notesDir: notes)
        XCTAssertNil(store.processingStartedAt("a"))
        store.markProcessing("a")
        let started = try XCTUnwrap(store.processingStartedAt("a"))
        XCTAssertLessThan(abs(started.timeIntervalSinceNow), 60)
    }

    // MARK: A late Save merges, it never replaces

    func testALateSaveKeepsWhatTheFormDoesNotShow() {
        let saved = SpeakerHints(count: 3, participants: "Other participants: Anna", terms: ["Entra ID"], capture: "in_person")
        let answer = SpeakerHints(count: nil, participants: "Other participants: Anna, Pere", terms: nil, capture: nil)
        let m = LateAnswer.merged(existing: saved, answer: answer)
        XCTAssertEqual(m.participants, "Other participants: Anna, Pere")
        XCTAssertEqual(m.count, 3)
        XCTAssertEqual(m.terms, ["Entra ID"])
        XCTAssertEqual(m.capture, "in_person")
        XCTAssertEqual(LateAnswer.merged(existing: nil, answer: answer), answer)
        // A blank field means "leave it", not "erase it".
        XCTAssertEqual(LateAnswer.merged(existing: saved, answer: SpeakerHints()).participants, "Other participants: Anna")
    }

    func testALateSaveKeepsAnEarlierSpokenLanguageAndTemplate() {
        let saved = LanguageOverride(code: "ca", noteLanguage: "en", template: "sales_call")
        let m = LateAnswer.merged(existing: saved, answer: LanguageOverride(code: "", noteLanguage: "ca", template: nil))
        XCTAssertEqual(m, LanguageOverride(code: "ca", noteLanguage: "ca", template: "sales_call"))
    }

    // MARK: Recorder take or dropped file

    func testTheRecordersOwnNameAndItsSidecarsMarkARecorderTake() throws {
        let rec = URL(fileURLWithPath: "/r/Meeting 2026-12-05 14.30.00.wav")
        XCTAssertTrue(DroppedFileSheet.isRecorderTake(url: rec, workDir: dir, base: "Meeting 2026-12-05 14.30.00"))
        let dropped = URL(fileURLWithPath: "/r/interview.m4a")
        XCTAssertFalse(DroppedFileSheet.isRecorderTake(url: dropped, workDir: dir, base: "interview"))
        // A calendar-renamed take no longer has the recorder's name, and neither does the second half of a split;
        // without a sidecar the name alone cannot say so: that is why the recorder marks every take it saves
        // (`markRecorderTake`, tested below) instead of relying on this check.
        let renamed = URL(fileURLWithPath: "/r/Weekly sync.wav")
        XCTAssertFalse(DroppedFileSheet.isRecorderTake(url: renamed, workDir: dir, base: "Weekly sync"))
        for suffix in ["bookmarks", "scratchpad", "day", "ask-later"] {
            let base = "Weekly sync \(suffix)"
            try Data("{}".utf8).write(to: dir.appendingPathComponent("\(base).\(suffix).json"))
            XCTAssertTrue(DroppedFileSheet.isRecorderTake(url: URL(fileURLWithPath: "/r/\(base).wav"), workDir: dir, base: base), suffix)
        }
    }

    func testAMarkedBaseIsNotOfferedAgain() throws {
        let url = URL(fileURLWithPath: "/r/x.m4a")
        XCTAssertEqual(DroppedFileSheet.decide(workDir: dir, base: "x", source: url, isLiveCapture: false), .offer)
        DroppedFileSheet.markOffered(workDir: dir, base: "x")
        XCTAssertEqual(DroppedFileSheet.decide(workDir: dir, base: "x", source: url, isLiveCapture: false), .skip(.alreadyOffered))
    }

    // MARK: Batches

    func offer(_ name: String = "call.m4a", enabled: Bool = true, canPresent: Bool = true, pending: Int = 1,
               session: Bool = false) -> DroppedFileSheet.OfferPlan {
        DroppedFileSheet.offerPlan(enabled: enabled, canPresent: canPresent, url: URL(fileURLWithPath: "/r/\(name)"),
                                   workDir: dir, base: (name as NSString).deletingPathExtension, pendingCount: pending,
                                   offeredThisSession: session)
    }

    func testADroppedFileIsOfferedOnceAndNeverInABigBatch() throws {
        XCTAssertEqual(offer(), .offer)
        XCTAssertEqual(offer(enabled: false), .ignore)
        XCTAssertEqual(offer(canPresent: false), .ignore, "notifications are off: not lost, asked when they are on")
        XCTAssertEqual(offer(session: true), .ignore)
        XCTAssertEqual(offer("Meeting 2026-12-05 14.30.00.wav"), .ignore, "the recorder's own take")
        // More than three at once: nobody is asked, and each is marked so a later pass does not ask about old imports.
        XCTAssertEqual(offer(pending: 4), .markOnly)
        XCTAssertEqual(offer(pending: 3), .offer)
        DroppedFileSheet.markOffered(workDir: dir, base: "call")
        XCTAssertEqual(offer(pending: 1), .ignore)
    }

    func testEveryTakeTheRecorderSavesIsMarkedWhateverItIsNamed() {
        for base in ["Weekly sync", "Weekly sync 2"] {   // a calendar title, a second half
            XCTAssertTrue(DroppedFileSheet.markRecorderTake(workDir: dir, base: base, enabled: true))
            XCTAssertEqual(offer("\(base).wav"), .ignore, base)
        }
        // With the option off nothing is written: the stop path stays exactly as it was.
        XCTAssertFalse(DroppedFileSheet.markRecorderTake(workDir: dir, base: "Other", enabled: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Other.sheet-offered.json").path))
    }

    func testTheNameShownInANotificationCarriesNoControlOrBidiCharacters() {
        let evil = "call\u{202E}gpj.m4a\u{0007}\n\u{200B}"
        let shown = DroppedFileSheet.displayName(evil)
        XCTAssertEqual(shown, "callgpj.m4a")
        XCTAssertEqual(DroppedFileSheet.notificationText(fileName: evil).title, "Who is in callgpj.m4a?")
        XCTAssertEqual(DroppedFileSheet.displayName(String(repeating: "a", count: 200)).count, 80)
        XCTAssertEqual(DroppedFileSheet.displayName("\u{202E}"), "this file")
    }
}
