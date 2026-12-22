package moe.kirakara.app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/** The same Dart isolate owns the queue, Show and DLNA even without a controller window. */
internal class PlaybackHost(private val app: Context, val engine: FlutterEngine) {
    companion object {
        var casting: PlaybackHost? = null
            private set
        private var paused: PlaybackHost? = null
        val reusable get() = casting ?: paused
    }

    val retained get() = reusable === this
    private val messenger = engine.dartExecutor.binaryMessenger
    private val stage = StageTexture(engine.renderer)
    private val stageChannel = MethodChannel(messenger, "kirakara/stage_texture")
    private val windowChannel = MethodChannel(messenger, "kirakara/window")
    val policy = PlaybackPolicy(app, messenger, ::setCasting)

    init {
        stageChannel.setMethodCallHandler(stage)
        windowChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "getLanNetworkInfo" -> result.success(policy.lan.read(call.arguments as? String))
                "shouldRequestWifiName" -> result.success(policy.lan.shouldRequest())
                "requestWifiName" -> {
                    policy.lan.requestPermission()
                    result.success(null)
                }
                "prepareShowFonts" -> {
                    thread(name = "Kirakara fonts") {
                        result.success(runCatching { prepareShowFonts(app) }.getOrNull())
                    }
                }
                "getAppVersion" -> result.success(BuildConfig.VERSION_NAME)
                "getAppInfo" -> result.success(mapOf(
                    "name" to app.getString(R.string.app_name),
                    "version" to BuildConfig.VERSION_NAME,
                    "developer" to app.getString(R.string.app_developer),
                ))
                else -> result.notImplemented()
            }
        }
    }

    fun attach(activity: MainActivity) {
        if (paused === this) paused = null
        policy.attach(activity)
    }

    fun pictureControl(action: String) {
        val controller = policy.activity ?: return
        if (casting !== this || controller.isFinishing || !controller.isInPictureInPictureMode) return
        policy.pictureControl(action)
        if (action == "close") {
            // Finish the PiP promptly, independently of the DLNA Stop round trip.
            // Keep the paused queue in this process until the controller returns.
            paused = this
            controller.finish()
        }
    }

    fun detach(activity: MainActivity) {
        if (policy.activity !== activity) return
        policy.detach()
        if (!retained) close()
    }

    private fun setCasting(active: Boolean) {
        val intent = Intent(app, CastPlaybackService::class.java)
        if (active) {
            app.startForegroundService(intent)
            casting = this
        } else {
            casting = null
            app.stopService(intent)
            // Let the platform channel finish replying before destroying a headless engine.
            if (!retained && policy.activity == null) Handler(Looper.getMainLooper()).post {
                if (!retained && policy.activity == null) {
                    close()
                    engine.destroy()
                }
            }
        }
    }

    private fun close() {
        windowChannel.setMethodCallHandler(null)
        stageChannel.setMethodCallHandler(null)
        policy.close()
        stage.close()
    }
}
