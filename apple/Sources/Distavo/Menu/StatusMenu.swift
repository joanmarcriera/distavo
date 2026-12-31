import SwiftUI
import AppKit
import DistavoCore
#if UNLOCK_ENABLED
import DistavoUnlock
#endif

/// The MenuBarExtra menu contents. One Button per item, matching the Python
/// rumps menu. "Support Distavo…" is present only when the donate link is set
/// AND the edition defines DONATE_ENABLED; "Send Feedback…" is EDITION_DIRECT
/// only. "Report an Issue…" ships in every edition (GitHub issues are allowed
/// by both the App Store and Setapp).
struct StatusMenu: View {
    @ObservedObject var controller: WatcherController
    @ObservedObject var capture: MeetingCaptureController
    @ObservedObject var meetingDetection: MeetingDetectionController

    init(controller: WatcherController) {
        self.controller = controller
        self.capture = controller.capture
        self.meetingDetection = controller.meetingDetection
    }

    /// " · day · 2 sessions" on the Stop item while a day recording runs; empty otherwise and in other editions.
    private var dayLabel: String {
        #if EDITION_DIRECT
        return capture.dayModeLabel.map { " · \($0)" } ?? ""
        #else
        return ""
        #endif
    }

    var body: some View {
        Text(controller.status)
        if let error = controller.lastError {
            Text("⚠︎ \(error)")
        }
        // Finished 16-bit recordings could be stored smaller (#6670): a passive suggestion, never a dialog, hidden while
        // a recording or a question is open.
        if let n = controller.compactionOffer, !capture.ownerBusy {
            Button("Make \(n) recording\(n == 1 ? "" : "s") smaller…") { controller.showCompactionSettings() }
            Button("Hide this suggestion") { controller.dismissCompactionOffer() }
        }
        // Under 25 GB free on the recordings volume (#6670); read at most once a minute, hidden otherwise.
        if let line = controller.lowDiskLine { Text("⚠︎ \(line)") }
        // Read from the .failed markers on disk, so recordings that failed in an
        // earlier run stay visible instead of silently never producing a note.
        if !controller.failedRecordings.isEmpty {
            let count = controller.failedRecordings.count
            Text("⚠︎ \(count) recording\(count == 1 ? "" : "s") failed — no note was written")
            Button("Retry \(count) failed recording\(count == 1 ? "" : "s")") {
                controller.retryFailedRecordings()
            }
        }

        // Too short to transcribe (Vikunja #2185): not failures — offer the Bin.
        if !controller.tooShortRecordings.isEmpty {
            let count = controller.tooShortRecordings.count
            Text("\(count) recording\(count == 1 ? "" : "s") too short to transcribe")
            ForEach(controller.tooShortRecordings.prefix(5), id: \.base) { entry in
                Button("Delete “\(entry.base)” (\(entry.reason))") {
                    controller.deleteTooShortRecording(entry.base)
                }
            }
            if count > 1 {
                Button("Delete all \(count) too-short recordings") {
                    controller.deleteAllTooShortRecordings()
                }
            }
        }

        #if UNLOCK_ENABLED
        // The one-time unlock (docs/unlock-design.md): only while a note is really waiting.
        if !controller.notesWaiting.isEmpty {
            Button("\(UnlockText.waiting(controller.notesWaiting.count))…") { controller.showWaitingNotes() }
        }
        #endif

        // Transcribed while no summary model could be reached: the queue opens the transcripts.
        if !controller.transcriptsWaiting.isEmpty {
            let count = controller.transcriptsWaiting.count
            Button("\(count) transcript\(count == 1 ? "" : "s") ready, note\(count == 1 ? "" : "s") waiting…") {
                controller.showProcessingQueue()
            }
        }

        // Unreadable after two identical conversion failures (Vikunja #5283/#5404): Retry or Bin.
        if !controller.unreadableRecordings.isEmpty {
            let count = controller.unreadableRecordings.count
            Text("⚠︎ \(count) recording\(count == 1 ? "" : "s") could not be read")
            Button("Retry \(count) unreadable recording\(count == 1 ? "" : "s")") {
                controller.retryUnreadableRecordings()
            }
            ForEach(controller.unreadableRecordings.prefix(5), id: \.base) { entry in
                Button("Move “\(entry.base)” to the Bin (\(entry.reason))") {
                    controller.trashUnreadableRecording(entry.base)
                }
            }
        }

        Divider()

        if MeetingCaptureController.isSupported {
            if let offer = meetingDetection.pendingOffer, !capture.isRecording {
                // Vikunja #2945: the menu-bar answer to a detected call (also the
                // fallback when notifications are not allowed).
                Text("📞 \(offer)")
                Button("● Record this call") { meetingDetection.accept() }
                Button("Not now") { meetingDetection.decline() }
            }
            if let now = controller.scheduleMenuNow, !capture.isRecording {
                // Scheduled recording: the meeting on now that was reminded (or could not be, notifications off).
                // A String first, never a literal: the calendar title is untrusted and must not be markdown.
                let label = "Now: " + now.safeTitle + " — Record"
                Button(label) { controller.recordScheduledFromMenu(occurrence: now.occurrenceKey) }
            }
            Button(capture.isRecording
                   ? "⏹ Stop recording (\(capture.elapsedLabel)\(capture.silenceNotice.map { " · \($0)" } ?? "")\(dayLabel))"
                   : "● Record meeting (system audio + mic)") {
                capture.toggle()
            }
            #if EDITION_DIRECT
            // Day mode (docs/day-mode.md): only on a Mac its owner allowed it on (Settings > Recording).
            if capture.dayModeAllowed, !capture.isRecording {
                Menu("Record the Day") {
                    ForEach(DayModeLength.allCases, id: \.self) { length in
                        Button(length.menuTitle) { capture.startDay(length) }
                    }
                }
            }
            #endif
            if capture.isRecording, let input = capture.liveInputName {
                Text("🎙 \(input)")   // #4039: the input actually recorded, live
            }
            if capture.isRecording, capture.silenceNotice != nil {
                // Vikunja #2665: the menu-side answer to the silence suggestion
                // (also the fallback when notifications are denied).
                Button("Keep recording") { capture.keepRecording() }
            }
            if capture.isRecording {
                // Vikunja #2068: a take started by mistake — stop, delete, never transcribe.
                Button("✕ Stop and delete recording") { capture.discard() }
                Button("Quick Notes…") { capture.showQuickNotes() }   // #2949
                if LiveAssistSwitch.offered(recording: capture.isRecording) {   // docs/live-assist.md
                    Button("Live Assist…") { capture.showLiveAssist() }   // the click switches it on if needed
                }
                Button("Mark Key Moment") { capture.markKeyMoment() }   // #2950
                if capture.newMeetingMarkerAvailable {   // #6668: off by default; never in day mode
                    Button(NewMeetingMarks.markTitle) { capture.markNewMeeting() }
                }
                // Also after the option was switched off mid-recording: the marks already set stay and can be taken back.
                if let remove = NewMeetingMarks.removeTitle(count: capture.newMeetingMarkCount) {
                    Button(remove) { capture.removeLastNewMeetingMark() }
                }
            }
        }

        Button("Process now") { controller.processNow() }
        Button("Processing Queue…") { controller.showProcessingQueue() }
        Button("Process a recording with…") { controller.processRecordingWith() }
        if controller.namesNeeded > 0 { Button(AskLaterPolicy.menuTitle(count: controller.namesNeeded)) { controller.askNamesForOldest() } }   // Ask Me Later, used up

        Divider()

        // 1.18: everything that acts on an existing note (regenerate, export,
        // transcript, rename speakers, compare, ask, search) lives in the Notes
        // window, on the note selected there.
        Button("Notes…") { controller.showNotes() }
        if controller.scheduleMenuVisible { Button("Today's Meetings…") { controller.showTodaysMeetings() } }   // scheduled recording
        if controller.dayMapAvailable { Button("Day Map…") { controller.showDayMap() } }   // day map: only with the option on and a cut day
        #if EDITION_DIRECT
        if controller.dayBoardAvailable { Button("Day Board…") { controller.showDayBoard() } }   // cockpit piece 1: only with the option on
        #endif
        Button("Open last note") { controller.openLastNote() }
            .disabled(!controller.hasLastNote)
        Button("Open Action Items…") { controller.showActionItems() }
        Button("Write Today's Day Log") { controller.writeDayLog() }   // D102
        Button("Update People Pages") { controller.updatePeoplePages() }
        Button("Meeting Brief…") { controller.showMeetingBrief() }
        Button("Merge People…") { controller.showMergePeople() }
        #if !EDITION_APPSTORE
        Button("Name Voices…") { controller.showNameVoices() }   // #2944
        #endif

        Divider()

        Menu("Watch interval") {
            ForEach(WatcherController.intervalChoices, id: \.self) { secs in
                Button(WatcherController.intervalLabel(secs)) { controller.setInterval(secs) }
            }
        }

        Button(controller.allowLocalOllama
               ? "✓ Use local Ollama (loads Mac)"
               : "Use local Ollama (loads Mac)") {
            controller.toggleAllowLocal()
        }

        Divider()

        Button("Open meeting-notes folder") { controller.openNotesFolder() }
        Button("Open recordings folder") { controller.openRecordingsFolder() }

        Menu("Activity") {
            if controller.recentActivity.isEmpty {
                Text("No activity yet")
            } else {
                ForEach(Array(controller.recentActivity.reversed().enumerated()), id: \.offset) { _, entry in
                    Text(entry)
                }
            }
            Divider()
            Button("Open full log…") { controller.openLog() }
        }

        #if EDITION_DIRECT
        Button("Check for Updates…") { controller.updater?.checkForUpdates() }
        #endif

        Button("Settings…") { controller.showSettings() }

        Menu("Help") {
            Button("Take the Tour…") { controller.showTour() }
            Button("What's New in This Version…") { controller.showWhatsNew() }
            Button("Set Up Distavo…") { controller.showSetup() }
            Divider()
            Text("Drop or sync recordings into your watch folder — Distavo turns each new one into a Markdown note.")
            Text("Supported: wav, m4a, mp3, opus, ogg, flac, aac, mov, mp4, m4v (not mkv/webm).")
            Divider()
            Text("Tip: point the watch folder at an iCloud Drive or Google Drive folder. Record on your phone, and Distavo processes each file once it finishes syncing to your Mac.")
            Divider()
            Button("Open project page…") {
                if let url = URL(string: Links.projectURLString) { NSWorkspace.shared.open(url) }
            }
            Button("Report an Issue…") {
                if let url = Support.issueURL() { NSWorkspace.shared.open(url) }
            }
            #if EDITION_DIRECT
            Button("Send Feedback…") {
                if let url = URL(string: Links.feedbackURLString) { NSWorkspace.shared.open(url) }
            }
            #endif
            Button("Open-source acknowledgements…") {
                if let url = URL(string: Links.noticesURLString) { NSWorkspace.shared.open(url) }
            }
        }

        #if DONATE_ENABLED
        if let url = Links.donateURL {
            Button("Support Distavo…") { NSWorkspace.shared.open(url) }
        }
        #endif

        Divider()

        Button(controller.isPaused ? "Resume watching" : "Pause watching") {
            controller.togglePause()
        }
        Button("Quit") { NSApplication.shared.terminate(nil) }
    }
}
