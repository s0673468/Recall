"""Temporary closed Android activity diagnostics for the synthetic APK."""
import re


LIFECYCLE_LABELS = {
    'mcc', 'mnc', 'locale', 'touchscreen', 'keyboard', 'keyboard_hidden', 'navigation',
    'orientation', 'screen_layout', 'ui_mode', 'screen_size', 'smallest_screen_size',
    'density', 'layout_direction', 'color_mode', 'grammatical_gender', 'font_weight',
    'window_config', 'font_scale', 'assets_paths',
}


def describe_fixture_lifecycle(raw):
    pattern = r'RecallFixtureLifecycle:\s+(engine_configured|engine_activity_destroyed|handled_assets_paths|config_[a-z_]+)$'
    facts = [match[1] for line in raw.splitlines() if (match := re.search(pattern, line))]
    return {
        'configured': min(facts.count('engine_configured'), 9),
        'handled_assets_paths': min(facts.count('handled_assets_paths'), 9),
        'destroyed': min(facts.count('engine_activity_destroyed'), 9),
        'changes': sorted({fact[7:] for fact in facts
                           if fact.startswith('config_') and fact[7:] in LIFECYCLE_LABELS}),
    }
