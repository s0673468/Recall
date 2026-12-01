"""Select the Flutter VM files for an affected-area gate."""

import os
import subprocess

from affected_tests import dart_tests

BASE_REF = "refs/worktree/fleet-gate-base"
REVIEW = "lib/features/review/"
SCREENS = REVIEW + "presentation/screens/"
WIDGETS = REVIEW + "presentation/widgets/"

# Only these source areas can use a smaller run. Shared app wiring, persistence,
# credentials, native hosts, test changes and all other paths get the full run.
AREA_PATHS = {
    "card rendering": (
        REVIEW + "domain/card_back.dart", REVIEW + "domain/cloze.dart",
        REVIEW + "domain/inline_html.dart", WIDGETS + "card_face.dart",
    ),
    "reading": (
        SCREENS + "primer_library_screen.dart", SCREENS + "primer_screen.dart",
        SCREENS + "read_screen.dart", WIDGETS + "desktop_reading_pane.dart",
        WIDGETS + "study_reading_action.dart", REVIEW + "domain/primer_layout.dart",
    ),
    "study": (SCREENS + "study_screen.dart", WIDGETS + "rating_bar.dart"),
    "deck browsing": (SCREENS + "decks_screen.dart", SCREENS + "card_search_screen.dart"),
    "stats": (
        SCREENS + "stats_screen.dart", WIDGETS + "concept_retention_panel.dart",
        WIDGETS + "due_forecast_chart.dart", WIDGETS + "retention_panel.dart",
        WIDGETS + "review_heatmap.dart", WIDGETS + "stats_chart_styles.dart",
    ),
    "settings": ("lib/features/settings/presentation/screens/settings_screen.dart",),
}

# Explicit opt-outs. All other files (including new files, the main paths,
# generated study day/cloze rules and mixed files with protected checks) run
# on every PR. A transitive source dependency can also pull these files back in.
SCOPED_TESTS = {
    "test/card_face_math_html_regression_test.dart": {"card rendering"},
    "test/study_math_cloze_regression_test.dart": {"card rendering", "study"},
    "test/concept_primer_extra_figures_test.dart": {"reading", "card rendering"},
    "test/concept_primer_test.dart": {"reading", "card rendering"},
    "test/reading_library_polish_test.dart": {"reading"},
}


def git(root, *args):
    return subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True,
    ).stdout.decode()


def gate_base(root):
    try:
        # Check existence separately so a broken pin cannot look absent.
        git(root, "show-ref", "--exists", BASE_REF)
    except subprocess.CalledProcessError as error:
        if error.returncode != 2:
            raise
        return os.environ.get("FLEET_GATE_BASE")
    return git(root, "rev-parse", "--verify", BASE_REF).strip()


def source_area(path):
    for area, paths in AREA_PATHS.items():
        if path in paths:
            return area
    return None


def select(root, files):
    try:
        base = gate_base(root)
        if not base:
            return files, "full (no base)"
        base = git(
            root, "rev-parse", "--verify", "--end-of-options", f"{base}^{{commit}}",
        ).strip()
        ancestors = git(root, "merge-base", "--all", base, "HEAD").splitlines()
        if len(ancestors) != 1:
            return files, "full (ambiguous merge base)"
        changed = git(
            root, "diff", "--name-only", "--no-renames", "--no-ext-diff", "-z",
            ancestors[0], "HEAD", "--",
        )
        paths = changed.rstrip("\0").split("\0") if changed else []
        if not paths:
            return files, "full (no changed files)"
        areas = {source_area(path) for path in paths}
        if None in areas or any(not (root / path).is_file() for path in paths):
            return files, "full (unmapped or removed file)"
        if len(areas) / len(AREA_PATHS) > 0.4:
            return files, "full (more than 40% of areas changed)"
        affected = set(dart_tests(root, paths))
        if affected == {"test"}:
            return files, "full (source has no test consumer)"
    except (OSError, subprocess.CalledProcessError, ValueError):
        return files, "full (could not compute affected files)"

    selected = [
        name for name in files
        if name not in SCOPED_TESTS or name in affected or SCOPED_TESTS[name] & areas
    ]
    return selected, f"changed-area {len(selected)}/{len(files)} groups"
