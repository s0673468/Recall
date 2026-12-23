"""Invented review files and a recording connection. No SQLite or Anki access."""

import hashlib
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import anki_apply as apply  # noqa: E402
import anki_restore_snapshot as restore  # noqa: E402


def write(path, value):
    raw = json.dumps(value).encode()
    path.write_bytes(raw)
    return hashlib.sha256(raw).hexdigest()


class DeleteReviewTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.review = self.root / "review"
        self.review.mkdir()
        (self.root / "verified").mkdir()
        self.placeholder = self.root / "placeholder"
        self.placeholder.write_bytes(b"placeholder")
        self.card = {
            "card_id": "b",
            "nid": 8,
            "cid": 80,
            "guid": "g8",
            "cloud_note_id": 18,
            "front": "Q",
            "back": "A",
        }
        self.batch = {
            "schema": "recall.delete-batch/v1",
            "operation": "apply",
            "batch_id": "unit",
            "cards": [self.card],
        }
        self.choices = {"b": "delete"}
        self.records = [
            {
                "nid": 7,
                "action": "edit",
                "revision_kind": "wording",
                "cards": [{"front": "New", "back": "Answer"}],
            },
            {
                "nid": 8,
                "guid": "g8",
                "cloud_note_id": 18,
                "action": "delete",
                "cards": [],
            },
        ]
        self.save()
        self.live = [(8, "g8", "Q\x1fA", 80)]
        self.writes = []
        self.conn = Mock()
        self.conn.execute.side_effect = self.execute
        self.connect = self.enterContext(
            patch.object(apply.ac, "connect", return_value=self.conn)
        )
        for module, name, value in [
            (apply, "require_collection", None),
            (apply, "collection_digest", "state"),
            (apply, "verify_backup", None),
            (apply.ac, "deck_name_to_id", {}),
            (apply.ac, "basic_mid", 1),
        ]:
            self.enterContext(patch.object(module, name, return_value=value))

    def save(self, **overrides):
        digest = write(self.review / "batch.json", self.batch)
        answers = {
            "batch_id": "unit",
            "batch_content_sha256": digest,
            "choices": self.choices,
        }
        answer_hash = write(self.review / "choices.json", answers)
        manifest = {
            "delete_review_kind": "manual",
            "nids": [r["nid"] for r in self.records],
            "batch_id": "unit",
            "batch_content_sha256": digest,
            "choices_sha256": answer_hash,
        }
        write(self.root / "manifest.json", {**manifest, **overrides})
        write(self.root / "verified/batch_0.json", self.records)

    def execute(self, sql, args=()):
        if sql.startswith(("INSERT", "UPDATE", "DELETE")):
            self.writes.append((sql, args))
            return
        if sql.startswith("SELECT n.id,n.guid,n.mid"):
            return [(7, "g7", 1, "", "Old", 1), (8, "g8", 1, "", "Q\x1fA", 1)]
        cursor = Mock()
        if "LEFT JOIN cards" in sql:
            self.assertEqual(args, (8, "g8"))
            cursor.fetchall.return_value = self.live
        elif sql.startswith("SELECT COUNT"):
            cursor.fetchone.return_value = (1 if self.writes else 2,)
        elif sql.startswith(("SELECT MAX", "SELECT COALESCE")):
            cursor.fetchone.return_value = (80,)
        elif sql.startswith("SELECT * FROM cards"):
            cursor.fetchall.return_value = [(args[0] * 10,)]
        elif sql.startswith("SELECT id FROM cards"):
            cursor.fetchall.return_value = [(80,)]
        elif sql.startswith("SELECT guid,mid"):
            cursor.fetchone.return_value = ("g7", 1)
        elif sql.startswith("PRAGMA integrity"):
            cursor.fetchone.return_value = ("ok",)
        elif sql != "BEGIN IMMEDIATE":
            self.fail(sql)
        return cursor

    def run_job(self, commit=False, **kwargs):
        options = {
            "job_dir": self.root,
            "db_path": self.placeholder,
            "tag": "test",
            "delete_review": self.review,
            "backup_path": self.placeholder,
        }
        return apply.execute_job(commit=commit, **{**options, **kwargs})

    def rejected(self, **kwargs):
        prior = list(self.root.glob(".recall-delete-*"))
        for commit in (False, True):
            with self.assertRaises(apply.ApplyError):
                self.run_job(commit, **kwargs)
            self.assertEqual(self.writes, [])
            self.assertEqual(list(self.root.glob(".recall-delete-*")), prior)

    def test_explicit_only(self):
        self.rejected(delete_review=None)
        for choice in (
            "suggested",
            "keep",
            "original",
            "undecided",
            "add",
            True,
            "DELETE",
        ):
            self.choices["b"] = choice
            self.save()
            self.rejected()
        self.choices.clear()
        self.save()
        self.rejected()
        self.connect.assert_not_called()

    def test_exact_set_and_target(self):
        for key, value in (
            ("guid", "g9"),
            ("cloud_note_id", 19),
            ("cloud_note_id", 18.0),
            ("card_id", "a"),
            ("cid", 81),
        ):
            old = self.records[1]
            self.records[1] = {**old, key: value}
            self.save()
            self.rejected()
            self.records[1] = old
        self.batch["cards"].append(
            dict(self.card, card_id="a", nid=7, cid=70, cloud_note_id=17, guid="g7")
        )
        self.choices["a"] = "delete"
        self.save()
        self.rejected()
        self.choices.update(a="delete", b="keep")
        self.save()
        self.rejected()
        self.connect.assert_not_called()

    def test_stale_or_ambiguous_evidence(self):
        for key in ("batch_id", "batch_content_sha256", "choices_sha256"):
            self.save(**{key: "wrong"})
            self.rejected()
        self.save()
        path = self.review / "batch.json"
        path.write_bytes(path.read_bytes() + b" ")
        self.rejected()
        self.batch["schema"] = "recall.delete-batch/v2"
        self.save()
        self.rejected()
        self.batch["schema"] = "recall.delete-batch/v1"
        self.batch["cards"].append(self.card)
        self.save()
        self.rejected()
        self.batch["cards"].pop()
        self.save()
        answers = self.review / "choices.json"
        answers.write_text(answers.read_text().replace('"b":', '"b":"keep","b":'))
        with self.assertRaisesRegex(apply.ApplyError, "duplicate JSON key"):
            self.run_job()
        self.connect.assert_not_called()

    def test_preflight_whole_job(self):
        _, receipt = self.run_job()
        for rows in (
            [],
            self.live * 2,
            [(8, "other", "Q\x1fA", 80)],
            [(8, "g8", "changed", 80)],
            [(8, "g8", "Q\x1fA", 81)],
        ):
            self.live = rows
            with self.assertRaisesRegex(apply.ApplyError, "exact live card"):
                self.run_job(True, dry_run_receipt=receipt)
            self.assertEqual(self.writes, [])

    def test_new_answers_need_new_receipt(self):
        _, receipt = self.run_job()
        self.batch["batch_id"] = "other"
        self.save()
        self.rejected(dry_run_receipt=receipt)
        self.batch["batch_id"] = "unit"
        self.save()
        path = self.review / "choices.json"
        path.write_bytes(path.read_bytes() + b" ")
        self.rejected(dry_run_receipt=receipt)
        manifest = self.root / "manifest.json"
        write(
            manifest,
            dict(
                json.loads(manifest.read_text()),
                choices_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
            ),
        )
        with self.assertRaisesRegex(apply.ApplyError, "changeset_digest"):
            self.run_job(True, dry_run_receipt=receipt)
        self.assertEqual(self.writes, [])

    def test_commit_and_replay_even_if_live_rows_return(self):
        _, receipt = self.run_job()
        self.assertFalse(self.writes)
        result, _ = self.run_job(True, dry_run_receipt=receipt)
        self.assertEqual(result["counts"]["delete"], 1)
        self.assertEqual(
            [args for sql, args in self.writes if sql.startswith("DELETE")],
            [(8,), (8,)],
        )
        self.conn.commit.assert_called_once()
        self.writes.clear()
        self.rejected(dry_run_receipt=receipt)

    def test_legacy_edit(self):
        self.records.pop()
        self.save()
        write(self.root / "manifest.json", {"nids": [7]})
        result, _ = self.run_job(delete_review=None)
        self.assertEqual(result["counts"]["edit"], 1)

    def test_restore_cannot_bypass_review(self):
        source = self.root / "synthetic"
        source.write_bytes(b"placeholder")
        with patch.object(restore, "_plan", return_value={"delete_nids": [8]}):
            for commit in (False, True):
                with self.assertRaisesRegex(
                    apply.ApplyError, "require --delete-review"
                ):
                    restore.execute_restore(
                        db_path=self.placeholder,
                        source_path=source,
                        receipts_dir=self.root,
                        pass_tag="test",
                        marker="content_revalidate::x",
                        commit=commit,
                    )
        self.assertFalse(self.writes)

    def test_cli_without_review_refuses_mixed_job(self):
        import io

        args = [
            "anki_apply.py",
            "--job",
            "unit",
            "--db",
            str(self.placeholder),
            "--tag",
            "test",
        ]
        with (
            patch.object(apply.ac, "job_dir", return_value=str(self.root)),
            patch.object(sys, "argv", args),
            patch.object(sys, "stderr", io.StringIO()) as err,
            patch.object(sys, "stdout", io.StringIO()),
        ):
            with self.assertRaises(SystemExit) as exit_status:
                apply.main()
            self.assertEqual(exit_status.exception.code, 1)
            self.assertIn("--delete-review", err.getvalue())
        self.connect.assert_not_called()

    def test_reservation_race_cannot_start_writes(self):
        _, receipt = self.run_job()

        def reserve_elsewhere(*args):
            (
                self.root / (".recall-delete-" + hashlib.sha256(b"unit").hexdigest())
            ).touch()

        apply.verify_backup.side_effect = reserve_elsewhere
        with self.assertRaisesRegex(apply.ApplyError, "cannot reserve"):
            self.run_job(True, dry_run_receipt=receipt)
        self.assertFalse(self.writes)

    def test_restore_approval_is_operation_specific(self):
        source = self.root / "synthetic"
        source.write_bytes(b"placeholder")
        args = {
            "db_path": self.placeholder,
            "source_path": source,
            "receipts_dir": self.root,
            "pass_tag": "test",
            "marker": "content_revalidate::x",
            "delete_review": self.review,
            "commit": False,
        }
        with (
            patch.object(restore, "_plan", return_value={"delete_nids": [8]}),
            patch.object(restore, "_table_digest", return_value="history"),
        ):
            with self.assertRaisesRegex(apply.ApplyError, "batch or version"):
                restore.execute_restore(**args)
            self.batch["operation"] = "restore"
            self.save()
            summary, _ = restore.execute_restore(**args)
            self.assertIn("choices_sha256", summary["plan"])
            self.live *= 2
            with self.assertRaisesRegex(apply.ApplyError, "exact live card"):
                restore.execute_restore(**args)
        self.assertFalse(self.writes)

    def test_weekly_cannot_fall_back_to_manual(self):
        for extra in (
            {"source_revision": "r1"},
            {"selection_export_sha256": "digest"},
            {"delete_review_kind": None},
        ):
            self.save(**extra)
            self.rejected()
        self.records[1]["proposal_id"] = 18
        self.save()
        self.rejected()
        self.connect.assert_not_called()
