# Spoken proposals (cockpit piece 2): design, 18 Dec 2026

Piece 1 is the day board (`docs/superpowers/specs/2026-12-17-day-board-design.md`, `docs/day-board.md`). This piece adds a section "Heard today"
to it: PROPOSALS made from what the owner said in FINISHED sessions of today. Nothing is ever ticked or written by itself.

## Intent
Marc says "I've sent the proposal" at the end of a call, or "plan for today: the quote, then the van" into a voice memo at 08:05. The board
should notice, show one row for each, and let him accept with one click. A wrong guess must cost one click and nothing else.

## What the owner sees
- `Heard 11:42 -> tick "Send the proposal to Anna"?` with "Tick" and "Not this". Tick = the board's existing tick path (a task of a note through
  `toggleActionItem`, the Action Items window's code; an objective through `DayPlan.toggle`).
- `Heard 08:05 -> use these 3 as today's plan?` with "Use" and "Not this". Use = ONE objective line in today's day file through `DayPlan.append`
  (its Stamp guard, lock and re-read): `Plan from the 08:05 recording: 3 tasks (note "<base>")`. The task boxes of the note are never copied
  (Action Items would list them twice).
- A row that has an answer is never shown again. An accepted item is not proposed again that day, even if it is unticked later.

## Rules (decided)
- Key `cockpit.spoken_proposals`: off on decode, for a wrong type and for fresh installs; it counts only while `cockpit.day_board` is on
  (`CockpitConfig.spokenProposalsActive`). Off = no section, no file, no log line, no extra scan work: the board's model and refresh key are piece 1's.
- Direct edition only: all app code is inside `#if EDITION_DIRECT`. What the other editions do NOT have: the section and its "Heard today" label,
  the buttons, the menu or window code, the Settings toggle and its caption. What they DO carry, because it is in `DistavoCore`: the config key
  (`cockpit.spoken_proposals`, inert), the pure logic and the numbers-only log line text (`CockpitStore.logLine`, "Day board: spoken proposals today: ...").
  The Settings search words do not mention it (no per-edition keyword gate exists, so none was added). Checked with `grep -aiqF "heard today"` on both
  Debug dylibs: present in Direct, absent in App Store.
- Finished sessions of the board's day only: a session with a note (`noteReady`). Never a running recording, never live text, never a
  kept-without-note session, never a `@variant` or `.prev-` note. A session without `.segments.json` gives nothing.
- No model call, no Ollama fallback, no voice matching in this piece.

### A. Spoken done (`SpokenDone.proposals`)
A sentence (a piece of one segment) said by the owner that has a completion word, has no not-yet word, is not a question, is not taken back by the
next sentence and is not about somebody else, and matches an OPEN item through `PointsToCover` (60% of the item's content words heard in that
sentence, and at least 2 words: an item with fewer than 2 content words, "Call Anna", is never proposed, and one heard word is never enough).
The best match (most content words heard) wins; a tie proposes none; one proposal per item per session, from the earliest sentence. Items: today's
objectives and the open tasks of today's notes that are unassigned or the owner's own (`owner:` Pere Vila is never ticked from the owner's sentence).
A task of a NOTE can only be ticked by a sentence said at or after that note's session start (a 14:00 task is not done by what was said at 08:05);
objectives of the day file have no such limit. The time shown ("Heard 11:42") and the plan line use the session's own start (`DayBoard.Session.start`:
calendar or recorder evidence), never a date read from the base name.
Completion words (en/ca/es, one table in the file): done, finished, sent, completed, shipped, delivered, closed, submitted, booked, paid, signed;
fet(a), acabat/ada, enviat/ada, tancat/ada, lliurat/ada, completat/ada; hecho/a, terminado/a, enviado/a, cerrado/a, entregado/a, completado/a, acabado/a.
Not-yet words and phrases silence the whole sentence: not, no, never, will, gonna, need(s), must, should, tomorrow, later, pending, going to,
to do, have to, still need, and the conditionals and modals if, once, when, until, unless, could, would, can, might, almost, nearly, yet; falta,
cal, demà, després, pendent, he de, hauré de, tinc que, si, quan, fins, gairebé, mai, encara, podria; mañana (but not "esta mañana"), luego,
pendiente, tengo que, hay que, voy a, si, cuando, hasta, casi, nunca, aún, podría.
A sentence that is a question (ends in "?", holds "¿", or OPENS with is/are/did/do/does/have/has/was/were, heu, qui, quien: Whisper often drops the
"?") proposes nothing. A sentence whose NEXT sentence opens with no / wait / sorry / actually (espera, perdó/perdón, de fet, en realidad) is taken
back and proposes nothing. A sentence whose subject is somebody else proposes nothing: the completion word (perfect auxiliary skipped) comes right
after they/he/she (ell, ellos, ...) or a capitalised name in the same clause ("Pere sent me", "They've finished", "Pedro ha enviado"), unless that
word is one of the item's own words ("Proposal sent"). "We" is kept; a passive ("The proposal to Anna is sent") is not somebody else's.

### B. Spoken plan (`SpokenPlan.offer`)
A SOLO session (exactly one speaker label) of the owner whose first 60 words hold a plan cue that says TODAY (en/ca/es table: "plan for today",
"today's plan", "today I want", "objectives for today", "avui vull", "el pla d'avui", "els objectius d'avui", "hoy quiero", "el plan de hoy",
"los objetivos de hoy", ...; a bare "my plan" or "the plan is" is not a cue) and whose own note has at least one open `- [ ]` line that the owner can
tick (unassigned or the owner's own; placeholders such as "None stated" excluded). The same solo guard as below applies.

### Who is the owner (`SpokenOwner.labels`)
No model. A label is the owner when it is named like `note_owner` (full or first name), is "Me", is mapped to such a name by `.speaker-names.json`,
is the recording's own channel label for the owner (`TranscriptMeta.ownerSpeaker`; the global `user_speaker` setting is deliberately NOT used),
or is the only speaker of a solo session and an engine label (`SPEAKER_nn`) nobody named otherwise. That last guess is made only when the recording
gives no reason against it (`SpokenProposals.soloGuessAllowed`): the base is a recorder take (`DroppedFileSheet.isRecorderTake`: its exact file name
or a recorder sidecar; an imported file is not), the who-was-there answer (`.speakers.json`) has no count or a count of 1, and the matched calendar
event (`.calendar.json`) has fewer than 2 attendees. A name that is only a voice guess (`by_voice`) never counts. With the default `note_owner` "Me" and none of those, nobody is the owner and nothing is proposed.

### Ids and store
A proposal id is `<item hash>:<occurrence hash>` (item hash = the item's own id: note path, line hash, ordinal; occurrence hash = base name and
segment start in whole seconds); a plan's is `plan:<hash of the base>`. The store is `workDir/cockpit-YYYY-MM-DD.json`: one file per day, ids and
outcomes (`accepted` / `dismissed`) only, atomic write. The FIRST outcome of an id stands (a later different answer is ignored and not counted).
A file that cannot be decoded is empty for reading and is set aside as `.corrupt-<time>` when a new outcome is written (if the move fails, nothing is
written); a file that exists but cannot be read at all (an I/O error) makes the write fail and is moved and overwritten by nothing. Old days' files are left alone (a few hundred bytes each; nothing deletes them).

### Gate numbers
Each answer writes one numbers-only activity-log line, `Day board: spoken proposals today: 3 accepted, 1 dismissed`.
`CockpitStore.Counts.dismissedExceedAccepted` is the stop rule: after a week of real use, more "Not this" than "Tick"/"Use" means the feature goes.

## Limits (said plainly)
- A keyword match inside ONE language. "Ja he enviat la proposta al client" does not tick "Send the proposal to the client" (only "client" is
  shared); a test pins that as the expected result. Verbs rarely carry the match ("send"/"sent", "enviar"/"enviat" share too few letters): nouns do.
  An item of one or two short words may never reach 60%.
- It can match an item whose words were said about something else. The row says what time it was heard and the tooltip gives the sentence.
- The solo-session rule is a guess: a played-back video or somebody else alone in a recording is not told apart from the owner's own memo.
- Only the NEWEST 40 finished sessions of the day are read (`SpokenProposals.maxSessions`).
- Two clicks on "Use" are one: the row's buttons are off while its answer runs, and a day file that changed outside but already holds the line counts as done.
- Precision over recall: any not-yet word silences a sentence ("not done but I sent the invoice" proposes nothing).
- A sentence cut across two segments is not joined.

## Approaches considered
1. **Keyword match now (chosen).** Reuses `PointsToCover`, deterministic, no cost, testable with invented text, nothing leaves the Mac, and a wrong
   row costs one click. Its recall is modest and it is single-language.
2. **A model call later.** A local model (Ollama, or Foundation Models) could judge "does this sentence say that item is done" across languages and
   verb forms. Not now: it adds latency and cost per refresh, makes tests depend on a model, needs a prompt and a validator of its own, and the
   board is refreshed every 30 s. It is the right next step only if the stop rule above says the keyword match is too weak rather than too noisy;
   it would sit behind the same `Proposal` type and the same store.
3. **Auto-tick above a confidence.** Rejected outright: nothing is ever ticked without a click.

## Not in this piece
Tour steps (added at release), a version bump, live proposals, proposals from the running recording, a pass over a person's own words.
