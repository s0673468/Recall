package com.german.health_anki_flutter

import android.content.Context
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import java.util.concurrent.TimeUnit

internal class ReviewUploadSchedule(context: Context) {
    private val workManager = WorkManager.getInstance(context)
    private val connected = Constraints.Builder()
        .setRequiredNetworkType(NetworkType.CONNECTED)
        .build()

    fun enqueue() = workManager.enqueueUniqueWork(
        enqueueName,
        ExistingWorkPolicy.KEEP,
        OneTimeWorkRequestBuilder<ReviewUploadWorker>()
            .setConstraints(connected)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .setInitialDelay(1, TimeUnit.MINUTES)
            .build(),
    )

    fun schedulePeriodic() = workManager.enqueueUniquePeriodicWork(
        periodicName,
        ExistingPeriodicWorkPolicy.KEEP,
        PeriodicWorkRequestBuilder<ReviewUploadWorker>(15, TimeUnit.MINUTES)
            .setConstraints(connected)
            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
            .setInitialDelay(15, TimeUnit.MINUTES)
            .build(),
    )

    companion object {
        const val enqueueName = "recall-review-upload"
        const val periodicName = "recall-review-upload-periodic"
    }
}
