---
name: distavo-release
description: Use when cutting a Distavo release — tagging a v* version, updating apple/metadata/whats-new/en-GB.txt, bumping MARKETING_VERSION/CURRENT_PROJECT_VERSION in apple/project.yml, running or approving release.yml / release-appstore.yml / submit-appstore.yml, the app-store-submission GitHub environment approval gate, or a Setapp manual upload. Trigger phrases: "cut a release", "tag a new version", "ship v1.x.x", "update What's New", "approve the App Store submission", "bump the version", "Setapp upload". Complements (does not duplicate) the mac-appstore-submission-api skill, which owns the App Store Connect REST API detail.
---

# Distavo release

One codebase, three channels, one `v*` git tag fires two GitHub Actions workflows at once.

## Before tagging — MUST update What's New

```sh
$EDITOR apple/metadata/whats-new/en-GB.txt
```

`release-appstore.yml`'s first step (`Preflight — What's New release notes present`) hard-fails
(`exit 1`) if this file is missing or empty (`[ -s "$f" ]`) — **before** the ~20-minute build, so
fix it here, not after a failed run. Bullet style, no version header (see the file for current
tone).

Also add the release's app-tour steps: in `apple/DistavoCore/Sources/DistavoCore/AppTour.swift` append `TourStep`s
with `since: "<the new MARKETING_VERSION>"` and `inFullTour: false` for what the release adds, each naming the exact
Settings place (rules in `docs/app-tour.md`). `ops/pre-tag-check.sh` warns when a version has none.

## Version bump — check reality, not the docs

`apple/project.yml` holds `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`. `docs/release-automation.md`
(refreshed 2026-10-16) says the bump is manual because
**`.github/workflows/version-bump.yml` is `on: workflow_dispatch` only** (as is `ci.yml`: run `swift test` locally before tagging). Dev moved to
self-hosted Forgejo (`git.riera.co.uk`) for most repos. **But not this one — verified 2026-09-05:
`git push forgejo main` is refused with "Mirror Repository marc/distavo is read-only". For Distavo,
GitHub is PRIMARY and Forgejo is the read-only mirror, so push and tag to `origin`.** Treat the workflow file as
ground truth over the doc table. Bump manually:

```sh
python3 scripts/bump-minor-version.py     # bumps apple/project.yml, docs/setapp-submission.md,
                                            # ops/site/index.html; prints NEW_MARKETING_VERSION=
git commit -am "chore(release): bump version to X.Y.Z (build N) [skip version bump]"
```

The `[skip version bump]` trailer matters even manually — it's what the (currently dormant)
auto-bump job checks for.

## Tag → two workflows fire

```sh
git tag v1.10.0 && git push origin v1.10.0
```

**`release.yml` (Direct DMG)** — `macos-latest`, single job:
imports the Developer ID cert → `xcodegen generate` → archive `-scheme Distavo -configuration
Release -xcconfig configs/Direct.xcconfig` → export (`developer-id` method) → `notarytool submit
--wait` + `stapler staple` the **app**, then build + notarize + staple the **DMG** →
`spctl -a -vvv --type exec` Gatekeeper check → (if `SPARKLE_ED_PRIVATE_KEY` is set) sign a Sparkle
appcast, else silently skip — **check this secret exists before assuming Direct auto-update
actually ships** → `gh release create`/`upload` → `Publish appcast to distavo.com` (runs
`ops/publish-appcast.sh $RELEASE_TAG` over SSH; since e947d1d; no-ops with a warning if
`APPCAST_DEPLOY_SSH_KEY` is unset — then run the script by hand). Notarization uses the ASC API key
(`notarytool --key`; since 89cad1a — the Apple ID + app-specific password gave HTTP 401 on v1.15.0).
Secrets: `APPLE_TEAM_ID`, `DEVELOPER_ID_CERT_P12_BASE64`, `DEVELOPER_ID_CERT_PASSWORD`,
`ASC_API_KEY_ID`, `ASC_API_ISSUER_ID`, `ASC_API_KEY_P8_BASE64`, `APPCAST_DEPLOY_SSH_KEY`.
`workflow_dispatch` with empty `release_tag` = dry run (DMG as build artifact only, no Release);
with `release_tag=vX.Y.Z` it builds and publishes that existing tag (Release + appcast) without
re-firing the App Store upload — use it to recover a failed Direct run.
**Still verify the live feed** (`curl -s https://distavo.com/appcast.xml | grep shortVersionString`).

**`release-appstore.yml` (App Store upload)** — two jobs:
1. `upload-appstore` (`macos-latest`, 30 min timeout): preflights the What's New file + all 8
   secrets, imports **both** `Apple Distribution` (signs the `.app`) and `3rd Party Mac Developer
   Installer` (signs the `.pkg`) certs into one throwaway keychain, installs the ASC API key +
   Mac App Store provisioning profile (validated: team ID, app ID `TEAMID.uk.co.riera.distavo`,
   `get-task-allow=false`), archives `-scheme Distavo-AppStore`, checks the archive embeds
   `Contents/embedded.provisionprofile` (else `TestFlight`-ineligible per ITMS-90889), exports the
   signed `.pkg`, re-checks the payload for that same file, then `altool --upload-app` — and
   greps the upload log for `90889`/"missing a provisioning profile" as a **hard failure even on
   exit 0** (Apple can accept-with-warning).
2. `submit-for-review` (`ubuntu-latest`, needs job 1): sits behind the **`app-store-submission`**
   GitHub environment — configure a required reviewer there once; every release then needs
   **one Approve click** on that environment, after which
   `python3 scripts/submit-appstore-review.py --until submit` runs. The version's `releaseType` is
   `AFTER_APPROVAL`, so it goes live automatically once Apple approves — no second click.

**Retry path** — `submit-appstore.yml`: manual `workflow_dispatch`, `dry_run` **defaults true**,
`until` picks a stop phase (`processed|compliance|version|attach|submit`). Use it if processing
timed out, after fixing an App Review rejection, or to stage-test before a real submission. Same
ASC secrets as `release-appstore.yml`.

## One version in review at a time (learned 2026-09-17, v1.14.0)

If the previous version is still `WAITING_FOR_REVIEW`/`IN_REVIEW`, the tag's App Store run uploads the
build fine but `submit-for-review` fails with **409 `ENTITY_ERROR.RELATIONSHIP.INVALID` "You cannot
create a new version of the App in the current state"**. Two ways out: replace the pending submission
(cancel it, rename the draft to the new version, attach the new build — loses the queue place), or wait.
For waiting: `nohup ops/submit-when-review-clears.sh <blocking> <new> <build> > ~/Library/Logs/Distavo/submit-when-clear.log 2>&1 &`
polls ASC every 30 min and dispatches `submit-appstore.yml` (dry_run=false) when the queue clears;
manual equivalent: `gh workflow run submit-appstore.yml --ref main -f version=X -f build_number=N -f dry_run=false -f until=submit`.
Locally the submit script needs PyJWT: `uv run --with "pyjwt[crypto]" --with requests python3 scripts/submit-appstore-review.py …`
with `ASC_API_KEY_P8_PATH/ASC_API_KEY_ID/ASC_API_ISSUER_ID` mapped from the `APPLE_API_*` names in `~/.tokens`.

## Setapp — stays manual

The **first** Setapp version must be uploaded through the Setapp Web UI (needs Marc's vendor
account; see `docs/setapp-submission.md` §4.1) — not scriptable, Setapp's own rule. Later versions
can be scripted once that first upload exists. The `Distavo-Setapp` scheme/xcconfig is already
release-ready (`configs/Setapp.xcconfig`, bundle ID `uk.co.riera.distavo-setapp`) — only the
upload step is manual.

## Gotchas

- All three editions ship as `Distavo.app` (`PRODUCT_NAME`) but only two bundle IDs exist
  (`uk.co.riera.distavo` for Direct + App Store, `uk.co.riera.distavo-setapp` for Setapp) — don't
  assume one bundle ID per edition.
- `CODE_SIGN_STYLE: Manual` everywhere; `DEVELOPMENT_TEAM` is deliberately blank in
  `apple/project.yml` and injected only via `DEVELOPMENT_TEAM=...` on the CI `xcodebuild` line.
- For the App Store Connect REST mechanics themselves (submission state machine, the 409 traps,
  age-rating/pricing/privacy prerequisites) — see the `mac-appstore-submission-api` skill; this
  skill only covers Distavo's CI wiring around it.
- Full secrets list + one-time Apple/Setapp setup: `docs/release-automation.md` and
  `docs/distribution-checklist.md`.

## Gotcha learned 2026-09-10 (v1.11.0 first tag failed twice in 90 s)

Global `xcodebuild` overrides reach **every** target in the build, including SwiftPM
**resource-bundle targets** (`FluidAudio_FluidAudio` since 1.11). Two of them break the archive:
`-xcconfig configs/Direct.xcconfig` on the command line leaks `CODE_SIGN_ENTITLEMENTS` (the
bundle looks for `Distavo.entitlements` inside the package checkout), and
`PROVISIONING_PROFILE_SPECIFIER=…` on the command line makes Xcode refuse ("does not support
provisioning profiles"). Rules: select the edition by **scheme + configuration only** (each target
maps its configs to its xcconfig in `project.yml`), and pass the profile as the user setting
`DISTAVO_APPSTORE_PROFILE_NAME=…`, which `configs/AppStore.xcconfig` turns into a target-scoped
`PROVISIONING_PROFILE_SPECIFIER`. `DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE` and `CODE_SIGN_IDENTITY`
are fine globally. Reproduce locally with an ad-hoc archive (`CODE_SIGN_IDENTITY=-`) — it fails
the same way. A tag whose runs failed before `gh release create` can be deleted and re-pushed.
