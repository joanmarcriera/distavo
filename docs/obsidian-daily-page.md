# Day page in the Obsidian vault (`notes.vault_daily_page`)

Code: `apple/DistavoCore/Sources/DistavoCore/VaultDailyPage.swift` (the header comment is the rule), tests `VaultDailyPageTests`,
`VaultDailyPageConfigTests`. App: `Core/WatcherController+VaultDaily.swift`, Settings > Notes > "Obsidian & frontmatter".

## What it does
After a note has been copied into the vault (`VaultExport`, needs `notes.vault_dir`), Distavo keeps one page for that
meeting's day: `<vault>/<subfolder>/Distavo <YYYY-MM-DD>.md`, with one marked block:

```
<!-- distavo:day:start -->
# Distavo 2026-12-18

## Meetings
- 09:30 [[2026-12-18 Standup]] - first line under Highlights
- 14:05 [[2026-12-18 Budget]] - Budget review - Cap agreed.

## Open tasks
- Send figures (Ana, due 2026-12-20) [[2026-12-18 Budget]]
<!-- distavo:day:end -->
```

* Meetings: oldest first. The title is shown unless the link already says it. The highlight is the first line under a
  Highlights / Summary heading (also Resum, Resumen, Destacats), about 160 characters.
* Open tasks are plain `- ` lines, never `- [ ]`, so Obsidian task queries and Distavo's Action Items list each task once
  (in the note). A task ticked in the vault copy drops off at the next rebuild.
* Links are the real vault file names from `<work>/<base>.vault.json`.

## Rules
* OFF on decode, for a wrong type and for fresh installs. It counts only when a vault is set. With it off nothing is read,
  written or logged, and the per-note copy is byte-identical to before (a test pins it).
* The day is the meeting's (calendar match, else the date in the recording name, else the copy's file date), not the date
  in the vault file name.
* Only the block between the markers is rewritten; everything else on the page is kept byte for byte (BOM, CRLF, no final
  newline). A marker is a line with only the marker on it, outside a code fence; the same text in a sentence or in a fenced
  block is yours and is kept. A page without markers gets the block appended (refused when it ends inside a code fence that
  is never closed). Damaged markers (one alone, two blocks) mean nothing is
  written and a notification says so. A page that is not UTF-8 text, or over 2 MB, is never touched.
* Same input, same bytes, and no write when nothing changed. A page changed between the read and the write is re-read
  and rebuilt on the new bytes (your typing is kept); three tries, then it is left alone.
* Titles and task texts are untrusted: `[ ] < > |` become look-alikes, `# ^ \` go, `%%` and `$$` collapse, control and
  bidi characters go, every backtick becomes an apostrophe (no Dataview inline query can run), so a title cannot close
  the block, make a link, an embed, a tag, a heading, a checkbox or run a query.
* A copy exported under the page's own name (`Distavo <date>.md`) blocks the page for that day (it is never written over a
  note). Exported copies are named `<date> <title>.md`, so this needs an empty frontmatter date.
* The page path never leads out of the export folder: a page that is a symbolic link is followed only when its real target is
  inside the (resolved) export folder, compared by path components; a link elsewhere, a broken link or a folder is refused
  before anything is read or written; so is a link to the vault copy of a recorded meeting. The sub-folder setting drops `..` and `.` components.
* Nothing scans the vault: `VaultExport.conflict` keeps it outside the notes, recordings and work folders.
* Two exports finishing together are applied one after the other (one lock over the whole step). A record whose date is
  more than 30 hours from the day is skipped without opening its copy.
* A failure logs "Vault day page for <base>: not updated: <why>" on every export and posts a notification once per reason
  per launch; the recording and its note are
  never affected.

## Known limits
* A meeting that moves to another day after export (a late calendar match) keeps its line on the old page until that
  page is next rebuilt; the old page is not touched.
* Turning the option on does not backfill past days; a day's page appears when one of its notes is next exported (a
  regenerate, a speaker rename).
