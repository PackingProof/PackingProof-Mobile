package app.packingproof.mobile

import android.app.Activity
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal class ScreenDimPlatform(private val activity: Activity, messenger: BinaryMessenger) {
    companion object {
        @Volatile var dimmed = false
            private set
    }

    private val channel = MethodChannel(messenger, "app.packingproof.mobile/screen_dim")
    private var previous: Float? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "dim" -> {
                    if (!activity.hasWindowFocus()) {
                        result.error("inactive", "Window is inactive", null)
                        return@setMethodCallHandler
                    }
                    val params = activity.window.attributes
                    if (previous == null) {
                        previous = params.screenBrightness
                        val level = if (params.screenBrightness >= 0) params.screenBrightness else
                            Settings.System.getInt(
                                activity.contentResolver, Settings.System.SCREEN_BRIGHTNESS, 255
                            ) / 255f
                        params.screenBrightness = level.coerceIn(0f, 0.08f)
                        activity.window.attributes = params
                        dimmed = true
                    }
                }
                "restore" -> restore()
                else -> {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
            }
            result.success(null)
        }
    }

    fun restore() {
        val original = previous ?: return
        previous = null
        dimmed = false
        val params = activity.window.attributes
        params.screenBrightness = original
        activity.window.attributes = params
    }

    fun dispose() {
        restore()
        channel.setMethodCallHandler(null)
    }
}
