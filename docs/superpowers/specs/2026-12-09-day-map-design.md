# Day map: one long recording becomes its conversations and a day log

Design, 9 Dec 2026. Status: approved by the owner on 9 Dec 2026, with the amendment near the end. Evidence and the six decisions:
`docs/drafts/2026-12-08-day-map-proposal.md`. Approved there: the day map at Stop (1), one day log for solo
stretches (2), ending a take on sleep / lock / midnight (3), no join-sound detection (4), no chunked recorder
first (5).

## Why

The owner leaves the recorder on for a working day. On 8 Dec 2026 a take of 7 h 12 min held three
conversations, a 7-minute one, two long stretches of talking to coding assistants, and lunch. The app asked
"Was this two meetings?" and cut once, at lunch. Both halves got one speakers question and one note each, so
each note mixes a meeting with hours of dictation.

Measured on three days (4, 7, 8 Dec): silence does not separate such a day (75 quiet gaps of a minute or more
on 8 Dec, 20 of them over 4 minutes), but how densely people talk does. Conversations: 78-96% of seconds
active. Solo stretches: 3-35%. A 5-minute density rule found 14 blocks; 12 are conversations by their
transcripts; the 2 wrong ones are dense dictation that the transcript exposes (one voice, no questions).

## Goals

- A long take ends as: one recording and note per conversation, one "day log" recording and note for all the
  solo stretches, nothing transcribed for silence.
- The owner sees the proposed map and corrects it in one window, at Stop.
- A recorder forgotten overnight ends its take by itself (sleep, lock, midnight, the 8 h cap) and that take
  is cut like any other. Outside day mode nothing starts a new take, so a forgotten week is ONE take of at
  most 8 h and then nothing: that is the safe answer, and day mode is the tool for "every day".
- Each conversation gets its own speakers question and speaker count.

## Not goals

- Join sounds, calendar or "which app holds the microphone" as inputs (the calls of this owner run on another
  computer; decision 4).
- Chunked, crash-safe recording (decision 5). The 8 h cap and `.part` recovery stay as they are.
- Changing day mode's cutter or grouping day mode takes (a later phase; day mode takes never get a day map).
- Recognising topics inside a conversation.

## Must never happen

- A cut inside a dense block, or anywhere but a quiet second.
- A frame of audio lost: every frame of the take is in exactly one output file, silence included (it goes
  with the part before it; `TrailingSilence` trims it in the pipeline as today).
- Anything automatic that cannot be undone from the files on disk: every cut writes `<base>.daymap.json`
  (the take's name, each output's ranges in the take), so the take can be rebuilt frame for frame from its
  parts. A "join back" command is not in this design; the record that makes it possible is.
- A change for anybody with the option off: no window, no sidecar, no log line, byte-identical notes.

## Approaches considered

1. **Cut the take at Stop from the levels, check with the transcript afterwards (chosen).** The recorder
   already keeps one level per second per channel (`TwoMeetingsDetector.samples`) and an N-part lossless cut
   exists (`SplitPlan`, `cutParts`, `finishHalves`, built for Mark New Meeting). Each part then runs through
   the unchanged pipeline. Cheap, and the speakers question is asked per conversation before transcription,
   which is what `TwoMeetingsSplit` was built for.
2. **Transcribe the whole take, then cut the note.** Best classification (voices and questions are known
   before cutting), but one speaker count is forced on the whole day, which is the bug `TwoMeetingsSplit`
   fixed, and a 7 h take is transcribed before the owner sees anything.
3. **Keep the take whole and make notes from time ranges of it.** No copies, fully reversible, but every
   feature keyed to "one recording = one base" (sidecars, transcript window, regenerate, voices, compaction)
   would need ranges. Too wide a change.

## How it works

### 1. The rule (`DayMap.swift`, DistavoCore, pure, header = spec)

Input: the samples `TwoMeetingsDetector` already holds, plus the take's duration. Output: `DayMap` = ordered
blocks covering the whole take, each `conversation`, `solo` or `silence`.

- A second is **active** when either channel is over its threshold. Thresholds per channel exactly as
  `TwoMeetingsSplit` rule 4 (geometric mean of the 10th and 90th percentile second, never under the gate; a
  channel without speech is ignored). Unmeasured seconds are active (unknown is never quiet).
- **Density** = share of active seconds in a centred 5-minute window.
- A **conversation** opens where density reaches 50% and closes where it falls to 25%; it is trimmed to its
  first and last active second and must last 5 minutes.
- Between conversations: a stretch with under 20 active seconds, or a quiet gap of 10 minutes or more, is
  **silence**; the rest is **solo**. A solo stretch shorter than 2 minutes between a conversation and a
  silence joins the conversation.
- **Cut points**: one per boundary between blocks of different kinds, placed in the longest quiet run inside
  the boundary zone, `keepSilence` (10 s) before that run ends, as `TwoMeetingsSplit` rule 7. No quiet second
  in the zone = the two blocks stay one part, labelled by the larger.
- Adjacent parts must each keep 30 s (the `NewMeetingMarks` minimum).
- The numbers (5 min, 50%, 25%, 5 min, 10 min) are `DayMap.Policy` fields. They were set on three days of one
  owner; the header says so.

Tests: synthetic level sequences shaped on the three measured days (no real levels in the repo: it is
public). The script that produced the evidence moves to `tools/noise-study/daymap.py`.

### 2. At Stop

Option `recording.day_map` (off on decode and for fresh installs). With it on, and a take of 60 minutes or
more whose map has at least two parts that are not silence:

- The map replaces "Was this two meetings?" for that take (with the option off, that question is unchanged).
- A plan from the owner's own marks (`NewMeetingMarks`) still wins: marks set = no map, as today.
- **Window** (non-modal, like `MicChooserPanel`, because a modal stops the recorder tick of a new recording):
  a horizontal timeline with clock times, one coloured band per block, and a list under it:

  ```
  10:06-10:29  Conversation   23 min   [Conversation v]
  10:29-12:56  Solo          146 min   [Day log      v]
  12:56-13:42  Conversation   46 min   [Conversation v]
  13:42-14:03  Silence        21 min   [Leave out    v]
  ...
  [Save as One Recording]                       [Cut and Save]
  ```

  Per row the owner can change the kind, or merge it with the row above. Boundaries are not draggable in the
  first version (my call: merge and re-label cover the three measured days; dragging needs a waveform).
  Return = Cut and Save. Closing the window = Save as One Recording. It closes itself as "save as one" when
  a new recording starts and after 10 minutes without an answer.
- **Cut and Save**: a new single-pass writer, `DayMapCut` (reviewer's finding: `cutParts` rewrites the head
  once per cut, and a day has up to 15 cuts of a 5-10 GB take; and solo parts are not adjacent, so they
  cannot be one contiguous cut). It reads the take once and streams each range into its output file
  (one per conversation, one day log that receives every solo range in order), in the take's own format
  through the same file settings as `RecordingSplit.cut`. Outputs are written under hidden `.split-*.part`
  names; when the frames written add up to the take frame for frame, the outputs are renamed and only then
  the take is removed; any failure removes the outputs and saves the take as one. Free space: the existing
  `SplitPlan.hasRoomToCut` (the outputs together are the take's size). Rule 8 of `TwoMeetingsSplit` stays:
  file and tick clock more than 5 s apart = saved as one (measured on the 8 Dec take: 1 s apart after 7 h
  12 min).
- Each conversation part is named by its own start and gets the speakers question once, later parts never
  pre-filled (`finishHalves`, which learns to skip the question for the day log).
- Quick Notes lines and key moments are routed to the part that holds their time, re-timed to that file
  (`routeSidecars` per range; through the day log's offsets for a solo stretch). Typed `people` stay with the
  first conversation.
- **Silence** rows: the audio stays in the part before it. "Leave out" only means no part of its own.
- Non-interactive stops (silence stop, 8 h cap, sleep/lock/midnight from section 4): see section 5.
  Quit and a storage stop save as one, as for marks.

### 3. The day log

All `solo` parts of one take become ONE recording, written by `DayMapCut` under the recorder's ordinary name
for the first solo stretch's start (`Meeting <date> <time>.wav`, so everything keyed to the recorder's exact
name keeps working: start evidence, compaction, convert-to-16-bit, recall aids, `isRecorderTake`). What makes
it a day log is `<base>.daylog.json` in the work dir (for each stretch: offset in the file, clock time it
began, length). No speakers question: the participants line is the owner's configured name alone, or empty
when none is configured.

- Pipeline unchanged. `NoteAssembly` adds, only when the sidecar exists, a clock-time heading per stretch
  in the note and one footer line. The summary uses a bundled template `day_log` (what I worked on, decisions
  I dictated, open tasks), chosen like a pick on the sheet.
- `.daylog.json` and `.daymap.json` are per-base sidecars: they move with `moveSidecars` and are listed in
  `DayModeDisposal.sidecarKinds`.
- The note's title starts "Day log" (from the template), not the file name.
- A take with one solo part still gets the day-log name and template.

### 4. Second look after transcription

In `Pipeline.processOne`, after diarisation, for a part that came from a day map (`<base>.daymap.json`:
kind, the take it came from):

- A **conversation** part with one voice of 30 s or more and under 2 questions per 10 minutes: the note's
  warnings and footer say "Day map: this looks like solo talk, not a conversation". Nothing is moved.
- A **day log** with a stretch of 3 minutes or more that has two voices of 30 s each and 4 or more questions
  per 10 minutes: the note says "Day map: 17:10-17:17 looks like a conversation" and the Notes window's
  existing Split Recording… action is where the owner acts.
- Deterministic, from the timed segments. Never rewrites, moves or deletes anything.

### 5. Takes nobody was there to answer for

A take of 60 minutes or more that ended by the 8 h cap, a silence stop, or section 6's rules: the proposed map
is applied without the window, only when every cut point sits in a quiet run of 60 s or more; otherwise the
take is saved as one. One log line (numbers only) and one notification ("Saved as 3 conversations and a day
log"). Reason: nothing is lost by a cut, and a forgotten day should not wait for a click. The pieces can be
joined again only from the `.daymap.json` record, by hand, so this is its own switch:
`recording.day_map_unattended` (off everywhere). With it off such a take is saved as one, exactly as today;
the levels are gone with the recorder, so there is no map for it later (Notes > Split Recording… remains).
The same after a crash or a quit: start-up recovery saves the `.part` as one.

### 6. Ending a take by itself

Option `recording.end_on_sleep` (off on decode and for fresh installs):

- System sleep or lid close: the take stops through the normal stop path, at once.
- Screen locked or display asleep for 5 minutes: the same. Not at once: a locked screen during a call on the
  other laptop is normal.
- Midnight: the take stops and, only in day mode, the next starts.
- Each is a `StopReason` of its own that asks nothing (like `.storage`), posts one notification, and is not
  a call somebody ended (`AskLaterPolicy.countsAsNextCall` false).
- Nothing restarts a recording on wake outside day mode.

## Amendment, 9 Dec 2026 (owner's feedback after approval, and the research)

The owner approved the design and added three things: show who spoke when as coloured bars (as Teams'
recap does), show the plan of the day and let him say who was in each conversation while it is being
transcribed, and at the end check whether the same voice is in two conversations so the voice record is a
good one. Research: `docs/research/2026-12-09-day-map/` (14 products, 11 open-source projects read in source,
the methods literature). What it changed:

### A. One window for the whole day, and no question that blocks (replaces the modal questions of section 2)

Reading the code showed that `finishHalves` asks the speakers question in a modal alert once per part: a day
of seven parts would be seven alerts in a row, each stopping the one-second tick of a new recording. So for
a take cut by the day map:

- **Cut and Save** publishes every part at once and asks nothing. The parts go to the queue in order.
- The map window then becomes the **day window**: one row per part with its state (waiting, transcribing,
  done), and for each conversation a "Who was there?" field. Typing a name saves that conversation's
  participants sheet (`SpeakerHints`, merged as `LateAnswer.merged` does). Saved before that part's turn in
  the queue: the pipeline reads it as usual. Saved after: the existing late-answer path regenerates the note
  and keeps the `.prev-` copy. Nothing new is invented for this; it is Names Later without the reminder.
- Limit, stated in the window: the number of speakers and the spoken language are inputs of transcription
  and cannot be given late. Day-map parts use automatic speaker count.
- The window can be closed and reopened (menu "Day Map…", shown only while a day's parts exist); it is
  rebuilt from the `.daymap.json` records.

### B. Who spoke when (`SpeakerBands.swift`, pure)

Once a conversation has its timed transcript, its row shows a band: one lane per speaker, a bar where that
speaker talks. Every product that documents this uses a row per speaker (Teams, Gong); none documents how
they merge or cap, so these are our calls:

- Same speaker's segments closer than 1 s are one bar (screenpipe merges under 0.75 s).
- Lanes ordered by talk time; at most 6 lanes, the rest folded into "Others" (`ConversationStats` already
  folds minor speakers).
- Colours from the eight-colour Okabe-Ito palette (distinguishable with colour-blindness). A NAMED person
  keeps one colour in every conversation and on every day (a stable hash of the name; Sonix does this);
  an unnamed `SPEAKER_nn` takes the next free colour by talk time.
- The talk share per speaker is written beside the lane. Clicking the band opens the transcript window for
  that conversation at that time.
- The same view is reused later in the transcript window; not in this design.

### C. The same voice in two conversations (not in the App Store edition; needs `transcribe.voice_profiles`)

When the last part of the day has its note, the day window offers "Check Voices Across These
Conversations". It runs the existing Name Voices scan on exactly those conversations
(`VoiceReview.group` already groups a voice across meetings and never puts two speakers of one meeting in
one voice). For each voice found in two or more conversations the window says so ("the same voice at 10:06
and 12:56") and naming it once names it in each, through the ordinary rename.

`VoiceRecordQuality` (pure) says, before "Remember this voice" is ticked, whether the day's samples make a
good record, with the numbers: speech alone in 2 or more conversations, 30 s or more in each, and every
pair of per-conversation samples at 0.65 similarity or more. The bars come from omi's source (teach only
from 30 s, "recurring" only from two conversations, every pair of clips close) and FluidAudio's; they are
set for other thresholds than ours and must be checked on the owner's recordings before anything relies on
them. A voice heard in one conversation only is "one meeting: a guess", as today. Nothing is stored
without the tick. Wording follows Teams' consent model: opt in, delete any time.

### D. What the open-source rules changed in section 1

- Adopted: join blocks a short lull apart BEFORE dropping short ones (pyannote's order).
- Not adopted, and why: closing only after a sustained time under 25%, an opening on a very dense short
  window, a closing threshold that depends on a block's age (screenpipe, hyprnote). Each is a plausible
  improvement; none can be judged on three unlabelled days.
- Nobody else uses a share of active seconds: omi cuts on a silence timeout (120 s default) and its own
  users report meetings split at pauses; its newer pipeline hands pauses of 2 minutes or more to an LLM and
  cuts hard only past 5 minutes. Our rule is untested outside these three days.
- The literature's warning: the best published conversation finder from voicing alone found 63.5% of
  hand-labelled conversations (87.5% of those over a minute), and annotators agreed with each other 54% of
  the time. So the map must stay a proposal, and the rule should be scored (Pk, WindowDiff, boundary
  F1 at 60 s) once the owner has corrected a few days in the window: the corrections are the labels.

### E. Not taken

Telling the far end from the owner on one microphone by cheap signal processing (weak evidence), topic
chapters inside a conversation, LLM titles for rows before a note exists (the row shows its clock time,
then the note's title).

## Phases (each shippable alone, behind its switch)

1. `DayMap` rule + tests + the script in `tools/`. **Done, 9147082a.**
2. `DayMapCut` (one-pass writer, records, sidecar routing), day-log sidecar, note headings, template.
3. `SpeakerBands`, the second look (section 4), `VoiceRecordQuality`: pure, tested.
4. App: option, Stop path, the day window (A, B), menu item.
5. App: voices across the day (C).
6. End on sleep / lock / midnight (section 6).
7. Unattended map (section 5).

## Left to the builder

Window layout details, colours, wording of notices and log lines, the `day_log` template text, file names of
tests, how `DayMapCut` shares code with `RecordingSplit.cut`.

## Calls made by the writer, not by the owner

No draggable boundaries in the first version; marks win over the map; the day log keeps a recorder file
name; one-pass writer instead of repeated cuts; the 5 s clock rule stays; a forgotten week outside day mode
is one take; synthetic test levels only.

## Not verified

The rule has run on three days of one owner, checked against transcripts, not hand labels. Nothing in
sections 2-6 exists. Recorder behaviour at sleep has never been measured in this app.

## Asked for on 9 Dec 2026, for another day (not built)

- **Working hours:** start recording by itself at the start of the working day and stop at its end (his example:
  9 to 5), by default on working days. Fits phase 6 (ending a take by itself); the start is new.
- **Usual meetings:** a very short list the owner types once, "usually at this hour I have this kind of meeting
  with these people". Used as a hint only: to pre-fill "Who was there?" and the template of a conversation the
  day map finds near that hour, never to cut. Must be very simple to enter.
