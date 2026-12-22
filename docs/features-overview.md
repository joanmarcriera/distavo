# Features overview (Settings > Features)

Distavo has about fifty optional features, nearly all off. Settings > Features lists them in one place.

- Each row: title, one plain sentence, on or off (a switch for a plain boolean, words plus a symbol otherwise), what it waits for, and "Show in Settings", which opens the real pane and highlights its section.
- Header: "N of M on", a search field, and three filters: all, only what is on, only what differs from a new install.
- A switch edits the Settings draft like any other pane; Save or Revert applies it. A helper (Live assist cue cards, Heard today, the daily vault page) can be switched on only while what it needs is on; it can always be switched off.
- Not switched here: anything that needs a permission (calendar, scheduled recording), a folder (Obsidian vault, sales export), a model download (voices, Live assist, language packs), a per-Mac consent (day mode), a shortcut, or that cannot be undone (shrinking recordings). Those show their state and the reason.
- Day mode reads "on" only on the Mac it was allowed on.

The list is `FeatureCatalog` in DistavoCore. A test fails when a boolean config key is in neither an entry nor `excludedBooleanKeys`.
