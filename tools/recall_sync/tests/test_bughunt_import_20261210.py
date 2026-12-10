"""Bug hunt 2026-12-10 (topic: import). Invented paths, mocked children."""

from __future__ import annotations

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


if __name__ == "__main__":
    unittest.main()
