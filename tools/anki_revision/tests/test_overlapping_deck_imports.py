"""Overlapping imports of synthetic decks, notes and cards without a network."""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_import_to_supabase import Collection, FakeSupabase, importer


class OverlappingDeckImportsTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=Path.cwd())
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.collection = Collection(self.root / "synthetic.anki2")
        self.addCleanup(self.collection.con.close)
        self.collection.con.execute("DELETE FROM decks WHERE id != 1")
        self.cloud = FakeSupabase(max_rows=2)
        self.owner = "synthetic-owner"

    def run_import(self):
        self.collection.con.commit()
        with (
            mock.patch.object(importer, "LIVE_DB", str(self.collection.path)),
            mock.patch.object(importer, "USER_ID", self.owner),
            mock.patch.object(Path, "home", return_value=self.root),
            mock.patch.object(tempfile, "tempdir", str(self.root)),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            importer.run(self.cloud)

    def add_cloud_deck(self, did, name=None):
        return self.cloud.add("decks", {
            "user_id": self.owner,
            "deck_id": did,
            "name": name or f"Synthetic {did}",
            "deleted": False,
        })

    def restore_deck(self):
        self.collection.con.execute("INSERT INTO decks VALUES (2, 'New empty deck')")

    def attempt_overlapping_import(self):
        try:
            self.run_import()
        except BlockingIOError as error:
            self.assertIn("Another Recall collection import is running", str(error))

    def run_stale_import(self):
        try:
            self.run_import()
        except RuntimeError as error:
            self.assertIn("Anki collection changed before cleanup", str(error))

    def assert_newer_deck_is_visible(self):
        self.assertEqual(
            {d["deck_id"] for d in self.cloud.tables["decks"] if not d["deleted"]},
            {1, 2},
        )
        self.assertEqual(self.cloud.tables["notes"], [])
        self.assertEqual(self.cloud.tables["cards"], [])

    def test_deck_created_after_initial_read_survives_cleanup(self):
        stale = self.add_cloud_deck(3)

        def overlap(query, _page):
            if query.table_name == "notes":
                self.cloud.after_select = None
                self.add_cloud_deck(2, "New empty deck")

        self.cloud.after_select = overlap
        self.run_import()

        self.assertIsNone(self.cloud.after_select)
        self.assert_newer_deck_is_visible()
        self.assertTrue(stale["deleted"])

    def test_deck_updated_after_initial_read_survives_cleanup(self):
        deck = self.add_cloud_deck(2)
        identity = deck["id"]

        def overlap(query, _page):
            if query.table_name == "notes":
                self.cloud.after_select = None
                self.cloud.rewrite("decks", deck, {"name": "New empty deck"})

        self.cloud.after_select = overlap
        self.run_import()

        self.assertIsNone(self.cloud.after_select)
        self.assert_newer_deck_is_visible()
        self.assertEqual(deck["id"], identity)

    def test_restored_unchanged_deck_survives_older_cleanup(self):
        self.add_cloud_deck(1, "Home")
        deck = self.add_cloud_deck(2, "New empty deck")
        version = deck["updated_at"]

        def overlap(query, _page):
            if query.table_name == "notes":
                self.cloud.after_select = None
                self.restore_deck()
                self.attempt_overlapping_import()
                self.assertEqual(self.cloud.writes, [])

        self.cloud.after_select = overlap
        self.run_stale_import()

        self.assert_newer_deck_is_visible()
        self.assertEqual(self.cloud.writes, [])
        self.run_import()
        self.assertEqual(deck["updated_at"], version)
        self.assertEqual(self.cloud.writes, [])

    def test_restored_unchanged_note_and_card_survive_older_cleanup(self):
        self.collection.con.commit()
        self.collection.con.execute("PRAGMA journal_mode=WAL")
        self.collection.con.execute("PRAGMA wal_autocheckpoint=0")
        self.collection.card(1, ctype=0, queue=0, due=1)
        self.run_import()
        self.cloud.writes.clear()
        self.collection.con.execute("DELETE FROM cards")
        self.collection.con.execute("DELETE FROM notes")
        main_mtime = self.collection.path.stat().st_mtime_ns

        def overlap(query, _page):
            if query.table_name == "notes":
                self.cloud.after_select = None
                self.collection.card(1, ctype=0, queue=0, due=1)
                self.attempt_overlapping_import()
                self.assertEqual(self.cloud.writes, [])

        self.cloud.after_select = overlap
        self.run_stale_import()

        self.assertEqual(self.collection.path.stat().st_mtime_ns, main_mtime)
        for table in ("notes", "cards"):
            self.assertFalse(self.cloud.tables[table][0]["deleted"], table)
        self.assertEqual(self.cloud.writes, [])
        self.run_import()
        self.assertEqual(self.cloud.writes, [])

    def test_deck_updated_at_cleanup_write_survives(self):
        deck = self.add_cloud_deck(2)

        def overlap(query):
            if query.table_name == "decks" and query.action == "update":
                self.cloud.rewrite("decks", deck, {"name": "New empty deck"})

        self.cloud.before_write = overlap
        self.run_import()

        self.assert_newer_deck_is_visible()

    def test_lock_blocks_newer_import_even_after_cleanup_check(self):
        self.add_cloud_deck(1, "Home")
        self.add_cloud_deck(2, "New empty deck")

        def overlap(query):
            if query.table_name == "decks" and query.action == "update":
                self.cloud.before_write = None
                self.restore_deck()
                with self.assertRaisesRegex(BlockingIOError, "Another Recall collection import"):
                    self.run_import()

        self.cloud.before_write = overlap
        self.run_import()
        self.assertIsNone(self.cloud.before_write)
        self.run_import()

        self.assert_newer_deck_is_visible()


if __name__ == "__main__":
    unittest.main()
