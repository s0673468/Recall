"""Overlapping imports of empty synthetic decks, with no network or content."""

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
            mock.patch.object(tempfile, "tempdir", str(self.root)),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            importer.run(self.cloud)

    def add_cloud_deck(self, did):
        return self.cloud.add("decks", {
            "user_id": self.owner,
            "deck_id": did,
            "name": f"Synthetic {did}",
            "deleted": False,
        })

    def publish_newer_snapshot(self):
        self.cloud.before_write = None
        self.cloud.after_select = None
        self.collection.con.execute("INSERT INTO decks VALUES (2, 'New empty deck')")
        self.run_import()

    def assert_newer_deck_is_visible(self):
        self.assertEqual(
            {d["deck_id"] for d in self.cloud.tables["decks"] if not d["deleted"]},
            {1, 2},
        )
        self.assertEqual(self.cloud.tables["notes"], [])
        self.assertEqual(self.cloud.tables["cards"], [])

    def test_newer_imports_new_empty_deck_survives_older_cleanup(self):
        stale = self.add_cloud_deck(3)

        def overlap(query, _page):
            if query.table_name == "notes":
                self.publish_newer_snapshot()

        self.cloud.after_select = overlap
        self.run_import()

        self.assertIsNone(self.cloud.after_select)
        self.assert_newer_deck_is_visible()
        self.assertTrue(stale["deleted"])

    def test_newer_imports_existing_empty_deck_survives_older_cleanup(self):
        deck = self.add_cloud_deck(2)
        identity = deck["id"]

        def overlap(query, _page):
            if query.table_name == "notes":
                self.publish_newer_snapshot()

        self.cloud.after_select = overlap
        self.run_import()

        self.assertIsNone(self.cloud.after_select)
        self.assert_newer_deck_is_visible()
        self.assertEqual(deck["id"], identity)

    def test_newer_publish_between_cleanup_read_and_write_survives(self):
        self.add_cloud_deck(2)

        def overlap(query):
            if query.table_name == "decks" and query.action == "update":
                self.publish_newer_snapshot()

        self.cloud.before_write = overlap
        self.run_import()

        self.assert_newer_deck_is_visible()


if __name__ == "__main__":
    unittest.main()
