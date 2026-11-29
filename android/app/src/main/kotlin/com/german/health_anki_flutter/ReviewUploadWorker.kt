package com.german.health_anki_flutter

import android.content.Context
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

internal enum class ReviewUploadOutcome(val wireValue: String) {
    STARTED("started"),
    DRAINED("drained"),
    PARTIAL("partial"),
    FAILED("failed"),
}

internal data class ReviewUploadRun(
    val outcome: ReviewUploadOutcome,
    val count: Int = 0,
) {
    val retry get() = outcome != ReviewUploadOutcome.DRAINED
}

class ReviewUploadWorker(context: Context, parameters: WorkerParameters) :
    CoroutineWorker(context, parameters) {

    override suspend fun doWork(): Result {
        var run = ReviewUploadRun(ReviewUploadOutcome.FAILED)
        try {
            run = withContext(Dispatchers.Main.immediate) {
                if (!mayReplay()) {
                    ReviewUploadRun(ReviewUploadOutcome.STARTED)
                } else {
                    withTimeoutOrNull(90_000) { replay() }
                        ?: ReviewUploadRun(ReviewUploadOutcome.FAILED)
                }
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            // The durable queue remains the retry authority.
        } finally {
            withContext(NonCancellable + Dispatchers.IO) {
                runCatching { RecallOperationalDiagnostics.recordReviewUpload(applicationContext, run) }
            }
        }
        return if (run.retry) Result.retry() else Result.success()
    }

    private suspend fun replay(): ReviewUploadRun {
        val loader = FlutterInjector.instance().flutterLoader()
        val engine = FlutterEngine(applicationContext, null, false)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, channelName)
        val completion = CompletableDeferred<ReviewUploadRun>()
        val locks = ReviewEngineLocks(headless = true)
        try {
            // Headless replay needs only these application-context plugins.
            // It does not use path_provider (JNI) or the activity plugins.
            engine.plugins.add(com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin())
            engine.plugins.add(io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin())
            engine.plugins.add(locks)
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "mayReplay" -> result.success(mayReplay())
                    "complete" -> {
                        val outcome = ReviewUploadOutcome.entries.firstOrNull {
                            it.wireValue == call.argument<String>("outcome")
                        } ?: ReviewUploadOutcome.FAILED
                        val count = call.argument<Int>("count")?.coerceIn(0, 1000) ?: 0
                        result.success(null)
                        completion.complete(ReviewUploadRun(outcome, count))
                    }
                    else -> result.notImplemented()
                }
            }
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "recallReviewUploadMain"),
            )
            return completion.await()
        } finally {
            channel.setMethodCallHandler(null)
            locks.closeWhenOutboxIdle(engine::destroy)
        }
    }

    private fun mayReplay() =
        visibleActivities.isEmpty() && !ReviewEngineLocks.hasReviewProducer()

    internal companion object {
        const val channelName = "com.german.ankiReview/reviewUpload"
        // Main thread only. App activities and WorkManager use the same process.
        val visibleActivities = mutableSetOf<MainActivity>()
    }
}
