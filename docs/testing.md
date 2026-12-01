# Local test feedback

Use the smallest relevant checks while editing, then run the required CI on the
final commit. Recall is public and its hosted checks use free standard runners.

Prepare the pinned SDK with `./tool/bootstrap_flutter` and resolve dependencies
with `./tool/flutterw pub get`. Reuse the SDK and package/build caches; do not run
`flutter clean` between ordinary edits. Install each Python tool's requirements
in an isolated environment when working on that tool.

```sh
# Plan only. Includes branch changes since merge-base, staged, unstaged and
# untracked files; both paths of renames/deletions are considered.
python3 tool/affected_tests.py --base origin/main

# Run portable checks on ger-z. The default is two Flutter workers; choose a
# concurrency no larger than the fleet reservation.
python3 tool/affected_tests.py --base origin/main --run --concurrency 2

# Include an extra dependency when a change has a relationship beyond imports.
python3 tool/affected_tests.py --base origin/main --path lib/features/review/data/recall_api.dart

# Run selected native Android checks, after pub get.
python3 tool/affected_tests.py --base origin/main --lane android --run
```

Recall's application platforms are Android and web. There is no iOS lane:
iOS is not maintained, and its preserved tests are tagged `apple-mobile` and
skipped.

Dart selection follows transitive imports, exports and parts, including
conditional platform imports. File-based Dart contract tests run alongside each
Dart subset. A new module with no test consumer runs the full Flutter suite.
Python tool changes select their owning suite without starting Flutter. Native
changes select that native lane plus all Flutter contracts. Unknown paths,
dependency/configuration changes, selector changes or an unavailable Git base
select all lanes. Plans list deferred native lanes explicitly.

The analyzer remains broad because type errors can cross a test boundary. The
selector is a feedback aid, not a proof of exhaustive dependencies: runtime data,
reflection and semantic relationships still need the full final CI. Each executed
command prints its wall time and exit status. Narrow runs do not create reusable
passing-gate receipts. Combined plans avoid repeating the flag-report suite
when its Dart wrapper is already selected.

## Suite speed

Hosted CI splits the Flutter tests into four whole-file shards with
`tool/flutter_test_shards.py` and runs each at `--concurrency=4`, the hosted
runner's vCPU count. Matching test-source/SDK timings balance loading and test
cost; new or edited files fall back to source-size estimates. Timing metadata
never selects or excludes tests. Built-in `--total-shards` is avoided because it
slices the tests inside every file, so each shard would still compile the whole suite.
The required `flutter` check passes only when `flutter-checks` (analyze, browser
and tooling tests) and every `flutter-tests` shard succeeded.

On a PR, the Flutter VM shard planner reads `refs/worktree/fleet-gate-base`
first. If the ref is absent, it uses `FLEET_GATE_BASE` (GitHub supplies the PR
base SHA). A broken ref triggers a full run. The planner compares the
committed head with the merge base. `tool/flutter_gate_selection.py` maps
specific presentation sources to their test groups. Only named groups can be
deferred, and imports can pull them back in. The fixture main paths, generated
rules, protected tests and new test files run every time. Changes outside the
map, more than 40% of mapped areas, missing history, or a selection error run
every group. The first shard logs the selection. The browser checks, analyzer,
Android lanes and standalone Python suites run for every PR.

The full target is the same `CI` workflow on a push to main or a manual run.
`Nightly full checks` calls it every night on main and has no separate notifier.
To run the Flutter VM portion locally after `pub get`, use the same shard
planner and Flutter command. Set `FLEET_GATE_BASE` to a commit for the PR
selection, or pass `--full` to ignore all base settings for the full run.

```sh
shard_files="$(python3 tool/flutter_test_shards.py --total 1 --index 0 --full)"
./tool/flutterw test --reporter=failures-only --exclude-tags apple-mobile \
  --no-pub --concurrency=2 $shard_files
```

The local before/after measurements and full-gate results are recorded in
[Test gate performance](test-gate-performance.md). Use the JSON reporter for
per-file loading and test-body timings; include loading costs when comparing
shards because compilation dominates this suite.

Use `--no-timings` on the shard-listing command to reproduce the former
source-size partition for a comparison. Refresh the advisory profile only from
complete, successful JSON-reporter runs of the unchanged test sources, using
the current Flutter pin and four workers. Stale entries may remain: their
hash/SDK mismatch safely falls back without making a test edit fail the gate.

Tests that drive a 503 or an offline transport through postgrest wrap the call
in `withInstantRetryBackoff` (`test/support/instant_retry_backoff.dart`). Every
retry still runs; only the real 1 s + 2 s + 4 s backoff sleep is skipped.

## Study flow in a browser

After preparing the pinned Flutter SDK and dependencies, run this fixture-only
acceptance in headless Chrome (set `CHROME_EXECUTABLE` if Chrome is not on PATH):

```sh
mkdir -p build/t
TMPDIR=build/t timeout --signal=INT --kill-after=10s 180s \
  ./tool/flutterw test --no-pub --platform chrome --concurrency=1 \
  --reporter=expanded --timeout=20s test/study_flow_browser_acceptance_test.dart
```

The 180-second budget includes browser compilation/startup. The relative
checkout-local temporary directory also keeps Chromium's Unix socket paths short
in deeply nested worker checkouts. Flutter currently ignores `--concurrency` for
web tests; this command runs one test file in one browser.

The 12 cases exercise the production StudyScreen, controller, durable store and
browser Web Locks with synthetic cards, in-memory preferences and a fake API.
They check Space reveal, second Space = Good, each 1–4 rating (ignored before
reveal), an unrevealed next card, Like/unlike, dislike, and restoration with Undo.
Both ordinary completion and catch-up completion say **Undo hide** after dislike
or a deletion flag, including after the transient notice expires. A rating after
restoration still says **Undo last rating** and its Undo removes the pending
rating and daily count.

The previous Chrome attempt used the native widget fixtures in
`study_flow_polish_test.dart` and stalled on storage. Browser promise callbacks
need the real event loop; awaiting Web Locks inside Flutter's fake async clock
can park setup or an action indefinitely. This dedicated acceptance uses
`tester.runAsync` for setup, actions and storage assertions, with a five-second
bound on action completion. It keeps production locking and existing tests
unchanged. No account, production configuration, real card/article content or
external test service is used. This checks this checkout's preserved Flutter
Study surface; Recall Hub acceptance belongs to its own repository.

## Coverage boundaries

List feedback uses open card flags and the existing note `node::` tags. The
library and reading rows say **Has liked cards** / **Has disliked cards**, since
primers have no direct feedback identity. Both icons can appear for one concept;
deletion flags and unmapped notes do not imply dislike. One paginated metadata
load serves every row, with pending local actions overlaid before mapping.
Feedback loads independently, so a slow optional read cannot block reading rows.
The Stats library route also reuses its already-loaded review identities to map
legacy cached likes that have a card ID but no note GUID. Unmapped card IDs stay
unmarked; this fallback does not fetch card content or add network requests.

`test/list_feedback_test.dart`, `test/recall_api_list_feedback_test.dart` and
`test/list_feedback_lists_test.dart` cover this contract with synthetic metadata
and an in-memory HTTP transport. The last file also runs with `--platform chrome`
using the browser command above. This covers the preserved Flutter list surface;
the maintained Recall Hub web client remains in its separate repository.
`test/list_feedback_stats_cache_test.dart` checks the Stats-to-library fallback
with the production cache shape and asserts no duplicate metadata reads.

- Flutter tests exercise scheduling, replay/idempotency, auth, owner isolation,
  offline state and synthetic UI flows. Mock HTTP tests do not execute PostgreSQL
  RPCs or prove production row-level security. Schema/RPC checks have their own
  documented local/production authority in `scripts/supabase/README.md`.
- Android unit/lint and `assembleDebugAndroidTest` check code and compilation.
  Building the instrumentation APK does **not** execute its device tests.
- Keep Android native behavior checks when changing Kotlin bridges, widgets or
  persistence. iOS XCTest and the simulator helper are not maintained
  (Android + web only); the CI `ios-native` context is retired and kept only as
  a check name.
- Python tools have direct suites in `tools/*/tests`, `tool/tests`, `scripts/tests`
  and `web/tool/tests`. The broad Flutter suite alone is not the whole CI gate.

For a failing behavior, add a regression that fails before the fix, run that
test while iterating, then use the affected plan. Required CI runs the per-PR
selection on the final head. A changed head invalidates its earlier receipt.
