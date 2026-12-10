package com.german.health_anki_flutter

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import java.util.concurrent.Executor
import java.util.concurrent.Executors

internal object RecallReminderDeliveryEligibility {
    fun canAttemptDelivery(readiness: RecallNotificationReadiness): Boolean =
        readiness == RecallNotificationReadiness.READY

    fun canDeliver(wasActive: Boolean, recordCommitted: Boolean): Boolean =
        wasActive && recordCommitted
}

internal object RecallReminderScheduler : RecallReminderSchedule() {
    // Channel writes and alarm changes share one order, even across activities.
    val worker: Executor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "recall-reminder")
    }
}

internal data class RecallReminderCount(
    val ownerKey: String,
    val count: Int,
    val updatedAt: Long,
)

/// Writes require a live owner. A cold receiver may read a candidate, but
/// needs independent proof from the saved session before using its count.
internal open class RecallReminderSchedule {
    private var verifiedOwner: String? = null

    private companion object {
        private const val preferencesName = "recall_reminder"
        private const val activeKey = "active"
        private const val hourKey = "hour"
        private const val minuteKey = "minute"
        private const val ownerKey = "owner_key"
        private const val countOwnerKey = "count_owner_key"
        private const val dueCountKey = "due_count"
        private const val dueCountUpdatedAtKey = "due_count_updated_at_ms"
        private const val triggerAtKey = "trigger_at_ms"
        private const val suppressedDayKey = "suppressed_study_day_ms"
        private const val requestCode = 5103
        // A zero says nothing about cards that fell due later (Dart:
        // reminderZeroCountMaxAge). An older zero leaves the reminder generic.
        private const val zeroCountMaxAgeMs = 60L * 60 * 1000
    }

    fun setOwner(context: Context, signedInOwner: String?) {
        val prefs = preferences(context)
        if (signedInOwner != null && verifiedOwner == signedInOwner &&
            prefs.getString(ownerKey, null) == signedInOwner
        ) return
        verifiedOwner = null
        // Invalidation preserves the alarm and atomically clears both of the
        // durable count fields and the previous owner.
        val ownerSaved = prefs.edit().putString(ownerKey, signedInOwner).clearCount().commit()
        RecallReminderNotifications.dismiss(context)
        check(ownerSaved) { "Reminder owner was not saved" }
        verifiedOwner = signedInOwner
    }

    fun invalidateCount(context: Context) {
        check(preferences(context).edit().clearCount().commit()) {
            "Reminder count invalidation was not saved"
        }
    }

    fun apply(
        context: Context,
        settings: RecallReminderSettings,
        nowMillis: Long = System.currentTimeMillis(),
    ) {
        val prefs = preferences(context)
        val signedInOwner = prefs.getString(ownerKey, null)
        // An apply queued by a replaced session cannot affect the new session.
        if (settings.ownerKey != signedInOwner) return
        if (!settings.enabled) {
            cancel(context)
            return
        }
        val pendingTriggerAt = if (prefs.getBoolean(activeKey, false)) {
            prefs.getLong(triggerAtKey, 0L).takeIf { it > 0L }
        } else {
            null
        }
        val edit = prefs.edit()
            .putBoolean(activeKey, true)
            .putInt(hourKey, settings.hour)
            .putInt(minuteKey, settings.minute)
            .clearCount()
        if (settings.studiedToday) {
            edit.putLong(
                suppressedDayKey,
                maxOf(suppressedDay(context), RecallReminderTime.studyDay(nowMillis)),
            )
        }
        check(edit.commit()) { "Reminder eligibility was not saved" }
        if (settings.studiedToday) RecallReminderNotifications.dismiss(context)
        // The same PendingIntent replaces the existing alarm. If scheduling
        // fails, the prior count has already been cleared.
        schedule(context, settings.hour, settings.minute, nowMillis, pendingTriggerAt)
        val dueCount = settings.dueCount
        val updatedAt = settings.dueCountUpdatedAt
        if (signedInOwner != null && signedInOwner == verifiedOwner &&
            dueCount != null && updatedAt != null
        ) {
            val saved = prefs.edit()
                .putString(countOwnerKey, signedInOwner)
                .putInt(dueCountKey, dueCount)
                .putLong(dueCountUpdatedAtKey, updatedAt)
                .commit()
            if (!saved) {
                // A failed commit can still have changed SharedPreferences in
                // memory. The earlier durable edit already cleared this count.
                prefs.edit().clearCount().apply()
                error("Reminder count was not saved")
            }
        }
        if (!settings.studiedToday && currentDueCount(context, nowMillis) == 0) {
            RecallReminderNotifications.dismiss(context)
        }
    }

    fun cancel(context: Context) {
        val prefs = preferences(context)
        val owner = prefs.getString(ownerKey, null)
        val day = suppressedDay(context)
        // Keep the signed-in owner and the anonymous daily suppression marker.
        // Settings changes can cancel an alarm without releasing the session.
        check(prefs.edit().clear().putString(ownerKey, owner)
            .putLong(suppressedDayKey, day).commit()) { "Reminder cancellation was not saved" }
        RecallReminderNotifications.dismiss(context)
        cancelAlarm(context)
    }

    private fun SharedPreferences.Editor.clearCount() =
        remove(countOwnerKey).remove(dueCountKey).remove(dueCountUpdatedAtKey)

    fun restore(context: Context, nowMillis: Long = System.currentTimeMillis()) {
        val prefs = preferences(context)
        if (!prefs.getBoolean(activeKey, false)) return
        schedule(
            context,
            prefs.getInt(hourKey, 19).coerceIn(0, 23),
            prefs.getInt(minuteKey, 0).coerceIn(0, 59),
            nowMillis,
        )
    }

    fun canConsume(context: Context, nowMillis: Long): Boolean {
        val prefs = preferences(context)
        val triggerAt = prefs.getLong(triggerAtKey, 0L)
        val day = RecallReminderTime.studyDay(nowMillis)
        return prefs.getBoolean(activeKey, false) && triggerAt in 1..nowMillis &&
            RecallReminderTime.studyDay(triggerAt) == day && suppressedDay(context) < day
    }

    fun consume(
        context: Context,
        nowMillis: Long = System.currentTimeMillis(),
        verifiedCount: Int? = null,
    ): Boolean {
        if (!canConsume(context, nowMillis) || verifiedCount == 0) return false
        // Record the day BEFORE posting. Keep recurrence armed without Dart.
        val day = RecallReminderTime.studyDay(nowMillis)
        val recordCommitted = preferences(context).edit().putLong(suppressedDayKey, day).commit()
        return RecallReminderDeliveryEligibility.canDeliver(true, recordCommitted)
    }

    internal fun currentDueCount(context: Context, nowMillis: Long): Int? =
        countCandidate(context, nowMillis)?.count

    internal fun countCandidate(
        context: Context,
        nowMillis: Long,
        allowSavedOwner: Boolean = false,
    ): RecallReminderCount? {
        val prefs = preferences(context)
        if (!prefs.getBoolean(activeKey, false)) return null
        val signedInOwner = prefs.getString(ownerKey, null) ?: return null
        if ((!allowSavedOwner && verifiedOwner != signedInOwner) ||
            prefs.getString(countOwnerKey, null) != signedInOwner
        ) return null
        val dueCount = prefs.getInt(dueCountKey, -1)
        val updatedAt = prefs.getLong(dueCountUpdatedAtKey, 0L)
        if (dueCount < 0 || updatedAt !in 1..nowMillis ||
            RecallWidgetFreshness.isStale(true, updatedAt, nowMillis) ||
            RecallReminderTime.studyDay(updatedAt) != RecallReminderTime.studyDay(nowMillis) ||
            (dueCount == 0 && nowMillis - updatedAt > zeroCountMaxAgeMs)
        ) return null
        return RecallReminderCount(signedInOwner, dueCount, updatedAt)
    }

    private fun suppressedDay(context: Context): Long =
        preferences(context).getLong(suppressedDayKey, Long.MIN_VALUE)

    private fun schedule(
        context: Context,
        hour: Int,
        minute: Int,
        nowMillis: Long,
        pendingTriggerAtMillis: Long? = null,
    ) {
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val triggerAt = RecallReminderTime.nextTriggerAtMillis(
            hour = hour,
            minute = minute,
            nowMillis = nowMillis,
            pendingTriggerAtMillis = pendingTriggerAtMillis,
            suppressedThroughStudyDay = suppressedDay(context),
        )
        check(preferences(context).edit().putLong(triggerAtKey, triggerAt).commit()) {
            "Reminder time was not saved"
        }
        // Inexact by design: no exact-alarm permission/access is needed.
        manager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent(context))
    }

    private fun cancelAlarm(context: Context) {
        val manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        manager.cancel(pendingIntent(context))
    }

    private fun pendingIntent(context: Context): PendingIntent = PendingIntent.getBroadcast(
        context,
        requestCode,
        Intent(context, RecallReminderReceiver::class.java),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun preferences(context: Context) =
        context.getSharedPreferences(preferencesName, Context.MODE_PRIVATE)
}
