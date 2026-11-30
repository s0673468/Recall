package com.german.health_anki_flutter

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executor

class RecallReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        receive(context, RecallReminderNotifications.readiness(context)) {
            postNotification(context, it)
        }
    }

    internal fun receive(
        context: Context,
        readiness: RecallNotificationReadiness,
        clock: () -> Long = System::currentTimeMillis,
        beginAsync: () -> (() -> Unit) = { goAsync()::finish },
        verifySaved: (Context, RecallReminderCount, (Boolean) -> Unit) -> (() -> Unit) =
            RecallReminderProof::start,
        worker: Executor = RecallReminderScheduler.worker,
        post: (Int?) -> Unit,
    ) {
        val schedule = RecallReminderScheduler
        val channelGeneration = deliveryChannelGeneration
        val allowSavedOwner = deliveryChannel == null
        val endBroadcast = beginAsync()
        val handler = Handler(Looper.getMainLooper())

        fun deliverAndFinish(candidate: RecallReminderCount? = null, deadline: Long = 0) {
            try {
                val now = clock()
                val verifiedCount = candidate?.count?.takeIf {
                    SystemClock.uptimeMillis() < deadline &&
                        deliveryChannelGeneration == channelGeneration &&
                        schedule.countCandidate(context, now, allowSavedOwner) == candidate
                }
                deliver(context, now, readiness, verifiedCount = verifiedCount, post = post)
            } catch (_: RuntimeException) {
                // A failed storage read or write cannot prove alarm eligibility.
            } finally {
                endBroadcast()
            }
        }

        worker.execute {
            val candidate = try {
                val now = clock()
                if (RecallReminderDeliveryEligibility.canAttemptDelivery(readiness) &&
                    schedule.canConsume(context, now)
                ) {
                    schedule.countCandidate(context, now, allowSavedOwner)
                } else {
                    null
                }
            } catch (_: RuntimeException) {
                // A failed storage read or write cannot prove alarm eligibility.
                endBroadcast()
                return@execute
            }
            if (candidate == null) {
                deliverAndFinish()
                return@execute
            }
            // Only the Flutter proof request needs the Android main thread.
            handler.post {
                if (deliveryChannelGeneration != channelGeneration) {
                    worker.execute { deliverAndFinish() }
                    return@post
                }
                verify(context, deliveryChannel, candidate, verifySaved) { approved, deadline ->
                    worker.execute { deliverAndFinish(candidate.takeIf { approved }, deadline) }
                }
            }
        }
    }

    private fun verify(
        context: Context,
        channel: MethodChannel?,
        candidate: RecallReminderCount,
        verifySaved: (Context, RecallReminderCount, (Boolean) -> Unit) -> (() -> Unit),
        complete: (Boolean, Long) -> Unit,
    ) {
        // An outgoing clear can fail while Dart changes accounts or the queue.
        // The alarm may only use count data after an independent verification.
        val handler = Handler(Looper.getMainLooper())
        val budget = if (channel == null) savedProofTimeoutMillis else deliveryProofTimeoutMillis
        val deadline = SystemClock.uptimeMillis() + budget
        var finished = false
        var stopProof: (() -> Unit)? = null
        lateinit var timeout: Runnable
        fun finish(approved: Boolean) {
            if (finished) return
            finished = true
            handler.removeCallbacks(timeout)
            try {
                stopProof?.invoke()
            } finally {
                complete(approved, deadline)
            }
        }
        timeout = Runnable { finish(false) }
        handler.postAtTime(timeout, deadline)
        try {
            if (channel == null) {
                val stop = verifySaved(context.applicationContext, candidate, ::finish)
                if (finished) stop() else stopProof = stop
                return
            }
            channel.invokeMethod("verifyDelivery", candidate.arguments(), object : MethodChannel.Result {
                override fun success(result: Any?) = finish(result == true)
                override fun error(code: String, message: String?, details: Any?) = finish(false)
                override fun notImplemented() = finish(false)
            })
        } catch (_: RuntimeException) {
            finish(false)
        }
    }

    internal fun onReceiveAt(context: Context, nowMillis: Long) {
        deliver(context, nowMillis, RecallReminderNotifications.readiness(context)) {
            postNotification(context, it)
        }
    }

    internal fun deliver(
        context: Context,
        nowMillis: Long,
        readiness: RecallNotificationReadiness,
        schedule: RecallReminderSchedule = RecallReminderScheduler,
        verifiedCount: Int? = null,
        post: (Int?) -> Unit,
    ) {
        val deliver = RecallReminderDeliveryEligibility.canAttemptDelivery(readiness) &&
            schedule.consume(context, nowMillis, verifiedCount)
        // Every one-shot attempt arms the next slot, including ignored nudges
        // and blocked permission/channel settings, independent of count proof.
        schedule.restore(context, nowMillis)
        if (!deliver) return
        try {
            post(verifiedCount)
        } catch (_: SecurityException) {
            // Permission can be revoked between the readiness check and notify.
            // Tomorrow is already armed; never crash or retry twice today.
        }
    }

    private fun postNotification(context: Context, verifiedCount: Int?) {
        val manager = RecallReminderNotifications.ensureChannel(context)
        val openStudy = Intent(Intent.ACTION_VIEW, Uri.parse(RecallContracts.studyUri), context, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val contentIntent = PendingIntent.getActivity(
            context,
            notificationRequestCode,
            openStudy,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, RecallReminderNotifications.channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val notification = builder
            .setSmallIcon(R.drawable.ic_study)
            .setContentTitle(context.getString(R.string.reminder_title))
            .setContentText(RecallReminderNotifications.body(context, verifiedCount))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(contentIntent)
            .setAutoCancel(true)
            .setCategory(Notification.CATEGORY_REMINDER)
            .build()
        manager.notify(RecallReminderNotifications.notificationId, notification)
    }

    internal companion object {
        private const val notificationRequestCode = 5105
        private const val deliveryProofTimeoutMillis = 500L
        private const val savedProofTimeoutMillis = 3_000L
        var deliveryChannel: MethodChannel? = null
            private set
        @Volatile private var deliveryChannelGeneration = 0L

        fun attachDeliveryChannel(channel: MethodChannel) {
            deliveryChannel = channel
            deliveryChannelGeneration++
        }

        fun detachDeliveryChannel(channel: MethodChannel) {
            if (deliveryChannel === channel) {
                deliveryChannel = null
                deliveryChannelGeneration++
            }
        }
    }
}

class RecallReminderRestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val pending = goAsync()
        RecallReminderScheduler.worker.execute {
            try {
                RecallReminderScheduler.restore(context)
            } catch (_: RuntimeException) {
                // A failed write leaves the next foreground reconciliation to re-arm.
            } finally {
                pending.finish()
            }
        }
    }
}
