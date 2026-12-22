# Live Assist in day mode: design (2026-12-22)

Branch `lane/day-live-assist` (from `lane/next-1.26`). Decided with Marc on 2026-12-22; the four numbered
decisions below are his, the rest are calls made while writing this and are marked "call".

## Why

Marc records the whole day ("Record the Day"). When a call happens inside that day he wants the same live
help an ordinary recording gives (live text, catch-up, Ask, cue cards, open question, talk balance, points
to cover), and he wants the day to know where one meeting ends and the next begins, by itself or because he
said so. Today Live Assist is blocked in day mode (`LiveAssistPolicy.isOff`, `StatusMenu`), "Mark New
Meeting" is off in day mode, and back-to-back meetings without 4 quiet minutes end up in one take.

## Goals

1. Live Assist runs during a day recording, as ONE session for the day: the panel and its text survive the
   change from one take to the next.
2. A change of meeting is marked by the owner (menu, shortcut, panel button) or by a call app taking or
   releasing the microphone. A marked meeting becomes its own recording and note.
3. From the live panel the owner can mark a key moment, mark a new meeting and get to the people field.
4. Everything is behind one new option, off on decode and for fresh installs, Direct edition only.

## Non-goals

- Languages other than English (the `LiveAssistPolicy` language rule is unchanged).
- Telling people apart live. In a room with one microphone every line is "me"; talk balance and the open
  question only mean something on a call. Say so in the docs, change nothing.
- A calendar event starting never sets a mark (decision 2).
- Changing `DaySessionCutter`'s rules, the day-mode voice check or its deletion rule.
- The App Store and Setapp editions.

## Anti-goals

- Losing audio at a meeting change. A mark never restarts the recorder.
- Hiding the live panel from screen sharing (decided 2026-12-04; stays visible). Hence nothing private
  (names, notes, points) is typed or shown in it.
- A live model running for 8 hours on a day spent alone.
- Any change when the option is off: no timer, menu item, mark, log line; prompt and note byte-identical.

## Marc's decisions

1. A call app taking or releasing the microphone sets a new-meeting mark by itself: **yes**.
2. A calendar event starting sets a mark: **no**. It may only label the divider line in the panel.
3. Live transcription runs only while the panel is open or a call is on, not all day: **yes**.
4. A marked meeting becomes its own recording and note: **yes**.

## Approaches considered

- **A. Lift the block and nothing else.** Every take change (4 quiet minutes, the 10-minute silent roll)
  would close the panel, wipe the text and reload the model. Rejected.
- **B. A mark cuts at once by restarting the recorder** (the internal path `countManualSession` +
  `stop(.daySession)` + `startNextDayTake` exists). Simple, but the gap between takes is unmeasured and a
  mark pressed mid-sentence would lose words. Rejected (anti-goal).
- **C. Chosen: a day-long live session over per-take audio, and marks that are cut when the take ends.**
  The panel, the transcript log and the catch-up/Ask state live for the day; the audio feed is re-attached
  at each take; marks reuse `NewMeetingMarks.plan` / `SplitPlan` / `TwoMeetingsSplit.splitPart`, which are
  lossless and tested.

## Design

### Option

`live_assist.day_mode` (bool; off on decode, for a wrong type and for fresh installs). It counts only with
`live_assist.enabled` on and in a day recording that day mode itself allows. `LiveAssistPolicy.isOff`
becomes: master switch off, or a day take with this key off. Add it to `FeatureCatalog` (requires
`live_assist.enabled`; Direct only; `needsRecorder`), to `ConfigTransfer` as its rules require (it can start
the live model download: check the `download.models` consent group covers it), a toggle in the Live Assist
settings section with one sentence, and a tour step `since: "1.26.0"` (Direct only).

### The day session (call)

- `LiveAssistController` gets a day scope: the panel, `LiveTranscriptLog`, catch-up and Ask state, cue-card
  cooldowns and the coach are created when the day's live session first becomes active and end when the DAY
  ends (every day-end path: Stop, delete, the day's time limit, quit, storage stop, a failed take start
  after its retries). A take ending (`.daySession`, silent roll, length cap) does NOT end them.
- At each take change the audio side is detached and re-attached to the new recorder (sink, ring,
  resampler follow that recorder's rate). The transcriber may be recreated per take (the cached model load
  is under 0.2 s, `docs/live-transcript-spike.md`); what must not happen is the panel closing or the text
  being wiped. Lines keep wall-clock times so they stay in order across takes.
- The panel shows a divider line at each meeting change (a take change after quiet, or a mark): the clock
  time, and "New meeting". If scheduling is on and a trusted event is running now, its `safeTitle` may be
  added (`Text(verbatim:)`, never in a prompt); if that is not cheap, the time alone is fine.
- Catch-up and Ask read the text since the last divider by default (a catch-up across yesterday's standup
  and this call is noise). (call)
- Live text is still never written to disk or to the log.

### When the model runs (decision 3)

Pure rule in Core, fake clock, tested (`DayLiveActivity` or similar): live transcription is ACTIVE while
the panel is open or a listed call app holds the microphone (`CallEndStop.callActive`); it goes idle 60 s
after both are false (call) and the transcriber is released. A call starting activates it WITHOUT opening
the panel (the panel is visible in screen sharing); the menu's "Live Assist…" opens it. Text starts at the
moment of activation: nothing before it is transcribed live, and the panel says so in one line when it
opens on an empty session ("Live text starts now"). `callActive` unreadable (nil) = not a call.

### Marks in day mode (decisions 1 and 4)

- With the option on, a day take accepts new-meeting marks: "Mark New Meeting" in the menu and in the
  panel, and the existing hotkey if `new_meeting_hotkey_enabled` is on. `recording.new_meeting_marker`
  need not be on for day takes (call: one switch, not two); ordinary recordings are unchanged.
- Automatic marks, pure rule in Core with a fake clock (`DayCallMarks` or similar): a mark when a listed
  call app takes the microphone after none held it for 30 s, and a mark when the last one has released it
  for the same grace `CallEndStop` uses. A double within 2 s of any mark is one mark (existing rule). One
  numbers-only log line per automatic mark.
- At the end of the take (any take end, including the day's end, except quit and a storage stop, which
  save as one as today) `NewMeetingMarks.plan` decides and the take is cut through the existing path.
  Each part is a day session of its own: its own `.day.json` (start = the part's start), so the voice
  check and the too-short rule apply per part; sidecars routed by `routeSidecars`; **no speakers question,
  no notification** (day mode asks nothing; the one exception is a cut that fails with audio at risk).
- **Protection is the whole take's** (`DaySessionParts.write`): Quick Notes, a key moment or a take over 90
  minutes is recorded on every part (`DaySession.takeProtection`): each part is still judged, none is deleted.
- **Typed people** go to the part in which the field was last edited (`ScratchpadNotes.peopleAt`; without a
  time, the first part). The same rule holds for any split.
- **Calendar**: each part is matched on its own start and length (`CalendarMatcher.bestPerPart`, the existing
  rule), and an event is offered only to the part it overlaps most. A part with no event keeps its name.
- **A second half that cannot be named** (any split): the rename is retried, then the take is put back whole
  (a hard link, no copy), then the half gets the next free recorder name and goes to the pipeline. The cut is
  not counted, one log line, one notification.
- **The next take must start without waiting for the cut.** Today `cuttingParts` refuses a start while
  parts are copied; in day mode the copy has to run off the main actor beside the next take. If that
  cannot be done safely (two writers, the hidden `.split-*.part` names, start-up recovery), stop and
  return `ESCALATE:` with what blocks it; do not fall back to approach B silently.
- No room to cut (`SplitPlan.hasRoomToCut`) = saved as one, one log line, no notice.

### Panel buttons

A row in `LiveAssistPanel`: **Key Moment** (same action as the menu), **New Meeting** (only where a mark is
accepted), **People…** (opens Quick Notes with the people field focused; Quick Notes stays hidden from
sharing). In an ordinary recording the row shows Key Moment and People…, and New Meeting when
`recording.new_meeting_marker` is on. Each button has an accessibility label. (call)

### Found on the way, not part of this change

- `docs/live-assist.md` says other stops let the transcriber's tail finish; the code cancels on every
  stop. Fix the sentence in the doc.
- Quick Notes closes at each take end. With People… in the panel this will be noticed; keep the Quick
  Notes panel open across day takes if it is a small change, else list it in the report.
- `endSilentDayTake` looks only at note lines and key moments, not at typed people. Leave it; report it.

## Tests

Core, headless, in the suite: the policy with the new key (off = as before for every existing case), the
activity rule, the automatic-mark rule, day-take marks through `NewMeetingMarks.plan` into parts with
their `.day.json`, catch-up/Ask reading since the last divider, the `FeatureCatalog` and `ConfigTransfer`
walks, the tour test. Prompt digests unchanged with the option off.

App: type-check and a Debug build of all three editions; `ops/pre-tag-check.sh` still passes (the other
editions carry no menu item or toggle). A test-home run without a microphone: extend the existing hooks
(`DISTAVO_TEST_OPEN=live`, `DISTAVO_TEST_LIVE_AUDIO=<wav>`) with a day variant so the panel can be seen
surviving a take change and a mark producing two parts.

**Never run against the real data, and never stop or signal the installed Distavo: a real day recording
is running on this Mac.** Test home only (`DISTAVO_TEST_HOME`), a Debug copy under another bundle id.

## Docs

`docs/live-assist.md`, `docs/day-mode.md`, the manual checks ("Live Assist in day mode": a real call, a
real mark, screen sharing, 8 hours), one paragraph in `CLAUDE.md`, What's New only if every edition has it
(it does not: Direct only, so no What's New line).

## Left to the builder

Names of the new types, where the day scope lives inside `LiveAssistController`, how the feed is
re-attached, the exact log lines (numbers only), the wording of the two panel lines and the settings
sentence (plain, true per edition).
