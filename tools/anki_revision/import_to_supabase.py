#!/usr/bin/env python3
"""One-way, idempotent import: desktop collection.anki2 -> Supabase (anki-review).

Content flows DOWN only. FSRS scheduling state is seeded ONLY for cards the cloud
has not reviewed yet (`cloud_seen = false`); once the app has reviewed a card the
importer never touches its scheduling again. This is what makes re-running safe.

Designed to run unattended on the M1 hub against a downloaded copy of the
collection (see ~/Code/_archive/Anki-management/ANKI_WEB_PLAN.md section 4). For
local/manual runs it
reads the live Mac collection by default.

Env:
  SUPABASE_URL          https://<ref>.supabase.co
  SUPABASE_SERVICE_KEY  service-role (secret) key -- bypasses RLS. Keep out of git.
  SUPABASE_USER_ID      a0000000-0000-4000-8000-000000000001
  ANKI_COLLECTION       optional path to a collection.anki2 copy

Dry run (no network, verifies parsing only):
  python import_to_supabase.py --dry-run

Mass-cleanup guard: an import refuses to hide more than half of the live cloud
notes or cards once that is more than MASS_CLEANUP_MIN_ROWS rows (an empty or
half-downloaded Anki profile would otherwise hide the whole library). It exits
with MASS_CLEANUP_EXIT and hides nothing. For a deliberate big deletion, rerun
by hand with:
  python import_to_supabase.py --allow-mass-cleanup
"""

import datetime as dt
import fcntl
import json
import os
import re
import shutil
import sqlite3
import struct
import sys
import tempfile
import time
from contextlib import closing
from pathlib import Path

# The importer and Anki schema helpers are versioned together. Production may
# invoke this file from a thin runtime wrapper, but it never imports mutable
# installed-skill code.
from anki_common import DEFAULT_SUPABASE_OWNER, connect, deck_name_to_id

LIVE_DB = os.environ.get(
    "ANKI_COLLECTION",
    os.path.expanduser("~/Library/Application Support/Anki2/User 1/collection.anki2"),
)
USER_ID = os.environ.get("SUPABASE_USER_ID", DEFAULT_SUPABASE_OWNER)
LATEX = re.compile(
    r"\\\(|\\\[|\$\$"
)  # math delimiters: inline \( … \), display \[ … \] / $$ … $$
FSEP = "\x1f"  # Anki field separator inside notes.flds
FSRS_PARAMETERS_FIELD = 6  # Packed 21-float vector in Anki deck_config.config.
FSRS_PARAMETERS_COUNT = 21
FSRS_SETTINGS_KEY = "fsrs_params"
# The FSRS columns the importer seeds while the cloud has not reviewed a card.
SCHEDULE_COLUMNS = (
    "stability", "difficulty", "state", "due", "reps", "lapses", "last_review"
)
NOTE_COLUMNS = ("deck_id", "mid", "front", "back", "tags", "has_latex", "anki_mod", "deleted")
SNAPSHOT_ATTEMPTS = 3
# Cleanup may hide at most this share of the live cloud rows in one import,
# unless the number hidden is this small. One-off deletions in Anki stay
# automatic; an empty or partial collection cannot wipe the library.
MASS_CLEANUP_MAX_SHARE = 0.5
MASS_CLEANUP_MIN_ROWS = 20
# A refusal is a real failure for autosync, distinct from EX_TEMPFAIL retries.
MASS_CLEANUP_EXIT = os.EX_DATAERR


class ImportBusy(BlockingIOError):
    """Another importer holds the local lock."""


class CollectionChanged(RuntimeError):
    """Cleanup must be retried against a fresh snapshot."""


class MassCleanupRefused(RuntimeError):
    """Cleanup would hide most of the live library; needs a deliberate override."""


def _check_mass_cleanup(pending_deletes, live_counts):
    """Refuse before any soft delete when one table would lose too much."""
    for table, pending in pending_deletes.items():
        hidden, live = len(pending), live_counts[table]
        if hidden > MASS_CLEANUP_MIN_ROWS and hidden > MASS_CLEANUP_MAX_SHARE * live:
            raise MassCleanupRefused(
                f"Refusing to hide {hidden} of {live} live Recall {table}: the Anki "
                "collection looks empty or incomplete. Nothing was hidden. If this "
                "deletion is deliberate, rerun the importer with --allow-mass-cleanup."
            )


def _iso(epoch):
    """Epoch seconds (or ms) -> ISO-8601 UTC, or None."""
    if not epoch:
        return None
    if epoch > 1e12:  # someone stored milliseconds
        epoch /= 1000.0
    return _safe_iso(epoch)


def _safe_iso(epoch):
    """Epoch seconds -> ISO-8601 UTC; None if it's out of a sane date range
    (filtered-deck / corrupt due values can be astronomically large)."""
    try:
        return dt.datetime.fromtimestamp(epoch, dt.timezone.utc).isoformat()
    except (ValueError, OverflowError, OSError):
        return None


def _read_varint(buf, offset):
    """Read a protobuf-style varint from buf at offset -> (value, new_offset)."""
    shift, value = 0, 0
    while offset < len(buf):
        b = buf[offset]
        offset += 1
        value |= (b & 0x7F) << shift
        if not (b & 0x80):
            return value, offset
        shift += 7
    raise ValueError("truncated varint")


def _packed_float_field(buf, target_field):
    """Return a packed little-endian float field from Anki's deck config blob."""
    offset = 0
    while offset < len(buf):
        tag, offset = _read_varint(buf, offset)
        field, wire_type = tag >> 3, tag & 0x7
        if wire_type == 2:
            length, offset = _read_varint(buf, offset)
            data = buf[offset : offset + length]
            offset += length
            if field == target_field and length % 4 == 0:
                return list(struct.unpack("<" + "f" * (length // 4), data))
        elif wire_type == 0:
            _, offset = _read_varint(buf, offset)
        elif wire_type == 5:
            offset += 4
        else:
            raise ValueError(f"unsupported deck config wire type: {wire_type}")
    return None


def fsrs_settings_payload(con):
    """Extract the desktop FSRS parameter vector for user_settings seeding."""
    row = con.execute(
        "SELECT id, name, config FROM deck_config ORDER BY id LIMIT 1"
    ).fetchone()
    if not row:
        return None
    deck_config_id, deck_config_name, config = row
    params = _packed_float_field(config, FSRS_PARAMETERS_FIELD)
    if not params or len(params) != FSRS_PARAMETERS_COUNT:
        return None
    return {
        "user_id": USER_ID,
        "settings_key": FSRS_SETTINGS_KEY,
        "settings_value": {
            "parameters": [round(float(v), 8) for v in params],
            "desired_retention": 0.9,
            "source": "anki_deck_config",
            "deck_config_id": deck_config_id,
            "deck_config_name": deck_config_name,
        },
    }


def build_payloads(con):
    """Read the collection -> (decks, notes, card_seed, settings). Pure read.

    card_seed maps guid -> the FSRS seed dict to use IF the cloud hasn't seen the
    card yet. `due` for a review card is days since collection creation (col.crt),
    NOT unix epoch -- convert against crt.
    """
    crt = con.execute("SELECT crt FROM col").fetchone()[0]
    name_to_did = deck_name_to_id(con)
    decks = [
        {"user_id": USER_ID, "deck_id": did, "name": name, "deleted": False}
        for name, did in name_to_did.items()
    ]

    # A card in a filtered deck keeps its home deck and real due date in
    # odid/odue; `did`/`due` then name the filtered deck and a queue position.
    rows = con.execute(
        """
        SELECT n.guid, CASE WHEN c.odid THEN c.odid ELSE c.did END, n.mid,
               n.flds, n.tags, n.mod, c.data,
               CASE WHEN c.odid AND c.odue THEN c.odue ELSE c.due END,
               c.reps, c.lapses, c.type, c.queue, c.id
        FROM notes n JOIN cards c ON c.nid = n.id
        """
    ).fetchall()
    # Older Anki versions keep FSRS memory state without `lrt`. FSRS reads a
    # missing last review as "fully forgotten", so fall back to the newest
    # review that moved the memory state. Like Anki's FSRS, skip manual and
    # rescheduled entries (types 4/5, usually ease 0) and filtered-deck
    # practice without rescheduling (type 3 with factor 0).
    rated_at = dict(
        con.execute(
            """
            SELECT cid, MAX(id) FROM revlog
            WHERE ease > 0 AND type NOT IN (4, 5) AND NOT (type = 3 AND factor = 0)
            GROUP BY cid
            """
        ).fetchall()
    )

    notes, card_seed = [], {}
    for (
        guid, did, mid, flds, tags, mod, data, due, reps, lapses, ctype, queue, cid
    ) in rows:
        parts = flds.split(FSEP)
        front = parts[0] if parts else ""
        back = parts[1] if len(parts) > 1 else ""
        notes.append(
            {
                "user_id": USER_ID,
                "guid": guid,
                "deck_id": did,
                "mid": mid,
                "front": front,
                "back": back,
                "tags": tags.strip(),
                "has_latex": bool(LATEX.search(front) or LATEX.search(back)),
                "anki_mod": mod,
                "deleted": False,
            }
        )
        fsrs = json.loads(data) if data else {}
        # `due` units depend on card type:
        #   type 0 (new)         -> position int (no real due date)
        #   type 2 (review)      -> days since collection creation (col.crt)
        #   type 1/3 (re/learning) -> unix epoch SECONDS for the next step, or a
        #     day number like type 2 for day-or-longer steps. Anki tells them
        #     apart by magnitude, which also covers suspended/buried cards.
        if ctype == 0:
            state, due_abs = 0, None
        elif ctype == 2:
            state, due_abs = 2, _safe_iso(crt + due * 86400)
        else:
            state = 1 if ctype == 1 else 3
            due_abs = _safe_iso(due if due > 1_000_000_000 else crt + due * 86400)
        card_seed[guid] = {
            "user_id": USER_ID,
            "guid": guid,
            "stability": float(fsrs.get("s", 0.0)),
            "difficulty": float(fsrs.get("d", 0.0)),
            "state": state,
            "due": due_abs,
            "reps": reps,
            "lapses": lapses,
            "last_review": _iso(fsrs.get("lrt") or rated_at.get(cid)),
            # desktop suspension (queue == -1) -> Recall dormancy. Importer-owned
            # for ALL cards (like content), orthogonal to the FSRS columns.
            "suspended": queue == -1,
        }
    return decks, notes, card_seed, fsrs_settings_payload(con)


def _fetch_all(sb, table_name, columns, **eq):
    """Fetch ALL matching rows. PostgREST caps a single GET, so page.

    Keyset on `id`: unordered offset pages can skip a row the app updates
    mid-read, and a skipped reviewed card would be reseeded. A server cap may
    be below the requested page, so only an empty page ends the read.
    """
    if "id" not in columns.split(","):
        columns = f"id,{columns}"
    rows, after = [], None
    while True:
        q = sb.table(table_name).select(columns)
        for col, val in eq.items():
            q = q.eq(col, val)
        if after is not None:
            q = q.gt("id", after)
        chunk = q.order("id").limit(1000).execute().data
        if not chunk:
            return rows
        if after is not None and chunk[-1]["id"] <= after:
            raise RuntimeError(f"{table_name} pagination did not advance")
        rows.extend(chunk)
        after = chunk[-1]["id"]


def _instant(value):
    return dt.datetime.fromisoformat(value.replace("Z", "+00:00"))


def _float32(value):
    return struct.unpack("!f", struct.pack("!f", float(value)))[0]


def _same_schedule(row, schedule):
    """True when a cloud row already holds `schedule`. PostgREST echoes `real`
    columns at float32 precision and timestamps in its own format; anything
    that cannot be compared counts as changed."""
    for col in SCHEDULE_COLUMNS:
        have, want = row.get(col), schedule[col]
        if have is None or want is None:
            same = have is None and want is None
        elif col in ("stability", "difficulty"):
            same = _float32(have) == _float32(want)
        elif col in ("due", "last_review"):
            try:
                same = _instant(have) == _instant(want)
            except ValueError:
                same = False
        else:
            same = have == want
        if not same:
            return False
    return True


def _same_values(row, payload, columns):
    # SQLite payloads and PostgREST JSON use the same scalar types here.
    # Compare the written values exactly, including whitespace in text.
    return all(row.get(column) == payload[column] for column in columns)


def _snapshot_file_state(path):
    """Detect writes, replacement, and appearance/disappearance of a WAL."""
    try:
        stat = path.stat()
    except FileNotFoundError:
        return None
    return stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns


def _read_payloads(source):
    """Parse a validated private copy without taking SQLite locks on Anki.

    Anki holds an exclusive WAL lock while open, so even SQLite's read-only
    backup API can hang on the live collection. Copy both files with ordinary
    reads, rejecting any copy whose sources changed. Only the private copy is
    opened by SQLite, which recovers its WAL, checks it, and checkpoints it into
    one database before parsing. Return the source state with the payloads so
    cleanup can check that it still describes the current collection.
    """
    files = (source, Path(f"{source}-wal"))
    for attempt in range(SNAPSHOT_ATTEMPTS):
        # A fresh private directory per attempt also discards any stale WAL or
        # SQLite recovery files from a rejected copy, including on exceptions.
        with tempfile.TemporaryDirectory(prefix="recall-anki-snapshot-") as directory:
            snapshot_path = Path(directory) / "collection.anki2"
            try:
                before = tuple(_snapshot_file_state(path) for path in files)
                if before[0] is None:
                    raise OSError("Anki collection is missing")
                shutil.copyfile(source, snapshot_path)
                if before[1] is not None:
                    shutil.copyfile(files[1], Path(f"{snapshot_path}-wal"))
                after = tuple(_snapshot_file_state(path) for path in files)
                if before != after:
                    raise OSError("Anki collection or WAL changed during copying")
                with closing(connect(str(snapshot_path))) as snapshot:
                    if snapshot.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
                        raise sqlite3.DatabaseError("Anki snapshot failed quick_check")
                    checkpoint = snapshot.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()
                    if checkpoint[0] != 0:
                        raise sqlite3.DatabaseError("Anki snapshot checkpoint was busy")
                    if snapshot.execute("PRAGMA journal_mode=DELETE").fetchone() != ("delete",):
                        raise sqlite3.DatabaseError("Anki snapshot could not leave WAL mode")
            except (OSError, sqlite3.DatabaseError) as error:
                last_error = error
            else:
                with closing(connect(str(snapshot_path), ro=True)) as snapshot:
                    return build_payloads(snapshot), after
        if attempt + 1 < SNAPSHOT_ATTEMPTS:
            time.sleep(0.05)
    raise RuntimeError(
        f"Could not create a consistent Anki snapshot after {SNAPSHOT_ATTEMPTS} attempts; "
        "the collection or WAL kept changing, was unreadable, or failed validation. "
        "Retry when Anki is idle."
    ) from last_error


def _check_cleanup_source(source, expected, stage):
    current = (
        _snapshot_file_state(source),
        _snapshot_file_state(Path(f"{source}-wal")),
    )
    if current != expected:
        raise CollectionChanged(f"Anki collection changed {stage} cleanup. Retry the import.")


def run(sb, allow_mass_cleanup=False):
    """Import changed desktop rows through an already-built Supabase client."""
    # All imports on the hub share this lock, even with different collection
    # paths or runtime directories. Autosync already holds .autosync.lock
    # while it invokes us, so the importer needs its own lock.
    lock_path = Path.home() / "Code/_runtime/recall-anki-sync/.import.lock"
    lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ImportBusy("Another Recall collection import is running") from None
        _run_locked(sb, allow_mass_cleanup)
    finally:
        os.close(fd)


def _run_locked(sb, allow_mass_cleanup=False):
    # Capture possible removals before the local snapshot. Decks published by
    # another import after this point must not become our cleanup candidates.
    previous_decks = _fetch_all(
        sb, "decks", "deck_id,updated_at", user_id=USER_ID, deleted=False
    )
    source = Path(LIVE_DB)
    (decks, notes, card_seed, fsrs_settings), source_state = _read_payloads(source)

    cloud_decks = {
        row["deck_id"]: row
        for row in _fetch_all(sb, "decks", "deck_id,name,deleted", user_id=USER_ID)
    }
    deck_rows = [
        deck
        for deck in decks
        if not _same_values(cloud_decks.get(deck["deck_id"], {}), deck, ("name", "deleted"))
    ]
    if deck_rows:
        sb.table("decks").upsert(deck_rows, on_conflict="user_id,deck_id").execute()

    cloud_notes = {
        row["guid"]: row
        for row in _fetch_all(
            sb,
            "notes",
            ",".join(("guid", "updated_at") + NOTE_COLUMNS),
            user_id=USER_ID,
        )
    }
    note_rows = [
        note for note in notes
        if not _same_values(cloud_notes.get(note["guid"], {}), note, NOTE_COLUMNS)
    ]
    written_notes = {note["guid"] for note in note_rows}
    if note_rows:
        sb.table("notes").upsert(note_rows, on_conflict="user_id,guid").execute()
    if fsrs_settings and not _fetch_all(
        sb,
        "user_settings",
        "settings_key",
        user_id=USER_ID,
        settings_key=FSRS_SETTINGS_KEY,
    ):
        sb.table("user_settings").insert(fsrs_settings).execute()

    note_ids = {guid: row["id"] for guid, row in cloud_notes.items()}
    if written_notes.difference(note_ids):
        note_ids.update(
            (row["guid"], row["id"])
            for row in _fetch_all(sb, "notes", "id,guid", user_id=USER_ID)
        )

    # `suspended` shipped in migration 002; probe so a not-yet-migrated cloud
    # (e.g. the autosync job racing the migration) degrades to the old payload
    # instead of erroring on an unknown column.
    try:
        sb.table("cards").select("suspended").limit(1).execute()
        has_suspended = True
    except Exception:
        has_suspended = False
        print("note: cards.suspended column absent — skipping suspension sync")

    link_columns = ("note_id", "deleted")
    if has_suspended:
        link_columns += ("suspended",)
    cloud_cards = {
        row["guid"]: row
        for row in _fetch_all(
            sb,
            "cards",
            ",".join(("guid", "cloud_seen", "updated_at") + link_columns + SCHEDULE_COLUMNS),
            user_id=USER_ID,
        )
    }

    # Homogeneous writes: PostgREST derives the column list from the payload,
    # so mixing full rows with base-only rows either nulls out scheduling on seen
    # cards or inserts new ones without it (NOT NULL violation on `stability`).
    # THE GUARD: scheduling is only ever written where the cloud has not
    # reviewed the card, and that is enforced by the write itself, because a
    # first phone review can land after the reads above.
    new_rows, link_rows, reseed = [], [], []
    for guid, seed in card_seed.items():
        base = {
            "user_id": USER_ID,
            "guid": guid,
            "note_id": note_ids[guid],
            "deleted": False,
        }
        if has_suspended:
            base["suspended"] = seed["suspended"]
        current = cloud_cards.get(guid)
        if current is None:
            schedule = {k: seed[k] for k in SCHEDULE_COLUMNS}
            new_rows.append({**base, **schedule})
            continue
        # Carry each note write through to the card version, even if the
        # previous import stopped after committing the note.
        if (
            guid in written_notes
            or not _same_values(current, base, link_columns)
            or _instant(current["updated_at"]) < _instant(cloud_notes[guid]["updated_at"])
        ):
            link_rows.append(base)
        if current["cloud_seen"] is False:
            schedule = {k: seed[k] for k in SCHEDULE_COLUMNS}
            if not _same_schedule(current, schedule):
                reseed.append((guid, schedule))
    if new_rows:
        # Insert only: a row created since the read is left untouched.
        sb.table("cards").upsert(
            new_rows, on_conflict="user_id,guid", ignore_duplicates=True
        ).execute()
    if link_rows:
        sb.table("cards").upsert(link_rows, on_conflict="user_id,guid").execute()
    for guid, schedule in reseed:
        # apply_review holds the row lock while it sets cloud_seen, and
        # PostgreSQL rechecks this filter after the lock, so a review that
        # commits first wins and the reseed becomes a no-op.
        sb.table("cards").update(schedule).eq("user_id", USER_ID).eq(
            "guid", guid
        ).eq("cloud_seen", False).execute()

    live = {n["guid"] for n in notes}
    stale = [guid for guid in cloud_notes if guid not in live]
    pending_deletes = {
        table: [
            guid for guid in stale if guid in rows and rows[guid]["deleted"] is False
        ]
        for table, rows in (("notes", cloud_notes), ("cards", cloud_cards))
    }
    if not allow_mass_cleanup:
        # One decision for the whole cleanup: decks are not hidden either.
        _check_mass_cleanup(
            pending_deletes,
            {
                table: sum(1 for row in rows.values() if row["deleted"] is False)
                for table, rows in (("notes", cloud_notes), ("cards", cloud_cards))
            },
        )
    live_deck_ids = {d["deck_id"] for d in decks}
    stale_decks = [d for d in previous_decks if d["deck_id"] not in live_deck_ids]
    has_cleanup = bool(stale_decks) or any(pending_deletes.values())
    if has_cleanup:
        _check_cleanup_source(source, source_state, "before")

    for table, pending in pending_deletes.items():
        if pending:
            sb.table(table).update({"deleted": True}).eq("user_id", USER_ID).eq(
                "deleted", False
            ).in_("guid", pending).execute()

    # Preserve deck identity and history. Keep the row version guard for
    # cloud changes that do not take the importer lock.
    for deck in stale_decks:
        sb.table("decks").update({"deleted": True}).eq("user_id", USER_ID).eq(
            "deck_id", deck["deck_id"]
        ).eq("updated_at", deck["updated_at"]).execute()

    if has_cleanup:
        # Anki can write while the cloud updates are in flight. A fresh import
        # restores any rows that returned to the collection during that window.
        _check_cleanup_source(source, source_state, "during")

    seeded = len(new_rows) + len(reseed)
    print(
        f"decks={len(decks)} notes={len(notes)} cards_seeded={seeded} stale={len(stale)} "
        f"decks_written={len(deck_rows)} notes_written={len(note_rows)} "
        f"cards_linked={len(link_rows)}"
    )


def dry_run():
    """Parse the collection and report counts + a sample, without any network."""
    (decks, notes, card_seed, fsrs_settings), _ = _read_payloads(Path(LIVE_DB))
    latex = sum(1 for n in notes if n["has_latex"])
    review = sum(1 for c in card_seed.values() if c["state"] == 2)
    print(
        f"decks={len(decks)} notes={len(notes)} cards={len(card_seed)} "
        f"has_latex={latex} review_state={review} new_state={len(card_seed) - review}"
    )
    if fsrs_settings:
        params = fsrs_settings["settings_value"]["parameters"]
        print(f"fsrs_params={len(params)} first={params[0]} last={params[-1]}")
    print("decks:", [d["name"] for d in decks])
    if not notes:
        return
    g0 = notes[0]["guid"]
    print(
        "sample note:",
        json.dumps(
            {
                k: (v[:60] + "..." if isinstance(v, str) and len(v) > 60 else v)
                for k, v in notes[0].items()
            },
            ensure_ascii=False,
        ),
    )
    print("sample card:", json.dumps(card_seed[g0], ensure_ascii=False))


if __name__ == "__main__":
    if "--dry-run" in sys.argv:
        dry_run()
    else:
        try:
            from dotenv import load_dotenv

            load_dotenv(
                os.path.join(os.path.dirname(os.path.abspath(__file__)), ".env")
            )
        except ImportError:
            pass
        if not os.environ.get("SUPABASE_SERVICE_KEY"):
            sys.exit("SUPABASE_SERVICE_KEY is empty — paste it into cloud/.env first.")
        from supabase import create_client

        client = create_client(
            os.environ["SUPABASE_URL"], os.environ["SUPABASE_SERVICE_KEY"]
        )
        try:
            run(client, allow_mass_cleanup="--allow-mass-cleanup" in sys.argv)
        except (ImportBusy, CollectionChanged) as error:
            print(error, file=sys.stderr)
            raise SystemExit(os.EX_TEMPFAIL) from None
        except MassCleanupRefused as error:
            print(error, file=sys.stderr)
            raise SystemExit(MASS_CLEANUP_EXIT) from None
