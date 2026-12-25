# Live assist and note options

Two groups of opt-in features. **Live assist** works while the built-in recorder runs: live text of the call, the
owner's own cue cards, "Catch me up" and "Ask about the call", plus a recording notice for the call chat. The
**note options** add sections to the finished note. Every key is off for a config predating it and for fresh
installs; with them off, nothing changes.

Boundaries that hold for all of it: nothing answers on the owner's behalf, nothing hides a window from screen
sharing (the Live Assist panel is an ordinary window on purpose), nothing looks at faces, gaze or emotion, and
nothing leaves the Mac except a request to the owner's own local Ollama server.

## Live assist

Settings > Recording > Live assist. Each Swift file's header comment is its spec; this page is the overview.

### Options

| Key | Default | What it does |
|---|---|---|
| `live_assist.enabled` | off | Master switch. While the built-in recorder runs, a floating Live Assist panel opens with the call as text. The helpers below count only when this is on (`cueCardsOn`, `catchUpOn`, `askOn`), so one switch turns everything off without forgetting the choices. |
| `live_assist.cue_cards` | off | Shows the owner's cards when the other side says a trigger (in one room: when anyone does). |
| `live_assist.cue_cards_folder` | `cue-cards` | Folder of cards; resolved like every path (`~`, absolute, or under `~/Documents/Distavo`). Read once at each recording start. |
| `live_assist.catch_up` | off | "Catch me up" button: three short lines about the last N minutes. |
| `live_assist.catch_up_minutes` | 3 | N, 1-15. |
| `live_assist.ask` | off | A question field answered from the call so far, with `[mm:ss]` times. |
| `live_assist.max_cards_shown` | 2 | Cards held in the panel at once, 1-5 (config file only). |
| `live_assist.card_cooldown_seconds` | 300 | A card that came up is not shown again for this long, 0-3600 (config file only). |
| `live_assist.open_question` | off | Pins the other side's last question at the top of the panel until it is answered, replaced or two minutes old. |
| `live_assist.talk_balance` | off | One quiet line: your share of the talk and how long you have been talking. |
| `live_assist.monologue_seconds` | 150 | When the talk-balance line turns to a highlight colour, 30-900 (config file only). |
| `live_assist.points_to_cover` | off | The owner's `[ ]` Quick Notes lines get a tick IN QUICK NOTES (not in the Live Assist panel) when they are heard. |
| `notes.points_to_cover` | off | The same points as a `## Points to cover` section of the note (any language). |
| `recording.notice_enabled` | off | When a recording starts, puts a short line on the clipboard ("I'm recording this call for my own notes...") and shows a notification "Recording notice copied", to paste into the call chat. Not for day-mode takes. Distavo never sends it. |
| `recording.notice_text` | empty | The owner's own wording (trimmed, 500 characters); empty = the built-in English, Catalan or Spanish text, by `transcribe.language`. |

### When live text starts (`LiveAssistPolicy`)

At each recording start (and when it is switched on during a recording, below), in this order:

1. Master switch off, or a day-mode take without `live_assist.day_mode`: nothing happens, no panel
   (see "Live Assist in day mode").
2. Not Apple silicon: the panel says so.
3. **English only for now.** The meeting is not English when the transcription language is pinned to another
   language (or the recording's own language is known and is another). The panel then says "Live text is
   available for English meetings only." and no transcriber starts. Measured in
   `docs/live-transcript-spike.md`: the engine (Parakeet) has no Catalan, and Catalan through it is
   wrong-language text. With the language on auto the transcriber starts and the panel offers **Pause live text**
   (silence goes to the transcriber, so times stay right).
4. The Fast (Parakeet) model is not on disk: the panel says so and offers to install it (below). Live assist
   never downloads it by itself.

A failure of live assist (the model does not load, repeated decode errors) never stops or disturbs the recording:
one line in the activity log (no text of the call), and the reason in the panel.

### Switching it on during a recording (`LiveAssistSwitch`)

**Live Assist…** is in the menu while anything records, ordinary or day, whatever the settings say: nobody has
to go to Settings. The click is the consent.

- A switch that is off is switched on and saved (like the menu's pause: no settings backup, no rescan; an open
  Settings window follows): `live_assist.enabled`, and in a day recording `live_assist.day_mode` too. The helpers
  (cue cards, Catch me up, Ask and the rest) stay as they are in Settings.
- Live text starts for the recording that runs, from that moment: nothing said before is transcribed, the panel
  says "Live text starts now.", and in an ordinary recording the times still count from its start. In a day
  recording the new-meeting marks, the owner's and the call app's, also count from that moment only. No recording
  notice is put on the clipboard (it belongs to the start of a recording).
- No Apple silicon, or a meeting language pinned to non-English: the panel says why and **nothing is switched
  on**. A missing model is switched on, and the panel offers to install it.
- A Settings save during a recording does the same: switched on, live assist begins for that recording (the panel
  opens for an ordinary recording; in a day recording it stays closed, as always); switched off, the live session
  ends and the recording goes on untouched. Marks already set are kept. A save that changes something else leaves
  a running session alone. Changes to the helpers or the language apply from the next recording or day take.

### Installing the live speech model

"**Install the Live Speech Model**" (about 460 MB) is in two places: Settings, Recording, Live assist (while the
switch is on, whatever the transcription engine or pinned model is) and the panel's notice when the model is the
reason live text does not run. Not on an Intel Mac, where the notice says why instead. Pressing it is the
consent, also during a recording; nothing else starts it. It is one install for both places
(`LiveModelInstaller`, states in `LiveModelInstall`): waiting while a transcription holds the models,
downloading n %, preparing, then "Installed", or the reason it failed (no room, no network). **Cancel** stops it.
The recorder is not involved: the download runs off the main thread like any other model download.

The download goes to `models/parakeet-installing/` and is moved into place only when it is whole, so a cancelled
or failed one never looks installed (and is thrown away: the next press starts again).

When it lands while a recording runs, live text starts for that recording without a restart, with times counted
from the start of the recording. In a day recording the session is released and loads the model when it is wanted
(panel open or a call on).

### How the audio gets there

`MeetingRecorder.writeMixed` copies each mixed stereo buffer (left = microphone = "me", right = system audio =
"them") into a preallocated `LiveAudioRing` right before writing the file. The recorder's queue never waits and
never allocates for it: a busy or full ring drops the block for the live side only, and the drop becomes a gap
marker, so the consumer pushes the same length of silence and live times keep the recording's clock. A separate
utility queue (`LiveAudioPipe`) drains the ring every 100 ms, resamples each side to 16 kHz (`LiveResampler`) and
pushes it into `LiveTranscriber`. Updates replace lines of their own side only (`LiveAssistFeed`,
`LiveTranscriptLog.revise(side:from:with:)`).

Every stop path ends the session: Stop, Stop and delete, Quit, the silence / length / call-end stops, a lost
capture pass `MeetingCaptureController.stop(reason:)` or `discard()`, which call `LiveAssistController.end`.
Every one of them cancels the transcriber. A day-mode take end detaches instead (below).
The "Was this two meetings?" split happens after that stop.

### The panel

Floating, resizable, non-activating, like Quick Notes, opened automatically when live assist starts and from the
menu (**Live Assist…**, in the menu while anything records); closed at stop. It is **visible to screen sharing**
(no `sharingType = .none`): a product decision. It shows the rolling text (newest 300 lines, tentative text
dimmed), the cue cards with the trigger that fired and a dismiss button, "Catch me up", the Ask field, and any
reason why something is off. All text from the transcriber, the model or a card file is shown literally
(`Text(verbatim:)`, or for a highlighted line an `AttributedString` built from plain strings): never Markdown, no
links. Find, follow and copy need no option of their own: they are part of the panel.

**Find** (`LiveTranscriptSearch`, its header is the rule). The field "Find in this call…" searches the WHOLE live
log, not only the 300 lines on screen. Case and diacritics are ignored; the words must be said one after the other,
the last one may be unfinished ("price li" finds "price list"). The name shown before a line counts as a word
("them price"), matched only whole; in one room a line has no name, so "me" and "them" match only spoken words
(as the last word, also the start of one: "meeting"). A phrase may run on into the
next line of the same side within 3 s. Typing only counts and highlights. Return or "Older match" goes to a hit
(newest first, "2 of 5 · 00:02"), "Newer match" goes back; a hit older than the shown lines brings up its
30 lines each side. Escape in the field, or the clear button, empties it and returns to the newest line. In a day
recording the search covers the whole day. The query is never stored or logged.

**Following** (`LiveFollowState`). The panel follows the newest line until the reader scrolls up or jumps to a hit.
Then a button over the text says "Latest", or "Latest (3 new)" counting the lines that became final since; it goes
back to the newest line. Scrolling to the bottom does the same, except after a jump, which needs the button (or a
cleared search). Text that grows below the view never stops following. While the reader is up, the first shown line
is held: new lines are added below and nothing is taken away above, so the text being read does not move. Following
again goes back to the newest 300.

**Behind** (`LiveBehindNotice`). One line, "Live text is behind; the recording is complete and will be transcribed
in full.", when live text lost a second or more (the recorder's ring was full, for instance while the model was
still loading, or the decoder skipped audio to catch up), or when 30 s of audio went by with no decode finished.
It stays for a minute after the last loss. A single dropped block says nothing. The recording is never affected.

### Copy

Nothing goes to the clipboard without a click, apart from the recording notice (an option of its own). **Copy**,
beside the find field: the whole call (in a day recording, "This Meeting"), or the last 1, 5 or 10 minutes. A catch-up
and an answer each have a copy button of their own. A line is `[mm:ss] them: text`, named exactly where the panel
names it: no "me" or "them" from one room (`LiveTranscriptCopy`). The pasteboard is marked **this Mac only**
(`.currentHostOnly`), so Universal Clipboard does not send it to other devices. A clipboard manager on this Mac can
still keep it. Nothing copied is logged. The panel's text can also be selected and copied with Cmd-C: that is the
system's ordinary copy, without the "this Mac only" mark.

### The stream

`LiveTranscriptLog` holds `LiveTranscriptLine` (start, end, text, side `.me`/`.them`/`.unknown`). The producer
calls `append`, `revise(side:from:with:)` (replaces that side's lines starting at or after a time) and
`settle(side:upTo:)` (nothing of that side before it changes any more). The side-less `revise(from:with:)` and
`settle(upTo:)` act on every side, for a single-stream producer. Times are sanitised (non-finite start drops the
line, negatives become 0, a bad end becomes the start). All text of the call is kept in memory; guards of 1 000
characters per line and 50 000 lines only protect against a runaway producer. Queries: `text(from:to:)`,
`text(lastSeconds:now:)` ("[mm:ss] them: text" lines), `plainText(...)`, `wordCount`. `LiveTime` is the one time
format: `mm:ss`, `h:mm:ss` from an hour.

### Echo suppression (call on the speakers)

With the call on the laptop speakers the microphone ("me") also hears the other side ("them"), so the same
sentence arrives twice, a second or so apart. `LiveEchoFilter` (its header is the spec) hides the "me" line that
is only an echo; `LiveAssistFeed` applies it, so the panel (`tail`), the cue-card matcher, Catch me up and Ask all
read the de-echoed text (`feed.log`; `feed.rawLog` keeps everything the transcriber produced).

A "me" line is an echo of a "them" line (or of the "them" lines near it together, when the source sentence was
cut in two) when ALL of these hold:

- the two overlap or are at most 3 s apart, and the "them" line did not start more than 2 s after the "me" line
  (an echo cannot come before its source; the owner saying it first is the owner talking);
- both have at least 3 words (4 for the combined test);
- the longest common subsequence of their words (case, punctuation and accents ignored, so "Què" = "que") over
  the word count of the SHORTER line is 0.8 or more, so an echo of half the sentence still counts;
- the "me" words outside that common subsequence are under 30% of the "me" line. A repeat with the owner's own
  words on top is kept.

Only a "me" line can be hidden. The decision is a pure function of the lines, recomputed after every update, so a
tentative line the transcriber revises is judged again and comes back if it stops matching. Both sides talking at
once about different things, and short replies ("yes exactly"), are never touched. Not covered: an echo that the
transcriber renders very differently from the source, and headphone users (nothing to hide, nothing is).

### One room (`LiveRoomMode.swift`)

Live assist knows who spoke by channel only: the microphone is "me", the Mac's own sound is "them". When the call
runs on another device (a phone or a second laptop on speaker) or people are in the room, every voice arrives on
the microphone. So until the system side has carried speech, nothing is named. It is not an option and has no key.

**The rule.** A live session starts in room mode. It has sides once a FINAL "them" line of 3 words or more arrives
(a notification sound, music without words, two words or tentative text do not count). It is a room again when the
newest such line ended 5 minutes ago or more.

**In a room**

- Lines carry no "me" / "them" and no colour.
- The talk balance and its monologue warning (when `talk_balance` is on) are replaced by one quiet line, "One
  microphone: Distavo can't tell who is talking."
- The open question and cue cards listen to every final line. The question reads "[mm:ss] Asked: ..." and is
  cleared by a newer question, after 120 s, or by one later line of 8 words or more that is not a question (the
  "I answered" rule cannot be used).
- Points to cover match every line (they already did).
- The echo filter has nothing to do: without system text no line can be an echo.
- Catch me up and Ask send the transcript without "me:" / "them:", and one rule tells the model that speakers are
  not told apart. With sides the prompts are what they were before; microphone lines from an earlier room stretch
  go to the model as "unknown".

**A change during a recording** is one dividing line in the panel, "Call audio heard: showing who is talking." or
"No call audio for 5 minutes: not showing who is talking.", and one log line without any text. Lines already
shown are never renamed: a line keeps the mode of the stretch it starts in. With sides again, the talk balance
counts no microphone talk from the room stretches.

**Limits**

- Every recording with a normal call starts in a room, until the other side's first final line (about 10 s after
  they speak). If you speak first, those lines stay unnamed and a divider follows them; until then your own lines
  can raise a cue card or pin a question.
- In a normal call, 5 minutes without 3 words from the other side (a long presentation) goes back to a room: the
  monologue warning stops, and a `monologue_seconds` over 300 can never fire.
- After going back to a room, Catch me up and Ask drop the names for the WHOLE call, the part that had sides
  included.
- Speech from anything else the Mac plays (a video, an announcement) counts as the call and names the lines for
  5 minutes.
- A mixed meeting (people in the room AND a call on this Mac) has sides: everybody in the room reads "me".
- Nobody is told apart inside a room: no voice matching.
- The finished note is not affected.

### Cue cards

One Markdown file per card in the folder, with `title:` and `triggers:` frontmatter (comma list, `[a, b]` or a
`- item` list). Files starting with `_` or `.`, and non-`.md` files, are ignored; at most 200 cards; the body shown
is cut at 1 500 characters. A card without triggers is never shown. **Open Cue Cards Folder** (panel and
Settings) creates the folder and, when it is empty, writes `_example card.md` explaining the format
(`CueCardFolder`); it is ignored because of the `_`.

Matching is deterministic: case- and diacritic-insensitive, on word boundaries ("price" does not fire on
"priceless" or "pricey"; hyphens, apostrophes and the Catalan middle dot are boundaries). The one tolerance is a
regular plural on the LAST word of a trigger: a trailing "s" or "es", in either direction, when the shorter word has
4 or more letters, so "price" fires on "prices" and "prices" on "price", "preu" on "preus", "precio" on "precios",
"price list" on "price lists" (not on "prices list"), but "new" does not fire on "news" and nothing else is
stemmed (no verb forms: list "cuesta" and "cuestan" yourself). Triggers of fewer than 3 letters are ignored, multi-word triggers can span two consecutive increments, only the other side's text triggers (every line in one room),
a shown card is not shown again for the cooldown, at most `max_cards_shown` at a time, newest first. The panel
feeds the matcher only lines that became final, so revised words never fire a card. `CueCardLog` + `footerLine()`
give "Cue cards shown: ..." for the note footer later (not wired).

### Live coach: open question, talk balance, points to cover

Three more deterministic helpers (no model, no request, nothing stored). Each counts only while `live_assist.enabled`
is on and only once live text really runs (never while the model loads, when it is blocked, or after it failed: then
no timer runs and nothing is shown). They are pure readings of the live log, recomputed on every update and once a
second, so an expiry or a running monologue moves in a silent stretch. They never answer for the owner.

**Lag, honestly.** Final lines reach the log a median 8 s (p95 about 12 s) after they end
(`docs/live-transcript-spike.md`), and the rules read final text only. So a question is pinned about 10 s after it
was asked, an answer closes it about as late, and a quick answer can arrive in the same update as the question (then
it is never pinned). The rules below are chosen so that the delay does not make a wrong state.

**Privacy decision (5 Dec 2026): points are never drawn in the Live Assist panel.** The panel is visible to screen
sharing on purpose; Quick Notes is hidden from it (`sharingType = .none`). The owner's talking points are private, so
their ticks live in the Quick Notes panel only: a `[ ]` line there shows a check mark and dimmed text once heard.
Without live text (not English, switch off, model missing or failed) Quick Notes is exactly as before.

**Open question** (`LiveOpenQuestion.swift`, its header is the spec). A question is a final `.them` line whose last
sentence passes the `QuestionsAsked` rule (ends in "?", 4+ words, not a "..., right?" tag). Only the newest one is
pinned, as "[mm:ss] They asked: ...". It is cleared when `.me` has said 8 words in total in final lines that END
after the question line's end minus 1.5 s (so a quick answer overlapping the question counts), when a newer question
arrives, or 120 s after it was asked. An echo of the question through the microphone is not an answer (the filtered
log is read). A `.unknown` line (single-stream test audio) is never a question from them. A question the transcriber
cuts across two lines is judged on the line that carries the "?". Only the last two minutes are looked at (binary
search on the sorted log).

**Talk balance** (`LiveTalkBalance.swift`). "You 62% · them 38% (last 10 min; whole call: you 55%) · you have been
talking for 2:10". Shares use final lines only: speech time per side is the union of its line intervals (overlaps
merged); whole percent, always adding up to 100. Nothing under 60 s of speech in total. The last-10-minutes share is
shown once the call is longer than 10 minutes and that window holds 60 s of speech, else the whole call. The monologue
runs from my first line after the other side's last FINAL line of 3+ words (shorter interjections do not reset it) to
now. For "am I still talking" the times (never the text) of my tentative lines count too, with a 15 s grace; it is
shown from 30 s. Past `monologue_seconds` the line turns orange: colour only, no sound, notification or popup.
The tracker keeps running totals for lines older than 30 s and reads only the newer ones each update (it starts over
if the log changed behind that mark, for instance an echo found late), so a 3-hour call costs the same per second as a
short one.

**Points to cover** (`PointsToCover.swift`, the header holds the exact rule). Points are Quick Notes lines starting
with `[ ]` or `- [ ]` (also `[]`, `* [ ]`), typed before or during the call; up to 12, 120 characters. The Quick Notes
ticks and the note both read them through the same sanitised reader (`PointsToCover.parse(_: ScratchpadNotes?)`), so
they see the same list. The matching rule, exactly:

- Words: lowercased, diacritics folded, split on anything that is not a letter or digit.
- Content words of a point: words with a digit; ALL-CAPS tokens of 2-5 letters as typed ("NDA", "SLA", "GPU"); 3-letter
  words; and words of 4+ letters, all except stop words (English, Catalan, Spanish function words, and "time, next,
  think, know, good, work, thing, back, call" with their inflections and Catalan/Spanish equivalents).
- Digits, ALL-CAPS and 3-letter words match only EXACTLY ("20" is not "200", "NDA" is not "agenda", "GPU" is not
  "GPUs"). Only 4+ letter words may stem-match.
- Stem match: both words 4+ letters without digits, a common prefix of at least 4 letters, and the rest of each word
  after that prefix is empty or one of these short endings: s, e, es, ed, d, r, er, ing, ion, ly, y, ies, al, a, o, as,
  os, ar, ir, an, en, ant. Yes: price/prices/pricing, contract/contracts, budget/budgeting, preu/preus,
  presupuesto/presupuestos, reunion/reuniones, enviar/envio. No: timeline/time, overview/over, financial/final,
  present/press, database/data, plan/plant, contract/contractor.
- A point is matched when 60% of its content words (`heard * 10 >= content * 6`) were said by anyone anywhere in the
  call. A point with no content word ("ask them") is "not checked", never "not matched".

Note section (`notes.points_to_cover`, built in `NoteAssembly` from the timed transcript and the Quick Notes already
loaded for the prompt, so `processOne` and Regenerate write it the same way): after `## Questions asked`, before
`## Conversation statistics`. Plain lines, never checkboxes, so Action Items never lists them:

    - Matched: pricing per seat (12:40; pricing, seat) (Marc)
    - Not matched: contract length
    - Not checked: ask them (no distinctive word to look for)

    _Matched by keyword; check the transcript before relying on it._

The time is the start of the first segment where the words said so far match the point; the words are the point's own
content words found by then. The speaker is written last as "(Name)" because that is the one place Rename Speakers
rewrites a human name (`SpeakerRename` rewrites a name as `(Name)` at the end of a list item; a `SPEAKER_01` label is
rewritten anywhere): renaming Marc to Marc Riera, or SPEAKER_01 to a name, updates this section too. No points, or no
timed transcript: no section. The `[ ]` lines still reach the summary prompt exactly as typed. The index of spoken
words (exact set plus buckets by the first 4 letters) keeps a 3-hour transcript with a dozen unmatched points to
milliseconds.

### Catch me up and Ask

`LiveCatchUp` (three short lines about the last N minutes; under 30 words the model is not called) and `LiveAsk`
(a typed question answered from the call so far, at most 4 sentences, cites `[mm:ss]`, says "Not said in this call
so far." when absent). Both build a prompt with a token budget (newest text kept), treat the transcript as quoted
untrusted data, and clean the answer; `LivePromptSupport.sanitiseAnswer` removes every kind of link.

The "Catch me up" button keeps `live_assist.catch_up_minutes`; the small arrow beside it asks about the last 1, 5
or 10 minutes, once, without changing the setting.

Route (`LiveAssistRoute`): the same local-only choice as Ask Your Notes (`AskEndpointGuard`,
`docs/ask-local-only.md`): the endpoint is resolved for every request, every address must be local, the pinned
address is used, anything unverifiable fails closed and nothing is sent. Ollama only, with the configured model;
when summaries are set to the on-device model the buttons are disabled with the reason, and a non-local endpoint
disables them when the panel opens. 60 s timeout per request. One request runs at a time; while one runs, or while
Distavo is processing a recording, one more waits and anything beyond that shows "Busy".

#### Measured against a local model (2026-12-04)

`LiveAssistModelLiveTests` (skipped unless `DISTAVO_LIVE_ASSIST_LIVE=1`; model from `DISTAVO_LIVE_ASSIST_MODEL`)
runs both helpers through `LiveAssistRoute` on a synthetic five-minute sales call (32 lines, 718 words, invented
people) against the local Ollama, model `gemma4:12b`, `num_ctx` 16 384, Apple silicon Mac:

| Call | Latency |
|---|---|
| Catch me up, cold (model not loaded) | 9.6 s |
| Catch me up, warm | 1.4 to 1.6 s |
| Ask, fact that was said | 2.4 to 2.8 s |
| Ask, fact that was never said | 1.9 to 2.0 s |

Catch me up gave three plain-text lines, all about the last minute of the call. Ask for a said fact quoted the figure
and cited the right `[mm:ss]` line. One real finding: for a fact that was never said the model answered "It was
not said in this call so far." (its own lead-in), which `isNotSaid` did not accept, so it came back as an answer
instead of "not said"; `isNotSaid` now accepts the lead-ins ("It was", "That has not been") and the prompt asks for
the exact sentence. Still open: a question about something never said that is close to something said ("payment
terms" on a call that discussed the price) gets an answer about the nearby fact, not "not said". Measured on
5 Dec 2026 (`testNotSaidRate`, gemma4:12b, the same synthetic call): 9 of 10 never-said questions, each next to
something that was said, came back "not said" (the miss was "payment terms" again), and 8 of 8 said facts were
answered with the right figure and a cited time, none refused. The prompt was left as it is. The model is
loaded for about five minutes after use (Ollama keep-alive), so only the first press after a pause pays the load.

### What is never stored

Live text, the find query, cue-card hits, catch-up lines and answers live in memory only and are thrown away when
the recording stops. Distavo writes nothing of them to disk or to the log (the log gets counts and reasons only).
The way out is the owner's own copy: a Copy button, to this Mac's clipboard ("Copy" above), or Cmd-C on selected
text. The note comes from
the normal pipeline on the finished recording, exactly as without live assist.

### Testing on a copy (DEBUG builds only)

With a test home (`DISTAVO_TEST_HOME`, see `CLAUDE.md`): `DISTAVO_TEST_OPEN=live` opens the panel at launch, and
`DISTAVO_TEST_LIVE_AUDIO=<path to a WAV>` feeds that file through the same ring, consumer, resampler and
transcriber at real-time pace with live assist treated as enabled (a stereo file = me/them, a mono file = one
unknown side). No microphone permission is needed. The code that reads the variable and the file is compiled only
under DEBUG (`LiveTestAudio`); a Release build never takes this path.

`DISTAVO_TEST_LIVE_QUERY=<text>` fills the find field, and on a test home every Copy goes to a pasteboard of its
own, `uk.co.riera.distavo.test-copy`, so a check never overwrites the clipboard.

Switching it on during a recording: with `DISTAVO_TEST_OPEN=record` or `day` and the recorder on a file (`TestTape`,
`docs/day-mode.md`, "Testing"), `DISTAVO_TEST_LIVE_STEPS="20:menu,45:off,60:on"` runs, at those seconds, the menu's
action, or a Settings save with the master switch off or on. It does not open the menu itself.

### Manual checks on a signed build

What headless tests cannot prove (TCC, the real recorder path, the panel):

0. One room, with a real microphone: join a call on a PHONE on speaker (nothing playing on the Mac), talk for two
   minutes: no "me" or "them" on any line, the talk-balance place says "One microphone...", a question gets pinned
   as "Asked:". Then join a call on the Mac: the divider appears after the other side's first sentence and the new
   lines are named. Play only a notification sound or music without words on a phone-only call: still no names.

1. Switch live assist on with the Fast model downloaded; start a recording in an English call. The panel opens,
   text appears within a few seconds, "me" and "them" lines land on the right side, tentative text is dimmed and
   firms up.
2. Scroll the text up: it stops following; scroll back down: it follows again.
3. Share the screen in the call app: the panel is visible to the other side (on purpose).
4. Cue cards on, a card with a trigger the other side says: it comes up with "Heard ...", dismiss removes it, it
   does not come back within 5 minutes. Open Cue Cards Folder on an empty folder writes `_example card.md`.
5. Catch me up and Ask with a local Ollama: answers in plain text; a second press while one runs says "Waiting";
   a third says "Busy". With summaries on the on-device model, or a public Ollama URL, the buttons are disabled
   with the reason.
6. Pin the language to Catalan: the panel says English only and no model loads. Language auto: "Pause live
   text" is offered and pauses.
7. Move the Parakeet model folder away: the panel says the model is missing and shows "Install the Live Speech
   Model"; nothing downloads until it is pressed.
8. Each stop path ends live assist and closes the panel, and the recording and its note are as without live
   assist: Stop, Stop and delete, Quit while recording, silence auto-stop, the length limit, the call-end stop,
   "Was this two meetings?" split. Day mode without `live_assist.day_mode`: no panel, no notice.
9. Recording notice on: starting a recording copies the text and shows "Recording notice copied"; paste it.
10. Activity log after a recording: one "Live assist ended" line with counts, no text of the call.
11. Open question on: the other side asks a long question, about 10 s later it is pinned with its time; answer it in a
    sentence of 8+ words and it goes a few seconds after; ask two in a row and the second replaces the first; wait 2
    minutes and it goes. On speakers (echo) your microphone repeating the question does not close it.
12. Talk balance on: nothing for the first minute of speech; then the line; keep talking past `monologue_seconds` and
    the line turns orange with no sound or popup; let the other side say a sentence and it resets. Talking for a
    stretch while the live text is still catching up does not make the line say you stopped.
13. Points to cover on: type `[ ] pricing per seat` in Quick Notes before and during the call; saying the words ticks
    the line IN QUICK NOTES. Share the screen: Quick Notes is not visible and the Live Assist panel shows nothing
    about points. With live text off or not English, Quick Notes looks as it always did. With `notes.points_to_cover`
    on, the finished note has `## Points to cover` ("Matched ... (12:40; words) (Name)"), Action Items does not list
    those lines, and Rename Speakers changes the name in them.
14. A long recording (an hour or more): memory of Distavo stays flat; the recording file is unaffected.
15. Day recording with `live_assist.day_mode`, panel open, silent room, no call: after about 5 minutes the panel
    says it is paused and the log has "Live assist asleep"; speaking brings the text back within half a minute;
    a silent evening shows few wakes; Catch me up while paused loads the model.

## Live Assist in day mode (`live_assist.day_mode`, Direct edition)

Off by default, and it counts only with `live_assist.enabled`. Settings, Recording, Live assist, "Also during a
day recording", or **Live Assist…** in the menu during a day recording. With it off, and nobody clicking, a day
recording has no panel, no mark and no log line.

**One session for the whole day.** The recorder starts a new take after every session, so the transcriber, the
audio ring and the resampler come and go with each take (`Attachment`) while the panel, the text, the cue cards
and the points stay (`Session`). The session ends when the day ends.

**The model runs only while it is wanted** (`DayLiveActivity`): while the panel is open or a listed call app
holds the microphone, and for 60 s after both stop. A call starts the text without the panel being open. Times
on screen are clock times. A divider ("HH:mm · New meeting", `LiveDayTimeline`) marks a new take or a mark, and
Catch me up and Ask read only what follows the last one.

**It sleeps in a silent room** (`DayLiveSleep`, 2026-12-24). With the panel left open on an empty evening the model
made 18,000 decodes on silence. So, while the panel alone keeps it running (no call app on the microphone):

- after 5 minutes of listening without a word (tentative or final) the model is released. The text stays and the
  panel says "Paused: nobody is talking. It resumes when someone speaks."
- asleep, more than 2 s of sound in a row on either side, over the day cutter's own quiet limit, loads it again
  (the recorder's once-a-second levels; no extra audio tap);
- a wake by sound that hears no word within 60 s sleeps again, and the next wake by sound waits 1, 2, 4, 8, then
  at most 10 minutes from falling asleep. Any word resets the wait;
- a call app taking the microphone, reopening the panel or choosing "Live Assist…", and Catch me up or Ask wake
  it at once and reset the wait.

"Pause live text" stops the clock (a paused model does not sleep). The log has one line when it falls asleep and
one when it wakes, numbers only. What this costs: the words spoken in the about 3 s it takes to notice the sound are
missed (what follows waits in the 10 s ring while the model loads, so it is only late, unless loading takes longer),
and after several false wakes speech can wait up to 10 minutes unless a call starts or the owner asks. The live model can invent a word on hiss, which keeps it awake; not measured yet.
Outside a day recording none of this applies.

**Meeting boundaries.** The owner marks them (menu, panel button, or the new-meeting shortcut when
`recording.new_meeting_hotkey_enabled` is on; `recording.new_meeting_marker` need not be on for a day take).
`DayCallMarks` adds one when a call app starts holding the microphone after 30 s without one, and one when it
lets go for 60 s (back-dated to the release). See `docs/day-mode.md`, "Marks in a day take".

**The panel's buttons** (Direct edition, day recording or not): Key Moment, New Meeting (only where a mark is
accepted), People… (Quick Notes, cursor in the people field; Quick Notes stays hidden from screen sharing, the
panel never is). Quick Notes still closes at each take end.

Live text stays in memory only, as for any recording.

## Note options

Four opt-in additions to the note (the points section is described under "Live coach"). None uses a model, none changes
a note unless switched on: with the keys off the note is byte-identical to what earlier versions wrote.

### Conversation statistics (`notes.conversation_stats`)

Settings > Notes > Conversation > "Add conversation statistics to the note". Adds `## Conversation statistics`
at the end of the note (after Key moments, Tracked terms and Questions asked, before the provenance footer): a
small table with one row per speaker and one line for the whole call. Code and rules: `ConversationStats.swift`
(its header is the spec), tests `ConversationStatsTests`.

| Column | Meaning |
|---|---|
| Talk time, Share | Union of the speaker's own segments; share of everyone's talk time |
| Turns, Longest turn | A turn is a run of one speaker's segments with nobody else starting in between |
| Questions | Sentences ending in "?" of 4 words or more, not counting a statement with a bare tag ("..., right?"); the same ones the Questions asked list shows |
| Median reply | Gap from the end of another speaker's turn that ends in a question to the start of this speaker's next turn; only 0 to 30 s count |
| Words/min | Own words over own talk time; "–" under 10 s of talk |
| Fillers/100 words | Small lists: English um, uh, erm, "you know", "I mean"; Catalan eh, "o sigui", "vull dir"; Spanish eh, "o sea", "en plan", bueno. Chosen by the transcript language when known, all lists when not, "–" for a known language without a list. "like" is left out on purpose |

Speakers with under 10 s of talk are folded into one "Others" row. The names are the speaker labels of the timed
transcript, so they are the renamed ones after "Rename Speakers". No judgement words: numbers only. A recording
without timed segments (or without speaker labels) gets no section.

### Questions asked (`notes.questions_asked`)

Settings > Notes > Conversation > "List the questions that were asked". Adds `## Questions asked`:

    - [12:40] Anna: "Could you walk me through your last project?" — answered
    - [13:25] Marc Riera (you): "Does that cover what you wanted to hear?" — no answer heard

A question is a sentence ending in "?" (also the Spanish "¿...?") with at least 4 words, copied from the transcript
(cut to 200 characters). A statement that only ends in a confirmation tag ("They will be in the contract, right?",
"..., oi?", "..., vale?") is not a question, unless it opens with a question word ("Do you have the budget,
right?"); a call with one speaker label in all lists nothing, because nobody could answer. Answered means another speaker starts a turn of 6 or more words within 20 s after the
question. The list is chronological; the owner's own questions carry "(you)" (the speaker named like `note_owner`,
or the resolved owner speaker label). Over 40 questions: the unanswered ones are kept first, shown in time order,
and a last line says "and N more questions". Code: `QuestionsAsked.swift`, tests `QuestionsAskedTests`.

Both sections are built in `NoteAssembly` from the timed segments, so `Pipeline.processOne` and
`Pipeline.regenerate` (which reads `<base>.segments.json`) write them the same way, also into a transcript-only
note. `ConversationNoteOptionsTests` pins the order and the byte-identical off state.

### Interview debrief template (`interview_debrief`)

A bundled summary template for the owner's OWN interview, as the candidate: Role and company as stated, Questions
I was asked (with a one-line gist of each answer), What I asked them, What I promised to send or do, What to
prepare for the next round, Next steps and dates as stated. It says "not stated" where the transcript gives
nothing. It sits after "Interview" in the template list and the stop-sheet picker, and is chosen by hand only
(a sidecar, a folder rule or Settings): the `auto` template never picks it, a recruiter or interviewer in the
participants line still picks "Interview".
