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
import io.flutter.plugin.common.MethodChannel

class RecallReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val now = System.currentTimeMillis()
        val readiness = RecallReminderNotifications.readiness(context)
        val schedule = RecallReminderScheduler
        val candidate = schedule.countCandidate(context, now)
        val channel = deliveryChannel
        if (channel == null || candidate == null ||
            !RecallReminderDeliveryEligibility.canAttemptDelivery(readiness) ||
            !schedule.canConsume(context, now)
        ) {
            deliver(context, now, readiness) { postNotification(context, it) }
            return
        }

        // An outgoing clear can fail while Dart continues into a new account
        // or changes the queue. Require fresh proof from that engine at delivery.
        val pending = goAsync()
        val handler = Handler(Looper.getMainLooper())
        var finished = false
        lateinit var timeout: Runnable
        fun finish(approved: Boolean) {
            if (finished) return
            finished = true
            handler.removeCallbacks(timeout)
            try {
                val receivedAt = System.currentTimeMillis()
                val verifiedCount = candidate.count.takeIf {
                    approved && deliveryChannel === channel &&
                        schedule.countCandidate(context, receivedAt) == candidate
                }
                deliver(context, receivedAt, readiness, verifiedCount = verifiedCount) {
                    postNotification(context, it)
                }
            } finally {
                pending.finish()
            }
        }
        timeout = Runnable { finish(false) }
        handler.postDelayed(timeout, deliveryProofTimeoutMillis)
        try {
            channel.invokeMethod("verifyDelivery", mapOf(
                "ownerKey" to candidate.ownerKey,
                "dueCount" to candidate.count,
                "dueCountUpdatedAt" to candidate.updatedAt,
            ), object : MethodChannel.Result {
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
        // and blocked permission/channel settings. No Flutter engine is needed.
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
        var deliveryChannel: MethodChannel? = null
            private set

        fun attachDeliveryChannel(channel: MethodChannel) {
            deliveryChannel = channel
        }

        fun detachDeliveryChannel(channel: MethodChannel) {
            if (deliveryChannel === channel) deliveryChannel = null
        }
    }
}

class RecallReminderRestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        RecallReminderScheduler.restore(context)
    }
}
