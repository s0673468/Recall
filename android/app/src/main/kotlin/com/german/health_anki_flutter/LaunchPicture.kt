package com.german.health_anki_flutter

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The letter Android shows while the app starts. The page opens with the same
 * letter and moves it into the name, so it has to know when Android's own copy
 * is gone. Until then the copy lies on top and would hide the start of it.
 */
internal class LaunchPicture {
    /** Whether he tapped the app's icon, and not a reminder or the widget. */
    var fromIcon = false
    private var gone = false
    private val waiting = mutableListOf<MethodChannel.Result>()

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "fromIcon" -> result.success(fromIcon)
            "gone" -> if (gone) result.success(null) else waiting += result
            else -> result.notImplemented()
        }
    }

    fun leave() {
        gone = true
        waiting.forEach { it.success(null) }
        waiting.clear()
    }
}
