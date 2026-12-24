# Recall product acceptance

This is the repeatable product inventory and local acceptance contract for
Recall. It covers the complete user-facing surface in this repository. The
fixture is local, synthetic, deterministic, and cannot connect to production.

## Acceptance boundary

Recall has one product role: an authenticated learner. The same person also has
a signed-out state. There is no admin, authoring, guest, sign-up, password-reset,
or onboarding surface in this app.

The local fixture uses production-like volume and the normal app shell:

- 1,600 cards across 32 decks;
- 28 automatic technical decks and 4 manually opened curricula;
- 12,000 review-log rows across 190 days;
- 72 concept nodes and 72 primers;
- due, future, new, relearning, long-text, HTML, cloze, LaTeX, card/primer
  SVG, missing-media, revalidation, empty, offline, and partial-failure data.

All identifiers, emails, card text, review history, and credentials are
synthetic. `SanitizedRecallApi` overrides every exercised network method and
uses an invalid `.invalid` host as a final fail-closed boundary. The harness
does not read local production configuration, secure sessions, or user data.

Run the executable acceptance suite with:

```bash
./tool/flutterw test --no-pub test/production_scale_acceptance_test.dart
./tool/flutterw test --no-pub --platform chrome \
  test/production_scale_acceptance_test.dart test/web_shell_test.dart \
  test/browser/browser_sync_platform_events_test.dart
./tool/flutterw build web --release --no-pub \
  -t tool/recall_acceptance.dart \
  --base-href /Recall/ \
  --no-web-resources-cdn
```

The web harness accepts `RECALL_ACCEPTANCE_SCENARIO=rich`, `empty`, `offline`,
`partial_stats_failure`, or `signed_out` as a compile-time Dart define. `empty`
represents an account with no decks, cards, reviews, tags, concepts, or primers,
not merely an empty Study queue.

The fixture lives in `test/support` so both native and Chrome test compilers
can resolve it. The separate acceptance entrypoint displays a TEST DATA banner;
the normal website never imports that fixture or displays its banner.

## The frame and its routes

The look is in [design-language.md](design-language.md). Study, Read and Stats
are places; everything else is a page opened over them.

| Surface | Entry | Acceptance criteria | Finite risk cases |
|---|---|---|---|
| Startup | App launch | Cards kept on the device show without a loading page. A startup failure shows a readable error and says that offline data was kept. | Slow loader; loader exception; disposal while loading. |
| Sign in | Signed-out launch | Email and password accept input; the password is obscured; Sign in has a pending state; success opens Study; a failure stays on the form in words. The button stays above the keyboard. | Empty field; invalid credentials; double submit; restored session; external sign-out. |
| Study | Default place and `recall://study` | Study is the initial route. The only accepted deep link selects Study. Unknown schemes, hosts, paths, queries, and ports do nothing. | Cold link; warm link from another place; repeated link; malformed link. |
| Read, Stats | Their word | Choosing another place refreshes it without replacing the card in progress. Choosing the current one does nothing and keeps scroll and search. | One part fails; empty library; long list. |
| Settings, Choose a deck | "…" on Study; on Read and Stats it opens Settings at once | Opens a page; back returns to the same place and card. | Back during an update; long deck list; large text. |
| Explainer | A row in Read or Stats, or "Read: …" under an answer | Opens one explainer; back returns to its source without changing review state. Opened from an answer, its end offers "Back to the card". Opened from Read, its end names the next one in the contents, which takes its place, so back still leads to Read. Figures fit the width; tapping one opens it large with pinch-zoom. | Missing SVG; long title or body; unsupported markup. |
| System back | Android back gesture, Escape on a laptop | From Read or Stats, first back selects Study. From a page, back closes that page. On two pages, back first puts the facing explainer away. | Back during a page turn; repeated back. |

The words Study, Read and Stats run along the bottom of a phone, folded and
unfolded, both ways up. They stand at the left in a window 1000 logical pixels
wide or more, and on a phone lying down (under 500 high). Two pages show only
from 1000, unless large text leaves too little room for both. Resizing or
folding keeps the card, whether its answer shows, the place, the search and the
line he was reading.

On two pages the question lies left and its answer, or the explainer about it,
right. Keyboard input in a search field never triggers the Study keys.

Browser sync acceptance also covers reconnect, focus, page visibility,
serialized wake signals, bounded visible polling, replay-before-refresh,
failure recovery, disposal, and remote settings arriving during a revealed
card. Native-only reminder notifications and widgets are outside browser
parity; see [the website contract](../WEB_SETUP.md).

## Study inventory

| Feature or control | Acceptance criteria | Finite risk cases |
|---|---|---|
| The dot after the name | Still when all is well. It breathes while Recall loads for longer than a moment, and is peach once a review could not be sent; then a tap on the name says so in one sentence. No count, sync line or offline sign shows anywhere on Study. | Restart; reconnect; a refused review; reduced motion; screen reader. |
| Question card | Rich text is readable and scrollable. HTML, cloze, code, lists, LaTeX, missing media, and long content do not crash or clip. Meaningful image alt text is exposed once; authored empty alt stays decorative. | 320 px width; 2x text; malformed markup; revised content for the same card id; absent/empty/meaningful alt. |
| Show answer | Reveals the current card's answer and becomes the four ratings in the same place. Space does the same. It cannot rate or advance by tapping card content. | Repeated tap or Space; long answer; content revalidation card. |
| Again, Hard, Good, Easy | Only the four words, never an interval. Keys 1–4 select the matching rating once the answer is on screen. One visible card records at most one rating, and a press meant for the key that was there before does nothing. | Double tap or key press; keyboard input before reveal; reduced motion; offline outbox; last card; sync failure; rating while undo runs. |
| Undo | Takes back the latest rating or mark, restores the count and shows the question first. Confirms an Undo in another deck. Explains a late or failed attempt and allows retry after a refused save. | Refresh during Undo; offline restart after each write; last card; offline pending review; the end page; second tap; U and Ctrl+Z; mid page turn. |
| "…" | Like this card, Hide it until Sunday (once the answer shows), Something's wrong with it, Choose a deck, Refresh, Settings. An action always applies to the card it was opened on. | Card changes under an open sheet; short window; 2x text. |
| Something's wrong with it | Asks what is wrong without advancing the card. Each reason enqueues exactly once, confirms in one line and folds the card's corner until the app restarts. | Cancel; offline queue; flag sync failure; repeated open. |
| Catch-up | Above 60 due cards or twice the recent daily average, whichever is higher, "…" offers "Start catch-up": 20 a day, oldest due first, then lowest recall probability. "Review all due cards" ends it. A selected deck with at most 20 due cards shows them all, and those count toward the shared plan. The page itself never mentions a backlog. | Large backlog; persisted plan; daily cap; next-day reset; restart. |
| End of the session | "Done for today.", or "Enough for today." when a catch-up day is finished. No number. Up to three explainers worth rereading. The day's own drawing fills the room that is left; it draws itself once a day, is still with reduced motion, and is absent on low windows. "Keep going" pulls more; once nothing is left it becomes "Refresh". | Empty ahead queue; offline; repeated exhaustion; zero cards; undo from here. |
| Load error | Says so in words with "Try again", without clearing the owner-scoped snapshot or outboxes. | First launch offline; corrupt cache; restored snapshot. |
| Reread row | Opens the explainer. Opening removes only that suggestion. Undo removes only suggestions added by the undone lapse. | Missing explainer; synced review; offline local completion. |

## Choose a deck

| Feature or control | Acceptance criteria | Finite risk cases |
|---|---|---|
| Let Recall choose | Selects the automatic stream and returns to Study. A check mark shows the current choice. | No automatic decks. |
| Deck rows | Automatic decks come first, by subject. "Only when you pick them" holds the manual ones; they never enter automatic queues. A row opens exactly that deck. No counts. | 32 decks; long name; `Opt-in::`; experimental name. |
| Find a deck | Appears once there are enough decks to need it and filters both groups. | No match; large text. |

## Stats inventory

| Feature or control | Acceptance criteria | Finite risk cases |
|---|---|---|
| The number | Out of 100 cards seen again in the last four weeks, how many came back, then one sentence comparing it with the start of the line. Too little history says so and shows no number. | No reviews; all Again; boundary timestamp; 12,000 rows; missing earlier month. |
| The line | Four-week averages by week. Touching it names the week and its number. A screen reader hears the first and last values. | Missing weeks; today-only activity; narrow phone; 2x text. |
| Worth reading again | Up to four explainers with at least two misses, most missed first. | Missing tags or metadata; fewer samples; missing explainer. |
| Loading and errors | The number and the topics resolve on their own; one failure cannot blank the other. A failed history says so and offers "Try again". Pulling down reads the server; coming back to Stats does not. | One part fails; offline; repeated pull. |

Review-log, note-tag, due-date, and due-queue reads use keyset pagination. The
regression fixture forces a second page after 500 rows and verifies the stable
timestamp/id or guid cursor.

## Read and explainer inventory

| Feature or control | Acceptance criteria | Finite risk cases |
|---|---|---|
| Find a topic or a card | Filters explainers by title and module at once, and cards by their words. Clearing restores the page. | Empty query; no match; punctuation; rapid type and clear. |
| Reread and Lately | Up to three explainers behind missed cards, even after sync, then the ones about cards seen lately. Opening one clears its suggestion. | Same topic in both; missing metadata; next-day expiry; nothing studied. |
| Contents | Every explainer once, by chapter. A chapter opens in place. | Missing module; long title; hundreds of rows. |
| Explainer body | Renders safe supported HTML, LaTeX, and optional SVG with readable wrapping. | Missing or broken SVG; long body; 2x text; back navigation. |
| Try it | Outside a session, an explainer ends with a card or two he keeps missing there: four reviews in 14 study days with misses on at least two. It is never graded. | Hidden and suspended cards are excluded; optional decks only when selected. |
| Feedback | Two quiet words after the last paragraph. | Offline; repeated tap; account switch. |
| Refresh and errors | Pulling down reloads. Failed downloads keep the last library for the account; a successful empty response clears it. An error never touches Study. | One input fails; offline cold start; malformed response. |

## Settings and account inventory

| Feature or control | Acceptance criteria | Finite risk cases |
|---|---|---|
| Remember N of 100 cards | Saves only when the drag ends. The line under the slider gives the reviews a day this takes and follows the drag, from current stability of automatic review cards, and nothing without usable data. | Minimum; maximum; interrupted drag; offline save. |
| New cards a day | Changes one step, or runs while held and saves on release. Clamps from 0 through 999, persists the latest value, and has distinct spoken labels. | Rapid taps; both bounds; cloud failure; restart. |
| Oldest, Newest, Random | Mutually exclusive; affects the next queue load. | Change during a session; restart; offline pending value. |
| Remind me to study | Appears only in the phone apps. Requests permission when enabling; schedules only when due work is known and nothing was studied today; disabling cancels it. After a refusal it offers the phone's own settings. | Denied permission; unknown activity; zero due; account switch; missing settings activity. |
| Reminder time | Opens two wheels, hour and minutes; Set reschedules. Putting the sheet away changes nothing. | 00:00; 23:59; disabled state; day boundary. |
| New cards by deck | One step for one deck only; "Same as the rest" removes it. | 32 decks; 0; 999; long or duplicate names; offline save. |
| Sign out | Asks once. Signs out only after the review and flag outboxes are empty, and says so when it can't. | Pending writes; sync failure; external sign-out; next account. |

Preferences, snapshots, review outboxes, flag outboxes, catch-up state, and
remediation state are scoped by a one-way hash of the authenticated owner id.
The first owner after upgrade can claim legacy unscoped review state once.
Later owners cannot see it. Malformed pending preferences are preserved under
the same hashed owner scope and removed from the live pending slot so cloud
recovery can continue.

## Native, PWA, and accessibility inventory

| Feature or control | Acceptance criteria | Local evidence | Remaining boundary |
|---|---|---|---|
| iOS/Android due widget | Signed out shows an open/load state. Signed in shows due count, singular/plural label, updated/stale freshness, and opens `recall://study`. A failed native update must be retried even when the snapshot is unchanged. | Dart bridge regressions, Kotlin host contracts, Swift source/config checks, native compilation, and Android instrumentation APK assembly. | Widget rendering and tap on physical iPhone/Android; Swift widget behavior has no XCTest. |
| Study reminder notification | Contains no card/deck content, opens Study, delivers only when eligible, and offers settings recovery after denial. | Controller, Swift, Kotlin, and configuration tests. | Permission prompt, delivery, and tap on physical devices. |
| Android launcher shortcut | Opens only the exact Study deep link. | Manifest/configuration contract tests. | Installed-launcher tap. |
| Installed deep link | Cold and warm `recall://study` launches select Study; malformed variants are ignored. | Dart route tests plus all five Android host instrumentation tests on an API 36 emulator, including both notification-permission states. | Installed iOS cold/warm launch and physical Android launcher behavior. |
| Background/foreground sync | Requests a bounded sync, keeps failures non-fatal, and never exports raw error or user content. | Dart and Android native tests, operational envelope tests, and native compilation. | iOS fetch-result/timeout behavior and OS scheduler execution on installed apps. |
| Review haptics | Reveal, rating, undo, and completion map to their intended native feedback; web and unsupported platforms are no-ops. | Method-channel mapping tests. | Perceived feel and hardware setting interaction on physical iOS/Android. |
| Native launch continuity | Native splash remains visually continuous until Flutter paints and never exposes a white flash. | Launch-screen/configuration contracts. | Cold launch recording on physical iOS/Android. |
| PWA boot and installed identity | Shows an immediate splash, surfaces boot errors, uses the Recall name/icons/theme, loads local CanvasKit assets, and avoids registering a service worker on localhost. | Release web build, manifest/bootstrap tests, local browser pass. | Installed home-screen launch and deployed cache upgrade/offline behavior. |
| Reduced motion and tab accessibility | `disableAnimations` resolves transitions to zero. Inactive tabs retain state but reject pointer input and leave semantics/focus traversal. | Motion and indexed-stack widget tests. | VoiceOver/TalkBack focus order on hardware. |
| Zoom and large text | The PWA does not disable browser zoom. Core flows fit at 320×640 with 2x text and rating controls remain reachable. | Static viewport regression; widget visual tests. | VoiceOver/TalkBack and browser pinch zoom on real hardware. |
| Orientation and window class | The maintained iOS target is iPhone-only and stays portrait; web and Android resize between one page and two. No primary action clips. | iOS configuration, shell layout, and viewport widget tests. | Physical rotation and browser window management. |

## Evidence ledger

| Contract slice | Required executable evidence | Pass condition |
|---|---|---|
| Sanitized scale and core learner flow | `test/production_scale_acceptance_test.dart` | Corpus invariants, account isolation, restart/replay, rich traversal, and four degraded states all pass. |
| Every focused control/state contract | Full Flutter test suite, including pagination, owner scope, motion, Settings, native bridges, and platform configuration tests | No failed or skipped repository-owned regression. |
| Static correctness | `flutter analyze --no-pub` | No analyzer diagnostics. |
| Production-like web compilation | Sanitized acceptance entrypoint built in release mode with the deployed `/Recall/` base href and local web resources | Build exits zero on the same commit as tests. |
| Real browser surface | Compiled release fixture traversed at phone and desktop viewports | Primary controls remain reachable; no runtime exception, overflow, or stale route state. |
| Native compilation | iOS simulator tests/build and Android app/unit/instrumentation APK assembly | Compilers and host contract tests pass. Device-only rows remain explicitly bounded. |

The 2026-08-29 local rerun exercised the compiled rich release fixture at
411×914 and 1440×1000. Reveal, rating, undo, all tabs, the 72-row primer list,
the long-title/SVG primer, and Settings completed with no browser runtime
warning/error or clipped primary control. The API 36 emulator then passed all
five Android host instrumentation tests after the notification permission was
granted; the preceding denied-permission run also passed its blocked-delivery
path.

The 2026-08-31 rerun repeated the compiled rich release fixture at 411×914 and
1440×1000. It exercised reveal, rating, undo, flagging, direct-deck selection,
retention windows, future-date exclusion, primer search/opening, scheduling,
per-deck overrides, and sign-out cancellation. Separate release builds proved
the empty account across Study, Stats, and Read, an offline seeded review, an
isolated forecast failure with retention and concepts intact, and synthetic
signed-out sign-in. The browser emitted no runtime warning or error during the
rich pass and no primary control clipped. Android unit tests and instrumentation
APK assembly passed. The iOS simulator configuration compiled, but the local
CoreSimulator worker died before XCTest execution began; no current-run iOS
XCTest or installed-device behavior is claimed.

## Bug reproduction and disposition

| ID | Reproduction evidence | Shared cause | Disposition |
|---|---|---|---|
| RPA-001 | Rapidly call Good twice before the first async rating finishes; session count was 2 for one visible card. | Review mutation had no in-flight serialization. | Fixed with a controller lock and disabled rating controls. Regression: `a rapid double rating records the visible card only once`. |
| RPA-002 | Make the native widget update throw, then publish the identical snapshot; update attempts stayed at 1. | Dedupe state advanced before the platform acknowledged the update. | Fixed by committing dedupe state only after success and queueing one latest retry. Regression: `retries an unchanged snapshot after a transient update failure`. |
| RPA-003 | Save all-decks snapshot, then a direct-deck snapshot; the all-decks cache was replaced. | Every filter wrote the same snapshot key. | Fixed with per-deck snapshot keys and scoped clear. Regression: `all-decks and direct-deck snapshots remain independent`. |
| RPA-004 | Account A writes a snapshot/outbox, signs out, and account B starts; unscoped storage made A's state readable. | Review local state had no authenticated owner namespace. | Fixed with hashed owner scopes and a one-owner legacy claim. Regressions cover isolation, in-flight cleanup, and migration. |
| RPA-005 | Request 501 reviews, tags, due dates, or due cards behind a 500-row server cap; results stopped at 500 or offset paging could skip a row during mutation. | Aggregate reads were unpaged and the due queue used a mutable offset. | Fixed with stable keyset cursors. Regressions force page 2 for every data family. |
| RPA-006 | Seed a malformed owner pending preference plus a valid local mirror and cloud value; every sync returned early at the corrupt record. | The unreplayable pending slot remained permanently authoritative. | Fixed by preserving the malformed raw value in owner-scoped recovery storage, clearing only the unchanged live slot, then refreshing cloud state. |
| RPA-007 | Inspect the PWA viewport and attempt browser zoom; `user-scalable=no` and `maximum-scale=1` explicitly disabled it. | Boot HTML overrode the user's accessibility control. | Fixed by removing both restrictions. Static regression protects the viewport contract. |
| RPA-008 | Hold account A's first review or flag delivery open, replace the API session with account B while A's storage release is delayed, then release the delivery; the next A entry was sent through B's session. | Outbox draining checked only the storage namespace, not the authenticated user that began the flush. | Fixed by binding each delivery to both the API user and hashed owner scope. Regressions preserve A's undelivered suffix for reviews and flags. |
| RPA-009 | Hold account A's widget update open, sign out, sign in as B with the same aggregate, then release A's update; B's update was deduplicated and the queued clear became the final native state. | Widget acknowledgement used a shared signed-in boolean and shared queued snapshot across auth sessions. | Fixed with an in-memory session generation and owner identity. Regressions cover queued sign-out/sign-in and direct account replacement. |
| RPA-010 | While account A's widget update is held open, sign out A, sign in B, then sign out B before A's clear finishes; the shared clear-in-flight flag suppressed B's final clear and B's queued update ran last. | Clear deduplication tracked any queued clear instead of the signed-out session that requested it. | Fixed by binding queued clears to the auth generation. Regression proves the final native operation is a second clear. |
| RPA-011 | Traverse the rich production-scale fixture to Read, search for `concept 72`, and expect the final primer row; no result appeared. | The deliberately long final primer title replaced its searchable synthetic concept name, so the fixture contradicted its own user-flow assertion even though production title/module filtering was correct. | Fixed by retaining `Sanitized concept 72` in the long-title fixture. The corpus contract now proves both the search anchor and long-title risk case before the UI traversal. |
| RPA-012 | Pass `parital_stats_failure`; the harness silently ran the rich scenario and could report a green failure-state pass. | The scenario parser used rich as a catch-all default. | Fixed with one explicit branch per supported state and an `ArgumentError` for unknown values. Regression rejects a misspelled define. |
| RPA-013 | Sign in as synthetic account A, mutate cloud state, then sign in as B; both emails received one user id and shared reviews, flags, and preferences. Reconstructing dependencies also cleared local storage, and offline could never reconnect. | The fake model had one global identity/state bucket and immutable connectivity; its factory reset storage on every construction. | Fixed with deterministic synthetic owner ids, owner-scoped fake cloud state, mutable connectivity, and an opt-in storage reset. Regressions prove A/B isolation and exactly-once offline replay after reconstruction. |
| RPA-014 | Parse a card image with meaningful `alt`; CardFace kept only `src`, so assistive technology received no authored description. | The inline HTML image node discarded accessibility metadata and rendering had no semantic wrapper. | Fixed by preserving decoded alt text, exposing meaningful alt once, and excluding authored empty-alt images. Parser and widget semantics regressions cover absent, empty, and meaningful alt. |
| RPA-015 | Inspect the Settings minus/plus IconButtons with semantics enabled; global and per-deck steppers had indistinguishable unlabeled controls. | The shared stepper accepted only value/callback, so it had no setting context for accessible names. | Fixed by requiring a setting/deck label and emitting distinct `Decrease …` and `Increase …` tooltips. The production-scale Settings traversal asserts the global pair. |
| RPA-016 | Follow the documented harness command; it produced a debug build even though the clean-pass rule and shipped web lane require release behavior. | The repeatable command and evidence rule had drifted apart. | Fixed by documenting the sanitized release build with the deployed base href and local web resources. |
| RPA-017 | Build the release web harness; Flutter warned that `packages/cupertino_icons/CupertinoIcons` was referenced but its font asset was absent. | Recall used Cupertino icons on native iOS/modal surfaces without declaring the icon font package directly. | Fixed by adding the direct `cupertino_icons` dependency. The final release build must complete without the missing-font warning. |
| RPA-018 | Add reviews dated on a future local calendar day, then inspect retention, heatmap, concept rankings, review totals, and streaks; future rows contaminated past-looking Stats. | Stats transforms enforced only a lower date bound. | Fixed by rejecting future local days while retaining same-day later timestamps. Focused regressions cover every affected transform. |
| RPA-019 | Open web Settings and enable “Daily reminder”; the switch persisted as active and showed a time even though the web platform deliberately performed no delivery. | Settings exposed a native-only feature while the non-native platform adapter returned successful no-ops. | Fixed by exposing the reminder card only when the shell is running as native iOS or Android. The production-scale non-native traversal asserts that the control is absent. |
| RPA-020 | Launch the documented `empty` scenario, then open Stats or Read; it still exposed 12,000 reviews and 72 primers. | The fake API emptied only selected Study cards while returning the rich corpus from the remaining collection methods. | Fixed by emptying every learner-owned fake collection. A regression checks decks, queues, history, tags, concepts, primers, due dates, and counts together. |

## Clean-pass rule and blocked evidence

A local clean pass requires the production-scale suite, all focused regression
files, analyzer, full Flutter test suite, and release web build to pass on the
same commit. Visual acceptance must traverse the compiled rich fixture at phone
and desktop sizes with no runtime exception or clipped primary control.

The following are not represented as local passes:

- native widget, reminder, shortcut, haptic feel, launch appearance, background
  scheduling, VoiceOver, and TalkBack behavior require installed physical
  devices;
- Android emulator instrumentation is local evidence, not proof of physical
  notification delivery, launcher behavior, or OEM-specific background rules;
- TestFlight installability requires a merged build and App Store Connect;
- deployed PWA cache upgrade/offline behavior requires the production host;
- Undo deliberately restores a local pre-rating snapshot. Eliminating its
  documented cross-device conflict needs a server row-version schema change.

No production schema, storage, credentials, deployment, or user data may be
changed as part of this local acceptance run. Those boundaries require an
explicit approval and a separate live readback.
