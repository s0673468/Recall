"""Exercise the gate selector against real Git diffs and small test fixtures."""

import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import flutter_gate_selection as gate

STATS = gate.WIDGETS + "review_heatmap.dart"
READING = gate.SCREENS + "read_screen.dart"
STUDY = gate.SCREENS + "study_screen.dart"
BRIDGE = "lib/bridge.dart"
MAIN_PATH = "test/production_scale_acceptance_test.dart"
PRIVACY = "test/signout_isolation_test.dart"
REVIEW_WRITES = "test/reading_study_improvements_test.dart"
SCOPED_READING = "test/reading_library_polish_test.dart"
SCOPED_MATH = "test/card_face_math_html_regression_test.dart"
FILES = sorted([MAIN_PATH, PRIVACY, REVIEW_WRITES, SCOPED_READING, SCOPED_MATH])


class FlutterGateSelectionTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git("init", "-q")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        for path in [STATS, READING, STUDY]:
            self.write(path, "// initial source\n")
        self.write(MAIN_PATH, "".join(f"import '../{source}';\n" for source in [STATS, READING, STUDY]))
        self.write(BRIDGE, f"import '../{STATS}';\n")
        self.write(SCOPED_MATH, f"import '../{BRIDGE}';\n")
        self.write(SCOPED_READING, "")
        self.write(PRIVACY, "")
        self.write(REVIEW_WRITES, f"import '../{READING}';\n")
        self.base = self.commit()

    def git(self, *args):
        return gate.git(self.root, *args).strip()

    def write(self, path, content):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content)

    def commit(self):
        self.git("add", ".")
        self.git("-c", "commit.gpgSign=false", "commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def change(self, *paths):
        for path in paths:
            self.write(path, "// committed change\n")
        self.commit()

    def select(self, base):
        with patch.dict(os.environ, {"FLEET_GATE_BASE": base}):
            return gate.select(self.root, FILES)

    def test_small_change_keeps_main_privacy_review_writes_and_transitive_consumers(self):
        self.change(STATS)
        self.assertEqual(
            self.select(self.base),
            ([SCOPED_MATH, MAIN_PATH, REVIEW_WRITES, PRIVACY], "changed-area 4/5 groups"),
        )

    def test_area_map_covers_tests_without_a_direct_import(self):
        self.change(READING)
        self.assertEqual(
            self.select(self.base),
            ([MAIN_PATH, SCOPED_READING, REVIEW_WRITES, PRIVACY], "changed-area 4/5 groups"),
        )

    def test_worktree_base_overrides_environment(self):
        self.change(STATS)
        self.git("update-ref", gate.BASE_REF, self.base)
        self.assertEqual(self.select("missing")[1], "changed-area 4/5 groups")

    def test_broken_worktree_base_runs_everything_despite_valid_environment(self):
        self.change(STATS)
        for value in ["not an object ID\n", "ref: refs/heads/missing\n", "a" * 40 + "\n"]:
            with self.subTest(value=value):
                self.write(f".git/{gate.BASE_REF}", value)
                self.assertEqual(self.select(self.base), (FILES, "full (could not compute affected files)"))

    def test_missing_invalid_or_empty_base_comparison_runs_everything(self):
        self.assertEqual(self.select(""), (FILES, "full (no base)"))
        self.assertEqual(self.select("missing"), (FILES, "full (could not compute affected files)"))
        self.assertEqual(self.select(self.base), (FILES, "full (no changed files)"))

    def test_build_config_dependencies_test_helpers_and_unknown_paths_run_everything(self):
        for path in ["Makefile", "pubspec.lock", ".github/workflows/ci.yml", "test/support/fixture.dart", "lib/new.dart"]:
            with self.subTest(path=path):
                base = self.git("rev-parse", "HEAD")
                self.change(path)
                self.assertEqual(self.select(base), (FILES, "full (unmapped or removed file)"))

    def test_multiple_areas_and_deleted_module_run_everything(self):
        self.change(STATS, READING, STUDY)
        self.assertEqual(self.select(self.base), (FILES, "full (more than 40% of areas changed)"))
        base = self.git("rev-parse", "HEAD")
        self.git("mv", STATS, STATS + ".old")
        self.commit()
        self.assertEqual(self.select(base), (FILES, "full (unmapped or removed file)"))

    def test_diff_failure_runs_everything(self):
        git_command = gate.git

        def fail_diff(root, *args):
            if args[0] == "diff":
                raise subprocess.CalledProcessError(128, args)
            return git_command(root, *args)

        self.change(STATS)
        with patch.object(gate, "git", side_effect=fail_diff):
            self.assertEqual(self.select(self.base), (FILES, "full (could not compute affected files)"))
