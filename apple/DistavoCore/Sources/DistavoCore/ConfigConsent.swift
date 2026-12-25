// ConfigConsent.swift: the data behind the one rule of `ConfigTransfer.swift`.
//
//   An imported file, and Restore Defaults, may make this Mac quieter and safer without asking. Anything that sends
//   data to another machine, stops / starts / deletes / shrinks / renames recordings on its own, registers a global
//   shortcut, starts a large download or stores biometrics needs a tick in the preview, decided on the EFFECTIVE
//   result (the whole proposed config), not on one key in isolation.
//
// Two kinds of thing live here, both pure and tested in `ConfigTransferConsentTests`:
//
//  * `ConsentGroups.all`: each consent-bound option together with the gates and tuners that arm it. A group has a
//    `moves(current, proposed)` test ("does the PROPOSED config act on its own, or sooner, where this Mac's does not?")
//    and the ordered steps that put this Mac's values back when the owner does not tick it. Holding a group back
//    reverts the steps one at a time until `moves` is false, so the file's harmless keys still come across.
//    The shape of every `moves` is the same: the DANGEROUS key counts even while its gate is off, because the gate is
//    one click away in Settings and the owner will not see the stored value ("tuner counts with its gate off": a new
//    install stores `stop_after_unanswered_notices` = 3 with `suggest_stop_on_silence` off, and
//    `SilencePolicy.init(config:)` zeroes it only while the gate is off); and a gate coming ON counts when the
//    dangerous key is armed on the proposed side.
//  * `ConsentDestinations`: the non-loopback hosts that would really receive recordings or transcripts, mirroring
//    `Pipeline.chooseSummariser` (summary), `AppPipelineDeps` / `NetworkScope.usesLocalNetwork` (transcription).
//
// Left out on purpose (harmless on reading `Config.swift` and the call sites):
//   suggest_stop_on_silence alone      only posts a notification (`SilenceMonitor`: it never stops by itself);
//   meeting_detection.enabled          only OFFERS to record, never starts;
//   calendar.enabled                   reads the calendar only after the per-Mac EventKit permission, read-only;
//   schedule.enabled with plan skip/remind and schedule.stop_behaviour   remind or do nothing; `record` is the group;
//   summarise.embedded_model           a Gemma download has its own opt-in in UserDefaults
//                                      (`summaryModelDownloadOptIn.*`, `GemmaSummaryModel.swift`), which a file cannot set;
//   (summarise.bigger_model is NOT harmless: with retry_summarise_bigger in when_done it makes server.url a
//   receiver, so it is a routing key of `ConsentDestinations`.)
//   recording.day_map_unattended, recording.end_on_sleep   read by nothing yet.
import Foundation

/// One step of putting this Mac's value back.
enum ConsentRevert {
    /// The value at a dotted JSON path becomes this Mac's again.
    case key(String)
    /// One entry of the `when_done` list is taken out unless this Mac already has it (the rest of the list stays).
    case whenDone(WhenDoneAction)
}

struct ConsentGroup {
    /// The tick's id: a config path (the first six kept the path they always had) or a name for a group.
    let id: String
    let label: String
    /// Preference order: the dangerous key first, its gate after, a tuner last.
    let revert: [ConsentRevert]
    /// True when `proposed` acts on its own (or sooner) where `current` does not.
    let moves: (_ current: Config, _ proposed: Config) -> Bool
    /// What the file wants, in words, for the preview (never a path).
    let wants: (_ current: Config, _ proposed: Config) -> String
}

enum ConsentGroups {
    private static func hours(_ n: Int) -> String { n == 0 ? "no limit: a forgotten recording keeps going" : "stop after \(n) hour\(n == 1 ? "" : "s")" }

    static let all: [ConsentGroup] = [
        // Biometrics.
        ConsentGroup(id: "transcribe.voice_profiles", label: "Remember voices (voice profiles)",
                     revert: [.key("transcribe.voice_profiles")],
                     moves: { c, p in p.transcribe.voiceProfiles && !c.transcribe.voiceProfiles },
                     wants: { _, _ in "on" }),
        // Deletes recordings.
        ConsentGroup(id: "day_mode.delete_without_my_voice", label: "Day mode: delete sessions without my voice",
                     revert: [.key("day_mode.delete_without_my_voice")],
                     moves: { c, p in p.dayMode.deleteWithoutMyVoice && !c.dayMode.deleteWithoutMyVoice },
                     wants: { _, _ in "on" }),
        // Sets day takes aside without a note (as a longer `min_recording_seconds` does).
        ConsentGroup(id: "day_mode.skip_silent_takes", label: "Day mode: do not transcribe takes with no speech",
                     revert: [.key("day_mode.skip_silent_takes")],
                     moves: { c, p in p.dayMode.skipSilentTakes && !c.dayMode.skipSilentTakes },
                     wants: { _, _ in "on" }),
        // Replaces originals.
        ConsentGroup(id: "compact_recordings_after_note", label: "Shrink recordings once the note exists",
                     revert: [.key("compact_recordings_after_note")],
                     moves: { c, p in p.compactRecordingsAfterNote && !c.compactRecordingsAfterNote },
                     wants: { _, _ in "on: the original recording is replaced by a smaller copy" }),
        // Stops a recording: the switch, or the same switch with a shorter wait.
        ConsentGroup(id: "auto_stop_on_silence", label: "Stop a recording automatically after silence",
                     revert: [.key("auto_stop_on_silence"), .key("auto_stop_silence_minutes")],
                     moves: { c, p in p.autoStopOnSilence && (!c.autoStopOnSilence || p.autoStopSilenceMinutes < c.autoStopSilenceMinutes) },
                     wants: { _, p in "on, after \(p.autoStopSilenceMinutes) minutes of silence" }),
        // Stops a forgotten recording: the count, with the suggestion that arms it (see the header: the count alone counts).
        ConsentGroup(id: "recording.stop_after_unanswered_notices", label: "Stop a forgotten recording after unanswered notices",
                     revert: [.key("recording.stop_after_unanswered_notices"), .key("suggest_stop_on_silence"), .key("suggest_stop_silence_minutes")],
                     moves: { c, p in
                         let n = p.recording.stopAfterUnansweredNotices, cn = c.recording.stopAfterUnansweredNotices
                         guard n > 0 else { return false }
                         if cn == 0 || n < cn { return true }                          // starts, or stops after fewer notices
                         if p.suggestStopOnSilence && !c.suggestStopOnSilence { return true }   // the gate that arms it comes on
                         return p.suggestStopOnSilence && p.suggestStopSilenceMinutes < c.suggestStopSilenceMinutes   // shorter wait
                     },
                     wants: { _, p in "stop after \(p.recording.stopAfterUnansweredNotices) unanswered silence notices (the take is kept)" }),
        // Stops a recording at a time limit, or stops stopping it. ANY change asks: a lower cap stops recordings earlier,
        // a higher one or none lets a forgotten recording fill the disk.
        ConsentGroup(id: "recording.max_duration_hours", label: "Change the recording time limit",
                     revert: [.key("recording.max_duration_hours")],
                     moves: { c, p in p.recording.maxDurationHours != c.recording.maxDurationHours },
                     wants: { _, p in hours(p.recording.maxDurationHours) }),
        // Stops a recording when the call app lets go of the microphone (armed while detection is on).
        ConsentGroup(id: "meeting_detection.stop_when_call_ends", label: "Stop a recording when the call ends",
                     revert: [.key("meeting_detection.stop_when_call_ends"), .key("meeting_detection.enabled")],
                     moves: { c, p in
                         p.meetingDetection.stopWhenCallEnds
                             && (!c.meetingDetection.stopWhenCallEnds || (p.meetingDetection.enabled && !c.meetingDetection.enabled))
                     },
                     wants: { _, _ in "on" }),
        // Renames recordings (armed while the calendar match is on).
        ConsentGroup(id: "calendar.rename_recordings", label: "Rename recordings after the calendar event",
                     revert: [.key("calendar.rename_recordings"), .key("calendar.enabled")],
                     moves: { c, p in
                         p.calendar.renameRecordings && (!c.calendar.renameRecordings || (p.calendar.enabled && !c.calendar.enabled))
                     },
                     wants: { _, _ in "on" }),
        // Copies finished sales-call notes and their recordings to a hand-off folder (armed by the folder).
        ConsentGroup(id: "sales_export.enabled", label: "Export sales calls to the hand-off folder automatically",
                     revert: [.key("sales_export.enabled"), .key("sales_export.folder")],
                     moves: { c, p in
                         p.salesExport.enabled
                             && (!c.salesExport.enabled || (!p.salesExport.folder.isEmpty && c.salesExport.folder.isEmpty))
                     },
                     wants: { _, _ in "on" }),
        // Starts a large download.
        ConsentGroup(id: "download.models", label: "Download speech models (may be several hundred megabytes)",
                     revert: [.key("transcribe.language_packs"), .whenDone(.retryTranscribeBigger), .key("live_assist.enabled"),
                              .key("transcribe.embedded_model"), .key("transcribe.preferred_catalan_model"), .key("transcribe.backend")],
                     moves: { c, p in !Set(downloads(p).keys).isSubset(of: Set(downloads(c).keys)) },
                     wants: { c, p in
                         let old = Set(downloads(c).keys)
                         return "may download " + downloads(p).filter { !old.contains($0.key) }.map(\.value).sorted().joined(separator: ", ")
                     }),
        // Puts text on the clipboard when a recording starts.
        // Day mode cuts the day into one recording per call when this is on.
        ConsentGroup(id: "live_assist.day_mode", label: "Live assist during a day recording (a call starts a new recording)",
                     revert: [.key("live_assist.day_mode"), .key("live_assist.enabled")],
                     moves: { c, p in p.liveAssist.dayMode && (!c.liveAssist.dayMode || (p.liveAssist.enabled && !c.liveAssist.enabled)) },
                     wants: { _, _ in "on: each call becomes its own recording and note" }),
        ConsentGroup(id: "recording.notice_enabled", label: "Copy a recording notice to the clipboard when a recording starts",
                     revert: [.key("recording.notice_text"), .key("recording.notice_enabled")],
                     moves: { c, p in
                         p.recording.noticeEnabled && (!c.recording.noticeEnabled || p.recording.noticeText != c.recording.noticeText)
                     },
                     wants: { _, p in p.recording.noticeText.isEmpty ? "on, with the built-in wording" : "on, with its own wording" }),
        // Sets shorter recordings aside as "too short" (never transcribed): only a LONGER minimum acts on more recordings.
        ConsentGroup(id: "min_recording_seconds", label: "Set aside recordings shorter than a longer minimum",
                     revert: [.key("min_recording_seconds")],
                     moves: { c, p in p.minRecordingSeconds > c.minRecordingSeconds },
                     wants: { _, p in "recordings under \(p.minRecordingSeconds) seconds are set aside, not transcribed" }),
        // Deletes files on its own (the transcription copies in the work folder).
        ConsentGroup(id: "storage.remove_work_wavs", label: "Remove transcription copies from the work folder",
                     revert: [.key("storage.remove_work_wavs")],
                     moves: { c, p in p.storage.removeWorkWavs && !c.storage.removeWorkWavs },
                     wants: { _, _ in "on: copies over a day old are deleted while the recording is still there" }),
        // Starts recording meetings from the calendar by itself (armed by the schedule switch).
        ConsentGroup(id: "schedule.default_plan", label: "Scheduled meetings: record by default",
                     revert: [.key("schedule.default_plan"), .key("schedule.enabled")],
                     moves: { c, p in p.schedule.defaultPlan == .record && (c.schedule.defaultPlan != .record || (p.schedule.enabled && !c.schedule.enabled)) },
                     wants: { _, _ in "records calendar meetings by itself" }),
    ]

    /// What a config may fetch from the internet: token -> words. Only with the built-in engine (a server backend
    /// never touches the packs or the model list) plus the live transcript model.
    static func downloads(_ c: Config) -> [String: String] {
        var out: [String: String] = [:]
        if c.transcribe.backend == "embedded" {
            let m = c.transcribe.embeddedModel
            out["model:\(m)"] = EmbeddedModelCatalog.isAutomatic(m) ? "the built-in models (chosen per meeting)" : "the built-in model \(m)"
            out["catalan:\(c.transcribe.effectivePreferredCatalanModel)"] = "the Catalan model"
            for pack in c.transcribe.enabledLanguagePacks { out["pack:\(pack.id)"] = "the \(pack.displayName) language pack" }
            if c.whenDone.contains(.retryTranscribeBigger) { out["bigger"] = "a bigger model after each recording" }
        }
        if c.liveAssist.enabled { out["live"] = "the live transcript model" }
        return out
    }
}

enum ConsentDestinations {
    /// Steps that stop a config from sending to a host through the routing choices (the URLs are handled per address).
    static let routing: [ConsentRevert] = [
        .key("transcribe.backend"), .key("summarise.backend"), .key("summarise.allow_local_fallback"),
        .key("summarise.embedded_enabled"), .whenDone(.retrySummariseBigger),
        // With the retry in `when_done`, naming a bigger model makes `server.url` a receiver (`receivers` below).
        .key("summarise.bigger_model"),
    ]

    /// The non-loopback hosts (lower case) that would actually receive recordings or transcripts, with why.
    /// Mirrors `Pipeline.chooseSummariser` and the transcribe dispatch in `AppPipelineDeps`.
    static func receivers(_ c: Config) -> [String: [String]] {
        var out: [String: [String]] = [:]
        func add(_ url: String, _ why: String) {
            guard !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !NetworkScope.isLoopbackHost(url) else { return }
            let host = NetworkScope.hostOf(url).flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? "an address that cannot be read"
            if !(out[host] ?? []).contains(why) { out[host, default: []].append(why) }
        }
        if c.transcribe.backend != "embedded" { add(c.transcribe.whisperxURL, "transcription") }
        let s = c.summarise
        if !(s.backend == "embedded" && s.embeddedEnabled) {
            if s.backend == "local" { add(s.local.url, "summaries") }
            else {
                add(s.server.url, "summaries")
                if s.allowLocalFallback { add(s.local.url, "summaries when the server is down") }
            }
        }
        if c.whenDone.contains(.retrySummariseBigger), let m = s.biggerModel, !m.isEmpty { add(s.server.url, "re-summarising with a bigger model") }
        return out
    }
}
