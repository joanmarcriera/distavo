# Free to download, one-time unlock

Status: **approved by the owner on 31 December 2026, not released yet.** App Store edition only. `release-appstore.yml` switches it on;
a plain `xcodegen generate`, the Direct edition and the Setapp edition stay without it.

Switch it on: `cd apple && DISTAVO_UNLOCK=YES xcodegen generate`, then build the scheme Distavo-AppStore as usual. That
includes `project-unlock.yml`, which links the `DistavoUnlock` library and sets `DISTAVO_UNLOCK_FLAG=UNLOCK_ENABLED` for the
App Store target alone (only `configs/AppStore.xcconfig` reads it). A plain `xcodegen generate` switches it off again.

## Rules

1. Recording and transcription are free without limit.
2. The first 10 notes are free. What counts: the first note, with its summary, of one recording. What does not: a
   regenerated note, another version of a recording that has its note, a failed note, a transcript-only note (the
   summary was rejected, or the recording was not a meeting), notes written while unlocked.
3. After 10, a new recording is still transcribed and its transcript saved. Its note waits and is written
   automatically after the unlock, from the saved transcript, with any corrections made to it.
4. One non-consumable purchase, `uk.co.riera.distavo.unlock`. The price shown is always the one StoreKit returns. When it
   cannot be loaded the app says so and the button is off.
5. Whoever first downloaded a version below `UnlockRules.firstFreeVersion` keeps everything.
6. What cannot be verified locks nobody out: the state is "unknown", notes are written (and counted), and the store is
   asked again, at most every 5 minutes.
7. No telemetry, accounts or servers. The count and the last verified answer are in `unlock.json` in Distavo's support folder.

Where it is said: one line under the list of notes, a section in Settings > General (terms, price, Unlock, Restore
Purchases), a menu line while a note is waiting, a sheet that only opens on a click, and one notification, the first time
a note waits.

## Where the code is

| Part | Place |
|---|---|
| Rules, versions, entitlement, wording | `apple/DistavoCore/Sources/DistavoUnlock/UnlockRules.swift` (pure) |
| Count, state, buy, restore | `.../DistavoUnlock/UnlockCenter.swift`, with the `PurchaseStore` protocol and the test store |
| StoreKit | `apple/Sources/Distavo/Unlock/StoreKitPurchaseStore.swift`, the only file that imports it |
| Screens, wiring | `Unlock/UnlockViews.swift`, `Core/WatcherController+Unlock.swift` |
| Holding a note | `DistavoCore/HeldNote.swift`: a neutral `noteGate`, nil by default, that knows nothing of purchases |

`DistavoUnlock` is its own library, linked by the App Store target only, and only when switched on. DistavoCore, which every edition links, holds
only the neutral gate.

## Edge cases

| Case | What happens |
|---|---|
| Offline after buying | Stays unlocked: the verified purchase is remembered |
| Offline, never verified | Unknown: notes are written |
| Ask to Buy | "Waiting for approval"; the approval arrives through `Transaction.updates` and the notes are written |
| Purchase confirmed, but not yet in the store's list | Unlocked at once and remembered |
| App Store call never returns | One wait of 15 seconds after launch, then notes are written; scans never wait for it |
| Cancelled | Nothing is said |
| Refunded | The unlock ends, existing notes stay, the count is where it was. Earlier paid buyers stay unlocked |
| Store verified but lists no purchase | A remembered purchase stays: only a revoked transaction ends it |
| Summariser offline when a note must wait | Transcribed all the same |
| Recording deleted while its note waits | The note is written from the transcript after the unlock |
| Moved to the Bin from Distavo's queue | The waiting note is dropped with it; the transcript file stays |
| Note fails after the unlock | An ordinary failure; Retry starts from the transcript |
| `unlock.json` deleted, or a new Mac | The count starts again; a purchase is found again through the store. Accepted, no attempt to prevent it |
| Sandbox, TestFlight, App Review | `originalAppVersion` is always `1.0` there, so it is ignored: testers see the limit and the purchase |

## Release order

On macOS `AppTransaction.originalAppVersion` is the marketing version first downloaded. It says nothing about what was
paid. So `firstFreeVersion` (call it **W**) must be a version that was never on sale at a price.

**The risk.** Say W is the version in which the feature first appears. A version goes live as soon as it is approved, and
the price is switched to free some time later. Everybody who buys in between has paid, and has W as original version: the
app takes them for free users and asks them to pay again. The reverse order is no better: price to free first, and
everybody who downloads the old version gets everything for ever.

**The order that harms no buyer** uses two versions, V (**1.28.0**) then W (**1.29.0**, the constant). Steps marked (owner) are clicks in App Store Connect.

1. When 1.27.0 has left review: `scripts/setup-unlock-purchase.py --go` creates the purchase from `apple/metadata/unlock.json`.
2. Tag **V**, flag on, constant = W, **still paid**. The workflow uploads it and stops after attaching the build.
   `scripts/setup-appstore-listing.py` then sends the store texts, while the version can still be changed. (owner) On the
   page of version 1.28.0, under In-App Purchases and Subscriptions, add "Distavo Unlock", then Add for Review and Submit. Apple
   takes a first purchase only this way; its API does not. In production everybody on V has an original version below W and is
   unlocked, so buyers of V see no limit. In review the sandbox shows the limit and the purchase (`review-notes.txt`).
3. When V is live and the purchase is approved: tag **W**. The workflow stops after attaching the build here too, because
   Apple copies the old store texts, which say "one purchase". Send the new ones with `scripts/setup-appstore-listing.py`, then run
   `scripts/submit-appstore-review.py --until submit --release MANUAL`. Once approved, W waits.
4. When W is approved and waiting: (owner) change the price of the app to free. Wait until the store shows it as free in every
   country, at least 24 hours. Schedule no price increase.
5. (owner) Release **W**. From here on new downloads start on the 10 free notes. Publish the website texts the same day.

Cost: whoever downloads V for free between steps 4 and 5 keeps everything. That is lost revenue for a few days, and no buyer
is harmed. Having W approved first keeps the gap to about a day.

Conditions:

- V and W are built with the unlock on: `release-appstore.yml` sets `DISTAVO_UNLOCK=YES` and stops when the archive has no product id.
  `ops/pre-tag-check.sh --full` builds the same way and checks that the other editions stay without it.
- The release pipeline publishes automatically on approval. **W must be set to manual release**, or not submitted before
  step 4 is finished.
- No version equal to or above W may ever be sold at a price. If another release has to go out while the app is still
  paid, raise the constant first. A build already live cannot be corrected, only replaced by an update.
- The app was free from launch until 6 September 2026. Those people are below W too and keep everything. This is intended:
  they cannot be told apart by version.
- Going back to a paid app after W: new buyers would have an original version at or above W and would be asked to pay
  again. Ship a build with the flag off first.
- Alternative, not built: compare `originalPurchaseDate` with the date of the price change. It needs one version instead of
  two, but the date must be fixed before the build is submitted, and price changes do not reach every country at once.

## Free codes for reviewers

Apple no longer offers promo codes for purchases; offer codes replace them, and they work for a one-time purchase on
macOS 15 or later. The unlock's buttons have "Redeem Code…" there (`RedeemCodeButton`), which opens Apple's own sheet.
Codes are made in App Store Connect once 1.29.0 is on sale and the purchase is approved: App > In-App Purchases >
Distavo Unlock > Offer Codes, a free offer, one-time codes. Apple's limits: at least 500 codes a batch, 6 months at most,
one code per customer and offer. [Apple's page](https://developer.apple.com/help/app-store-connect/manage-in-app-purchases/create-offer-codes-for-in-app-purchases/).
Not tested yet: redeeming a real code, which needs the approved purchase.

## What the owner does

The three (owner) steps above. Before submitting V, test a purchase, a
refund, Ask to Buy and Restore with a sandbox account.

## Testing

- Unit tests: `DistavoUnlockTests`, `HeldNoteTests`.
- A Debug build in a test home (`DISTAVO_TEST_HOME`) never talks to the App Store:
  `DISTAVO_TEST_UNLOCK=new|bought|paid|offline` chooses the answers, `DISTAVO_TEST_OPEN=unlock` opens the sheet.
- `ops/test-purchase.sh` runs the app's StoreKit code against Apple's local test store: buy, relaunch, refund, Ask to Buy, and
  a failed payment. StoreKit refuses a purchase in an app without a window; Distavo's button is always in one. Passed on 31 December 2026, macOS 27.2. There the
  original version was the marketing version, not the build number. Not covered: the sandbox, and an earlier buyer.
- `apple/StoreKit/DistavoUnlock.storekit`: local purchases from Xcode. No scheme refers to it. Choose it by hand in Edit
  Scheme > Run > Options and do not commit that change. Its price is invented. The version there is `1.0` as in the sandbox.

## Rollback

Make a build with the flag off and release it. Nobody is limited any more and the notes that were waiting are written at the
next scan, because without a gate a held note is written. Exception: waiting notes whose recording was deleted stay
transcripts. If the app stays free, take the purchase off sale first. If it becomes paid again, do that after the flag-off
build is live. Purchases already made need no action.
