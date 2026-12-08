package com.german.health_anki_flutter

import android.app.AlarmManager
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.time.Instant
import java.time.ZoneId
import java.util.Calendar
import java.util.TimeZone
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.random.Random
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowAlarmManager

/** Synthetic clock, Android preferences and alarms. No account, device or backend. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], manifest = Config.NONE)
class RecallReminderReconciliationTest {
    private lateinit var context: Context
    private lateinit var manager: AlarmManager
    private lateinit var originalZone: TimeZone
    private var nowMillis = 0L
    private val brt = TimeZone.getTimeZone("America/Sao_Paulo")
    private val owner = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private val settings = RecallReminderSettings(true, 19, 0, 3, false, ownerKey = owner)

    @Before
    fun setUp() {
        originalZone = TimeZone.getDefault()
        TimeZone.setDefault(brt)
        context = RuntimeEnvironment.getApplication()
        context.getSharedPreferences("recall_reminder", Context.MODE_PRIVATE).edit().clear().commit()
        RecallReminderScheduler.setOwner(context, owner)
        manager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        nowMillis = at(18, 0)
        ShadowAlarmManager.setCanScheduleExactAlarms(false)
    }

    @After
    fun tearDown() {
        RecallReminderScheduler.cancel(context)
        TimeZone.setDefault(originalZone)
    }

    @Test
    fun countRefreshDoesNotSkipAnInexactAlarmAwaitingDelivery() {
        apply(settings)
        assertEquals(at(19, 0), nextAlarm())

        // Inexact delivery can be delayed. A foreground/count reconciliation
        // after the requested time must keep today's still-pending reminder.
        nowMillis = at(19, 10)
        apply(settings.copy(dueCount = 4))

        assertEquals(at(19, 0), nextAlarm())
        assertEquals(1, shadowOf(manager).scheduledAlarms.size)
    }

    @Test
    fun changingTimeReplacesThePendingSlot() {
        apply(settings)
        nowMillis = at(19, 10)
        apply(settings.copy(hour = 20))

        assertEquals(at(20, 0), nextAlarm())
        assertEquals(1, shadowOf(manager).scheduledAlarms.size)
    }

    @Test
    fun consumedEligibilityDoesNotResurrectAnOverdueSlot() {
        apply(settings)
        assertEquals(true, RecallReminderScheduler.consume(context, at(19, 0)))
        assertFalse(RecallReminderScheduler.consume(context, at(19, 0)))
        nowMillis = at(19, 10)
        apply(settings)

        assertEquals(at(19, 0, day = 24), nextAlarm())
    }

    @Test
    fun aStalledClearOrCancelLeavesMainResponsiveAndPreservesWriteOrder() {
        val replacement = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        val prefs = context.getSharedPreferences("recall_reminder", Context.MODE_PRIVATE)
        val main = Looper.getMainLooper()
        nowMillis = at(0, 0, day = 24) - 1
        assertTrue(SystemClock.setCurrentTimeMillis(nowMillis))
        for ((method, args) in listOf("setOwner" to null, "cancel" to null)) {
            RecallReminderScheduler.setOwner(context, owner)
            apply(settings.copy(dueCount = 12, dueCountUpdatedAt = nowMillis))
            val writeEntered = CountDownLatch(1)
            val releaseWrite = CountDownLatch(1)
            val stallFirstCommit = AtomicBoolean(true)
            val wrapped = object : ContextWrapper(context) {
                override fun getSharedPreferences(name: String, mode: Int): SharedPreferences =
                    object : SharedPreferences by prefs {
                        override fun edit(): SharedPreferences.Editor {
                            val editor = prefs.edit()
                            return object : SharedPreferences.Editor by editor {
                                override fun putString(key: String?, value: String?): SharedPreferences.Editor {
                                    editor.putString(key, value)
                                    return this
                                }

                                override fun putLong(key: String?, value: Long): SharedPreferences.Editor {
                                    editor.putLong(key, value)
                                    return this
                                }

                                override fun remove(key: String?): SharedPreferences.Editor {
                                    editor.remove(key)
                                    return this
                                }

                                override fun clear(): SharedPreferences.Editor {
                                    editor.clear()
                                    return this
                                }

                                override fun commit(): Boolean {
                                    if (stallFirstCommit.getAndSet(false)) {
                                        assertFalse("Storage commit ran on Android's main thread", Looper.myLooper() == main)
                                        writeEntered.countDown()
                                        // The test releases the write in finally, even if an assertion fails.
                                        releaseWrite.await()
                                    }
                                    return editor.commit()
                                }
                            }
                        }
                    }
            }
            val blocked = reminderCall(wrapped, method, args)
            try {
                assertTrue(writeEntered.await(5, SECONDS))
                val nextOwner = reminderCall(context, "setOwner", replacement)
                val applyNew = reminderCall(context, "apply", mapOf(
                    "enabled" to true,
                    "hour" to 19,
                    "minute" to 0,
                    "dueCount" to 7,
                    "studiedToday" to false,
                    "dueCountUpdatedAt" to nowMillis,
                    "ownerKey" to replacement,
                ))
                var mainResponded = false
                Handler(main).post { mainResponded = true }
                shadowOf(main).idle()
                assertTrue(mainResponded)
                assertFalse(blocked.isDone)
                assertFalse(nextOwner.isDone)
                assertFalse(applyNew.isDone)
                releaseWrite.countDown()
                blocked.get(5, SECONDS)
                nextOwner.get(5, SECONDS)
                applyNew.get(5, SECONDS)
                assertEquals(replacement, prefs.getString("count_owner_key", null))
                assertEquals(7, prefs.getInt("due_count", -1))
                assertTrue(prefs.getBoolean("active", false))
            } finally {
                releaseWrite.countDown()
            }
        }
    }

    @Test
    fun alarmAfterActivityClosesUsesOnlyTheReverifiedSavedCount() {
        for ((count, approved) in listOf(12 to true, 0 to true, 12 to false, 0 to false)) {
            resetReminder()
            RecallReminderScheduler.setOwner(context, owner)
            apply(settings.copy(dueCount = count, dueCountUpdatedAt = nowMillis))
            assertEquals(
                RecallReminderCount(owner, count, nowMillis),
                RecallReminderSchedule().countCandidate(context, at(19, 0), allowSavedOwner = true),
            )
            var stopped = false
            var broadcastFinished = false
            var actual: String? = null
            RecallReminderReceiver().receive(
                context,
                RecallNotificationReadiness.READY,
                clock = { at(19, 0) },
                beginAsync = { { broadcastFinished = true } },
                verifySaved = { _, candidate, reply ->
                    assertEquals(RecallReminderCount(owner, count, nowMillis), candidate)
                    val stop = { stopped = true }
                    reply(approved)
                    stop
                },
                worker = Executor { it.run() },
            ) { actual = notificationText(it) }
            shadowOf(Looper.getMainLooper()).idle()
            val expected = when {
                !approved -> generic
                count == 0 -> null
                else -> "12 cards due"
            }
            assertEquals(expected, actual)
            assertEquals(true, broadcastFinished)
            assertEquals(true, stopped)
            assertEquals(at(19, 0, day = 24), nextAlarm())
        }
    }

    private fun reminderCall(context: Context, method: String, args: Any?): CompletableFuture<Unit> {
        val reply = CompletableFuture<Unit>()
        RecallReminderWrites.handle(context, MethodCall(method, args), object : MethodChannel.Result {
            override fun success(result: Any?) { reply.complete(Unit) }
            override fun error(code: String, message: String?, details: Any?) {
                reply.completeExceptionally(IllegalStateException(code))
            }
            override fun notImplemented() { reply.completeExceptionally(AssertionError(method)) }
        })
        return reply
    }

    @Test
    fun restoreAfterRebootOrUpdateKeepsOneAlarmAtLocalTime() {
        apply(settings)
        val pending = requireNotNull(shadowOf(manager).peekNextScheduledAlarm())
        manager.cancel(requireNotNull(pending.operation))
        RecallReminderScheduler.restore(context, nowMillis)
        RecallReminderScheduler.restore(context, nowMillis)

        assertEquals(at(19, 0), nextAlarm())
        assertEquals(1, shadowOf(manager).scheduledAlarms.size)
    }

    @Test
    fun timezoneRestoreRecalculatesTheWallTime() {
        apply(settings)
        val newZone = TimeZone.getTimeZone("America/Manaus")
        TimeZone.setDefault(newZone)
        RecallReminderScheduler.restore(context, nowMillis)

        assertEquals(at(19, 0, zone = newZone), nextAlarm())
        assertEquals(1, shadowOf(manager).scheduledAlarms.size)
    }

    @Test
    fun aPreviousDaysPendingTargetCannotFireToday() {
        apply(settings)
        nowMillis = at(10, 0, day = 24)
        apply(settings)

        assertEquals(at(19, 0, day = 24), nextAlarm())
    }

    @Test
    fun newlyEnabledAfterTheChosenTimeSchedulesTomorrow() {
        nowMillis = at(19, 10)
        apply(settings)

        assertEquals(at(19, 0, day = 24), nextAlarm())
    }

    @Test
    fun notificationReadsTheLatestCountAndNeverPrintsAnUnknownOrStaleCount() {
        val random = Random(53)
        val delivery = at(19, 0)
        for (dueCount in listOf(1, 12) + List(32) { random.nextInt(2, 20_001) }) {
            apply(settings.copy(dueCount = dueCount, dueCountUpdatedAt = nowMillis))
            assertEquals(dueCount, RecallReminderScheduler.currentDueCount(context, delivery))
            val unit = if (dueCount == 1) "card" else "cards"
            assertEquals("$dueCount $unit due", textAt(delivery))
            assertEquals(generic, textAt(at(19, 0, day = 24)))
        }

        for (unknown in listOf(
            settings.copy(dueCount = null),
            settings.copy(dueCountUpdatedAt = null),
            settings.copy(dueCountUpdatedAt = at(20, 0)),
        )) {
            apply(unknown)
            assertEquals(generic, textAt(delivery))
        }

        apply(settings.copy(dueCount = 12, dueCountUpdatedAt = nowMillis))
        println("Reminder sample: ${textAt(delivery)}")
        RecallReminderScheduler.cancel(context)
        assertEquals(generic, textAt(delivery))
    }

    @Test
    fun failedNewOwnerSetupCannotDeliverThePreviousOwnersCountOrSuppressWithZero() {
        for (previousCount in listOf(0, 12)) {
            for (failScheduling in listOf(false, true)) {
                resetReminder()
                RecallReminderScheduler.setOwner(context, owner)
                val a = settings.copy(dueCount = previousCount, dueCountUpdatedAt = nowMillis)
                apply(a)
                assertEquals(previousCount, RecallReminderScheduler.currentDueCount(context, nowMillis))

                val b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
                RecallReminderScheduler.setOwner(context, b)
                if (failScheduling) {
                    val brokenContext = object : ContextWrapper(context) {
                        override fun getSystemService(name: String): Any? {
                            check(name != Context.ALARM_SERVICE) { "synthetic alarm failure" }
                            return super.getSystemService(name)
                        }
                    }
                    assertThrows(IllegalStateException::class.java) {
                        RecallReminderScheduler.apply(
                            brokenContext, a.copy(ownerKey = b, dueCount = 7), nowMillis,
                        )
                    }
                }
                // If B's preferences fail, there is no B apply. A queued A
                // apply must leave the pending alarm generic in either case.
                apply(a)
                val body = deliveredText(at(19, 0))
                assertEquals(generic, body)
                println("Reminder sample after owner switch: $body")
            }
        }
    }

    @Test
    fun missingLiveProofUsesGenericCopyEvenIfTheNativeClearNeverArrived() {
        for (oldCount in listOf(0, 12)) {
            resetReminder()
            RecallReminderScheduler.setOwner(context, owner)
            apply(settings.copy(dueCount = oldCount, dueCountUpdatedAt = nowMillis))
            val delivery = at(19, 0)
            assertEquals(oldCount, RecallReminderScheduler.currentDueCount(context, delivery))
            val text = deliveredText(delivery, verifiedCount = null)
            assertEquals(generic, text)
            assertEquals(at(19, 0, day = 24), nextAlarm())
            println("Reminder sample without current owner proof: $text")
        }
    }

    @Test
    fun countOwnerMustMatchTheCurrentOwnerEvenIfAnOldRecordStillExists() {
        val prefs = context.getSharedPreferences("recall_reminder", Context.MODE_PRIVATE)
        apply(settings.copy(dueCount = 12, dueCountUpdatedAt = nowMillis))
        assertEquals("12 cards due", textAt(nowMillis))
        prefs.edit().putString("owner_key", "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").commit()
        assertEquals(generic, textAt(nowMillis))
        prefs.edit().remove("owner_key").commit()
        assertEquals(generic, textAt(nowMillis))
    }

    @Test
    fun generatedSessionsOnlyDeliverTheCurrentFreshSnapshot() {
        val random = Random(711)
        val zone = ZoneId.of("America/Sao_Paulo")
        repeat(6) { sequence ->
            resetReminder()
            var now = nowMillis
            var signedIn: String? = null
            var armed = false
            var snapshot: Pair<Int, Long>? = null
            var previous: RecallReminderSettings? = null
            repeat(36) { step ->
                when (random.nextInt(7)) {
                    0, 1 -> {
                        signedIn = (sequence * 36 + step).toString(16).padStart(32, '0')
                        RecallReminderScheduler.setOwner(context, signedIn)
                        snapshot = null
                        // A failed preference setup leaves any pending alarm generic.
                        if (random.nextBoolean()) {
                            RecallReminderScheduler.apply(context, settings.copy(
                                ownerKey = signedIn, dueCount = null,
                            ), now)
                            armed = true
                        }
                    }
                    2 -> {
                        signedIn = null
                        RecallReminderScheduler.setOwner(context, null)
                        RecallReminderScheduler.cancel(context)
                        armed = false
                        snapshot = null
                    }
                    3, 4 -> if (signedIn != null && armed) {
                        val old = snapshot
                        snapshot = if (old != null && random.nextBoolean()) {
                            // Ratings adjust the locally known count without
                            // claiming that the full snapshot was fetched again.
                            (old.first - 1).coerceAtLeast(0) to old.second
                        } else {
                            random.nextInt(13) to now
                        }
                        val (count, fetchedAt) = requireNotNull(snapshot)
                        val current = settings.copy(
                            ownerKey = signedIn, dueCount = count, dueCountUpdatedAt = fetchedAt,
                        )
                        RecallReminderScheduler.apply(context, current, now)
                        previous = current
                    }
                    5 -> previous?.takeIf { it.ownerKey != signedIn }?.let {
                        RecallReminderScheduler.apply(context, it, now)
                    }
                    else -> if (armed) {
                        val target = nextAlarm()
                        now = target + random.nextInt(45) * 60_000L
                        val sameDay = { timestamp: Long ->
                            Instant.ofEpochMilli(timestamp).atZone(zone).toLocalDate() ==
                                Instant.ofEpochMilli(now).atZone(zone).toLocalDate()
                        }
                        val due = snapshot?.takeIf {
                            signedIn != null && now - it.second in 0 until 12 * 3_600_000L &&
                                sameDay(it.second)
                        }?.first
                        val expected = when {
                            !sameDay(target) || due == 0 -> null
                            due == null -> generic
                            due == 1 -> "1 card due"
                            else -> "$due cards due"
                        }
                        assertEquals("sequence $sequence, step $step", expected, deliveredText(now))
                    }
                }
            }
        }
    }

    @Test
    fun alarmAtEveryTransitionBoundaryWithOrWithoutAColdProcess() {
        val random = Random(1044)
        val replacement = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        for (operation in listOf("sign-in", "switch", "sign-out", "sync", "rating")) {
            for (boundary in 0..4) {
                for (restart in -1..boundary) {
                    resetReminder()
                    val changesOwner = operation in listOf("sign-in", "switch", "sign-out")
                    val oldOwner = if (operation == "sign-in") null else owner
                    val newOwner = when (operation) {
                        "sign-out" -> null
                        "sign-in", "switch" -> replacement
                        else -> owner
                    }
                    val oldCount = if (operation == "sync") 0 else random.nextInt(3, 40)
                    val newCount = if (operation == "rating") 0 else random.nextInt(40, 80)
                    var schedule = RecallReminderSchedule()
                    schedule.setOwner(context, oldOwner)
                    schedule.apply(context, settings.copy(
                        ownerKey = oldOwner, dueCount = oldCount, dueCountUpdatedAt = nowMillis,
                    ), nowMillis)
                    var currentOwner = oldOwner
                    var currentCount = oldCount
                    var hasProof = oldOwner != null
                    var storedCount = hasProof
                    for (step in 0..boundary) {
                        when (step) {
                            1 -> {
                                if (changesOwner) {
                                    schedule.setOwner(context, null)
                                    hasProof = false
                                } else {
                                    schedule.invalidateCount(context)
                                }
                                storedCount = false
                            }
                            2 -> {
                                currentOwner = newOwner
                                currentCount = newCount
                            }
                            3 -> if (changesOwner && currentOwner != null) {
                                schedule.setOwner(context, currentOwner)
                                hasProof = true
                            }
                            4 -> if (currentOwner != null) {
                                schedule.apply(context, settings.copy(
                                    ownerKey = currentOwner,
                                    dueCount = currentCount,
                                    dueCountUpdatedAt = nowMillis,
                                ), nowMillis)
                                storedCount = hasProof
                            }
                        }
                        if (step == restart) {
                            // A new scheduler is the receiver in a new process.
                            // The actual SharedPreferences and alarm are retained.
                            schedule = RecallReminderSchedule()
                            hasProof = false
                        }
                    }
                    val expected = when {
                        !hasProof || !storedCount -> generic
                        currentCount == 0 -> null
                        else -> "$currentCount cards due"
                    }
                    assertEquals("$operation boundary=$boundary restart=$restart",
                        expected, deliveredText(at(19, 0), schedule))
                    assertEquals(at(19, 0, day = 24), nextAlarm())
                    assertEquals(1, shadowOf(manager).scheduledAlarms.size)
                }
            }
        }
    }

    private val generic = "A short review now keeps tomorrow’s queue lighter."

    private fun resetReminder() {
        RecallReminderScheduler.cancel(context)
        context.getSharedPreferences("recall_reminder", Context.MODE_PRIVATE).edit().clear().commit()
    }

    private fun textAt(now: Long, schedule: RecallReminderSchedule = RecallReminderScheduler): String =
        notificationText(schedule.currentDueCount(context, now))

    private fun notificationText(count: Int?): String =
        RecallReminderNotifications.body(
            count,
            generic = { generic },
            counted = { if (it == 1) "1 card due" else "$it cards due" },
        )

    private fun deliveredText(
        now: Long,
        schedule: RecallReminderSchedule = RecallReminderScheduler,
        verifiedCount: Int? = schedule.currentDueCount(context, now),
    ): String? {
        var text: String? = null
        RecallReminderReceiver().deliver(
            context, now, RecallNotificationReadiness.READY, schedule, verifiedCount,
        ) { count ->
            text = notificationText(count)
        }
        return text
    }

    private fun apply(value: RecallReminderSettings) =
        RecallReminderScheduler.apply(context, value, nowMillis)

    private fun nextAlarm(): Long =
        requireNotNull(shadowOf(manager).peekNextScheduledAlarm()).triggerAtTime

    private fun at(hour: Int, minute: Int, day: Int = 23, zone: TimeZone = brt): Long =
        Calendar.getInstance(zone).apply {
            set(2026, Calendar.OCTOBER, day, hour, minute, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
}
