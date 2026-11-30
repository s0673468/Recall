package com.german.health_anki_flutter

import android.content.Context
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal object RecallReminderWrites {
    fun handle(context: Context, call: MethodCall, result: MethodChannel.Result) {
        val schedule = RecallReminderScheduler
        val write: () -> Unit = when (call.method) {
            "setOwner" -> {
                val ownerKey = RecallContracts.reminderOwnerKey(call.arguments)
                if (call.arguments != null && ownerKey == null) {
                    result.error("invalid_reminder_owner", null, null)
                    return
                }
                { schedule.setOwner(context, ownerKey) }
            }
            "invalidateCount" -> ({ schedule.invalidateCount(context) })
            "apply" -> {
                val settings = RecallContracts.reminderSettings(call.arguments)
                if (settings == null) {
                    result.error(
                        "invalid_reminder_settings",
                        "Expected a complete, bounded reminder request.",
                        null,
                    )
                    return
                }
                { schedule.apply(context, settings) }
            }
            "cancel" -> ({ schedule.cancel(context) })
            else -> {
                result.notImplemented()
                return
            }
        }
        schedule.worker.execute {
            try {
                write()
            } catch (_: Exception) {
                result.error("reminder_write_failed", null, null)
                return@execute
            }
            result.success(null)
        }
    }
}
