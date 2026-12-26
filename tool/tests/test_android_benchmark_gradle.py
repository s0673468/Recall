"""Technical Gradle source isolation; no SDK, credentials or app data needed."""

from pathlib import Path
import sys
import unittest
from unittest.mock import patch

TOOL = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(TOOL))
import measure_android_cold_start as cold


RUNNER_ALIGNMENT = b'    constraints {\n        // Flutter integration_test also brings the runner onto the debug app\n        // classpath. AGP requires instrumentation to resolve the same version.\n        add("debugImplementation", "androidx.test:runner:1.7.0")\n    }\n'


class AndroidBenchmarkGradleTests(unittest.TestCase):
    def test_current_source_rewrites_only_one_application_id(self):
        data = (TOOL.parent / 'android/app/build.gradle.kts').read_bytes()
        original = b'        applicationId = "com.german.health_anki_flutter"\n'
        isolated = b'        applicationId = "com.german.recall.syntheticbenchmark"\n'
        self.assertEqual(data.count(original), 1)
        result = cold.isolated_gradle(data)
        self.assertEqual(result, data.replace(original, isolated, 1))
        self.assertEqual(result.count(isolated), 1)
        self.assertNotIn(original, result)

    def source_before_arm64_packaging(self):
        data = (TOOL.parent / 'android/app/build.gradle.kts').read_bytes()
        added = b'''        // Single-target Flutter builds still include secondary plugin ABIs.
        // Without libflutter.so those architectures cannot start the app.
        if (providers.gradleProperty("target-platform").orNull == "android-arm64" &&
            !providers.gradleProperty("split-per-abi").orNull.toBoolean()) {
            ndk {
                abiFilters.clear()
                abiFilters.add("arm64-v8a")
            }
        }
'''
        self.assertEqual(data.count(added), 1)
        return data.replace(added, b'', 1)

    def test_live_preparer_rejects_the_former_gradle_input(self):
        previous = self.source_before_arm64_packaging()
        self.assertEqual(cold.sha(previous),
                         'af73b717602c1baa9a2655293dcd00a0ed0e0fb670cb3dd4e18ea80dbe3ebff4')
        with self.assertRaises(cold.Refused) as caught:
            cold.isolated_gradle(previous)
        self.assertEqual(caught.exception.code, 'gradle_source_pin_changed')

    def source_before_work_manager(self):
        data = self.source_before_arm64_packaging()
        added = (
            b'    val workManagerVersion = "2.11.2"\n'
            b'    implementation("androidx.work:work-runtime:$workManagerVersion")\n'
            b'    testImplementation("androidx.work:work-testing:$workManagerVersion")\n'
        )
        self.assertEqual(data.count(added), 1)
        return data.replace(added, b'', 1)

    def test_superseded_pre_work_manager_source_pin_is_refused(self):
        previous = self.source_before_work_manager()
        self.assertEqual(cold.sha(previous),
                         '40b954e1b692f14fa8d587561c633db4506dbd267ce9d835c75314784849d418')
        with self.assertRaises(cold.Refused) as caught:
            cold.isolated_gradle(previous)
        self.assertEqual(caught.exception.code, 'gradle_source_pin_changed')

    def test_superseded_reminder_source_pin_is_refused(self):
        data = self.source_before_work_manager()
        self.assertEqual(data.count(RUNNER_ALIGNMENT), 1)
        data = data.replace(RUNNER_ALIGNMENT, b'', 1)
        added = b'    testImplementation("org.robolectric:robolectric:4.16.1")\n'
        self.assertEqual(data.count(added), 1)
        previous = data.replace(added, b'', 1)
        self.assertEqual(cold.sha(previous),
                         '729f278b435614cb6c6060000a3cec7ab9ca1de31d42098a5b693921951beb5d')
        with self.assertRaises(cold.Refused) as caught:
            cold.isolated_gradle(previous)
        self.assertEqual(caught.exception.code, 'gradle_source_pin_changed')

    def test_superseded_unaligned_runner_source_pin_is_refused(self):
        data = self.source_before_work_manager()
        self.assertEqual(data.count(RUNNER_ALIGNMENT), 1)
        previous = data.replace(RUNNER_ALIGNMENT, b'', 1)
        self.assertEqual(cold.sha(previous),
                         'ea553273c9ddc2a8870cc6ba411a55eef3976d74a6662da35896ca8ddcd73277')
        with self.assertRaises(cold.Refused) as caught:
            cold.isolated_gradle(previous)
        self.assertEqual(caught.exception.code, 'gradle_source_pin_changed')

    def test_unapproved_source_change_is_refused(self):
        data = (TOOL.parent / 'android/app/build.gradle.kts').read_bytes()
        with self.assertRaises(cold.Refused) as caught:
            cold.isolated_gradle(data + b'// synthetic unapproved change\n')
        self.assertEqual(caught.exception.code, 'gradle_source_pin_changed')

    def test_synthetic_source_rewrites_only_application_id(self):
        data = (b'android {\n  namespace = "com.german.health_anki_flutter"\n'
                b'  defaultConfig {\n'
                b'    applicationId = "com.german.health_anki_flutter"\n'
                b'  }\n}\n')
        with patch.object(cold, 'BASE_GRADLE_SHA', cold.sha(data)):
            result = cold.isolated_gradle(data)
        self.assertEqual(result, data.replace(
            b'applicationId = "com.german.health_anki_flutter"',
            b'applicationId = "com.german.recall.syntheticbenchmark"', 1))
        self.assertEqual(result.count(b'com.german.recall.syntheticbenchmark'), 1)

    def test_synthetic_missing_or_duplicate_application_id_is_refused(self):
        line = b'  applicationId = "com.german.health_anki_flutter"\n'
        for data in (b'android {}\n', line * 2):
            with self.subTest(data=data), patch.object(
                    cold, 'BASE_GRADLE_SHA', cold.sha(data)):
                with self.assertRaises(cold.Refused) as caught:
                    cold.isolated_gradle(data)
                self.assertEqual(caught.exception.code, 'application_id_transform_refused')


if __name__ == '__main__':
    unittest.main()
