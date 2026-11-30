package com.german.health_anki_flutter

import android.Manifest
import android.content.Context
import android.content.res.Configuration
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var notificationPermissionResult: MethodChannel.Result? = null
    private var reminderChannel: MethodChannel? = null
    private var fixtureConfiguration: Configuration? = null
    private var backgroundSyncChannel: MethodChannel? = null
    private var connectivityManager: ConnectivityManager? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private val validatedNetwork = ValidatedNetworkTransition<Network>()
    private var syncInFlight = false
    private var syncQueued = false
    private var reviewEngine: FlutterEngine? = null
    private var reviewEngineLocks: ReviewEngineLocks? = null
    private val reviewUploadSchedule by lazy { ReviewUploadSchedule(applicationContext) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        if (packageName == "com.german.recall.syntheticbenchmark") {
            fixtureConfiguration = Configuration(resources.configuration)
            Log.i("RecallFixtureLifecycle", "engine_configured")
        }
        registerMaintainedPlugins(flutterEngine)
        val locks = ReviewEngineLocks()
        reviewEngine = flutterEngine
        reviewEngineLocks = locks
        flutterEngine.plugins.add(locks)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, RecallContracts.cardImageCacheChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "cacheDirectory" -> result.success(applicationContext.cacheDir.absolutePath)
                    else -> result.notImplemented()
                }
            }
        MethodChannel(messenger, ReviewUploadWorker.channelName)
            .setMethodCallHandler { call, result ->
                if (call.method != "enqueue") {
                    result.notImplemented()
                } else if (runCatching { reviewUploadSchedule.enqueue() }.isSuccess) {
                    result.success(null)
                } else {
                    result.error("review_upload_schedule_failed", null, null)
                }
            }

        MethodChannel(messenger, RecallContracts.studyReminderChannel)
            .also {
                reminderChannel = it
                RecallReminderReceiver.attachDeliveryChannel(it)
            }
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "requestPermission" -> requestNotificationPermission(result)
                    "openSettings" -> {
                        if (RecallReminderNotifications.openSettings(this)) {
                            result.success(null)
                        } else {
                            result.error(
                                "notification_settings_unavailable",
                                "Notification settings are unavailable on this device.",
                                null,
                            )
                        }
                    }
                    else -> RecallReminderWrites.handle(applicationContext, call, result)
                }
            }

        MethodChannel(messenger, RecallContracts.widgetChannel)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "update" -> {
                        val snapshot = RecallContracts.widgetSnapshot(call.arguments)
                        if (snapshot == null) {
                            result.error(
                                "invalid_widget_snapshot",
                                "Expected a non-negative count and valid update time.",
                                null,
                            )
                        } else {
                            RecallWidgetProvider.store(applicationContext, snapshot)
                            result.success(null)
                        }
                    }
                    "clear" -> {
                        RecallWidgetProvider.clear(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        MethodChannel(messenger, RecallContracts.operationalDiagnosticsChannel)
            .setMethodCallHandler { call, result ->
                if (call.method != "mirror") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val payload = (call.arguments as? Map<*, *>)
                    ?.takeIf { it.keys == setOf("payload") }
                    ?.get("payload") as? String
                if (payload == null || !RecallOperationalDiagnostics.isCanonical(payload)) {
                    result.error(
                        "invalid_operational_diagnostics",
                        "Expected one bounded operational-event/v2 array.",
                        null,
                    )
                    return@setMethodCallHandler
                }
                try {
                    RecallOperationalDiagnostics.write(applicationContext, payload)
                    result.success(null)
                } catch (_: Exception) {
                    result.error(
                        "operational_diagnostics_write_failed",
                        "Could not update the local diagnostics mirror.",
                        null,
                    )
                }
            }

        backgroundSyncChannel = MethodChannel(messenger, RecallContracts.backgroundSyncChannel)
            .also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "ready") {
                        // Register after Dart has opened its secure storage.
                        runCatching { reviewUploadSchedule.schedulePeriodic() }
                        registerReconnectSync()
                        result.success(null)
                    } else {
                        result.notImplemented()
                    }
                }
            }
    }

    /**
     * Recall maintains its Android plugin surface explicitly because generated
     * registration output is not source controlled. Passkey/JNI plugins are
     * deliberately absent until the product enables a verified passkey flow.
     */
    private fun registerMaintainedPlugins(flutterEngine: FlutterEngine) {
        flutterEngine.plugins.add(com.llfbandit.app_links.AppLinksPlugin())
        flutterEngine.plugins.add(com.it_nomads.fluttersecurestorage.FlutterSecureStoragePlugin())
        flutterEngine.plugins.add(io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin())
        flutterEngine.plugins.add(io.flutter.plugins.urllauncher.UrlLauncherPlugin())
    }

    private fun requestNotificationPermission(result: MethodChannel.Result) {
        when (RecallReminderNotifications.readiness(this)) {
            RecallNotificationReadiness.READY -> {
                result.success(true)
                return
            }
            RecallNotificationReadiness.BLOCKED -> {
                result.success(false)
                return
            }
            RecallNotificationReadiness.NEEDS_RUNTIME_PERMISSION -> Unit
        }
        if (notificationPermissionResult != null) {
            result.error(
                "notification_permission_pending",
                "A notification permission request is already active.",
                null,
            )
            return
        }
        notificationPermissionResult = result
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            notificationPermissionRequestCode,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != notificationPermissionRequestCode) return
        val result = notificationPermissionResult ?: return
        notificationPermissionResult = null
        result.success(
            RecallReminderNotifications.readiness(this) ==
                RecallNotificationReadiness.READY,
        )
    }

    private fun registerReconnectSync() {
        if (networkCallback != null) return
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(
                network: Network,
                capabilities: NetworkCapabilities,
            ) {
                runOnUiThread {
                    val shouldSync = validatedNetwork.onCapabilitiesChanged(
                        network,
                        capabilities.hasCapability(
                            NetworkCapabilities.NET_CAPABILITY_VALIDATED,
                        ),
                    )
                    if (shouldSync) requestBackgroundSync()
                }
            }

            override fun onLost(network: Network) {
                runOnUiThread {
                    validatedNetwork.onLost(network)
                }
            }
        }
        connectivityManager = manager
        networkCallback = callback
        manager.registerDefaultNetworkCallback(callback)
        val active = manager.activeNetwork
        val capabilities = active?.let(manager::getNetworkCapabilities)
        if (active != null && validatedNetwork.onCapabilitiesChanged(
                active,
                capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true,
            )
        ) {
            requestBackgroundSync()
        }
    }

    private fun requestBackgroundSync() {
        runOnUiThread {
            val channel = backgroundSyncChannel ?: return@runOnUiThread
            if (syncInFlight) {
                syncQueued = true
                return@runOnUiThread
            }
            syncInFlight = true
            channel.invokeMethod("performSync", null, object : MethodChannel.Result {
                override fun success(result: Any?) = finishBackgroundSync()
                override fun error(code: String, message: String?, details: Any?) =
                    finishBackgroundSync()
                override fun notImplemented() = finishBackgroundSync()
            })
        }
    }

    private fun finishBackgroundSync() {
        runOnUiThread {
            syncInFlight = false
            if (syncQueued) {
                syncQueued = false
                requestBackgroundSync()
            }
        }
    }

    override fun onStart() {
        super.onStart()
        ReviewUploadWorker.visibleActivities += this
    }

    override fun onStop() {
        ReviewUploadWorker.visibleActivities -= this
        super.onStop()
    }

    // The outbox lease must outlive any queued native write during teardown.
    override fun shouldDestroyEngineWithHost() = false

    override fun onConfigurationChanged(newConfig: Configuration) {
        val previous = fixtureConfiguration
        if (previous != null && previous.updateFrom(newConfig) and Int.MIN_VALUE != 0) {
            Log.i("RecallFixtureLifecycle", "handled_assets_paths")
        }
        super.onConfigurationChanged(newConfig)
    }

    override fun onDestroy() {
        if (packageName == "com.german.recall.syntheticbenchmark") {
            val configuration = changingConfigurations
            // Android ActivityInfo config bits, printed only as closed labels.
            val labels = listOf(
                0x1 to "mcc", 0x2 to "mnc", 0x4 to "locale", 0x8 to "touchscreen",
                0x10 to "keyboard", 0x20 to "keyboard_hidden", 0x40 to "navigation",
                0x80 to "orientation", 0x100 to "screen_layout", 0x200 to "ui_mode",
                0x400 to "screen_size", 0x800 to "smallest_screen_size", 0x1000 to "density",
                0x2000 to "layout_direction", 0x4000 to "color_mode",
                0x8000 to "grammatical_gender", 0x10000000 to "font_weight",
                0x20000000 to "window_config", 0x40000000 to "font_scale",
                Int.MIN_VALUE to "assets_paths",
            )
            Log.i("RecallFixtureLifecycle", "engine_activity_destroyed")
            for ((flag, label) in labels) {
                if (configuration and flag != 0) Log.i("RecallFixtureLifecycle", "config_$label")
            }
        }
        ReviewUploadWorker.visibleActivities -= this
        reminderChannel?.let {
            RecallReminderReceiver.detachDeliveryChannel(it)
            it.setMethodCallHandler(null)
        }
        reminderChannel = null
        notificationPermissionResult?.success(false)
        notificationPermissionResult = null
        val manager = connectivityManager
        val callback = networkCallback
        if (manager != null && callback != null) {
            runCatching { manager.unregisterNetworkCallback(callback) }
        }
        networkCallback = null
        connectivityManager = null
        validatedNetwork.clear()
        backgroundSyncChannel = null
        val engine = reviewEngine ?: flutterEngine
        val locks = reviewEngineLocks
        reviewEngine = null
        reviewEngineLocks = null
        super.onDestroy()
        if (locks != null && engine != null) {
            locks.closeWhenOutboxIdle(engine::destroy)
        } else {
            engine?.destroy()
        }
    }

    private companion object {
        const val notificationPermissionRequestCode = 5102
    }
}
