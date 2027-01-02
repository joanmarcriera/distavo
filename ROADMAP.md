# Roadmap

Distavo is a native Swift/SwiftUI menu-bar app that ships in three editions from
one codebase. Distribution moves from a notarized direct download toward Setapp
and the Mac App Store. The detailed, copy-pasteable shipping steps live in
[`docs/distribution-checklist.md`](docs/distribution-checklist.md).

## Phase 1 — Native app + open source (current)

- Native Swift/SwiftUI rewrite with a UI-free `DistavoCore` package (no GPL
  dependencies — AVFoundation replaces ffmpeg, so the app can ship on the App
  Store).
- Public GitHub repository under an MIT license, CI, issue/PR templates, and
  contribution guidelines in place.
- Three build editions wired via `apple/configs/{Direct,Setapp,AppStore}.xcconfig`
  with reverse-DNS bundle IDs `uk.co.riera.distavo` / `uk.co.riera.distavo-setapp`.

## Phase 2 — Direct download (notarized)

- Developer ID signed, **notarized**, stapled `.app` / DMG published on GitHub
  Releases.
- Optional [Sparkle](https://sparkle-project.org/) auto-update for the Direct
  edition.

## Phase 3 — Setapp

- Link the Setapp Framework into the `-setapp` bundle (gated behind
  `EDITION_SETAPP`), upload the first build via the Setapp Web UI, pass review.

## Phase 4 — Mac App Store (live since 2026-07-02, v1.4.0)

- Sandboxed build (security-scoped bookmarks for the watched folders), Apple
  Distribution signing + provisioning profile, App Store Connect record, and
  App Review — done; current live version is 1.14.0 (id6785437932).
- Donations on the App Store would require StoreKit In-App Purchase (consumable
  "tip" products) — the external donate link is Direct-only and must stay gated.

Each phase's exact commands and credential prerequisites are in the
distribution checklist.

<!-- Reconciled 2026-09-24 by Claude: 12 tasks matched, 0 created, 2 marked done in Vikunja project 18 -->

## Ideas to check

- **Live Catalan and Spanish text:** `projecte-aina/stt_ca-es_conformer_transducer_large` (CC BY 4.0, needs a credit). On 30
  public read-aloud clips per language, word errors were 4.7% in Catalan, 4.0% in Spanish and 85.7% in English (2 Jan 2027).
  Not tried on real meetings, and it would have to be converted for the Mac. Look at it after 1.29.0.
