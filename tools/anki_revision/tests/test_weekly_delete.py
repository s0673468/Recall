"""Exercise the weekly exporter contract against invented Anki collections."""

import hashlib
import json
import shutil
import sqlite3
import tempfile
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

from test_anki_revision import anki_apply as apply, create_collection, write_job


def save(path, obj):
    raw = (json.dumps(obj, indent=2, ensure_ascii=False) + "\n").encode()
    path.write_bytes(raw)
    return hashlib.sha256(raw).hexdigest()


class WeeklyDeleteTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.db = self.root / "invented"
        create_collection(self.db)
        self.backup = self.root / "copy"
        shutil.copy2(self.db, self.backup)
        self.review = self.root / "external"
        self.review.mkdir()
        self.row = {
            "id": 42,
            "card_id": 900,
            "guid": "guid-7",
            "local_nid": 7,
            "local_matches": True,
            "original": {
                "id": 42,
                "guid": "guid-7",
                "front": "Old?",
                "back": "Old.",
                "deleted": False,
            },
            "flags": [],
            "events": ["é"],
        }
        self.snapshot = {
            "source_revision": "r1",
            "reviewed": [self.row, {"id": 43, "flags": []}, {"id": 44, "flags": []}],
            "notes": [dict(self.row["original"])],
            "cards": [{"id": 900, "note_id": 42, "guid": "guid-7", "deleted": False}],
            "hidden_ids": [],
            "flags_error": None,
            "missing": [],
            "mismatches": [],
            "stale_flags": [],
        }
        self.proposal = {
            "id": 42,
            "action": "delete",
            "old_front": "Old?",
            "old_back": "Old.",
            "flags": [],
        }
        self.batch = {
            "schema": "recall.card-review-batch/v1",
            "batch_id": "week",
            "source_revision": "r1",
            "window": {},
            "meta": {},
            "hidden_ids": [],
            "records": [
                self.proposal,
                {"id": 43, "action": "edit", "flags": []},
                {"id": 44, "action": "keep", "flags": []},
                {"id": "new", "action": "add"},
            ],
        }
        self.answers = {
            "schema": "recall.preference-selections/v1",
            "batch_id": "week",
            "notes": {},
            "updated_at": "2026-12-01T00:00:00Z",
            "choices": {"42": "delete", "43": "original", "new": "skip"},
        }
        self.record = {
            "nid": 7,
            "proposal_id": 42,
            "cloud_note_id": 42,
            "guid": "guid-7",
            "action": "delete",
            "cards": [],
            "original_front": "Old?",
            "original_back": "Old.",
        }
        self.job = write_job(self.root, self.record)
        self.manifest = {
            "nids": [7],
            "mode": "revise",
            "batch_id": "week",
            "source_revision": "r1",
        }
        self.save()

    def save(self):
        save(self.review / "snapshot.json", self.snapshot)
        raw = json.dumps(
            self.snapshot["reviewed"], sort_keys=True, ensure_ascii=False
        ).encode()
        self.batch["source_sha256"] = hashlib.sha256(raw).hexdigest()
        self.answers["batch_content_sha256"] = save(
            self.review / "batch.json", self.batch
        )
        self.manifest["selection_export_sha256"] = save(
            self.review / "choices.json", self.answers
        )
        save(self.job / "manifest.json", self.manifest)
        save(self.job / "verified/batch_001.json", [self.record])

    def run_job(self, receipt=None):
        return apply.execute_job(
            job_dir=self.job,
            db_path=self.db,
            tag="weekly",
            commit=receipt is not None,
            backup_path=self.backup,
            dry_run_receipt=receipt,
            delete_review=self.review,
        )

    def test_approved_cloud_card_is_not_local_cid(self):
        _, receipt = self.run_job()
        self.run_job(receipt)
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM notes").fetchone(), (0,))
            self.assertEqual(
                db.execute("SELECT oid,type FROM graves ORDER BY oid").fetchall(),
                [(7, 1), (70, 0)],
            )
        shutil.copy2(self.backup, self.db)
        with self.assertRaisesRegex(apply.ApplyError, "already reserved"):
            self.run_job(receipt)

    def test_reject_before_connection_even_with_recomputed_hashes(self):
        _, receipt = self.run_job()
        for obj, key, value in [
            (self.answers["choices"], "42", "suggested"),
            (self.answers["choices"], "42", "keep"),
            (self.answers["choices"], "43", "delete"),
            (self.answers["choices"], "new", "suggested"),
            (self.answers["choices"], "44", "keep"),
            (self.answers, "choices", {"42": "delete"}),
            (self.answers, "notes", []),
            (self.answers, "extra", 1),
            (self.answers, "batch_id", "old"),
            (self.answers, "schema", "v2"),
            (self.batch, "hidden_ids", [42]),
            (self.manifest, "source_revision", "r0"),
            (self.manifest, "mode", "garden"),
            (self.proposal, "action", "edit"),
            (self.proposal, "old_front", "changed"),
            (self.row, "local_matches", 2),
            (self.row, "local_matches", 1),
            (self.row, "local_matches", False),
            (self.row, "local_matches", "true"),
            (self.row, "local_matches", None),
            (self.row, "local_nid", 8),
            (self.row["original"], "id", 43),
            (self.row["original"], "deleted", True),
            (self.row["original"], "guid", "stale"),
            (self.row["original"], "back", "other"),
            (self.record, "proposal_id", 43),
            (self.record, "cloud_note_id", "42"),
            (self.record, "guid", "g"),
            (self.record, "original_back", "other"),
            (self.snapshot["reviewed"][1], "guid", "guid-7"),
            (self.snapshot["reviewed"][1], "card_id", 900),
            (self.snapshot["reviewed"][1], "local_nid", 7),
            (self.snapshot["reviewed"][1], "id", 42),
            (self.snapshot, "flags_error", "offline"),
            (self.snapshot, "missing", [{"card_id": 900}]),
            (self.snapshot, "mismatches", [{"guid": "wrong"}]),
            (self.snapshot, "stale_flags", [{"reason": "delete"}]),
            (self.snapshot, "source_revision", None),
            (self.snapshot, "cards", []),
            (self.snapshot, "notes", self.snapshot["notes"] * 2),
            (self.snapshot, "cards", self.snapshot["cards"] * 2),
            (self.snapshot["cards"][0], "id", "900"),
            (self.snapshot["cards"][0], "note_id", 43),
            (self.snapshot["cards"][0], "deleted", True),
            (self.snapshot["cards"][0], "guid", "other"),
            (self.snapshot["notes"][0], "deleted", 0),
            (self.row, "flags", None),
            (self.proposal, "flags", [{"reason": "dislike"}]),
            (
                self.batch,
                "records",
                [r for r in self.batch["records"] if r["id"] != 44],
            ),
            (self.batch, "records", [self.proposal, self.proposal]),
        ]:
            with (
                self.subTest(key=key, value=value),
                patch.dict(obj, {key: value}),
                patch.object(apply.ac, "connect") as connect,
            ):
                self.save()
                for prior in (None, receipt):
                    with self.assertRaises(apply.ApplyError):
                        self.run_job(prior)
                connect.assert_not_called()

    def test_flags_can_never_substitute_for_an_explicit_choice(self):
        for reason in ("dislike", "delete"):
            with self.subTest(reason=reason):
                self.row["flags"] = [{"id": 9, "reason": reason, "card_id": 900}]
                self.proposal["flags"] = list(self.row["flags"])
                self.snapshot["hidden_ids"] = [42]
                self.batch["hidden_ids"] = [42]
                self.save()
                _, receipt = self.run_job()
                for choice in ("keep", "undecided", "", True, None):
                    with (
                        self.subTest(choice=choice),
                        patch.dict(self.answers["choices"], {"42": choice}),
                        patch.object(apply.ac, "connect") as connect,
                    ):
                        self.save()
                        for prior in (None, receipt):
                            with self.assertRaises(apply.ApplyError):
                                self.run_job(prior)
                        connect.assert_not_called()
        self.save()
        self.run_job(receipt)
        with closing(sqlite3.connect(self.db)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM notes").fetchone(), (0,))

    def test_refuse_a_flag_on_another_card_and_duplicate_flags(self):
        flag = {"id": 9, "reason": "delete", "card_id": 900}
        self.batch["hidden_ids"] = self.snapshot["hidden_ids"] = [42]
        for flags in (
            [dict(flag, card_id=901)],
            [dict(flag, card_id="900")],
            [flag, dict(flag)],
            [flag, dict(flag, id="9")],
        ):
            with (
                self.subTest(flags=flags),
                patch.object(apply.ac, "connect") as connect,
            ):
                self.row["flags"] = self.proposal["flags"] = flags
                self.save()
                with self.assertRaisesRegex(apply.ApplyError, "weekly flag"):
                    self.run_job()
                connect.assert_not_called()

    def test_refuse_receipt_on_different_collection_then_forbid_cross_folder_replay(
        self,
    ):
        _, receipt = self.run_job()
        original = self.db
        restored = self.root / "restored" / "invented"
        restored.parent.mkdir()
        shutil.copy2(original, restored)
        self.db = restored
        with self.assertRaisesRegex(apply.ApplyError, "delete_target_sha256"):
            self.run_job(receipt)
        self.assertEqual(restored.read_bytes(), self.backup.read_bytes())
        self.db = original
        self.run_job(receipt)
        self.db = restored
        for prior in (None, receipt):
            with self.assertRaisesRegex(apply.ApplyError, "already reserved"):
                self.run_job(prior)
        self.assertEqual(restored.read_bytes(), self.backup.read_bytes())

    def test_local_card_cannot_be_swapped_before_dry_run_when_pinned(self):
        self.row["local_cid"] = 70
        self.save()
        self.run_job()
        with closing(sqlite3.connect(self.db)) as db:
            db.execute("UPDATE cards SET id=71 WHERE id=70")
            db.commit()
        shutil.copy2(self.db, self.backup)
        with self.assertRaisesRegex(apply.ApplyError, "exact live card"):
            self.run_job()
        self.assertEqual(self.db.read_bytes(), self.backup.read_bytes())
        for bad in ("71", None, True, 0, -1):
            self.row["local_cid"] = bad
            self.save()
            with self.assertRaisesRegex(apply.ApplyError, "invalid weekly local card"):
                self.run_job()

    def test_hidden_ids_must_match_flags_without_duplicates_or_aliases(self):
        self.row["flags"] = self.proposal["flags"] = [
            {"id": 9, "reason": "delete", "card_id": 900}
        ]
        for hidden in ([], [42, 42], [43], ["42"], [42, "42"], [900]):
            with (
                self.subTest(hidden=hidden),
                patch.object(apply.ac, "connect") as connect,
            ):
                self.batch["hidden_ids"] = self.snapshot["hidden_ids"] = hidden
                self.save()
                with self.assertRaises(apply.ApplyError):
                    self.run_job()
                connect.assert_not_called()

    def test_raw_bytes_and_source_bound(self):
        _, receipt = self.run_job()
        for name in ("batch", "snapshot", "choices"):
            self.save()
            path = self.review / (name + ".json")
            if name == "snapshot":
                save(path, {"reviewed": self.snapshot["reviewed"][::-1]})
            else:
                path.write_bytes(path.read_bytes() + b" ")
            with self.assertRaises(apply.ApplyError):
                self.run_job(receipt)
        self.answers["notes"] = {"42": "changed"}
        self.save()
        with self.assertRaisesRegex(apply.ApplyError, "changeset_digest"):
            self.run_job(receipt)

    def test_live_drift_and_siblings_leave_every_table_untouched(self):
        _, receipt = self.run_job()
        for statement in (
            "UPDATE notes SET flds='changed'",
            "UPDATE notes SET guid='changed'",
            "INSERT INTO cards(id,nid,did) VALUES (71,7,1)",
        ):
            shutil.copy2(self.backup, self.db)
            with closing(sqlite3.connect(self.db)) as db:
                db.execute(statement)
                db.commit()
                before = list(db.iterdump())
                with self.assertRaisesRegex(apply.ApplyError, "exact live card"):
                    self.run_job(receipt)
                self.assertEqual(before, list(db.iterdump()))

    def test_weekly_cannot_authorize_restore(self):
        with self.assertRaisesRegex(apply.ApplyError, "cannot authorize restore"):
            apply.deletion_review(self.review, {7}, self.db)

    def test_missing_or_duplicate_evidence(self):
        for name in ("snapshot", "choices", "batch"):
            self.save()
            path = self.review / (name + ".json")
            raw = path.read_bytes()
            path.unlink()
            with self.assertRaises(apply.ApplyError):
                self.run_job()
            path.write_bytes(b'{"duplicate":1,"duplicate":2,' + raw[1:])
            with self.assertRaisesRegex(apply.ApplyError, "duplicate JSON key"):
                self.run_job()
