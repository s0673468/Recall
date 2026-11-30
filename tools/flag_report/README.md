# Recall flag report

`flag_report.py` is a local, report-only authoring queue. It reads the fixed
live flag reasons from `note_flags`, resolves only the referenced note fronts
and deck names, and writes Markdown grouped by reason.

The tool is deliberately GET-only. It never inserts, updates, upserts, or
deletes cards or flags. The output contains only:

- the exact live reason (`wrong`, `confusing`, `too_long`, `duplicate`, or the one-tap
  `dislike` / `delete`, which also hide the card until the weekly review);
- `like` is a standing style preference, shown separately as “Liked (keep this style)”;
- the flag's `guid`;
- a plain-text front prefix capped at 160 characters, with script/style/SVG
  content removed;
- the deck name; and
- the `flagged_at` UTC calendar date.

It does not output `card_id`, `device`, `client_event_id`, `user_id`, `status`,
the back of a card, or the raw Supabase response. The front prefix is still
intended for the owner's private local report; do not send the report to a
shared log or external service.

## Run

Use the same private runtime environment as `tools/recall_sync`:

```bash
python -m pip install -r tools/flag_report/requirements.txt
python tools/flag_report/flag_report.py > /tmp/recall-flag-authoring-queue.md
```

The script requires `SUPABASE_URL` and `SUPABASE_SERVICE_KEY` from the environment
or a private `tools/flag_report/.env`. Set `SUPABASE_USER_ID` to use a specific
owner UUID, or omit it to use the importer's default owner. The report scopes
flags, notes, and decks to that owner, even when the same note or deck exists
in another account.

Use `--output PATH` to write the completed report to a local file, or
`--dry-run` to print the required schema without contacting Supabase.

## Fail-closed preflight

Before reading flag rows, the tool sends one read-only `GET` with `limit=0`
for each required projection:

| Table | Required columns |
| --- | --- |
| `note_flags` | `card_id`, `guid`, `reason`, `flagged_at`, `user_id` |
| `notes` | `guid`, `front`, `deck_id`, `user_id` |
| `decks` | `deck_id`, `name`, `user_id` |

Missing tables/columns, malformed rows, a reason outside the fixed live set,
or missing note/deck context abort the run before any Markdown is written.
The tool does not infer a schema migration from a successful partial read.
Recall owns the `note_flags` lifecycle and event-id uniqueness DDL under
[`scripts/supabase/`](../../scripts/supabase/README.md). Apply and verify that
schema only through its documented production boundary; this runtime preflight
is read-only evidence, not proof that every constraint, policy, or RPC matches.

## Tests

```bash
python -m unittest discover -s tools/flag_report/tests
```
