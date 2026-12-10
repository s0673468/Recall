"""Bug hunt 2026-12-10 (topic: import). Invented collections, in-memory cloud.

Each test fails on origin/main for the reason named in its docstring.
"""

import contextlib
import io
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from test_import_to_supabase import Collection, FakeSupabase, importer


class EmptyCollectionMassHideTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(dir=Path.cwd())
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.collection = Collection(self.root / "synthetic.anki2")
        self.addCleanup(self.collection.con.close)
        self.cloud = FakeSupabase()
        self.owner = "synthetic-owner"

    def run_import(self, **options):
        self.collection.con.commit()
        with (
            mock.patch.object(importer, "LIVE_DB", str(self.collection.path)),
            mock.patch.object(importer, "USER_ID", self.owner),
            mock.patch.object(Path, "home", return_value=self.root),
            mock.patch.object(tempfile, "tempdir", str(self.root)),
            contextlib.redirect_stdout(io.StringIO()),
        ):
            importer.run(self.cloud, **options)

    def seed_library(self, size=200):
        for cid in range(1, size + 1):
            self.collection.card(cid, ctype=2, queue=2, due=100, did=1 + cid % 2)
        self.run_import()

    def empty_collection(self):
        self.collection.con.execute("DELETE FROM cards")
        self.collection.con.execute("DELETE FROM notes")
        self.collection.con.execute("DELETE FROM decks WHERE id != 1")
        self.collection.con.execute("UPDATE decks SET name = 'Default' WHERE id = 1")

    def hidden(self):
        return {
            table: sum(1 for row in self.cloud.tables[table] if row["deleted"])
            for table in ("notes", "cards", "decks")
        }

    def test_fresh_empty_anki_profile_never_hides_the_whole_recall_library(self):
        """IMPORT-1: an empty collection soft-hides every note, card and deck.

        A fresh Anki install (or a profile that is still downloading from
        AnkiWeb) has only the 'Default' deck and no notes. The autosync job
        watches that path and imports it; the importer treats every cloud note
        as removed on the desktop and tombstones the whole library at once.
        """
        for cid in range(1, 201):
            self.collection.card(cid, ctype=2, queue=2, due=100, did=1 + cid % 2)
        self.run_import()
        live_before = [c for c in self.cloud.tables["cards"] if not c["deleted"]]
        self.assertEqual(len(live_before), 200)

        # The same path now holds an empty collection: decks only, no notes.
        self.collection.con.execute("DELETE FROM cards")
        self.collection.con.execute("DELETE FROM notes")
        self.collection.con.execute("DELETE FROM decks WHERE id != 1")
        self.collection.con.execute("UPDATE decks SET name = 'Default' WHERE id = 1")
        try:
            self.run_import()
        except Exception:
            pass  # Refusing loudly is an acceptable outcome.

        hidden = {
            table: sum(1 for row in self.cloud.tables[table] if row["deleted"])
            for table in ("notes", "cards", "decks")
        }
        self.assertEqual(
            hidden,
            {"notes": 0, "cards": 0, "decks": 0},
            "an empty Anki collection must not tombstone the whole Recall library",
        )


    def test_mass_cleanup_refusal_is_loud_and_hides_nothing(self):
        self.seed_library()
        self.empty_collection()
        self.cloud.writes.clear()
        with self.assertRaisesRegex(importer.MassCleanupRefused, "--allow-mass-cleanup"):
            self.run_import()
        self.assertEqual(self.hidden(), {"notes": 0, "cards": 0, "decks": 0})
        self.assertFalse(
            any(query.action == "update" for query in self.cloud.writes),
            "a refused import must not send any soft-delete update",
        )

    def test_deliberate_override_hides_the_removed_library(self):
        self.seed_library()
        self.empty_collection()
        self.run_import(allow_mass_cleanup=True)
        live_decks = [d for d in self.cloud.tables["decks"] if not d["deleted"]]
        self.assertEqual(self.hidden()["notes"], 200)
        self.assertEqual(self.hidden()["cards"], 200)
        self.assertEqual([d["name"] for d in live_decks], ["Default"])

    def test_ordinary_deletions_stay_automatic(self):
        self.seed_library()
        self.collection.con.execute("DELETE FROM cards WHERE id <= 30")
        self.collection.con.execute("DELETE FROM notes WHERE id <= 30")
        self.run_import()
        self.assertEqual(self.hidden()["notes"], 30)
        self.assertEqual(self.hidden()["cards"], 30)


if __name__ == "__main__":
    unittest.main()
