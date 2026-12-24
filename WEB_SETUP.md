# Recall website

> **Retired built-in PWA.** Web review now uses Recall Hub; see the
> [web client pointer](web/README.md) and the
> [Recall Hub source and setup guide](https://github.com/s0673468/recall-hub).
> This guide describes the legacy Flutter PWA. Its source is preserved, but it
> is no longer built or published: the Pages workflow is disabled, so the
> deployment notes below are historical.

Open [Recall](https://s0673468.github.io/Recall/) and sign in with the same
Recall account used on Android. The website is the same Flutter application,
with the same Supabase backend, FSRS scheduler, card renderer, and account-scoped
study settings. It does not import a second copy of your collection.

## Browser layout and features

The words Study, Read and Stats run down the left side of a wide window and
along the bottom of a narrow one. Settings and the decks are behind "…".
The website looks like the Android app: one design, dark only. See
[the design language](docs/design-language.md).

A window from 680 pixels wide shows two pages: the question left, its answer or
explainer right. The two scroll on their own. Narrower windows and large text
show one page. The card, the search and the place survive resizing.

The website does everything the phone app does on the page: reviewing, undo,
marking a card, choosing a deck, reading, search, Stats and Settings. Space
shows the answer; keys 1–4 rate it once it shows; U or Ctrl+Z undoes. Every page
is reachable with the keyboard.

Native daily reminder notifications, home-screen widgets, secure OS storage,
and haptics are device integrations. They remain available in the Android/iOS
apps; the website uses browser storage and does not promise scheduled delivery
after its tab closes. The website can be installed as a PWA using the browser's
install or Add to Home Screen action.

## Synchronization

Supabase remains the authority for cards, review history, scheduling, flags,
and study settings on every platform. Reviews and flags made without a
connection remain in the existing durable outboxes and replay on reconnect.
Pending settings are account scoped and replay before cloud settings are read.

An open, visible, online browser tab catches up once a minute, and immediately
on reconnect or returning to the page. Wake signals share one serialized sync
path: pending writes are delivered first, then an idle study queue refreshes.
An active card is preserved so a background refresh cannot replace a question
or answer while you are studying. Use Reload to explicitly reload that queue;
Decks, Stats, and Read refresh through their existing tab/refresh controls.
Hidden, offline, and signed-out tabs do not poll.

Undo is still the Android app's single-level session action. Local disposable
remediation and catch-up presentation state retain the existing device-local
behavior; they do not become a second cloud scheduling authority. Keep one
active Recall tab per browser while reviewing offline: browser storage is
shared across tabs, but write serialization is scoped to an app process.

## Development and deployment

From the repository root:

```bash
./tool/flutterw pub get
./tool/flutterw run -d chrome \
  --dart-define-from-file=config/supabase.local.json
./tool/flutterw build web --release --no-pub --base-href /Recall/ \
  --no-web-resources-cdn \
  --dart-define-from-file=config/supabase.local.json
```

Use only `SUPABASE_URL` and `SUPABASE_ANON_KEY` in build configuration. Never
bundle a password, service-role key, or automatic sign-in credentials. The
existing Pages workflow deploys the protected `main` build after merge.
The startup screen shows the website build's short commit ID (also available
in the page's `recall-build` metadata). A quiet **Update ready** notice appears
on desktop when a controlled tab has a new worker waiting. Narrow screens omit
the notice to keep header actions reachable. Open the notice for instructions,
or dismiss it and finish studying. It never reloads the page or changes the
running session. Finish the session, close **all** Recall tabs and standalone
PWA windows, then reopen Recall to let the versioned worker activate. Keep browser
data: pending reviews, flags, and settings use existing durable browser outboxes.
The notice arrives with this build; an older already-cached build still needs
the close-all-tabs/reopen step before it can show the new notice.

For isolated testing with synthetic data and no production connection, use
the commands and workflow inventory in
[product acceptance](docs/product-acceptance.md). A fixture pass proves app
behavior, not live account access or cross-device delivery. Live acceptance
requires an authenticated browser and the Android app to observe the same
account; do not create real reviews merely to populate a test screenshot.
