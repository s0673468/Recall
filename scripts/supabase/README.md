# Recall Supabase schema

This directory is the canonical, repository-owned schema for Recall’s separate
Supabase project. A fresh checkout no longer needs SQL from Health, a private
runtime directory, or an archived planning document.

The files describe the deployed contract used by the Flutter client, the Anki
importer, concept sync, flag tools, and review replay. They contain no project
URL, API key, service-role key, or production data. The established owner UUID
is schema data. The six original user-owned tables default to the signed-in account
when `user_id` is omitted. SQL-editor and service-role sessions without an
authenticated user keep the established sync owner as their fallback.

## Contract at a glance

| Object | Required contract | Writer |
| --- | --- | --- |
| `decks` | Anki deck id, name, soft deletion, per-user uniqueness | Anki importer |
| `notes` | content, tags, LaTeX metadata, deck link, soft deletion; `guid` uses `C` collation for bytewise keyset pagination | Anki importer |
| `cards` | note link (same owner as the note, 014), FSRS state, `cloud_seen`, `deleted`, `suspended` | importer for identity/content state; Recall for scheduling |
| `review_log` | review result and timing, `client_event_id` ledger | `apply_review`; Recall undo may delete its one exact row |
| `user_settings` | JSON `fsrs_params` and `recall_prefs`, unique per user/key | importer seed and Recall |
| `page_feedback` | one choice per owner and explainer, including clears | Recall and Recall Hub |
| `note_flags` | wrong/confusing/too_long/duplicate/dislike/delete corrections; like is a standing style preference | Recall inserts; revision tooling resolves corrections |
| `concept_nodes` | `node_id`, title, module, difficulty, update time | service-role concept sync |
| `concept_pages` | title, HTML primer, optional SVG hero figure, `extra_figures` (JSON array of at most 3 `{svg, after_paragraph}` inline figures, default `[]`), update time | service-role primer authoring |
| `deck_counts()` | due/new counts excluding deleted notes/cards and suspended cards | database RPC |
| `apply_review(...)` | atomic newest-review-wins merge with accumulated counters; a review for a deleted card or one outside the resolved owner's account is acknowledged with `0` and no log row | database RPC |
| `daily_review_stats(p_from date, p_to date)` | authenticated owner’s review counts, new cards, study seconds, and true retention per São Paulo study day | read-only database RPC |

User-owned tables have row-level security. `concept_nodes` and `concept_pages`
are global read-only reference data for clients; only service-role tooling writes
them. The service-role key remains outside Git.

`daily_review_stats` accepts inclusive dates up to 400 days apart. It uses the
same fixed UTC−03:00 midnight as Recall’s study-day code and returns only days
with a logged review. Each logged rating counts as a review. A card is new only
on the day of its first recorded review, and only when it has no desktop-era
reps (`015`): a card imported from desktop Anki keeps its lifetime `reps` but
has no Recall `review_log` rows, so `cards.reps` minus the card's Recall rows
above zero means it is not new. Health's Recall collector and the app's daily
new-card budget use the same rule. Study seconds are the sum of known
`elapsed_ms` values divided by 1,000 and truncated to whole seconds. The value
is NULL when every duration that day is unknown. True retention is the share
of eligible ratings at Hard or above, using Recall Stats’ review-state rules.
It is NULL when no ratings qualify. A caller without an authenticated user ID
has no review rows.

## Exact apply order

Apply each file as one transaction, in this order:

1. [`migrations/000_base_schema.sql`](migrations/000_base_schema.sql)
2. [`migrations/001_note_flags.sql`](migrations/001_note_flags.sql)
3. [`migrations/002_cards_suspended.sql`](migrations/002_cards_suspended.sql)
4. [`migrations/003_concept_nodes.sql`](migrations/003_concept_nodes.sql)
5. [`migrations/004_concept_pages.sql`](migrations/004_concept_pages.sql)
6. [`migrations/005_review_event_idempotency.sql`](migrations/005_review_event_idempotency.sql)
7. [`migrations/006_apply_review_rpc.sql`](migrations/006_apply_review_rpc.sql)
8. [`migrations/007_note_flags_hide_reasons.sql`](migrations/007_note_flags_hide_reasons.sql)
9. [`migrations/008_apply_review_missing_card.sql`](migrations/008_apply_review_missing_card.sql)
10. [`migrations/009_concept_pages_extra_figures.sql`](migrations/009_concept_pages_extra_figures.sql)
11. [`migrations/010_note_flags_like_reason.sql`](migrations/010_note_flags_like_reason.sql)
12. [`migrations/011_notes_guid_c_collation.sql`](migrations/011_notes_guid_c_collation.sql)
13. [`migrations/012_daily_review_stats.sql`](migrations/012_daily_review_stats.sql)
14. [`migrations/013_owner_defaults.sql`](migrations/013_owner_defaults.sql)
15. [`migrations/014_card_note_owner.sql`](migrations/014_card_note_owner.sql)
16. [`migrations/015_daily_review_stats_desktop_history.sql`](migrations/015_daily_review_stats_desktop_history.sql)
17. [`migrations/016_page_feedback.sql`](migrations/016_page_feedback.sql)

All migrations are idempotent. Re-running them preserves rows, and re-running
the whole list in this order on an up-to-date project changes nothing: every
file is a no-op there (`tests/test_bughunt_migration_rerun_pg.py` dumps the
schema after each file). Two rules keep it that way:

- An older file never puts back an older function body. `002`
  (`deck_counts`), `006` and `008` (`apply_review`) replace the function only
  when the live body is not a newer one, recognised by a name only the newer
  body uses: `note_flags` for `007`'s `deck_counts`, `v_card_found` for
  `008`'s and `v_owner_id` for `013`'s `apply_review`. `012`
  (`daily_review_stats`) skips its body when the live one has
  `desktop_history`, which only `015`'s uses. On a fresh install each
  file still creates exactly the body it always did.
- `007` only widens `note_flags_reason_check`. It keeps an existing check that
  already allows `dislike` and `delete`, so it never removes `010`'s `like`.

A new migration that replaces an existing function or widens an existing check
adds the matching guard to the earlier files; the re-run test fails until it
does. `000` uses `CREATE TABLE IF NOT EXISTS`; it intentionally does not guess
how to repair a wrongly shaped existing table. Later migrations extend that historical base;
`011` sets `notes.guid` collation without changing `000`. The verification step
reports drift instead.

### Fresh project

Create the isolated Recall Supabase project and configure Auth. Apply every
migration before running the importer or releasing a client. Then create the
private runtime environment with only `SUPABASE_URL`,
`SUPABASE_SERVICE_KEY`, and `SUPABASE_USER_ID`; do not commit it.

Create or restore the established owner in `auth.users` before applying the
base migration, and keep the private runtime’s `SUPABASE_USER_ID` equal to the
checked-in importer/schema owner. The importer supplies `user_id` explicitly.
`apply_review` writes the caller's owner ID explicitly, and signed-in flag
inserts can use the table default. Row-level security still requires the row
owner to equal `auth.uid()`. Review and flag rows must also match the card's
owner, including writes made by maintenance tools without a signed-in user.

### Existing production project

Migration `011` was applied to production on 2026-11-13.

Repository changes do not authorize a production schema change. Applying any
migration is a separate high-risk operation that requires German’s explicit
approval, a current schema/data backup, and an operator who has resolved the
exact Recall project. Never paste SQL merely because it merged.

Before an approved apply:

1. Take a fresh backup and stop if it fails:
   `~/Code/backup_/tools/pre-change-snapshot recall --reason "apply 0NN"`.
   It runs a fresh read-only export and an encrypted snapshot on the M1 and
   exits non-zero if either step fails (backup_ `docs/pre-change-snapshot.md`).
2. Run [`verify/verify_schema.sql`](verify/verify_schema.sql) read-only. Record
   every reported gap; do not treat a failure as permission to apply everything.
3. Review only the migration files needed to close those gaps, in order.
4. Apply one file at a time and stop on the first error.

`013` validates existing review and flag links. If any link has a different
owner from its card, the migration rolls back and preserves the rows.

`014` first counts cards whose owner differs from their note's owner. If there
are any, it stops with `014 refused: N card(s) belong to a different account
than their note (first card ids: …)` and changes nothing. The same check, read
only, before an apply:

```sql
select c.id, c.user_id as card_owner, n.user_id as note_owner
  from public.cards c
  join public.notes n on n.id = c.note_id
 where c.user_id <> n.user_id
 order by c.id;
```

An empty result means `014` will apply. It briefly locks `cards` and `notes`
while it re-checks every card link.

## Verification

After an approved apply, run:

1. [`verify/verify_schema.sql`](verify/verify_schema.sql). It reads PostgreSQL
   catalogs only and must return `VERIFY OK: Recall schema contract`.
2. [`verify/verify_apply_review.sql`](verify/verify_apply_review.sql). It tests
   new, duplicate, older, and timestamp-tie reviews, plus a review for a card
   id that does not exist (008: acknowledged with `0`, no log row; no card is
   deleted). It deliberately ends with
   an exception so PostgreSQL rolls back every test write. Success is the
   exception text `VERIFY OK (rolled back; card … untouched)`.
3. The client smoke checks: authenticated deck/count reads, one review with
   exact log/card readback, undo, one flag, and concept/primer reads. Production
   smoke writes need their own explicit approval.

The behavioral verification locks one non-deleted card for milliseconds. A real
review of that card waits until the statement rolls back.

For repository-only drift checking, run:

```bash
./tool/flutterw test --no-pub test/supabase_schema_contract_test.dart \
  --reporter=failures-only
```

This static test proves that every Supabase table/RPC named by current Recall
code has a checked-in migration and that documentation points to real files. It
does not prove production state.

To execute the migrations and both verification scripts against a disposable
local PostgreSQL (16 or newer), run:

```bash
RECALL_REQUIRE_PG=1 RECALL_PG_BIN=/path/to/postgresql/bin \
  python3 -B -m unittest discover -s scripts/supabase/tests -p 'test_*.py'
```

It creates a throwaway cluster on a private Unix socket with a minimal
stand-in for Supabase's `auth` schema and roles, applies all ordered migrations, checks
`apply_review` behaviour (including a card hard-deleted while its review was
queued, and the pre-008 failure), checks that `009` backfills existing primers
with `[]`, enforces the array/at-most-3 shape and leaves clients read-only, checks
`011` mixed-case GUID paging, idempotency, rollback and collation drift, and
checks `012` per-day calculations, account isolation, range validation, and
rollback. It checks `013` signed-in and no-JWT ownership, cross-account
isolation, and rollback. It checks that `014` refuses a card on another
account's note, refuses to apply over such existing data without changing it,
re-applies and rolls back. It checks that `015` does not count a migrated
desktop card as new, rolls back and re-applies. It re-runs every migration on a fully migrated
database with a `like` flag and checks the schema dump is unchanged after
each file. The suite deletes the cluster. Without PostgreSQL
binaries it skips unless `RECALL_REQUIRE_PG=1`. It never contacts Supabase.

## Rollback policy

The safe rollback is intentionally asymmetric:

- Roll back `015` with
  [`rollback/015_restore_daily_review_stats_012.sql`](rollback/015_restore_daily_review_stats_012.sql).
  It puts back `012`'s `daily_review_stats` body; no row changes. New-card
  counts then include migrated desktop cards again, and the schema verifier
  reports it until `015` is re-applied.

- Roll back `014` with
  [`rollback/014_restore_card_note_link.sql`](rollback/014_restore_card_note_link.sql).
  It restores the `note_id`-only card link and drops the `(id, user_id)` note
  index; no row changes. Another account can then attach a card to the owner's
  note again, and the schema verifier reports it until `014` is re-applied.

- Roll back `013` with
  [`rollback/013_restore_owner_defaults.sql`](rollback/013_restore_owner_defaults.sql).
  It restores the deployed fixed defaults on all six owner columns and the
  pre-013 review function and card links. Historical fresh installs had fixed
  defaults only on `review_log` and `note_flags`; the rollback targets the
  deployed schema. The verifier reports the old defaults until `013` is re-applied.

- Roll back `012` with
  [`rollback/012_drop_daily_review_stats.sql`](rollback/012_drop_daily_review_stats.sql).
  It drops the endpoint and preserves review history. Callers need to switch
  off the endpoint first. The schema verifier reports the missing function
  until `012` is re-applied.

- Roll back `011` with
  [`rollback/011_restore_notes_guid_default_collation.sql`](rollback/011_restore_notes_guid_default_collation.sql).
  It restores the database default collation and preserves note values and
  uniqueness. Ordering returns to the database locale, so older clients can
  fail the note-tag progress check again; deploy the collation-independent
  client check first. The schema verifier intentionally fails until `011` is
  re-applied.

- Roll back `010` with [`rollback/010_restore_flag_reasons.sql`](rollback/010_restore_flag_reasons.sql).
  It refuses while any like rows exist, including closed rows, preserving history.

- `009` needs no rollback for an incident: older clients never select
  `extra_figures`, and current clients fall back to the pre-009 select when the
  column is absent. To hide every inline figure, set the column to `[]` (after a
  backup of its values); do not drop it.
- Re-applying an older migration no longer downgrades a function (see the
  apply notes). To return `apply_review` to `006`'s body, roll back `013`
  first, then run
  [`rollback/006_drop_apply_review_rpc.sql`](rollback/006_drop_apply_review_rpc.sql)
  and re-apply [`migrations/006_apply_review_rpc.sql`](migrations/006_apply_review_rpc.sql).
  Clients use their client-side fallback between the two steps. No rows change.
- Drop `apply_review` with
  [`rollback/006_drop_apply_review_rpc.sql`](rollback/006_drop_apply_review_rpc.sql).
  Current clients then use their documented client-side fallback.
- If uniqueness enforcement itself must be removed, run
  [`rollback/005_drop_event_unique_indexes.sql`](rollback/005_drop_event_unique_indexes.sql)
  second. It preserves both `client_event_id` columns and every event value.
- Do not drop columns or tables from migrations `000`–`004` as an incident
  response. Current clients require `cards.suspended`; flags and concepts carry
  user-authored data. Restore behavior first, retain the additive schema, and
  decide any destructive removal later from a verified backup with separate
  approval.

There is no automated “drop the whole Recall schema” script. On a disposable
fresh project, deleting the project is the clean rollback. On production, table
or column removal is destructive data work and outside these scripts.

## Provenance

| Canonical file | Source reviewed |
| --- | --- |
| `000_base_schema.sql` | archived `Anki-management/ANKI_WEB_PLAN.md`, section 3 |
| `001_note_flags.sql` | private runtime `migrations/001_note_flags.sql` |
| `002_cards_suspended.sql` | private runtime `migrations/002_cards_suspended.sql` |
| `003_concept_nodes.sql` | private runtime `migrations/003_concept_nodes.sql` |
| `004_concept_pages.sql` | archived primer migration plus the recorded deployed `figure_svg` field |
| `005_review_event_idempotency.sql` | Health `supabase_migrate_recall_idempotency.sql` |
| `006_apply_review_rpc.sql` | Health `supabase_migrate_recall_review_rpc.sql` |
| `008_apply_review_missing_card.sql` | Recall-native: `006` with the card read before the log insert |
| `009_concept_pages_extra_figures.sql` | Recall-native: the 2026-10-21 multi-figure contract shared with METIS and primer publishing |
| `011_notes_guid_c_collation.sql` | recorded production collation fix, 2026-11-13 |
| `verify_apply_review.sql` and RPC rollback | matching Health verification/rollback SQL |

The canonical copies remove machine/project identifiers, add explicit grants,
and make DDL replayable. Migration `013` uses the signed-in owner for new rows
and preserves the established fallback for sync and SQL-editor sessions.

### 016 Explainer feedback

The last write to reach PostgreSQL wins. A null reason clears the choice.
The owner defaults to `auth.uid()` alone. PostgreSQL stamps `updated_at`
on every insert and update. Both clients save online only.

Obtain production approval and confirm the target project first. Stop on
any failed check. Keep other schema changes out of this window.

1. Take a fresh Recall backup with
   `~/Code/backup_/tools/pre-change-snapshot recall --reason "before 016"`.
   Verify its successful Drive receipt and restore path.
2. Run the read-only [schema verifier](verify/verify_schema.sql) from the
   pre-016 revision to confirm the baseline through 015. Investigate any drift.
3. Apply [016](migrations/016_page_feedback.sql) as one transaction.
4. Run the current [schema verifier](verify/verify_schema.sql). Require
   `VERIFY OK`, including the owner policy, composite key, timestamp trigger,
   no anonymous access and the backup reader’s SELECT.
5. On the M1, use the private backup runtime and
   `python3 -m backup_.recall_rest capture-catalog --output NEW_PRIVATE_FILE`.
   Use a new file outside the repository. Without recapture, scheduled
   backups fail on catalog drift at `table:page_feedback`.
6. Run `python3 -m backup_.recall_rest check-catalog --schema NEW_PRIVATE_FILE`
   with definition checks enabled. Require exit zero, `definitions_checked`
   true and no drift. Review the expected table, trigger, function and policy.
7. Install only the verified file as
   `~/.local/state/recall-backup/catalog.json` on the M1 with mode `0600`.
8. Force a fresh export and backup on the M1 with
   `~/Code/backup_/tools/pre-change-snapshot recall --reason "after 016"`.
9. Confirm this run passed `check-export`, the new manifest in
   `~/.local/state/recall-backup/daily/current` contains `page_feedback`,
   and the Drive receipt succeeded. An older retained export does not count.
   Only then release the clients and weekly reader.

**Rollback.** Stop both clients and the weekly page reader. With approval,
repeat step 1 and verify the current 016 schema. Run
[016_disable_page_feedback.sql](rollback/016_disable_page_feedback.sql).
Verify the rows remain, the owner policy is gone, anonymous and authenticated
access are revoked, and `service_role` retains SELECT. The normal 016 verifier
expects app access, so it should now report that difference. Repeat **steps
5–9** with the rollback definitions and a fresh rollback export before declaring
success. The removed policy changes the catalog even though the table remains.
To restore access, verify another fresh backup and the disabled state, then
repeat steps 3–9.
