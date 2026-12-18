package moe.kirakara.app

import android.os.Bundle
import android.view.View
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var windowChannel: MethodChannel? = null
    private var stage: StageTexture? = null
    private var policy: PlaybackPolicy? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        hideSystemBars()
        // A keyboard can restore the navigation bar without changing window
        // focus. Observe its dismissal without consuming Flutter's insets.
        var keyboardOpen = false
        val content = findViewById<View>(android.R.id.content)
        ViewCompat.setOnApplyWindowInsetsListener(content) { view, insets ->
            val open = insets.isVisible(WindowInsetsCompat.Type.ime())
            if (keyboardOpen && !open) {
                view.post { if (hasWindowFocus()) hideSystemBars() }
            }
            keyboardOpen = open
            insets
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            hideSystemBars()
            policy?.lan?.onFocus()
        }
    }

    override fun onResume() {
        super.onResume()
        policy?.lan?.setForeground(true)
    }

    override fun onPause() {
        policy?.lan?.setForeground(false)
        super.onPause()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == LanNetwork.WIFI_NAME_REQUEST) policy?.lan?.refreshAccess()
    }

    private fun hideSystemBars() {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        NativeStage.ensureLoaded()
        super.configureFlutterEngine(flutterEngine)
        val texture = StageTexture(flutterEngine.renderer)
        stage = texture
        policy = PlaybackPolicy(this, flutterEngine.dartExecutor.binaryMessenger)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kirakara/stage_texture")
            .also { it.setMethodCallHandler(texture) }
        windowChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kirakara/window")
        windowChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getLanNetworkInfo" -> result.success(policy?.lan?.read(call.arguments as? String))
                "shouldRequestWifiName" -> result.success(policy?.lan?.shouldRequest() == true)
                "requestWifiName" -> {
                    policy?.lan?.requestPermission()
                    result.success(null)
                }
                "prepareShowFonts" -> {
                    val app = applicationContext
                    thread(name = "Kirakara fonts") {
                        result.success(runCatching { prepareShowFonts(app) }.getOrNull())
                    }
                }
                "getAppVersion" -> result.success(BuildConfig.VERSION_NAME)
                "getAppInfo" -> result.success(mapOf(
                    "name" to getString(R.string.app_name),
                    "version" to BuildConfig.VERSION_NAME,
                    "developer" to getString(R.string.app_developer),
                ))
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        windowChannel?.setMethodCallHandler(null)
        windowChannel = null
        policy?.close()
        policy = null
        channel?.setMethodCallHandler(null)
        channel = null
        stage?.close()
        stage = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
