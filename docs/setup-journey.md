# Setup journey

Why: every optional feature of Distavo is a separate opt-in in Settings, off by default, and a new user does not
know they exist. The journey is one window, shown once on the first launch (and from Help any time), where the
user ticks the optional pieces they want. Nothing is switched on unless it is ticked.

Spec lives in the header of `apple/DistavoCore/Sources/DistavoCore/SetupJourney.swift` (pure, tested by
`SetupJourneyTests`); the app target only renders it: `apple/Sources/Distavo/Setup/` (model, view, window) and
`Core/WatcherController+Setup.swift` (opening, saving, UserDefaults).

## What a user sees

- **First launch**: nothing is pre-ticked: the checklist starts with exactly what the config already has on (a fresh install: nothing), so Return on an untouched window changes nothing. The recommended preset is only marked. The journey opens INSTEAD of the Settings window. Skip All, Esc or the close button save nothing. `distavo.didOnboard` is written when the window closes, so a quit while it is open leaves the next launch a first run (Settings and the full tour; the journey is not repeated).
  When it closes, the existing tour decision runs (the full tour for a new user). The welcome notification is unchanged.
- **Help > Set Up Distavo…** (every edition, always): the same window; what is already on is ticked. Continue switches on
  what is ticked and switches off only what was ticked when the window opened and is now unticked. A setting that
  was off and left unticked is never touched, and one switched on elsewhere meanwhile is not switched off.
- **Screen 1, a checklist**: each piece has a checkbox, one sentence on what it does and one on what it costs (a
  permission, a download, disk, what it keeps). A piece this Mac cannot run is greyed with its reason.
- **Screen 2, what happened**: what was switched on (with the Settings place to change it), what was switched off, and
  what is still off because it needs a folder. Buttons: Back, Open Settings…, Done.

## Presets

Four starting points at the top of the checklist (`SetupJourney.presets`), each a named set of pieces and one sentence on who it is
for. A preset only PRE-TICKS the boxes: every tick stays visible and changeable, nothing is applied until Continue, permissions are
still asked only by their buttons, and Obsidian still needs its folder. Pieces the edition lacks or this Mac cannot run are never ticked.

| Preset | Pieces |
|---|---|
| Lightweight | none: record, transcribe, note |
| Meetings | calendar titles, meeting detection, people pages |
| Project tracking | Meetings + day board (Direct) + remembered voices (not App Store) + Obsidian vault copy |
| Everything | every piece the edition ships and this Mac can run (in the Direct edition this equals Project tracking today) |

`recommendedPreset(for:)` reads the memory and chip (`SetupMac.memoryBytes`, `HardwareProbe`): under 16 GB or no Apple silicon =
Lightweight, 16 GB = Meetings, more = Project tracking; never Everything. The screen says why in one sentence ("Recommended for this
Mac: 16 GB of memory"). The recommended preset is only MARKED (badge and that line), on a first run too: both a first run and a re-run
start from what the config already has on (`startingChoices`), with no preset selected, so Return on an untouched first run changes
nothing (a first run must not switch on voiceprints or open a folder chooser by itself). Picking a preset on a first run ticks its
pieces plus whatever was already on (a second pick replaces the first); on a re-run it only ADDS ticks. A pick never unticks a piece
that is on. The one rule behind all of it: the journey switches a piece off only when the owner unticks that row in this window
(`apply(choices:startingFrom:)`); a Setapp install over a Direct user's config, say, must not lose voices or the vault folder. The window is 600 wide and at most 700
tall, never taller than the visible screen less 80 points; the list scrolls (scroller always visible) and the buttons never move.
Test hook: `DISTAVO_TEST_SETUP_SIZE=WxH` (test home).

## The pieces

| Piece | Editions | Config edit | Settings place |
|---|---|---|---|
| People pages | all | `notes.refresh_people_pages` = true | Settings > Notes > Update my people pages after every note |
| Remembered voices | Direct, Setapp (not App Store: biometric data) | `transcribe.voice_profiles` = true; needs Apple silicon | Settings > Transcription > Recognise remembered voices |
| Calendar titles | all | `calendar.enabled` = true | Settings > Notes > Calendar |
| Meeting detection | all; needs the recorder (macOS 14.4+) | `meeting_detection.enabled` = true | Settings > Recording > Meeting detection |
| Obsidian vault copy | all | `notes.vault_dir` = the chosen folder | Settings > Notes > Obsidian & frontmatter |
| Day Board | Direct only | `cockpit.day_board` = true (not "Heard today") | Settings > Recording > Day board |

Rules that tests pin:

1. Nothing is chosen by default; no choice = the config encodes to the same bytes.
2. A piece changes only its declared keys (a test diffs the encoded configs).
3. An edition never lists a piece it does not ship; a choice for one is ignored.
4. **Calendar**: the journey sets `calendar.enabled` only. macOS is asked for calendar access when the user presses
   "Allow calendar access…" in the row (the same `requestAccess()` the Settings button calls); showing the screen
   asks nothing, and until access is granted notes keep their normal names.
5. **Obsidian** needs a folder. Ticking it shows "Choose Folder…" (the Settings chooser, with the App Store bookmark);
   pressing Continue with none chosen opens the chooser once. No folder = nothing on, and the second screen says so. A
   folder inside the notes, recordings or work folders is refused with the reason Settings gives
   (`VaultExport.conflict`).
6. **Voices** say they are biometric data kept only on this Mac and only for people the user chooses to remember.
   The journey only switches the option on; a voice is stored later, when the user ticks it in a rename sheet.
7. Switching a piece off (unticking it on a re-run) only clears its setting. Voiceprints, notes and files stay.
8. `SetupJourney.shouldShow(didOnboard:alreadyShown:)`: only a never-onboarded install, once
   (UserDefaults `setup.journeyShown`, next to `distavo.didOnboard`). An existing user is never shown it by itself.

## Test hooks (a test home only, `DISTAVO_TEST_HOME`, DEBUG builds)

In a test home the journey is never shown by itself and writes nothing to UserDefaults. `DISTAVO_TEST_OPEN=setup`
opens it two seconds after launch (add `DISTAVO_TEST_SETUP_FIRSTRUN=1` to open it as on a first launch); Continue then saves into the test home's config. Never launch it on the real data.

Example: `open -n --env DISTAVO_TEST_HOME=<copy> --env DISTAVO_TEST_OPEN=setup <Debug app>`.

## Adding a piece

Add a `SetupPieceID` case and an `Entry` in `SetupJourney.swift` (title up to 40 characters, what up to 200, cost up
to 320, plain text, the exact Settings place), then `isOn`, `switchOn` and `switchOff`, and run `SetupJourneyTests`:
the key-diff test fails until the declared keys match what `apply` changes. A piece that needs a macOS permission
gets a `permissionButton`; the permission is requested only by that button.
