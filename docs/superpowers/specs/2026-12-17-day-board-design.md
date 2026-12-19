# Day board (cockpit, piece 1): design, 17 Dec 2026

Approved by Marc on 17 Dec 2026 ("Build piece one"). Study, mock-up and the other pieces:
`docs/research/day-cockpit-2026-12-17/` (README = proposal, `cockpit.html` = the look to follow).

## Intent
One window Marc keeps open all day. It answers at a glance: what happened today, who was in it, what is open
with those people, what did I want to do today. It is fed by FINISHED sessions only: no live text, no model call,
no voice matching. Later pieces (spoken objectives and "done", a 5-minute pass over the running recording, people
during a meeting) add to this window; they are not in this piece.

## Goals
- Today's sessions in time order, as a ribbon and a list: start, length, title, state (note ready / being
  processed / kept without a note). A click opens the note.
- People confirmed in today's notes (as `PeoplePages.collect` gives them; round 2, 18 Dec: then also people named today by a REMEMBERED voice, marked "recognised by voice", because the owner's real day left the panel empty; never the
  owner): role and organisation from their page, and the open tasks of their meetings split in three:
  they owe (owner is that person), you owe (owner is the note owner), also open. Reuse `MeetingBrief.entries`.
- Today's objectives: typed in the window, kept in `notes/days/YYYY-MM-DD.md` as `- [ ]` lines, tickable there.
  Yesterday's open objectives are offered ("Add to today"), never copied by themselves.
- Open tasks from today's notes, each with its note.
- Counts: voices still unnamed today (opens the Voices window), notes with warnings.
- A Cover button (and shortcut) that hides everything private in the window.

## Non-goals
Live text, summaries of a running meeting, proposals heard in speech, voice guesses, calendar, notifications,
sounds, scores, talk shares, any model call, any change to the pipeline, the recorder or an existing note's bytes
(other than a tick in the day file).

## Anti-goals
- A file written just because the window is open. Only typing an objective, a tick, or "Add to today" writes,
  and only the day file.
- A task listed twice in Action Items because of the board.
- A slow main thread: every scan runs off the main actor; one refresh at a time.
- Anything visible or changed while the option is off.

## Constraints
- `cockpit.day_board` (new `cockpit` config section, `CockpitConfig.swift`): OFF on decode and for fresh installs.
  Off = no menu item, no window, no timer, no file, no log line.
- Direct edition only (`#if EDITION_DIRECT` in the app target), like day mode. Pure logic in DistavoCore.
- The window asks macOS to leave it out of screen sharing and recordings (`sharingType = .none`, like Quick Notes; the effect depends on the macOS version, so there is also a Cover button): it shows other people's
  tasks and holds no live text of a call, so the 4 Dec 2026 rule about the Live Assist panel is not touched.
  Marc was told; he can reverse it.
- All text from notes, pages and the day file is shown with `Text(verbatim:)`: never Markdown, never a link made
  from note text.
- The day file is the owner's: written atomically, read-modify-write guarded by the file's modification date
  (changed outside = reload, nothing written), ticks through `ActionItems.toggle` under the board's own lock (the
  pipeline never writes `notes/days/`, so a tick must not wait for the scan lock).
- `notes/days/` must not show up as a meeting anywhere: Notes window, search index, people pages, day log, vault
  export, Ask, the project summary. Prove each with a test or by reading the code, and fix where it would.
- Tests never touch the process time zone; formatters take an injectable `TimeZone`.

## Approaches
1. Reuse `DayLog.render` and parse its Markdown: least code, but a string is a poor model and it has no people.
2. **Chosen:** a pure `DayBoard.build(...) -> DayBoardModel` that uses the same sources as `DayLog`
   (`NotesLibrary.scan`, `ActionItems`, `NoteWarnings`) plus `PeoplePages`/`MeetingBrief`, with the day file in
   `DayPlan.swift`. Counts must equal `DayLog.render`'s for the same folder (tested).
3. A database of the day: rejected, everything is derived from files and rebuilt at launch.

## Shape
- `DistavoCore/DayBoard.swift`: `DayBoardModel` (sessions, people, openTasks, objectives, carryOver, unnamedVoices,
  warnings; all `Equatable`, `Sendable`), `DayBoard.build(day:notesDir:workDir:ownerName:glossary:timeZone:extra:)`
  where `extra` carries what only the app knows (recording running since when, bases being processed or waiting,
  bases set aside), and `DayBoard.ribbon(...)` (fractions of the 08:00-19:00 window, widened to fit the day).
- `DistavoCore/DayPlan.swift`: `url`, `load`, `append(objective:)`, `toggle`, `carryOver(from:)`; sanitises a
  typed line (one line, control characters stripped, 200 characters, no leading box).
- `DistavoCore/CockpitConfig.swift` + `Config` wiring + Settings pane search terms.
- App (`#if EDITION_DIRECT`): `Cockpit/DayBoardWindowController.swift`, `Cockpit/DayBoardView.swift`,
  `Cockpit/DayBoardModel+App.swift` if needed, `Core/WatcherController+DayBoard.swift` (refresh when a note is
  saved, when recording state changes, and every 30 s while the window is visible; never while it is closed),
  menu item "Day Board…" (only with the option on), `Settings/Panes/Sections/DayBoardSection.swift` in the
  Recording pane, test hook `DISTAVO_TEST_OPEN=dayboard` (test home only).
- Look: follow `cockpit.html`: day ribbon on top (solid block = a session with a note, thin line = no note;
  shape as well as colour), left "Today's objectives", centre the sessions and people, right "Open from today".
  No "Heard" column in this piece. Light and dark, keyboard usable, statuses in words.

## Left to the builder
Names of private helpers, the exact SwiftUI structure, how `extra` is gathered from the controller, test fixture
layout. Anything that changes what Marc sees beyond this page comes back as a question.

## Done means
Core and embedded tests green, all three editions build, the App Store and Setapp binaries do not contain
"Day Board", `docs/day-board.md` + a CLAUDE.md paragraph + a "Day board" section in `docs/manual-checks-1.17.md`,
and the window seen on a copy of real data (DEBUG, `DISTAVO_TEST_HOME`).
