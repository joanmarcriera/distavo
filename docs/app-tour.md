# App tour

Why: a new user needs to know where things are (the menu-bar icon, the Notes window, Settings), and an owner who
updates needs to hear what a release added, because most new options are off until they are switched on. The tour is
one window, one step at a time, opened from Help or by itself at launch.

Spec lives in the header of `apple/DistavoCore/Sources/DistavoCore/AppTour.swift` (pure, tested by `AppTourTests`);
the app target only renders it: `apple/Sources/Distavo/Tour/` (window and view) and
`Core/WatcherController+Tour.swift` (launch decision, state, "Show Me").

## What a user sees

- **First launch**: the setup journey first (`docs/setup-journey.md`; it replaces the Settings window that first run used to
  open), then, when it closes, the full tour ("Welcome to Distavo"). If the journey is not shown (a test home, or it was
  shown before) the Settings window opens as before and the tour follows at once.
- **After an update**: once per version, "What's New in Distavo <version>" with the steps added since the version
  last shown, for the user's edition. A checkbox in that window, "Show what's new after an update", switches the
  automatic window off (UserDefaults `tour.showAfterUpdates`, default on).
- **Help menu** (always, whatever the checkbox says): "Take the Tour…" (the full tour) and "What's New in This
  Version…" (the steps of the running version; when it has none, those of the newest version that has steps; when the
  catalogue has none for the edition the window says "Nothing new to show for this version." with a "Take the Full
  Tour" button).
- Each step has a title, a few plain sentences, and, when it has something to open, a "Show Me" button. Show Me opens
  the Settings pane, Notes, a transcript, the Processing Queue, Today's Meetings, or a folder, and leaves the tour open, moved beside
  the window it opened (left of it when there is room, else right, else the left edge of the screen) so it covers
  nothing. The tour is an ordinary window (it does not float over other apps). Return = Next (Done on the last step);
  the left and right arrow keys move; Esc closes. Opening the same tour again only brings it to the front and keeps
  the page; the other tour (full vs what's new) replaces it.
- **Macs without the built-in recorder** (macOS 14.0 to 14.3): steps with `needsRecorder` (record, scheduled recording,
  live assist, recording notice, Ask Me Later, two meetings, Day mode) are left out of every tour.

## What a step teaches (1.25.0)

- **Points**: each step of the full tour and of 1.25.0 lists two to four short true sentences, "What you can do here"
  (`TourStep.points`, plus `editionPoints` for a sentence only some editions can say, e.g. "Remember this voice" is not in the
  App Store edition; `points(for:)` gives the list for an edition). Tests: plain text, at most 120 characters, menu names with their
  ellipsis, nothing naming a thing the edition lacks.
- **Show Me lands on the thing**: `TourAction.settings(pane, anchor:)` names a SECTION. The window opens on the pane, scrolls to the
  section and marks it for four seconds (its heading turns accent colour and says "This is what the tour is showing", pulsing unless
  Reduce Motion is on; VoiceOver is told "Showing the <section> section"). The anchors are plain strings registered in
  `SettingsAnchors` (DistavoCore) and marked in the Settings sources by `TourSection("Title", anchor: "id") { ... }`, a drop-in
  for `Section("Title")`; a test checks the registry and those calls agree exactly, that every anchor a step names exists for its pane,
  and that a step never appears where its section does not (edition, recorder). The caption under the button says what it will open
  (`TourAction.caption`: "Opens Settings > Recording and points at Day board.").
- **Show Me opens a transcript** (the speaker-colours step, `TourAction.transcript`; caption "Opens the transcript of one of your newest
  notes."): `TourTranscriptTarget.pick(rows:)` (DistavoCore, pure) takes the rows `NotesLibrary.scan` returns, keeps the notes that are
  not `@variant` runs and whose Open Transcript action is available (a saved transcript or a timed one), and among the newest 10 of
  them picks the newest with two or more speakers, else the newest. The app (`WatcherController+Tour.swift`,
  `showTranscriptForTour`) scans off the main actor, opens it through `showTranscriptViewer(base:fromTour:)` and moves the tour beside
  the window once it exists. No note with a transcript = the Notes window opens instead (the step's text says so). While the window
  the tour opened is in front it shows the line "Right-click a speaker's name to name them." in the accent capsule of the Settings
  section highlight (pulsing unless Reduce Motion is on) for 8 seconds or until the first click inside that window. It is view state
  (`TranscriptViewerModel.tourHintVisible`): nothing is written to disk, UserDefaults or the log, and a transcript opened any other way
  shows no hint. Test hook: `DISTAVO_TEST_TOUR_STEP=speaker-colours` with `DISTAVO_TEST_TOUR_SHOWME=1` runs this path in a test home.
- **Examples**: a step whose subject is not a Settings control (`TourIllustration`: speaker colours and right-click naming, the Day
  Board) draws a small labelled "Example" made of real SwiftUI views over `TourExamples` (invented people Anna, Joan and SPEAKER_02;
  colours from `SpeakerColours` through `SpeakerColour`, menu from `SpeakerNaming.plan` and `SpeakerNaming.Item.menuTitle`, so it
  cannot drift from the transcript window). Never real data.
- The window is 560 wide and as tall as the screen allows (at most 660, under the visible height less 90); the page scrolls when it is longer.

## At launch (`LaunchPlanner`)

Pinned by tests: an existing user gets at most the what's-new window, once per version (never the journey, Settings or the full
tour); a new user gets the journey then the full tour, or Settings then the full tour when the journey is not shown. On 2026-12-19
the owner reported the Settings window opening beside What's New after an update. Not reproduced: with `distavo.didOnboard` true and
the last-seen version 1.24.0 a launch of the 1.25.0 build opens only What's New (also after quitting with Settings open); the real
defaults hold `didOnboard` true, so the first-run branch is not taken. Ruled out in code: `runAfterLaunch`, `needsOnboarding`, the setup
code, the tour's Show Me, window restoration, any Settings scene. The remaining explanation is the Show Me button of the first step
(Day Board), which opens Settings and moves the tour beside it.

## The planner (`TourPlanner.plan`)

| Situation | Result |
|---|---|
| never onboarded (first run) | full tour, whatever the versions or the checkbox say |
| running version does not parse | nothing |
| "Show what's new after an update" off | nothing (never affects the first-run tour or the Help items) |
| onboarded, no usable last-seen version (installed before the tour existed, or garbage stored) | taken to have seen `TourCatalog.firstTourBaseline` (1.23.0, the release before the tour), so the next row applies: 1.23 straight to 1.25 shows the 1.24 and 1.25 steps |
| last seen < running | every step with last seen < `since` <= running, for the edition; none = nothing |
| last seen >= running (same version, downgrade) | nothing |

Steps are always filtered to the edition and, with `recorderAvailable` false, to those that do not need the recorder (`TourEdition`, from the `EDITION_*` compilation conditions). Versions are
compared numerically (`TourVersion`: 1.10 is newer than 1.9; "1.24" equals "1.24.0"; garbage is nil).

`tour.lastSeenVersion` (UserDefaults) is written when the window for a plan is first shown, so a crash or a closed
window never brings it back at every launch, and at a launch where the plan is "nothing" (never lowered by a
downgrade). The what's-new window does not open while a recording runs or starts (`capture.ownerBusy`); nothing is
written then, so the next launch shows it. The first-run full tour has no such guard (an ordinary window; a skipped
first run could never be recovered, and nobody is recording in the first second of a first launch), so there is no
"pending" flag. Opening a tour from the Help menu writes nothing.

## Adding steps for a release

1. In `AppTour.swift` append `TourStep`s to `TourCatalog.steps` with `since: "<the release's MARKETING_VERSION>"`,
   `inFullTour: false`, the editions that have the feature, and an `action` for Show Me. Write `since:` as a literal
   string: `ops/pre-tag-check.sh` greps for `since: "<version>"` and warns when there is none.
2. Name the exact Settings place ("Settings > Recording > Names later") and say the option is off until switched on.
   Check each sentence against the app and the edition: a Direct-only feature has `editions: [.direct]`, and a step
   that is in the App Store edition never names voices or day mode (a test enforces it).
3. Plain text only, title up to 40 characters, body up to 450, no links, no markdown, no em dash.
4. A basic that every new user needs goes in the full tour (`since` nil, `inFullTour: true`); the full tour stays
   between 6 and 12 steps in every edition.
5. `cd apple/DistavoCore && swift test --filter AppTourTests`.

## Test hooks (a test home only, `DISTAVO_TEST_HOME`, DEBUG builds)

UserDefaults is not redirected by a test home, so in one the tour never writes `tour.lastSeenVersion`, the "Show
what's new after an update" checkbox is held in memory, and the launch decision runs only when asked for. One write
remains: "Show Me" on a Settings step still writes `settings.selectedPane`, because the Settings window keeps its
selected pane only in that `@AppStorage` key and offers no other way to be told which pane to show (clicking a pane in
Settings writes it too). It is window chrome, not tour state.

- `DISTAVO_TEST_TOUR_STEP=<step id>` starts the tour on that step, and with `DISTAVO_TEST_TOUR_SHOWME=1` presses its Show Me a
  second later (to look at the section highlight).
- `DISTAVO_TEST_OPEN=tour` opens the full tour, `=whatsnew` the what's-new window, two seconds after launch (as the
  other `DISTAVO_TEST_OPEN` values).
- `DISTAVO_TEST_TOUR_LAST_SEEN=<version>` (or `none` = never stored) runs the launch decision as an onboarded user whose
  last-seen version is that one, and shows the result. `DISTAVO_TEST_TOUR_CURRENT=<version>` replaces the running
  version there (a development build is not at the version whose steps a check wants to see).

Example: `open -n --env DISTAVO_TEST_HOME=<copy> --env DISTAVO_TEST_TOUR_CURRENT=1.24.0 --env DISTAVO_TEST_TOUR_LAST_SEEN=1.23.0 <Debug app>`
shows the 1.24.0 steps; with `DISTAVO_TEST_TOUR_LAST_SEEN=1.24.0` nothing opens. Never `open distavo://...` while testing
(see CLAUDE.md, "Testing on a copy of the data").
