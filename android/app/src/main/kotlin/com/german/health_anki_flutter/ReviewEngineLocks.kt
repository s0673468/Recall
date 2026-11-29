package com.german.health_anki_flutter

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/**
 * Both engines run in the app process. Flutter dispatches these calls and
 * plugin detach on the main thread, including when WorkManager stops a worker.
 * The storage queue and the replay lease are separate: replay may call storage
 * while ratings and Undo continue to use short, serialized storage operations.
 */
internal class ReviewEngineLocks(private val headless: Boolean = false) : FlutterPlugin {
    private lateinit var channel: MethodChannel
    private var closing = false
    private var closeEngine: (() -> Unit)? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(binding.binaryMessenger, "com.german.ankiReview/reviewLocks")
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "acquireOutbox" -> {
                    when {
                        closing -> result.error("engine_closing", null, null)
                        outboxOwner == null -> {
                            outboxOwner = this
                            result.success(null)
                        }
                        else -> outboxWaiters.addLast(this to result)
                    }
                }
                "releaseOutbox" -> {
                    result.success(null)
                    releaseOutbox()
                    finishClosingIfIdle()
                }
                "beginReviewProducer" -> {
                    producerOwners += this
                    result.success(null)
                }
                "endReviewProducer" -> {
                    producerOwners -= this
                    result.success(null)
                }
                "acquireDrain" -> {
                    when {
                        closing -> result.success(false)
                        drainOwner == null -> {
                            drainOwner = this
                            result.success(true)
                        }
                        !headless && drainOwner?.headless == true ->
                            drainWaiters.addLast(this to result)
                        else -> result.success(false)
                    }
                }
                "releaseDrain" -> {
                    releaseDrain()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        producerOwners -= this
        outboxWaiters.removeAll { it.first === this }
        drainWaiters.removeAll { it.first === this }
        releaseOutbox()
        releaseDrain()
    }

    /**
     * The SharedPreferences plugin dispatches writes on its own task queue.
     * Keep this engine and its lease alive until Dart acknowledges that queue
     * has finished, even when its Activity goes away or its worker is stopped.
     */
    fun closeWhenOutboxIdle(destroy: () -> Unit) {
        closing = true
        closeEngine = destroy
        outboxWaiters.removeAll { it.first === this }
        drainWaiters.removeAll { it.first === this }
        finishClosingIfIdle()
    }

    private fun finishClosingIfIdle() {
        val destroy = closeEngine ?: return
        if (outboxOwner === this) return
        closeEngine = null
        // Complete the current platform message before detaching its engine.
        Handler(Looper.getMainLooper()).post { destroy() }
    }

    private fun releaseOutbox() {
        if (outboxOwner !== this) return
        val next = outboxWaiters.removeFirstOrNull()
        outboxOwner = next?.first
        next?.second?.success(null)
    }

    private fun releaseDrain() {
        if (drainOwner !== this) return
        val next = drainWaiters.removeFirstOrNull()
        drainOwner = next?.first
        next?.second?.success(true)
    }

    companion object {
        fun hasReviewProducer() = producerOwners.isNotEmpty()

        private val producerOwners = mutableSetOf<ReviewEngineLocks>()
        private var outboxOwner: ReviewEngineLocks? = null
        private val outboxWaiters = ArrayDeque<Pair<ReviewEngineLocks, MethodChannel.Result>>()
        private val drainWaiters = ArrayDeque<Pair<ReviewEngineLocks, MethodChannel.Result>>()
        private var drainOwner: ReviewEngineLocks? = null
    }
}
