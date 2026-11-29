package com.german.health_anki_flutter

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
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
                    grantDrainWaiter()
                    val token = if (closing) null else drainLeases.acquire(this)
                    if (token != null) {
                        result.success(token)
                    } else if (!closing && !headless && drainLeases.owner?.headless == true) {
                        drainWaiters.addLast(this to result)
                        scheduleDrainExpiry()
                    } else {
                        result.success(null)
                    }
                }
                "renewDrain" -> {
                    val token = (call.arguments as? Number)?.toLong()
                    result.success(!closing && token != null && drainLeases.renew(this, token))
                    if (drainWaiters.isNotEmpty()) grantDrainWaiter()
                }
                "releaseDrain" -> {
                    val token = (call.arguments as? Number)?.toLong()
                    if (token != null) drainLeases.release(this, token)
                    grantDrainWaiter()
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
        drainLeases.detach(this)
        grantDrainWaiter()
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
        scheduleDrainExpiry()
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

    companion object {
        fun hasReviewProducer() = producerOwners.isNotEmpty()

        private val producerOwners = mutableSetOf<ReviewEngineLocks>()
        private var outboxOwner: ReviewEngineLocks? = null
        private val outboxWaiters = ArrayDeque<Pair<ReviewEngineLocks, MethodChannel.Result>>()
        private val drainWaiters = ArrayDeque<Pair<ReviewEngineLocks, MethodChannel.Result>>()
        private val drainLeases = ReviewDrainLeases<ReviewEngineLocks>(SystemClock::elapsedRealtime)
        private val mainHandler = Handler(Looper.getMainLooper())
        private val drainExpiry = Runnable { grantDrainWaiter() }

        private fun grantDrainWaiter() {
            if (drainLeases.owner == null) {
                val next = drainWaiters.removeFirstOrNull()
                if (next != null) next.second.success(drainLeases.acquire(next.first))
            }
            scheduleDrainExpiry()
        }

        private fun scheduleDrainExpiry() {
            mainHandler.removeCallbacks(drainExpiry)
            if (drainWaiters.isNotEmpty()) {
                mainHandler.postDelayed(drainExpiry, drainLeases.remainingMillis)
            }
        }
    }
}

/** Monotonic expiry is a fallback for a stalled engine. A token fences late
 * renewal or release, including a new acquisition by the same engine. */
internal class ReviewDrainLeases<Owner : Any>(
    private val elapsedMillis: () -> Long,
    private val lifetimeMillis: Long = 120_000,
) {
    private data class Lease<Owner>(val owner: Owner, val token: Long, val expiresAt: Long)

    private var lease: Lease<Owner>? = null
    private var nextToken = 0L

    private fun active(): Lease<Owner>? {
        val current = lease ?: return null
        if (elapsedMillis() < current.expiresAt) return current
        lease = null
        return null
    }

    val owner: Owner? get() = active()?.owner

    val remainingMillis: Long
        get() = active()?.let { (it.expiresAt - elapsedMillis()).coerceAtLeast(0) } ?: 0L

    fun acquire(owner: Owner): Long? {
        if (active() != null) return null
        val token = ++nextToken
        lease = Lease(owner, token, elapsedMillis() + lifetimeMillis)
        return token
    }

    fun renew(owner: Owner, token: Long): Boolean {
        val current = active() ?: return false
        if (current.owner !== owner || current.token != token) return false
        lease = current.copy(expiresAt = elapsedMillis() + lifetimeMillis)
        return true
    }

    fun release(owner: Owner, token: Long) {
        val current = active() ?: return
        if (current.owner === owner && current.token == token) lease = null
    }

    fun detach(owner: Owner) {
        if (active()?.owner === owner) lease = null
    }
}
