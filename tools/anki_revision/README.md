# Recall-owned Anki revision tools

This directory is the versioned source for Recall's local Anki authoring and
one-way Supabase import seam. Production wrappers may invoke these files, but
must not maintain divergent copies or import code from an installed skill.

The canonical authoring standard is
[`docs/card-golden-standard.md`](../../docs/card-golden-standard.md). The thin
Codex skill is [`skills/anki-revision/SKILL.md`](../../skills/anki-revision/SKILL.md).
Install or verify the Codex copy with:

```bash
python3 skills/anki-revision/install.py
python3 skills/anki-revision/install.py --check
```

## Deletion review

For any deletion, pass `--delete-review DIR` to both runs of `anki_apply.py`
or `anki_restore_snapshot.py`. Omit it for other jobs. Supply the trusted review
directory separately from the compiled job. Verify current consent to apply,
the cloud mapping and an independent backup even with a matching receipt.

### Weekly apply

Supply the original `batch.json` (recall.card-review-batch/v1), `snapshot.json`
and untouched `choices.json` (recall.preference-selections/v1). Never reformat,
convert or regenerate an answer. The revise manifest pins the batch ID, source
revision and raw answer SHA-256 in `selection_export_sha256`. Answers pin the
raw batch bytes. The batch pins the sorted-key UTF-8 JSON of `snapshot.reviewed`.
Every non-keep proposal needs an action-specific answer. Only literal `delete`
on a delete proposal counts. Its proposal ID, cloud note ID, GUID, local note
and original text must agree. The cloud card ID is independent of Anki's card
ID. Require the exporter's JSON boolean `local_matches: true`, one matching
live cloud card and one matching live local card. A failed flags read, missing
joins, stale flags or conflicting identities stop the whole job. A flag only
explains why the card is hidden during study. The snapshot and batch must agree
on flags and hidden IDs. Flag identifiers must be unique and point to the
reviewed cloud card. If the exporter includes a local Anki card ID in
`reviewed[].local_cid`, it must still match. Older exports omit it. These
cannot distinguish a regenerated local card under the same unchanged note
before the dry run. Check the local card separately in that case. The dry-run
receipt pins the collection and evidence locations as well as the data.
Even on a hidden card, only the answer to that specific
deletion proposal counts. Weekly evidence cannot authorize a snapshot restore.

Before running either step, confirm the owner has also authorized applying this
batch. The writer can verify consistency of the files but cannot authenticate
the person who supplied them. Use the untouched export used to compile the job.
An answer saved again with different spacing will have a different digest.

### Manual apply and restore

For a non-weekly apply, explicitly set `delete_review_kind` to `manual` in the
manifest. Weekly jobs cannot fall back to this format. Restore only accepts
the restore operation. Supply these two unchanged UTF-8 files.

- `batch.json` has exactly `schema` (`recall.delete-batch/v1`), `operation`
  (`apply` or `restore`), a unique string `batch_id` and a `cards` list.
  Each entry has unique string `card_id` and `guid`, positive integer Anki
  `nid` and `cid`, and unique `cloud_note_id` (string or positive integer).
  Include the original exact `front` and `back` for every deletion candidate.
- `choices.json` has exactly `batch_id`, `batch_content_sha256` (lowercase
  SHA-256 of the batch bytes) and `choices` mapping every card ID to its
  answer. Only literal `delete` approves removal. The entire set must match.
- For apply, copy both batch fields and `choices_sha256` (hash of the answer
  bytes) into the job manifest. Each delete record needs matching `nid`,
  `guid`, `cloud_note_id` and empty `cards`. Restore derives targets from
  its snapshot plan. Both reject changed text and multi-card notes.

The operator verifies authorship, current approval and cloud identity separately.
Hashes bind files to receipts and cannot authenticate a user. Preserve the
`.recall-delete-*` reservations beside the collection and in the independent
evidence folder across recovery. Both folders must be writable for apply.
Restoring both from older copies also restores the old reservations. Check the
independent history before proceeding with a restored collection. A failed
write can consume a batch. Reconcile it and obtain fresh approval before retrying.

## Guarded content apply

Every future `edit` or `split` record declares `revision_kind` as `wording` or
`material`. A job containing material changes also declares a deterministic
manifest value such as `"revision_at": "20260812T120000Z"`. Material changes
replace older material markers with `content_revalidate::<revision_at>`;
wording-only edits leave any unresolved older marker untouched. New cards do
not need a marker because Recall already schedules them as unseen.

To move an existing card to another concept, the single card of an `edit`
record may include `tags_remove`:

```json
{
  "nid": 7,
  "action": "edit",
  "revision_kind": "wording",
  "cards": [{
    "front": "Existing front",
    "back": "Existing back",
    "tags_remove": ["node::old-concept"],
    "tags_add": ["node::new-concept"]
  }]
}
```

`tags_remove` must be a list of whitespace-free `node::` tags; other tags
cannot be removed. A non-empty removal list requires exactly one `node::` tag
in the same card's `tags_add`, different from every removed tag. Additional
non-concept tags may still be added. The field is forbidden on `keep`, `add`,
`split` (including its retained card), and `delete`, or at record level.
An empty list does nothing. Unchanged front and back are valid for a move
with `revision_kind: "wording"`.

Both dry run and apply reject the entire job if any removed tag is missing
from its current note. Apply removes those tags before merging additions,
the pass tag, and any material-change marker. Unrelated tags retain their
order; existing card scheduling and review history are preserved. Both
receipts include a `tag_changes` list for moves, with `nid`, `tags_add`, and
`tags_remove` together. Jobs without removals retain the existing receipt
format. `verify_compiled.py` checks that removed tags are absent and moved
notes have exactly one `node::` tag, even without `--require-concept-tags`.

Dry run first:

```bash
python3 tools/anki_revision/anki_apply.py \
  --root /path/to/jobs-root --job reviewed-job --db /path/to/collection.anki2 \
  --tag semantic_review_20260812
```

This writes a new mode-0600 receipt under `jobs/reviewed-job/receipts/`. It
never overwrites an earlier receipt. After an independent exact backup exists:

```bash
python3 tools/anki_revision/anki_apply.py \
  --root /path/to/jobs-root --job reviewed-job --db /path/to/collection.anki2 \
  --tag semantic_review_20260812 --backup /path/to/before.anki2 \
  --dry-run-receipt /path/to/dry-run-receipt.json \
  --apply --confirmation APPLY_ANKI_CHANGESET
```

The apply locks the database, matches the receipt and exact logical backup,
checks stable note identities, preserves existing card rows, reads integrity
and counts back, and emits a separate immutable apply receipt. Verify it with:

```bash
python3 tools/anki_revision/verify_compiled.py \
  --db /path/to/collection.anki2 --job-dir /path/to/jobs/reviewed-job \
  --apply-receipt /path/to/apply-receipt.json --tag semantic_review_20260812
python3 tools/anki_revision/anki_validate.py --db /path/to/collection.anki2
python3 tools/anki_revision/anki_lint.py --db /path/to/collection.anki2
```

External `recall.card-handoff/v1` jobs additionally require
`--handoff-resolution`. The resolution uses schema
`recall.card-handoff-resolution/v1`; all three check results have status
`passed`, the golden-standard result carries the current file SHA-256, the
duplicate result carries `scope: full-catalog` plus a non-empty catalog digest,
and the node result names `assigned-existing` or `proposed-new`.

## Guarded historical snapshot restore

`anki_restore_snapshot.py` is the narrower recovery path for an explicitly
authorized whole-library rollback. It restores exact source fronts, backs, and
stable Anki identities; preserves every current card row for notes that still
exist; removes notes absent from the source; and restores deleted notes/cards
under their original IDs. It never replaces the live collection wholesale.

The command is dry-run first and emits a private immutable receipt. Apply then
requires an independent exact backup, that receipt, and the literal
`RESTORE_ANKI_SNAPSHOT` confirmation. A reviewed
`recall.anki-tag-reversal/v1` artifact can reverse exact GUID-bound concept-tag
migrations while preserving unrelated technical tags.

The semantic compiler enforces the same contract: every reviewed `edit` or
`split` declares `revision_kind`, and a material batch compiles only when given
one canonical `--revision-at`. For the already-applied 2026-08 pass, use the
read-only bootstrap below rather than reapplying content.

## Gardening and import

`anki_garden_score.py` emits `recall.garden-queue/v2`. Its `--limit` is bounded
to 20–40. It uses open flags first, then mature Again rate (`--min-reviews`),
Anki lapses, answer latency, material-change validation failures, and an
explicit volatile/recheck-due input. Network input is read-only; fixture files
can supply every optional signal for deterministic rehearsal.

`import_to_supabase.py` is the versioned importer. The existing runtime service
should become a thin launcher pinned to this path; its `.env`, launchd plist,
and machine-specific state remain outside Git. Run its dry run and exact cloud
readback before changing that runtime ownership.

Cards and notes removed in Anki are soft-deleted in Recall (a later import that
sees them again restores them with their scheduling). The importer refuses that
cleanup when it would hide more than half of the live cloud notes or cards and
more than 20 of them in one run, which is what an empty, new or half-downloaded
Anki profile looks like. A refusal hides nothing (decks included), prints the
reason and exits with code 65 (`EX_DATAERR`); autosync logs it as
`import_mass_cleanup_refused` and keeps retrying on the normal schedule until
the real collection is back. For a deliberate large deletion, run the importer
once by hand with `--allow-mass-cleanup`:

```bash
python3 tools/anki_revision/import_to_supabase.py --allow-mass-cleanup
```

For a semantic job already applied before `revision_kind` existed,
`bootstrap_revalidation.py` builds a read-only
`recall.revalidation-bootstrap/v1` proposal. It selects exact live `edit` or
`split` results with `score_before <= 3`, records stable GUID/note-type identity
and current tags, and never mutates the collection. Review and route that
artifact through a guarded tag writer; do not treat it as authorization by
itself. The repo-owned guarded writer is dry-run first and changes no content or
scheduling:

```bash
python3 tools/anki_revision/apply_revalidation_markers.py \
  --db /path/to/collection.anki2 --artifact /path/to/bootstrap.json
python3 tools/anki_revision/apply_revalidation_markers.py \
  --db /path/to/collection.anki2 --artifact /path/to/bootstrap.json \
  --backup /path/to/before.anki2 --dry-run-receipt /path/to/dry-run.json \
  --apply --confirmation APPLY_REVALIDATION_MARKERS
```

## Focused validation

```bash
python3 -m unittest discover -s tools/anki_revision/tests -p 'test_*.py'
python3 -m unittest discover -s tools/semantic_review/tests -p 'test_*.py'
```
