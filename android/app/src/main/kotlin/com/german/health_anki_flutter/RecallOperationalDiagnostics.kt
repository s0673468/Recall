package com.german.health_anki_flutter

import android.content.Context
import android.system.Os
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

object RecallOperationalDiagnostics {
    private const val reviewUploadOperation = "upload_pending_reviews"
    private const val maxEvents = 100
    private const val maxUploadCount = 1000
    private const val maxPayloadBytes = 64 * 1024
    private val requiredKeys = setOf(
        "schema",
        "timestamp",
        "level",
        "project",
        "component",
        "operation",
        "outcome",
        "cause_code",
        "retryable",
        "run_id",
    )
    private val optionalKeys = setOf("commit_sha", "exit_code", "duration_ms")
    private val components = setOf("framework", "background_sync", "foreground_sync", "auth")
    private val operations = setOf(
        "handle_framework_error",
        "handle_uncaught_error",
        "sync_pending",
        "observe_auth_state",
    )
    private val outcomes = setOf("started", "succeeded", "failed", "skipped")
    private val causes = setOf(
        "none",
        "flutter.framework_error",
        "flutter.uncaught_error",
        "sync.background_failed",
        "sync.foreground_failed",
        "auth.stream_error",
    )
    private val timestampPattern = Regex(
        "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(?:\\.\\d{1,6})?Z$",
    )
    private val runIdPattern = Regex("^[A-Za-z0-9_-]{1,64}$")
    private val commitPattern = Regex("^[0-9a-f]{7,64}$")

    fun isCanonical(payload: String): Boolean {
        if (payload.toByteArray(Charsets.UTF_8).size > maxPayloadBytes) return false
        return runCatching {
            val events = JSONArray(payload)
            events.length() <= maxEvents && (0 until events.length()).all { index ->
                validateEvent(events.optJSONObject(index))
            }
        }.getOrDefault(false)
    }

    @Synchronized
    fun write(context: Context, payload: String) {
        require(isCanonical(payload))
        val events = existing(context).filter {
            it.optString("operation") == reviewUploadOperation
        }
        writeEvents(context, events + jsonEvents(payload))
    }

    /** Append one result even when the UI isolate and its exporter are absent. */
    @Synchronized
    internal fun recordReviewUpload(context: Context, run: ReviewUploadRun) {
        writeEvents(context, existing(context) + reviewUploadEvent(run))
    }

    internal fun reviewUploadEvent(run: ReviewUploadRun): JSONObject {
        val timestamp = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).apply {
            timeZone = TimeZone.getTimeZone("UTC")
        }.format(Date())
        val failed = run.outcome == ReviewUploadOutcome.FAILED
        return JSONObject()
            .put("schema", "operational-event/v2")
            .put("timestamp", timestamp)
            .put("level", if (failed) "error" else "info")
            .put("project", "recall")
            .put("component", "background_sync")
            .put("operation", reviewUploadOperation)
            .put("outcome", run.outcome.wireValue)
            .put("count", run.count.coerceIn(0, maxUploadCount))
            .put("cause_code", if (failed) "sync.background_failed" else "none")
            .put("retryable", run.retry)
            .put("run_id", UUID.randomUUID().toString())
    }

    private fun mirror(context: Context) =
        File(File(context.noBackupFilesDir, "RecallDiagnostics"), "operational-events-v2.json")

    private fun existing(context: Context): List<JSONObject> {
        val source = mirror(context)
        if (!source.isFile || source.length() > maxPayloadBytes) return emptyList()
        val payload = source.readText()
        return if (isCanonical(payload)) jsonEvents(payload) else emptyList()
    }

    private fun jsonEvents(payload: String): List<JSONObject> {
        val array = JSONArray(payload)
        return (0 until array.length()).map(array::getJSONObject)
    }

    private fun writeEvents(context: Context, events: List<JSONObject>) {
        val payload = JSONArray(
            events.sortedBy { it.getString("timestamp") }.takeLast(maxEvents),
        ).toString()
        require(isCanonical(payload))
        val destination = mirror(context)
        val directory = checkNotNull(destination.parentFile)
        if (!directory.exists() && !directory.mkdirs()) {
            error("diagnostics directory unavailable")
        }
        Os.chmod(directory.absolutePath, 0b111000000)
        val temporary = File.createTempFile(".operational-events-v2.", ".tmp", directory)
        try {
            FileOutputStream(temporary).use { stream ->
                stream.write(payload.toByteArray(Charsets.UTF_8))
                stream.fd.sync()
            }
            Os.chmod(temporary.absolutePath, 0b110000000)
            Os.rename(temporary.absolutePath, destination.absolutePath)
            Os.chmod(destination.absolutePath, 0b110000000)
        } finally {
            temporary.delete()
        }
    }

    private fun validateEvent(event: JSONObject?): Boolean {
        event ?: return false
        val keys = buildSet {
            val iterator = event.keys()
            while (iterator.hasNext()) add(iterator.next())
        }
        val isReviewUpload = event.optString("operation") == reviewUploadOperation
        val allowedKeys = if (isReviewUpload) requiredKeys + "count" else requiredKeys + optionalKeys
        if (!keys.containsAll(requiredKeys) || !allowedKeys.containsAll(keys)) return false
        if (event.optString("schema") != "operational-event/v2" ||
            event.optString("project") != "recall" ||
            event.opt("retryable") !is Boolean ||
            !isTimestamp(event.optString("timestamp")) ||
            !runIdPattern.matches(event.optString("run_id"))
        ) {
            return false
        }
        if (isReviewUpload) {
            val outcome = ReviewUploadOutcome.entries.find {
                it.wireValue == event.optString("outcome")
            } ?: return false
            val failed = outcome == ReviewUploadOutcome.FAILED
            val count = event.opt("count")
            return event.optString("component") == "background_sync" &&
                event.optString("level") == (if (failed) "error" else "info") &&
                event.optString("cause_code") == (if (failed) "sync.background_failed" else "none") &&
                event.optBoolean("retryable") == (outcome != ReviewUploadOutcome.DRAINED) &&
                isInteger(count) && (count as Number).toLong() in 0L..maxUploadCount.toLong()
        }
        if (event.optString("level") != "error" ||
            event.optString("component") !in components ||
            event.optString("operation") !in operations ||
            event.optString("outcome") !in outcomes ||
            event.optString("cause_code") !in causes
        ) {
            return false
        }
        if (event.has("commit_sha") && !commitPattern.matches(event.optString("commit_sha"))) {
            return false
        }
        if (event.has("exit_code") && !isInteger(event.opt("exit_code"))) return false
        if (event.has("duration_ms")) {
            val duration = event.opt("duration_ms")
            if (!isInteger(duration) || (duration as Number).toLong() < 0) return false
        }
        return true
    }

    private fun isInteger(value: Any?): Boolean {
        val number = value as? Number ?: return false
        return number.toDouble().isFinite() && number.toDouble() == number.toLong().toDouble()
    }

    internal fun isTimestamp(value: String): Boolean {
        val match = timestampPattern.matchEntire(value) ?: return false
        val parts = match.groupValues.drop(1).take(6).map(String::toInt)
        val calendar = Calendar.getInstance(TimeZone.getTimeZone("UTC")).apply {
            isLenient = false
            clear()
            set(parts[0], parts[1] - 1, parts[2], parts[3], parts[4], parts[5])
        }
        return runCatching { calendar.timeInMillis }.isSuccess
    }
}
