"""Bug hunt 2026-12-10 (topic: import). Invented paths, mocked children."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPT_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(SCRIPT_DIR))

import run_autosync  # noqa: E402


class AutosyncSourceCouplingTest(unittest.TestCase):
    def test_missing_concepts_file_does_not_stop_the_card_import(self) -> None:
        """IMPORT-2: a missing METIS concepts file blocks the Anki card import.

        run_once stats the collection and the concepts file in one try block.
        If concepts.yaml is moved or missing, it logs sync_source_unavailable
        and returns before starting either child, so new and edited Anki cards
        stop reaching Recall even though the collection is fine.
        """
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            repo, runtime = root / "repo", root / "runtime"
            (repo / "tools/anki_revision").mkdir(parents=True)
            (repo / "tools/recall_sync").mkdir(parents=True)
            runtime.mkdir()
            (repo / "tools/anki_revision/import_to_supabase.py").write_text("")
            (repo / "tools/recall_sync/sync_concept_nodes.py").write_text("")
            collection = root / "collection.anki2"
            collection.write_bytes(b"synthetic")
            concepts = root / "moved-away" / "concepts.yaml"  # does not exist
            runner = mock.Mock(return_value=subprocess.CompletedProcess([], 0))

            run_autosync.run_once(
                repo_root=repo,
                runtime_dir=runtime,
                collection=collection,
                concepts=concepts,
                log_path=root / "events.jsonl",
                settle_seconds=0,
                command_runner=runner,
                env_loader=lambda _: {
                    "SUPABASE_URL": "https://example.invalid",
                    "SUPABASE_SERVICE_KEY": "synthetic",
                },
            )

            scripts = [Path(call.args[0][1]).name for call in runner.call_args_list]
            self.assertIn(
                "import_to_supabase.py",
                scripts,
                "the card import must still run when only the concepts file is missing",
            )


    def make_fixture(self, root: Path) -> tuple[Path, Path, Path, Path]:
        repo, runtime = root / "repo", root / "runtime"
        (repo / "tools/anki_revision").mkdir(parents=True)
        (repo / "tools/recall_sync").mkdir(parents=True)
        runtime.mkdir()
        (repo / "tools/anki_revision/import_to_supabase.py").write_text("")
        (repo / "tools/recall_sync/sync_concept_nodes.py").write_text("")
        collection = root / "collection.anki2"
        collection.write_bytes(b"synthetic")
        concepts = root / "concepts.yaml"
        concepts.write_text("nodes: []\n", encoding="utf-8")
        return repo, runtime, collection, concepts

    def run_with(self, root: Path, concepts: Path, runner: mock.Mock) -> int:
        repo, runtime, collection, _ = self.make_fixture(root)
        return run_autosync.run_once(
            repo_root=repo,
            runtime_dir=runtime,
            collection=collection,
            concepts=concepts,
            log_path=root / "events.jsonl",
            settle_seconds=0,
            command_runner=runner,
            env_loader=lambda _: {
                "SUPABASE_URL": "https://example.invalid",
                "SUPABASE_SERVICE_KEY": "synthetic",
            },
        )

    def events(self, root: Path) -> list[dict]:
        return [
            json.loads(line)
            for line in (root / "events.jsonl").read_text().splitlines()
        ]

    def test_missing_concepts_file_is_a_logged_pending_failure(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            runner = mock.Mock(return_value=subprocess.CompletedProcess([], 0))
            result = self.run_with(root, root / "moved-away/concepts.yaml", runner)

            self.assertEqual(result, 1)
            self.assertEqual(runner.call_count, 1)
            self.assertFalse((root / "runtime/.last_sync_mtime").exists())
            self.assertEqual(
                [(e["operation"], e["outcome"], e["cause_code"], e["retryable"])
                 for e in self.events(root)],
                [
                    ("import_collection", "succeeded", "none", False),
                    ("sync_concepts", "failed", "concepts_source_unavailable", True),
                ],
            )

    def test_mass_cleanup_refusal_is_an_alarm_not_a_silent_retry(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            runner = mock.Mock(side_effect=[
                subprocess.CompletedProcess([], os.EX_DATAERR),
                subprocess.CompletedProcess([], 0),
            ])
            result = self.run_with(root, root / "concepts.yaml", runner)

            self.assertEqual(result, 1)
            self.assertFalse((root / "runtime/.last_sync_mtime").exists())
            first = self.events(root)[0]
            self.assertEqual(first["operation"], "import_collection")
            self.assertEqual(first["outcome"], "failed")
            self.assertEqual(first["level"], "error")
            self.assertEqual(first["cause_code"], "import_mass_cleanup_refused")
            self.assertFalse(first["retryable"])


if __name__ == "__main__":
    unittest.main()
