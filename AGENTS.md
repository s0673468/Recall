# Recall — agent instructions

<!-- shared-rules:v1 -->
Shared rules, skills and helper roles load on their own from this machine's
global instructions. This file holds only what is special about this project.
A shared safety or approval rule wins over this file; for project facts, this
file wins.
<!-- /shared-rules -->

## What this is

Recall is German's Android spaced-repetition review app (Flutter) with its own
Supabase project and FSRS scheduling engine, independent of Health data. Laptop
and web review use the separate Recall Hub repository. The Dart package name
stays `health_anki_flutter`. Shared Flutter UI comes from the pinned `house_style`
kit. Recall owns its auth and session storage. The Anki collector that feeds
Health stays in Health.

Platforms are **Android and web only**. iOS source, `IOS_SETUP.md` and the
built-in PWA (`WEB_SETUP.md`) are preserved history: do not build, test or
release from them. Preserved iOS tests are tagged `apple-mobile` and skipped.

## How to run and check it

Testing follows the shared `tests-work` block ("How we work with tests") in
`~/.config/agent-policy/policy.md`; `delivery-proof` selects the gate.

- Main paths: `./tool/bootstrap_flutter`, `./tool/flutterw pub get`, then
  `./tool/run_main_paths`: invented deck → reveal/rate → offline Undo → flag →
  deck search → Stats/Read → Settings. Expected results: `docs/main-paths.md`;
  matching incident checks: `docs/check-incidents.md`.
- `.flutter-version` and `tool/flutterw` select the supported SDK. The hosted
  `CI` PR gate always runs the main paths and keep list, with affected-area
  Flutter shards for mapped source changes. Main, manual and scheduled nightly
  runs use the full `CI` suite. See `docs/testing.md` for both speeds.
- Keep-list: FSRS scheduling, due/new counts and daily limits; durable outboxes,
  replay/acknowledgement, Undo and recovery; snapshots and owner migrations;
  account isolation, sign-out and secure sessions; honest counts, personal-data
  privacy, upgrade preservation, backup/restore and public-runner/gate boundaries
  (`test/ci_workflow_test.dart`). Full store/tester proof stays.
- Test-file removal also updates `tool/flutter_test_timings.json`.

## What must not break

- **Supabase is the source of truth** for cards, notes, FSRS state,
  `review_log` and `user_settings`. The local snapshot is a disposable cache. The
  review, flag and preference outboxes are pending writes: never discard them,
  and never let them make the device authoritative.
- **Replay is idempotent** through `client_event_id` and the `apply_review` RPC.
  Scheduling is newest-review-wins; `reps`/`lapses` accumulate from server state.
  The SQL and Dart halves must stay in step (`review_replay.dart` and
  `scripts/supabase/verify/`).
- **Desktop Anki authors content; Recall owns scheduling.** Never create or edit
  card or article content from code changes. Content work goes through the
  `anki-revision` skill.
- **Study days reset at midnight America/Sao_Paulo**, whatever the device
  timezone (`lib/features/review/domain/study_day.dart`, also Recall Hub's
  contract). Unknown counts stay unknown and never show as zero.
- **Schema changes** follow `scripts/supabase/README.md`. Repository changes
  never apply SQL to production; a production apply and production smoke writes
  each need their own approval and a current backup. Take that backup with
  `~/Code/backup_/tools/pre-change-snapshot recall --reason "<why>"` (runs from
  gema, M1 or M3) and stop if it fails.
- **Build input** is only `SUPABASE_URL` plus `SUPABASE_ANON_KEY`
  (`config/supabase.local.example.json` is for local bootstrapping). No
  service-role key or production data in the repository.
- **Diagnostics** (`operational-event/v2`) hold only fixed enums, timestamps,
  bounded numbers and an opaque run ID: no exception text, content,
  identifiers, paths, endpoints or credentials, and no network telemetry.
- **Look and feel** (checked by looking, not by tests):
  - Layout: screens fit a 320–360 dp phone at 2x text scale without overflow or
    clipped titles. An unfolded phone shows one page, like the folded one, with
    larger reading type and the words along the bottom; only a laptop window
    (from 1000 dp) shows two pages side by side.
    Settings and the places stay reachable in short windows.
  - Theme: dark only. Colours, type sizes and motion come from the
    `house_style` kit. Cards and explainers are set in STIX Two Text, the rest
    in DM Sans. Quiet text stays readable on its background.
  - Accessibility: buttons expose a semantic label and tap action with touch
    targets of at least 48 dp. Rating and undo announce live feedback. Sliders
    announce their real value. Charts give a short screen-reader summary.
  - Motion: respect reduced motion; haptics stay restrained; web feedback is a
    no-op.

## How it ships

Android is built and released from this repository on the existing package and
signing identity, preserving app data; a CI debug APK is not a signed in-place
update. Release signing, unsigned staging and device install steps are in
`ANDROID_SETUP.md`; install on a device only when asked. The tracked build
number must exceed the installed build. Web review ships from Recall Hub.

## Skills this project leans on

- Any screen change: `visual-acceptance`, against the look-and-feel list above
  and `docs/design-language.md` (the house-style kit defines the family design).
- Android build to put on German's phone: `job-android-delivery`.
  Before a build goes to German's phone, run the `job-android-delivery` upgrade check
  (`android-upgrade-check --old <his current build> --new <candidate> --start-emulator
  --package com.german.health_anki_flutter`): same signer, higher versionCode, installed over the old build on a
  throwaway no-GPU emulator, app data still there, app starts. Its PASS replaces the GPU
  emulator + Terra hands-on for this personal app (German, 2026-11-30).
- Pull request ready or stuck: `git-pr-babysit`; failing CI shard:
  `git-ci-flake-failure-miner`.
- Project-local: `skills/anki-revision` for any card, flashcard, library or
  semantic-review content work.

## Where to look

- `README.md`: data ownership, replay, undo and diagnostics contracts.
- `ANDROID_SETUP.md`, `docs/testing.md`, `scripts/supabase/README.md`.
- `docs/design-language.md`, `docs/content-revalidation.md`,
  `docs/bot-guide-study.md`, `docs/card-golden-standard.md`.
- `tools/recall_sync/README.md`: the Mac-local Anki autosync runtime.

## Calm screens

Show only what German can act on right now. Study never shows counters, sync
states, forecasts, intervals or captions. Numbers belong on Stats.
Show a problem in one short line only when German needs to act.
