# Scheduled recording (Vikunja #4004-#4008)

Why: on 2026-10-22 a meeting went unrecorded because nobody pressed Record. Scheduled recording makes a calendar
meeting either prompt you or start by itself. Everything is **off by default** (`schedule.enabled`, also for fresh
installs): with it off there is no timer, no calendar read, no notification and no menu item.

Available in all three editions. It reads the calendar through EventKit, read-only and with the permission the
Calendar feature already asks for (`docs/calendar-source.md`: EventKit first, no OAuth); no Accessibility or Screen
Recording permission. The call signal is the Core Audio mic-activity signal that Meeting detection uses.

## Settings

**Recording > Scheduled recording** (`ScheduledRecordingSection`), config section `schedule` in `watcher-config.json`:

| Setting | Config key | Default | Meaning |
|---|---|---|---|
| Offer to record my calendar meetings | `schedule.enabled` | off | Master switch. |
| Morning summary at | `schedule.digest_at_minute` | 480 (08:00) | Minutes after midnight, clamped to 0-1439. |
| Meetings with no choice | `schedule.default_plan` | `remind` | `skip`, `remind` or `record`. |
| Stop | `schedule.stop_behaviour` | `when_call_ends` | Or `ask_at_end`. Applies only to a recording the schedule started, see "Stopping". |
| (saved by Today's Meetings) | `schedule.series_rules`, `schedule.occurrence_choices` | empty | "Always" per recurring series; per-occurrence choices (old days are pruned). |

The section has its own "Allow calendar access..." button (macOS asks the first time; Distavo never asks by itself).
Calendars consulted are the ones in **Notes > Calendar** (`calendar.calendars`, empty = all). Distavo never writes to a
calendar.

## Which meetings count

Not all-day, not declined or cancelled, trusted (events you organise or accepted, `CalendarTrust`), and either a call
link (Meet, Teams, Zoom, Webex in the url, location or notes) or at least two attendees (`MeetingSchedule.candidates`).
Calendar text is untrusted: the url, location and notes are read only to look for a call link and are never shown or
stored; the title is shown only after `MeetingSchedule.safeTitle` and never goes into a prompt.

## Day flow

1. **Morning digest** (`MeetingDigest`, `ScheduleTicker`): at 08:00 by default, or at the first check after the Mac
   wakes, one notification "You have N meetings today" with an Open button (a tap opens it too). At most once a day (also
   across a relaunch), never on a day without meetings. No titles in it.
2. **Today's Meetings...** (menu item, only while the feature is on; also what the digest opens): one row per meeting with
   Skip / Remind me / Record automatically, and for a recurring meeting an "Always" menu that sets a series rule. Choices are
   saved at once. Meetings that have ended are dimmed.
3. **At the start** (`MeetingReminderPolicy`, checked every 30 seconds): *Remind* posts "<title> starts now. Record?" a minute
   before, with a Record button. *Record automatically* starts once the event has started **and**, with Meeting detection on,
   a call app or watched browser holds the microphone, so a 9:00 meeting whose call starts at 9:07 is not recorded from 9:00.
   No call signal within 10 minutes falls back to a reminder. With detection off it starts at the event start. An automatic
   start always posts "Recording started: <title>" saying how to stop. Never while already recording; "Pause watching" turns an
   automatic start into a reminder; after sleep it acts on wake while the event is still running.
4. **Stopping** (`ScheduledRecordingEnd`; only for a recording the schedule started: an automatic start or the Record button
   of a reminder or of the menu line; a recording you started by hand is never touched). The calendar end never stops a
   recording. Besides the silence auto-stop, the maximum length and Stop, `schedule.stop_behaviour` decides:
   - **When the call ends** (default): the recorder's call-end stop (`CallEndStop`, about a minute after the call app lets go
     of the microphone) is armed for THIS recording, **whether or not Meeting detection is on** (it reads the same read-only
     Core Audio "who is capturing" state, only while that recording runs). It needs a call that held the microphone for 90
     seconds first, so an in-person meeting, or a call you never joined, is never stopped this way. A call app is one of the
     listed apps (Zoom, Teams, FaceTime...); a call in a **browser** (Meet in Chrome, Teams on the web) only counts when
     Meeting detection's browser option (`meeting_detection.browser_detection`, off by default) is on, otherwise nothing
     is seen and the recording is not stopped by the call. The stop is the same one
     as for Meeting detection's option (the end-of-recording question follows; "after my next call" reminders become due).
   - **Ask me**: at the scheduled end ONE notification "<title> was due to end. Still recording." with Stop and Keep Recording
     (a plain tap does nothing); the same question once more 30 minutes after the first if it still runs, never a third.
     Stop is the normal stop (the end-of-recording question as usual) and works only while the recording running is still the
     scheduled one; the notification is withdrawn when that recording ends or the schedule is switched off. A recording that
     began after the scheduled end is never asked. With notifications not allowed there is no question (stop from the menu).
5. The recording is named after the event when Notes > Calendar > "Rename recordings made with Distavo" is on
   (`CalendarMatch`); the usual pipeline then produces the note.

## What the schedule will not do (review of 5 Dec 2026, `ScheduleTicker`)

- **It never records a meeting twice.** A meeting that was being recorded for 5 minutes of its own time is settled:
  stop early and nothing starts again, and no reminder follows.
- **A recording still running from the previous meeting** (under 5 minutes into this one) gives one reminder when it
  ends, never an automatic start. The recorder starting, the end-of-recording question being open and a day of
  day mode count as recording.
- **An automatic start that did not happen** (the previous question still open, microphone refused) becomes a
  reminder at the next tick. It is not retried as a start and it is not dropped.
- **A plan chosen in Today's Meetings after the reminder** counts again for that meeting.

- **Without notification permission nothing starts unseen** (`ScheduleTicker`, `notificationsAllowed`). An automatic start
  never happens; the digest is not marked as shown (it shows when notifications come back, the same day); a reminder is not
  lost: the meeting on now appears in the menu bar menu as "Now: <title> - Record" from a minute before the start to the
  scheduled end. The same line appears, with notifications allowed, for a meeting that was reminded and is not being
  recorded; it goes when you record, skip or the meeting ends. It is checked again when clicked (it can be up to 30 s old).
- **One banner per call, never a missing prompt** (`ScheduleOfferDedupe`). With Meeting detection on, the schedule's reminder
  and detection's "record this call?" banner do not both pop up, but nothing is ever swallowed. Detection's offer always
  stays (its menu item "Record this call" shows as for any offer); only its BANNER is skipped, and only when the schedule
  POSTED a reminder less than 5 minutes ago for a "Remind me" meeting with a call link that is still on. A reminder not yet
  posted holds nothing back; an in-person meeting (no call link) never touches a detection offer. The schedule's reminder is
  dropped only while detection's offer is pending right now and the meeting has a call link (never after "Not now" or a
  banner that was dismissed or timed out); the meeting then still shows as the menu line "Now: <title> - Record". So with a
  call joined 1 or 3 minutes after the start you get the reminder and the menu items; joined 7 minutes after, the reminder
  and, 5 minutes after it, detection's banner. An automatic start is not held back by a detection offer.
- **The call-end stop cannot cut a recording on someone else's call.** It is armed only for a meeting with a call link
  (an in-person meeting is never stopped by a call that happens to be on the Mac), and the listed call apps that already
  hold the microphone when the recording starts (the previous meeting overrunning) are ignored until each has released it
  once (`ScheduledCallSignal`). A Record button pressed on a stale reminder (the meeting is over) is a recording started by
  hand: not claimed, no stop, no question.

Known limits: the question at the scheduled end cannot be shown without notification permission; "When the call ends" does
nothing for an in-person meeting (use "Ask me" for those); the 30-second tick means the question comes up to 30 seconds late;
what a real calendar, a real call and real notifications do has not been checked (`docs/manual-checks-1.17.md`). A shared
calendar that other people can write to counts as yours (`CalendarTrust`), so with the default
plan set to "Record automatically" someone else's entry there can start a recording: keep the default on "Remind me".

## Your responsibility

Telling other participants that they are being recorded is yours; Distavo only shows that it is recording on your Mac.

## Testing without a calendar (DEBUG build, test home only)

Needs a test home (`DISTAVO_TEST_HOME`, see CLAUDE.md "Testing on a copy of the data") whose `watcher-config.json` has
`"schedule": {"enabled": true}`. `DISTAVO_TEST_SCHEDULE=<json file>` then supplies the events instead of EventKit (re-read
every tick) and `DISTAVO_TEST_OPEN=today` opens Today's Meetings at launch. The tick state is not saved in that mode (UserDefaults
is not redirected, so a check must not mark the real day's digest as shown). Format (`ScheduleTestEvents`):

```json
[{"id": "m1", "title": "Standup", "start_in_minutes": 2, "duration_minutes": 30, "attendees": 3},
 {"id": "m2", "series_id": "s", "title": "Weekly sync", "start": "2026-12-07T14:00:00Z", "end": "2026-12-07T15:00:00Z",
  "url": "https://meet.google.com/abc-defg-hij"}]
```

`start_in_minutes` counts from the first read. Optional: `attendees` (count), `url`, `location`, `notes`, `accepted`,
`organiser`. Entries without times are dropped.

## Verifying

Headless: `cd apple/DistavoCore && swift test --filter "MeetingSchedule|MeetingDigest|MeetingReminder|MeetingEnd|ScheduleTicker|ScheduledRecordingEnd|ScheduleChoice|SettingsPanes"`.
Manual steps (signed build, real calendar, one working day): `docs/manual-checks-1.17.md`, section "Scheduled recording".
