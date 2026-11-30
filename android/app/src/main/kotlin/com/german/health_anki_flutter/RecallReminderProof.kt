package com.german.health_anki_flutter

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel

internal fun RecallReminderCount.arguments() = mapOf(
    "ownerKey" to ownerKey,
    "dueCount" to count,
    "dueCountUpdatedAt" to updatedAt,
)

/** A short-lived engine that only reads session and review data. */
internal object RecallReminderProof {
    private const val channelName = "com.german.ankiReview/reminderProof"

    fun start(context: Context, candidate: RecallReminderCount, complete: (Boolean) -> Unit): () -> Unit {
        val loader = FlutterInjector.instance().flutterLoader()
        val engine = FlutterEngine(context, null, false)
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, channelName)
        fun stop() {
            channel.setMethodCallHandler(null)
            // This engine only reads. Detach even on a timeout so a stalled
            // verification cannot hold the shared storage lock.
            Handler(Looper.getMainLooper()).post { engine.destroy() }
        }
        try {
            engine.plugins.add(com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin())
            engine.plugins.add(io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin())
            engine.plugins.add(ReviewEngineLocks(headless = true))
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "candidate" -> result.success(candidate.arguments())
                    "complete" -> {
                        result.success(null)
                        complete(call.arguments == true)
                    }
                    else -> result.notImplemented()
                }
            }
            engine.dartExecutor.executeDartEntrypoint(
                DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "recallReminderProofMain"),
            )
        } catch (error: RuntimeException) {
            stop()
            throw error
        }
        return ::stop
    }
}
