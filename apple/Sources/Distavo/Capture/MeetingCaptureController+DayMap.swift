import AppKit
import Foundation
import DistavoCore

// The day map at Stop, recorder side (docs/superpowers/specs/2026-12-09-day-map-design.md, section 2 and
// amendment A). `DayMap` (DistavoCore) proposes the cuts, `DayMapStop` decides whether to offer them and words the
// window, `DayMapCut` writes the files. This file is the glue in the stop path: it holds the take back as a
// `.part` while the window is open, and on "Cut and Save" runs the one-pass writer and hands every part to the
// recorder's ordinary finalise. The window itself is owned by the watcher (`WatcherController+DayMap.swift`), so
// it outlives this stop path.
//
// With `recording.day_map` off NOTHING here runs: `dayMapOffer` returns nil before it reads a level, so the stop
// path, the calendar step, the log and the sidecars are exactly what they were.
//
// What happens to the take, in order:
//  1. `stop()` asks `dayMapOffer`; a map there means `deferFinalize` (the take stays a `.part`) and
//     "Was this two meetings?" is not asked (the map replaces it).
//  2. `finishStop` hands over to `offerDayMap` BEFORE the calendar step: a day is not one event, so the take is
//     not renamed to one. The match found while the recorder stopped is kept and applied only if the owner saves
//     the take as one (`saveDayMapAsOne`), also after a failed cut.
//  3. The window is NON-modal (a modal alert stops the one-second tick of a recording started meanwhile). The
//     take waits as a `.part` until: the owner answers; ten minutes pass without one (`DayMapStop.unansweredSeconds`);
//     the owner closes the window; or a new recording starts (`resolveDayMapForNewRecording`, from
//     `start()`). The last two and the timeout save the take as one WITHOUT the speakers question
//     (`.saveAsOneQuietly`): a modal question would stall the tick of the recording that is starting, and nobody is
//     there to answer after ten minutes. Only the owner's own "Save as One Recording" asks the ordinary question.
//  4. Cut and Save: free space first (`SplitPlan.hasRoomToCut`, one notice and saved as one when there is no room),
//     a free recorder file name for every output (a second later when the take's own `.part` holds the name: the
//     first output starts where the take starts), the `.daymap.json` record of every output BEFORE the long copy
//     (deleted again on any error), `DayMapCut.write` off the main actor, then the sidecars: typed notes and key
//     moments routed to the part their time falls in, the day log's `.daylog.json` and `.language.json`
//     (template `day_log`), the recorder-take marks and the typed people (kept for the first CONVERSATION).
//     Only after the sidecars were tried is each part finalised (a sidecar that cannot be written is logged and
//     the part is published anyway: the audio matters more than its template or its notes) (`finalizeHalf`: balance, trim, rename to its
//     `.wav` name, which the scanner can see at once). `finalizeDeferred` is never called on this path: the take's
//     `.part` is gone, and it would report a failed finalise. The recorder's own bookkeeping of the held take is
//     harmless; the recorder object is dropped with this call.
//  5. No speakers question for any part (amendment A): the window's "Who was there?" field is the way, through
//     the late-answer path. No language detection runs either (it belongs to the question's language row).
//  6. Quit while the window is open: nothing is cut, the take stays a `.part`, start-up recovery saves it as
//     one and restores the people typed in Quick Notes. Quit during the cut: `cancelDayMapCutForQuit` makes the
//     copy stop at its next chunk, the hidden temporary files are ignored by recovery and the take stays whole;
//     the records saved before the copy are left (the Day Map menu only lists records whose recording exists).
//     A quit between the first rename and the removal of the take leaves the take AND its parts (the audio twice:
//     `DayMapCut`'s header).

/// The decision the window (or the controller itself) took for a held-back take.
enum DayMapDecision: Equatable {
    /// The owner's own answer (the button): the ordinary speakers question follows.
    case saveAsOne
    /// Nobody answered, or a new recording started: saved as one with no question.
    case saveAsOneQuietly
    /// The owner's map, possibly corrected (re-labelled, merged).
    case cutAndSave(DayMap.Map)
}

/// What the window shows at stage 1.
struct DayMapProposal {
    var map: DayMap.Map
    /// When the take began on the clock.
    var takeStart: Date
}

/// The window's side, implemented by the watcher. All calls are on the main actor.
@MainActor
protocol DayMapPresenting: AnyObject {
    /// Show the proposal. `decide` must be called exactly once with the owner's choice (a repeat is ignored).
    func presentDayMapProposal(_ proposal: DayMapProposal, decide: @escaping @MainActor (DayMapDecision) -> Void)
    /// The controller answered the proposal itself (a new recording started): close the window.
    func dayMapProposalResolvedByRecorder()
    /// The cut began: the window shows that it is working.
    func dayMapCutBegan()
    /// The cut ended: the day with its parts, or nil when nothing was cut (saved as one).
    func dayMapCutEnded(_ day: DayMapStop.Day?)
}

/// What the capture controller keeps for the day map (an extension cannot store; one instance per controller).
@MainActor
final class DayMapHold {
    /// The long copy of "Cut and Save" is running: no new recording until every part is handed over.
    var cutting = false
    weak var presenter: DayMapPresenting?
    /// Non-nil while a proposal is open: answers it from this side.
    var answer: (@MainActor (DayMapDecision) -> Void)?
    /// Set to stop a cut that is copying (Quit).
    var cutFlag: CompactionFlag?
    var isOpen: Bool { answer != nil }
}

/// Everything `finishStop` knew, kept while the window is open.
@available(macOS 14.4, *)
private struct DayMapStopContext {
    let recorder: MeetingRecorder
    let outcome: MeetingRecorder.Outcome
    let config: Config
    let ask: Bool
    let recStart: Date
    let calendarMatch: CalendarMatch?
    let typedPeople: String
}

/// The free space was short (carried as an error out of the writer's task so the failure path can say how much).
private struct DayMapNoRoom: Error {
    var neededMB: Int
    var freeMB: Int
}

extension MeetingCaptureController {

    /// The day map's window is open: a Names-Later reminder waits (it would open a modal form over it). Does NOT
    /// count for `ownerBusy`: the scheduler's automatic start and a new recording must never wait for this window.
    var dayMapPanelOpen: Bool { dayMapHold.isOpen }

    /// Whether a Names-Later form or reminder must wait: a recording, a question, or the day map's window.
    var namesFormsHeld: Bool { ownerBusy || dayMapPanelOpen }

    // MARK: At Stop

    /// The map to offer for the take that is stopping, nil when there is none. Called before the recorder stops
    /// (`twoMeetings` is reset by the next start). Reads no level at all with the option off or for a stop nobody
    /// ended.
    func dayMapOffer(config: Config, stop: AskLaterPolicy.StopKind, hasMarksPlan: Bool) -> DayMap.Map? {
        guard config.recording.dayMap, AskLaterPolicy.countsAsNextCall(stop), !hasMarksPlan else { return nil }
        let map = DayMap.map(samples: twoMeetings.samples)
        guard DayMapStop.offers(dayMapOn: true, stop: stop, hasMarksPlan: hasMarksPlan, map: map) else { return nil }
        return map
    }

    /// The recorder stopped and the map is worth showing: hold the take and ask. No calendar match is applied.
    @available(macOS 14.4, *)
    func offerDayMap(_ map: DayMap.Map, recorder: MeetingRecorder, outcome: MeetingRecorder.Outcome, config: Config,
                     ask: Bool, recStart: Date, calendarMatch: CalendarMatch?, typedPeople: String) {
        let context = DayMapStopContext(recorder: recorder, outcome: outcome, config: config, ask: ask,
                                        recStart: recStart, calendarMatch: calendarMatch, typedPeople: typedPeople)
        guard let presenter = dayMapHold.presenter else {   // nobody to show it: saved as it always was
            saveDayMapAsOne(context, ask: ask)
            return
        }
        var answered = false
        let decide: @MainActor (DayMapDecision) -> Void = { [weak self] decision in
            guard let self, !answered else { return }
            answered = true
            self.dayMapHold.answer = nil
            switch decision {
            case .saveAsOne: self.saveDayMapAsOne(context, ask: context.ask)
            case .saveAsOneQuietly: self.saveDayMapAsOne(context, ask: false)
            case .cutAndSave(let chosen): self.cutDayMap(context, map: chosen)
            }
        }
        dayMapHold.answer = { [weak presenter] decision in
            presenter?.dayMapProposalResolvedByRecorder()
            decide(decision)
        }
        presenter.presentDayMapProposal(DayMapProposal(map: map, takeStart: recStart), decide: decide)
    }

    /// A new recording is starting (`start()`): an open day-map window cannot wait for the owner.
    func resolveDayMapForNewRecording() {
        guard let answer = dayMapHold.answer else { return }
        log("Day map: a new recording started, the earlier one is saved as one")
        answer(.saveAsOneQuietly)
    }

    /// Quit: a cut that is copying stops at its next chunk (the take stays whole).
    func cancelDayMapCutForQuit() { dayMapHold.cutFlag?.set() }

    // MARK: Save as one

    /// The take saved as one recording, exactly as the no-split path does it, with the calendar match applied now.
    @available(macOS 14.4, *)
    private func saveDayMapAsOne(_ c: DayMapStopContext, ask: Bool) {
        var savedURL = c.outcome.url
        if let match = c.calendarMatch {
            savedURL = CalendarRecordingStep.apply(match, recording: c.outcome.url, start: c.recStart, config: c.config,
                                                   recordingsDir: folderProvider(), log: log)
        }
        finishSaved(recorder: c.recorder, outcome: c.outcome, savedURL: savedURL, config: c.config,
                    silenceMinutes: nil, capHours: nil, ask: ask, calendarMatch: c.calendarMatch,
                    heldForCalendar: true, typedPeople: c.typedPeople, recStart: c.recStart)
    }

    // MARK: Cut and save

    @available(macOS 14.4, *)
    private func cutDayMap(_ c: DayMapStopContext, map: DayMap.Map) {
        let outputs = map.outputs
        guard DayMapStop.canCut(map) else {
            finishFailedDayMapCut(c, map: map, reason: "nothing to cut", noRoom: false)
            return
        }
        // A free recorder file name at each output's own start (a second later if that one is taken: for the output
        // that starts with the take, the take's own `.part` holds the name; never one another output takes).
        let fm = FileManager.default
        let recordingsDir = folderProvider()
        let folder = c.outcome.url.deletingLastPathComponent()
        var taken = Set<String>()
        var finals: [URL] = []
        for start in DayMapStop.starts(takeStart: c.recStart, outputs: outputs) {
            let free = (0..<5).lazy
                .map { folder.appendingPathComponent(MeetingRecorder.fileName(for: start.addingTimeInterval(Double($0)))) }
                .first { !fm.fileExists(atPath: $0.path) && !fm.fileExists(atPath: $0.appendingPathExtension("part").path)
                    && !taken.contains($0.lastPathComponent) }
            guard let free else { break }
            taken.insert(free.lastPathComponent)
            finals.append(free)
        }
        guard finals.count == outputs.count else {
            finishFailedDayMapCut(c, map: map, reason: "no free file name for a part", noRoom: false)
            return
        }

        let workDir = Config.resolvePath(c.config.workDir)
        let part = c.outcome.url.appendingPathExtension("part")
        let destinations = finals.map { $0.appendingPathExtension("part") }
        let bases = finals.map { DistavoState.baseFor(recordingsDir: recordingsDir, path: $0) }
        let records = DayMapCut.records(take: c.outcome.url.lastPathComponent, takeStart: c.recStart, outputs: outputs,
                                        bases: bases, unattended: false)
        let flag = CompactionFlag()
        dayMapHold.cutFlag = flag
        // No new recording until every part is handed over (the same guard as the speakers window): `start()` says
        // "Still saving the last recording".
        // Its own flag, not `stopQuestionOpen`: that one is cleared by any other stop that finishes meanwhile.
        dayMapHold.cutting = true
        dayMapHold.presenter?.dayMapCutBegan()
        let duration = map.duration
        Task { @MainActor [weak self] in
            // Off the main actor: the copy takes minutes for a day. Records first, deleted again on any failure.
            let result = await Task.detached(priority: .userInitiated) { () -> Result<DayMapCut.Written, Error> in
                let bytes = Int64(DistavoState.fileSize(part) ?? 0)
                let free = RecordingStorage.freeBytes(at: folder)
                guard SplitPlan.hasRoomToCut(partBytes: bytes, freeBytes: free) else {
                    return .failure(DayMapNoRoom(neededMB: Int(SplitPlan.roomNeeded(partBytes: bytes) / 1_000_000),
                                                 freeMB: Int((free ?? 0) / 1_000_000)))
                }
                do { try DayMapCut.saveRecords(records, workDir: workDir, bases: bases) }
                catch { return .failure(error) }
                do {
                    return .success(try DayMapCut.write(part: part, outputs: outputs, destinations: destinations,
                                                        tickDuration: duration, cancelled: { flag.isSet }))
                } catch {
                    for base in bases { DayMapRecord.delete(workDir: workDir, base: base) }
                    return .failure(error)
                }
            }.value
            guard let self else { return }   // the take is still a `.part` (or its parts exist): recovered at the next launch
            self.dayMapHold.cutFlag = nil
            self.dayMapHold.cutting = false
            switch result {
            case .success(let written):
                self.finishDayMapCut(c, map: map, outputs: outputs, urls: finals, bases: bases, written: written, records: records)
            case .failure(let error):
                if let noRoom = error as? DayMapNoRoom {
                    self.finishFailedDayMapCut(c, map: map, reason: "no room: \(noRoom.neededMB) MB needed, \(noRoom.freeMB) MB free", noRoom: true)
                } else {
                    self.finishFailedDayMapCut(c, map: map, reason: DayMapStop.failureReason(error), noRoom: false)
                }
            }
        }
    }

    /// Nothing was cut: one numbers-only line, one notification, and the take is saved as one (calendar match applied).
    @available(macOS 14.4, *)
    private func finishFailedDayMapCut(_ c: DayMapStopContext, map: DayMap.Map, reason: String, noRoom: Bool) {
        log(DayMapStop.failureLine(duration: map.duration, reason: reason))
        if noRoom { notify(SplitPlan.noRoomNotice.title, SplitPlan.noRoomNotice.body) }
        else { notify("Could not split the recording", "It is saved as one recording.") }
        dayMapHold.presenter?.dayMapCutEnded(nil)
        saveDayMapAsOne(c, ask: c.ask)
    }

    /// The parts exist as `.wav.part` files: every sidecar first, then the hand-over to the pipeline.
    @available(macOS 14.4, *)
    private func finishDayMapCut(_ c: DayMapStopContext, map: DayMap.Map, outputs: [DayMap.Output], urls: [URL],
                                 bases: [String], written: DayMapCut.Written, records: [DayMapRecord]) {
        let recordingsDir = folderProvider()
        let workDir = Config.resolvePath(c.config.workDir)
        let recDir = recordingsDir.standardizedFileURL.path
        func source(_ url: URL) -> String {
            let full = url.standardizedFileURL.path
            return full.hasPrefix(recDir + "/") ? String(full.dropFirst(recDir.count + 1)) : url.lastPathComponent
        }
        // Typed notes and key moments go to the part their time falls in.
        do {
            let moved = try DayMapCut.route(workDir: workDir,
                                            takeBase: DistavoState.baseFor(recordingsDir: recordingsDir, path: c.outcome.url),
                                            outputs: outputs, bases: bases, sources: urls.map(source))
            if moved.lines + moved.marks > 0 {
                log("Moved \(moved.lines) typed notes and \(moved.marks) key moments to the cut recordings")
            }
        } catch {
            log("Could not move the typed notes or key moments to the cut recordings")
        }
        // The day log is marked as one, and its note uses the day-log template.
        for (i, output) in outputs.enumerated() where output.kind == .solo {
            do {
                try DayLogRecord(output: output, rangeOffsets: written.files[i].rangeOffsets, takeStart: c.recStart)
                    .save(workDir: workDir, base: bases[i])
            } catch { log("Could not write the stretches of the day log") }
            do { try LanguageOverride(template: SummaryTemplateCatalog.dayLogID).save(workDir: workDir, base: bases[i]) }
            catch { log("Could not set the day-log template") }
        }
        markRecorderTakes(urls, config: c.config)
        // What was typed in Quick Notes belongs to the meeting the take began with: the first conversation (the day
        // log never gets people; `DayMapCut.route` placed the typed lines the same way).
        if let first = outputs.firstIndex(where: { $0.kind == .conversation }) {
            keepTypedPeople(c.typedPeople, for: urls[first], config: c.config)
        }
        log(map.logLine)
        // Every sidecar is on disk: publish. `finalizeHalf` balances, trims and renames each part to its `.wav` name.
        for url in urls { c.recorder.finalizeHalf(part: url.appendingPathExtension("part"), to: url) }
        let notice = DayMapStop.savedNotice(conversations: outputs.filter { $0.kind == .conversation }.count,
                                            dayLog: outputs.contains { $0.kind == .solo })
        notify(notice.title, notice.body)
        // Only a silent microphone is worth saying: this owner's calls often run on another computer, so a silent
        // system side is the normal case here and is not nagged about.
        if !c.outcome.microphoneHeard {
            notify("The microphone was silent in that recording",
                   "Check the Microphone permission in System Settings → Privacy & Security, and your input device.")
        }
        let stored = zip(bases, records).map { DayMapStop.StoredRecord(base: $0, record: $1, modified: Date()) }
        dayMapHold.presenter?.dayMapCutEnded(DayMapStop.day(from: stored))
    }
}

// MARK: - Testing on a copy

extension MeetingCaptureController {

    /// `DISTAVO_TEST_OPEN=daymap` with `DISTAVO_TEST_DAYMAP_LEVELS=<csv>` (one `mic,system` level per line, one
    /// line per second) and `DISTAVO_TEST_DAYMAP_TAKE=<…/Meeting yyyy-MM-dd HH.mm.ss.wav.held>` (renamed to `.wav.part` here: one present
    /// at launch would be saved as a recording by start-up recovery before this runs): the stop path of
    /// a long recording from the point where the recorder has stopped, without a microphone. Only in a test home
    /// (`Config.homeDir` is redirected by a DEBUG build of DistavoCore only), only for a `.wav.held` INSIDE it,
    /// and only with `recording.day_map` on. Returns false when it did nothing.
    @discardableResult
    func offerDayMapForTest() -> Bool {
        let env = ProcessInfo.processInfo.environment
        let home = Config.homeDir.standardizedFileURL.path
        guard home != FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path,
              #available(macOS 14.4, *),
              let levels = env["DISTAVO_TEST_DAYMAP_LEVELS"], let takePath = env["DISTAVO_TEST_DAYMAP_TAKE"],
              let text = try? String(contentsOfFile: levels, encoding: .utf8) else { return false }
        let held = URL(fileURLWithPath: takePath).standardizedFileURL
        let part = held.deletingPathExtension().appendingPathExtension("part")
        let config = configProvider()
        guard config.recording.dayMap, held.path.hasPrefix(home + "/"), held.lastPathComponent.hasSuffix(".wav.held"),
              (try? FileManager.default.moveItem(at: held, to: part)) != nil else {
            log("Day map test: not started (option off, or the take is not a .wav.held inside the test home)")
            return false
        }
        let samples: [TwoMeetingsSplit.Sample] = text.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",").compactMap { Float($0) }
            return f.count == 2 ? .init(seconds: 1, mic: f[0], system: f[1]) : nil
        }
        let url = part.deletingPathExtension()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "'Meeting' yyyy-MM-dd HH.mm.ss"
        guard let start = formatter.date(from: url.deletingPathExtension().lastPathComponent),
              let map = DayMap.map(samples: samples), DayMapStop.canCut(map) else {
            log("Day map test: no map to offer for \(samples.count) s of levels")
            return false
        }
        offerDayMap(map, recorder: MeetingRecorder(),
                    outcome: .init(url: url, microphoneHeard: true, systemAudioHeard: true), config: config,
                    ask: false, recStart: start, calendarMatch: nil, typedPeople: "")
        return true
    }
}
