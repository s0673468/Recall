package com.german.health_anki_flutter

import androidx.work.NetworkType
import androidx.work.WorkManager
import androidx.work.testing.WorkManagerTestInitHelper
import java.util.concurrent.TimeUnit
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], manifest = Config.NONE)
class ReviewUploadScheduleTest {
    @Test
    fun enqueuesOnlyOneOfEachNamedConnectedJob() {
        val context = RuntimeEnvironment.getApplication()
        WorkManagerTestInitHelper.initializeTestWorkManager(context)
        try {
            val manager = WorkManager.getInstance(context)
            val schedule = ReviewUploadSchedule(context)
            repeat(2) {
                schedule.enqueue().result.get(10, TimeUnit.SECONDS)
                schedule.schedulePeriodic().result.get(10, TimeUnit.SECONDS)
            }
            val onEnqueue = manager.getWorkInfosForUniqueWork("recall-review-upload")
                .get(10, TimeUnit.SECONDS).single()
            val periodic = manager.getWorkInfosForUniqueWork("recall-review-upload-periodic")
                .get(10, TimeUnit.SECONDS).single()
            assertEquals(NetworkType.CONNECTED, onEnqueue.constraints.requiredNetworkType)
            assertEquals(NetworkType.CONNECTED, periodic.constraints.requiredNetworkType)
            assertEquals(TimeUnit.MINUTES.toMillis(1), onEnqueue.initialDelayMillis)
            assertEquals(TimeUnit.MINUTES.toMillis(15), periodic.periodicityInfo?.repeatIntervalMillis)
            assertTrue(onEnqueue.periodicityInfo == null)
        } finally {
            WorkManagerTestInitHelper.closeWorkDatabase()
        }
    }

    @Test
    fun acceptsOnlyTheBoundedWorkerDiagnostic() {
        val event = RecallOperationalDiagnostics.reviewUploadEvent(
            ReviewUploadRun(ReviewUploadOutcome.PARTIAL, 10_000),
        )
        val payload = JSONArray().put(event)
        assertTrue(RecallOperationalDiagnostics.isCanonical(payload.toString()))
        assertEquals("partial", event.getString("outcome"))
        assertEquals(1000, event.getInt("count"))

        event.put("count", 1001)
        assertFalse(RecallOperationalDiagnostics.isCanonical(payload.toString()))
        event.put("count", 1000).put("client_event_id", "fixture")
        assertFalse(RecallOperationalDiagnostics.isCanonical(payload.toString()))
    }
}
