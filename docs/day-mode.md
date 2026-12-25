# Day mode: record the day (plan and spec, 3 Dec 2026)

Download (Direct) edition only. Off until the owner allows it on this Mac. Decisions of 23 Nov 2026:
Direct first; a session without the owner's voice can be deleted, but only once the owner switches that on (kept and marked by default, decided 2026-12-06); a Mac whose owner has not agreed stays out.

## What it does

Menu **Record the Day** (2 h, 4 h, 8 h, 10 h, until I stop). The built-in recorder runs for that long and the day is
cut into sessions; every session is an ordinary recording, so it gets an ordinary note. Nobody is asked anything
during the day: no speakers question, no silence notices, no "two meetings?" question.

## 1. Sessions (`DaySessionCutter`, pure, fed the recorder's once-a-second levels)

- A session ends after 4 minutes without sound on both channels (`day_mode.session_silence_minutes`, 1-30).
  The take is saved, the next one starts at once.
- A take in which nothing was heard is thrown away and replaced every 10 minutes, so a session never opens with
  more than 10 minutes of silence and a silent night leaves no files.
- "Quiet" is measured against the day so far, per channel, as in `TwoMeetingsSplit` rule 4 (a real room sits on
  the fixed noise gate). Until a channel has shown speech the fixed gate is used. A noise of 2 s or less does
  not end a quiet stretch as long as 80% of it is quiet. Levels that are not numbers, and time nobody measured,
  end a quiet stretch: unknown never cuts and never discards. They are not counted as sound either, so a
  stalled tick does not turn a silent take into a session.
- The recorder's microphone auto-switch, silence notices, call-end stop and level warnings are off during a day.
- A take needs 5 seconds of sound to be a session. Less is noise and is thrown away.
- The day ends at the chosen length, at Stop, or at Quit. The 8-hour limit of a single recording ends a session,
  not the day.
- Stop ends the day: the running take is saved when it holds a session and thrown away when nothing was heard.
  "Stop and delete recording" deletes the running take and ends the day. A take in which the owner typed Quick
  Notes or marked a key moment is always saved.
- If the recorder will not start the next take it is tried three times, ten seconds apart; then the day ends
  with a notification.
- Each take carries `<base>.day.json` in the work folder from its first second (so a take recovered after a
  crash is still a day session). It moves with the other sidecars.

## 2. Is the owner's voice in the session? (`DayModeVoiceCheck`, pure)

Runs in the pipeline right after transcription, before anything of the transcript is written, only for a
recording with a `.day.json` and only when day mode is allowed on this Mac.

| Verdict | When | What happens |
|---|---|---|
| present | a speaker scores 0.60 or more against the owner's remembered voice | note as usual |
| absent | the owner's voice is remembered, every speaker with 2 s or more of talk has a voice sample, and every one scores under 0.30 | session deleted when `delete_without_my_voice` is on (the default is off: kept, and the note says it would have been deleted) |
| uncertain | everything else | session kept, the note says why |

Uncertain, with the reason in the note: voice profiles are off or not in this edition; `note_owner` is not a
name; the owner's voice is not remembered; a speaker talked too little for a sample; the best score is between
0.30 and 0.60; the transcript has no speakers. Both numbers are guesses until they are measured on real days.

A speaker label is not always one person, so each label is sampled in up to 12 stretches of 10 s or more spread
over the session; one stretch that is the owner's makes the session "present".

Never deleted, whatever the voices say (kept and marked instead, review of 3 Dec 2026):

- the owner typed Quick Notes or marked a key moment in the session;
- the session was transcribed in parts (over 90 minutes): labels are per part and a part may be missing;
- the speakers come from the stereo channels (`transcribe.channel_speakers`): everybody at the microphone is
  one label. With that option on, day mode therefore deletes (when deleting is switched on) only sessions with no words;
- the session already has a note;
- the session was kept once: the decision is written into `.day.json` (`kept`) and a retry or a reprocess does
  not judge it again.

## 3. Deletion (`DayModeDisposal`)

Only with `day_mode.delete_without_my_voice` on (off by default). What follows is what happens then.

Absent, or a session with no words at all: the recording, the work WAV and every sidecar of that base (the
kinds listed in `DayModeDisposal.sidecarKinds`, so a neighbour named `<base>.v2` keeps its files) are removed
for good (not moved to the Bin). No transcript, note or sample of it is written. One line stays in
`day-mode-ledger.json` (work folder): start time, length, the reason. No names, no text. The day log lists them
under "Day mode".

`day_mode.delete_without_my_voice` is OFF by default (decided 2026-12-06): absent from a config, or on a fresh
install, it is off, and a session in which the owner's voice was not heard is kept, with a line in the note saying
it would have been deleted. Deleting needs the owner to switch the key on in Settings (a config that already holds
`true` keeps it; there is no migration of configs that already saved `true`: day mode has not been released and the only such config is the owner's, where it is off). Use the off state to check the rule on real days first.
A one-off "Process a recording with…" run never deletes.

A kept session with no words (deleting is off, or the session is protected) has nothing to make a note from.
It is not a failure: it is set aside like a too-short recording (`.tooshort` marker, reason
`DayModeDisposal.keptWithoutWords`), with a log line and no notification. The menu lists it with the too-short
recordings, which can be moved to the Bin from there.

**The word floor.** The same is done for a day session with words but nothing to make a note from, whether deleting
is on or off (the voice check comes first), unless the owner typed Quick Notes or marked a key moment in it, or it
has a note already:

- under 15 words in all (`DayModeDisposal.minWordsForNote`, 2026-12-16; reason `keptWithFewWords`);
- **near-wordless** (2026-12-24): under 100 words in all AND under 8 words a minute of the take
  (`isNearWordless`). The reason, and the log line, carry the numbers: `day mode: 57 words in 600 s, almost no talk;
  the recording was kept`. When the take's length cannot be read, only the 15-word rule applies.

The measurement (92 real day-mode takes of 17 to 24 December 2026, counts only): in an empty room the microphone's
hiss sits between the cutter's gate (0.003 RMS) and its ceiling (0.008), about 200 of every 600 s count as "sound",
and a 10-minute take is kept every 10 minutes all night (45 in one evening). Loudness cannot separate them (of 58
takes with under 5 s over the ceiling, two were real meetings of 745 and 955 words with 0 s over it), so
`DaySessionCutter`'s thresholds and discard rules are unchanged. Words can: the empty-room takes came to 19 to 57
words in about 600 s (at most 5.7 a minute, invented or stray), 16 of which became notes; real sessions had 9 or
more words a minute, or 100 or more. So the takes are still recorded, transcribed and kept; they just get no note.
"Process now" clears the marker, and the same rule sets the session aside again. Ordinary recordings are not
affected.

## Empty rooms: asking before transcribing (`SpeechGate`, `day_mode.skip_silent_takes`)

Off unless switched on (Settings > Recording > Day mode, "Do not transcribe takes in which nobody speaks"). The word
floor above needs a transcript first, so an empty room still costs language detection and a transcription. With this
option a voice-activity detector listens first.

**Detector.** The pyannote segmentation model (FluidAudio, about 6 MB) that the voice check already downloads; no new
dependency and no download of its own. Without that file (remembered voices never used on this Mac) there is no
answer and every take is transcribed as before.

**Rule** (header of `SpeechGate.swift`). A run of speech starts at probability 0.8 and lasts until it falls under
0.65; runs under 0.25 s do not count. "Nobody spoke" only when the runs add up to under 5 s AND the longest is under
2 s. No answer, an unreadable value, an unknown length or a detector that did not cover the whole take mean
"unknown": transcribe. "The whole take" is the longer of the recording's own length and the work WAV's, so a work WAV
cut short by a crash is transcribed, never set aside.

**Which takes.** Only a day-mode take (`.day.json`, permission on this Mac) with no Quick Notes, key moment or
`takeProtection`, not already kept and without a note. A one-off run with a chosen engine is never gated.

**What happens.** The session is first marked kept in its `.day.json` (if that cannot be saved, the take is
transcribed as usual), then the take is set aside as `.tooshort` and its recording is **kept**, also with
`delete_without_my_voice` on (an empty take that would have been deleted after transcription now stays). The log
line has numbers only. Only "Process now" transcribes it, and it is then never deleted: a Settings save, "Retry
failed" and "Use local Ollama" leave it set aside. The word floor above still applies: if it gets a note, the note
says the voices were not checked; if it has too few words, it is set aside again, and like any take set aside by the word
floor it is then transcribed again by the next Settings save or retry.

**Measured** (2026-12-24, one Mac, read-only: 125 of 168 day takes still had their recording; 43 did not and are not
measured). "Speech" and "longest" are seconds at the thresholds above.

| Takes | n | Speech min / median / max | Longest run min / median / max | Skipped |
|---|---|---|---|---|
| Near-wordless (the word floor's rule), one without a transcript included | 45 | 0 / 0.8 / 80 | 0 / 0.7 / 13.9 | 31 |
| Short real (under 100 words, 8 or more a minute) | 6 | 17 / 29 / 48 | 3.2 / 6.7 / 12.6 | 0 |
| Real note (100 words or more) | 74 | 27 / 912 / 7728 | 3.3 / 18 / 75 | 0 |

No real note was within 5.4 times of being skipped, no short real session within 3.4 times. The 14 near-wordless
takes it lets through are still set aside by the word floor after transcription. The detector ran at about 500 times
real time. The limits are one Mac and one week of one owner; `SpeechGateMeasureLiveTests` repeats the measurement.

Repeated the same day on the 128 takes then on disk (70.5 h): 0 of 74 real notes and 0 of 6 short real sessions
skipped, with the same margins; 33 of 48 near-wordless ones skipped. The work WAV's length was within 0.05 s of the
recording's on every take, so the whole-take check above costs nothing on real files.

## 3a. What the log says (numbers only)

Added after the first real day (4 Dec 2026), when the verdicts had to be measured again by hand.

- Per judged session, one line from `DayModeVoiceCheck.logLine`: the verdict, the best score against the
  owner's voice, how many speakers and stretches were compared, and what was done. For example
  `Day mode check: your voice was not heard, best 0.11, 2 speakers, 9 stretches compared; kept and marked`.
  No name, no speaker label, no word of the transcript.
- Per take that ends, one line from `DaySessionCutter.levelSummary`: the length of the take, how many seconds
  counted as sound and how many of them were sound only by the day's own quiet limit (under 0.008), the quiet
  limits in use, and the 10th and 90th percentile level of the day so far per channel. This is what a change
  to the cutter's limits has to be argued from.

## 4. Settings and the per-Mac permission

`day_mode` in the config file:

- `allowed_machine`: empty = off (every existing config and every fresh install). Settings > Recording >
  "Day mode" asks one question ("This Mac is mine, or its owner has agreed to all-day recording") and stores a
  hash of this Mac's hardware id. A config copied or migrated to another Mac does not match, so day mode is off
  there until someone answers the question on that Mac.
- `allowed_on`: the date of that answer.
- `session_silence_minutes`, `delete_without_my_voice` (off unless switched on).
- `skip_silent_takes` (off unless switched on; "Empty rooms" above). It does something only when the voice model is
  already on this Mac. A settings file cannot switch it on without a tick.

Without the permission the menu has no day-mode item, the recorder writes no `.day.json`, and the pipeline
deletes nothing.

## 5. Edition gate

All app code of day mode is inside `#if EDITION_DIRECT`: the menu, the Settings section, the recorder's day
loop and the pipeline hooks (`PipelineDeps.dayModeAllowed` and `speechActivity`, nil elsewhere). The pure logic in DistavoCore is
compiled into every edition and does nothing there. `ops/pre-tag-check.sh`-style gate: the App Store binary
must not contain the string "Record the Day".

## 6. Marks in a day take (`live_assist.day_mode`)

The option is switched on in Settings or by **Live Assist…** in the menu during the day (marks count from that
moment; `docs/live-assist.md`, "Switching it on during a recording"). With the option on, a day take takes new-meeting marks, the owner's and the automatic ones (call app starting or
ending; one numbers-only log line each). The take is cut at its end, on any end except Quit and a stop for a write
failure, which save it whole:

- `NewMeetingMarks.plan` decides as for any recording (every part at least 30 s), then
  `SplitPlan.withoutSilentParts` gives up any cut that would leave a part with under 5 s of sound: a call in a
  quiet room marks both its ends, and neither silence should be a recording. The log line says how many cuts
  were given up for each reason.
- The cut runs on a background task beside the take that now records, one take at a time. The finished take is a
  closed `.part`, the new names lie before the next take's, and start-up recovery runs only at launch. A quit
  during the copy leaves the whole take as one `.part`.
- Each part is a day session of its own (`DaySessionParts`: its own `.day.json`, written before the cut, with the
  part's start). No speakers question and no notification.
- What kept the whole take keeps every part: with Quick Notes, a key moment or a take over 90 minutes, no
  part is deleted by the voice rule (each is still judged, and its note says why it was kept).
- Each part is matched with the calendar on its own stretch; an event goes only to the part it overlaps most, and
  a part with none keeps its name.
- A cut that fails with audio at risk (the second half cannot be named) is the one thing day mode notifies: the
  take is put back whole, or the half is saved under the next free recorder name.
- No room to cut: saved as one, one log line, no notice.
- Typed people go to the part in which the field was last edited (`routeSidecars`, any split).

## Testing

A DEBUG build on a test home records from a file (`TestTape`): `DISTAVO_TEST_CAPTURE_AUDIO=<stereo wav>`,
`DISTAVO_TEST_CALL=<from>-<to>` (seconds of the file), `DISTAVO_TEST_MODELS_DIR=<folder>` (the Fast model goes in
`<folder>/parakeet/parakeet-tdt-0.6b-v3`), `DISTAVO_TEST_OPEN=day`, `DISTAVO_TEST_STOP_AFTER=<seconds>`.
No microphone, tap or call app is touched. Put `watch_enabled: false` and the global shortcuts off in the test
config, so the copy neither processes files nor takes a shortcut from the installed app.
Switching live assist on during such a run: `DISTAVO_TEST_LIVE_STEPS` (`docs/live-assist.md`, "Testing on a copy").

## Not in this step

Pause for a private stretch, the red dot with the day's elapsed time, cutting when a call starts or ends without
Live Assist, calendar-based
cuts, the end-of-day review window, solo-note template per session (the opt-in `non_meeting_guard` already
does this per recording), one loaded transcription model for the whole day (task 4019: the engine still loads a
model per file, about 50 MB growth per session; quit and reopen after a long day).
