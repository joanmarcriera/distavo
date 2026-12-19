# Day board (cockpit, piece 1)

Spec: `docs/superpowers/specs/2026-12-17-day-board-design.md`. Study and mock-up: `docs/research/day-cockpit-2026-12-17/`.

One window to keep open all day (menu "Day Board…", Direct edition only, `cockpit.day_board`, Settings > Recording > Day board; OFF on decode and
for fresh installs; off = no menu item, window, timer, subscription, file or log line). It is fed by FINISHED sessions only: no live text,
no model call, no voice matching.

## What it shows
- **Day line** on top, 08:00-19:00 widened to fit the sessions and the clock: solid block = a session with a note, thin line = no note yet,
  outlined block = the recording running now; the legend and the words in the list say the same (never colour alone).
- **Today's objectives** (left): typed lines kept in `notes/days/YYYY-MM-DD.md`, tickable; yesterday's open objectives offered with "Add to today".
- **Today's sessions** and **People today** (centre): start, length, title, state in words (note ready, being processed, waiting its turn, kept
  without a note: too short / failed). People are listed in two groups: the ones the owner confirmed in a note of today (`PeoplePages.collect`; never the owner), then, marked "recognised by voice" in words, people named today only by a REMEMBERED voice (`by_voice` in `.speaker-names.json` AND a profile name in `voice-profiles.json`, read only with `transcribe.voice_profiles` on; names must pass `PeoplePages.isPersonName`; a voice guess that is not a remembered profile stays out, with its tasks). Their open tasks from all their meetings (`MeetingBrief`), split: **They owe**
  (task owner is that person), **You owe** (task owner is the note owner: full name, first name, "me"), **Also open** (the rest, unassigned too). A first name alone that the person shares with the note owner (owner "Dana Owner", guest "Dana Smith", task "owner: Dana") is never "They owe" unless the person's page lists it as an alias; it goes to "You owe".
- **Open from today** and **To look at** (right): the open `- [ ]` lines of today's notes, grouped by session (time and text as a small heading, newest first), each with a box that ticks the task in its note (the Action Items toggle path: scan-lock wait, "rewriting notes right now" / "note changed" shown in words above the columns). People's task rows tick the same way.
  A session whose note has no title of its own (only the recording's name) shows a gist instead: the first highlight, else the first line or sentence of a summary section (also `## Destacats`, `## Resum…`, `## Resumen…`), else of any other non-working section, up to 90 characters, no model (`DayBoard.gist`); the name stays as tooltip and accessibility label.
  Also:  voices still unnamed (opens the Voices window; with voice
  profiles off it says so), notes with "Check this note" warnings.
- **Cover** button (also Control-Option-Command-C inside the window): hides everything private, keeps the recording status.

All text from notes, pages and the day file is shown with `Text(verbatim:)`. The window asks macOS to leave it out of screen sharing and recordings (`sharingType = .none`, like
Quick Notes); what that covers depends on the macOS version and the sharing app, so use Cover when you share your screen. In a DEBUG test home only, `DISTAVO_TEST_SHOW_IN_CAPTURE=1` leaves it visible to screenshots; `DISTAVO_TEST_APPEARANCE=dark|light` and `DISTAVO_TEST_DAYBOARD_SIZE=WxH` set its look and size (all three ignored outside a test home).

## What is stored where
- `notes/days/YYYY-MM-DD.md` (a symlink is followed, the link stays; never over `ActionItems.maxNoteBytes`; BOM, CRLF and code fences handled; the notes folder itself is never created, only `days/`): the only file the board writes, and only on typing an objective, a tick, or "Add to today". `DayPlan.swift` header = rules:
  guarded by the file's modification date and size (changed outside since the load = nothing written, reload), atomic replace, a tick is one byte
  through `ActionItems.toggle` under the board's own lock (the pipeline never writes `notes/days/`, so never `.busy`), a typed line is one line of
  at most 200 characters without control/bidi characters, list markers or box.
- "Add to today" appends the whole line to today's file, then changes the box of yesterday's line to `>` (one byte). `ActionItems` does not read
  `[>]` as a task, so Action Items lists the objective once. The old line stays in its file.
- `notes/days/` is read by `ActionItems.scan` (recursive: the objectives appear in Action Items, once) and by nothing that lists meetings
  (`NotesLibrary.scan`, `SearchIndex`, `PeoplePages.collect`, `DayLog`, Ask, `VaultExport`, `ProjectSummary`; `DayFileNotAMeetingTests`).
- Nothing else is written: `DayBoard.build` is read-only (tested by comparing the folder before and after).

## How it refreshes
Opening the window builds it. While it is open: every 30 s, when a note is saved, when recording starts or stops, and (debounced) when the queue
changes; each refresh is one at a time, off the main actor, and is skipped when `DayBoard.fingerprint` (a stat-only listing of notes, day files,
people pages, `.state` markers and today's speaker sidecars) and the app's `Extra` are unchanged. Closed window = nothing runs.

## Limits
- People's tasks come from `ActionItems.scan`, which looks at the newest 500 notes by modification date.
- Tasks need `summarise.action_items` (or hand-written `- [ ]` lines) in the notes.
- "Add to today" looks back up to 7 days for the earlier day file (a Monday finds Friday's).
- Not in piece 1: spoken objectives and "done" (piece 2, below), a pass over the running recording, people during a meeting.

## Round 2 notes (2026-12-18)
- Actions use the model's own day and stamp; the refresh key includes the calendar day (`DayBoard.refreshKey`), so a window left open past midnight rebuilds at its next refresh. The ribbon places blocks by wall-clock hour (the two clock-change days line up with the labels).
- A write re-reads the day file just before the atomic replace and refuses (`changedOutside`) if its bytes differ from what the new text was computed on. `ActionItems.toggle` takes `DayPlan.lock` for a file in a `days` folder; the window left is another process or an editor writing in the same microseconds.
- Typed objectives are deduplicated on the whole line ("Call Ana due: Fri" after "Call Ana" is added).

## Piece 2: "Heard today" (2026-12-18, `lane/cockpit-spoken`)
Spec: `docs/superpowers/specs/2026-12-18-spoken-proposals-design.md`. Key `cockpit.spoken_proposals` (Settings > Recording > Day board, under the board
switch, disabled while the board is off; OFF on decode and for fresh installs; counts only with `cockpit.day_board` on). Off = no section, no
`cockpit-*.json`, no log line, no extra work: the board's model and its refresh key are piece 1's.
- A section "Heard today" in the centre column lists PROPOSALS from finished sessions of today: `Heard 11:42 -> tick "<item>"?` (Tick / Not this) when
  the owner said an open objective or task was done, and `Heard 08:05 -> use these N as today's plan?` (Use / Not this) for a solo session that
  begins with a plan and has N open task lines in its note. Nothing is ticked or written until a button is pressed. Tick goes through the board's
  tick path and is recorded only when it worked; Use appends ONE objective line through `DayPlan.append` (it names the recording and the note, it
  never copies the boxes).
- Only the owner's own sentences count (a solo memo is taken as the owner's only for a recorder take with no sign of other people: who-was-there
  count of 2 or more, or a calendar event with 2 or more attendees, turns that guess off), a task of a note is ticked only by a sentence said at or
  after that note's session start, an item needs 2 content words and a sentence must say 2 of them, a "not yet", a conditional, a modal, a question
  (also one without its "?"), a sentence the next one takes back ("no, wait") or one about somebody else ("Pere sent me", "They've finished")
  silences a sentence, the match is the points-to-cover keyword rule inside one
  language (a Catalan sentence does not tick an English item: expected, tested), the best of several items wins and a tie proposes none.
- Stored: `workDir/cockpit-YYYY-MM-DD.json`, one per day: proposal ids and `accepted` / `dismissed`, nothing else. A row with an outcome is not shown
  again; an accepted item is not proposed again that day. Old days' files are never deleted by Distavo. An unreadable file is empty for reading and
  set aside as `.corrupt-<time>` when the next outcome is written.
- Log: one numbers-only line per answer (`Day board: spoken proposals today: 3 accepted, 1 dismissed`). Stop rule: more dismissed than accepted
  after a week of real use = remove the feature (`CockpitStore.Counts.dismissedExceedAccepted`). The first answer to an id stands.
- Editions: the section, its "Heard today" label, the buttons and the Settings toggle exist in the Direct edition only; the config key, the pure logic
  and the log line's text are in `DistavoCore` and so in every edition (inert there). The Settings search words do not mention the section.
- Refresh: the board's key gets `SpokenProposals.refreshKeyPart` (empty while the option or the board is off; else a stat of each finished session's
  note, `.segments.json`, speaker names, meta, who-was-there and calendar sidecars, the day's store and the note owner's name, taken from the sessions
  of the model on screen) only while the option is on; `.segments.json` is read only for a session when something is open, and never for another day.
- Not verified on a real recording (`docs/manual-checks-1.17.md`, "Spoken proposals").
