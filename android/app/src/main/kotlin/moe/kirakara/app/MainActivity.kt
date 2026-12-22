package moe.kirakara.app

import android.app.KeyguardManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.util.Rational
import android.view.View
import android.widget.Toast
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var host: PlaybackHost? = null
    private var castWindow: String? = null
    private var inPicture = false

    // Some phone shells dismiss the task with their own × instead of sending
    // setCloseAction. Confirm the exit only after the activity has stopped.
    private fun canDismissPicture() = castWindow != null && !isFinishing &&
        !isChangingConfigurations && !isDestroyed &&
        getSystemService(PowerManager::class.java).isInteractive &&
        !getSystemService(KeyguardManager::class.java).isKeyguardLocked

    private val confirmDismiss = Runnable {
        if (lifecycle.currentState == Lifecycle.State.CREATED && !isInPictureInPictureMode &&
            canDismissPicture()) {
            host?.policy?.pictureControl("close")
        }
    }

    private fun pictureAction(command: String, title: String, icon: Int): RemoteAction {
        val intent = Intent(this, CastPlaybackService::class.java).setAction(command)
        val action = PendingIntent.getService(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        return RemoteAction(Icon.createWithResource(this, icon), title, title, action)
    }

    private fun pictureParams(): PictureInPictureParams {
        val actions = when (castWindow) {
            "playing", "paused" -> listOf(
                pictureAction("replay", "重唱", android.R.drawable.ic_media_previous),
                if (castWindow == "playing")
                    pictureAction("pause", "暂停", android.R.drawable.ic_media_pause)
                else pictureAction("play", "播放", android.R.drawable.ic_media_play),
                pictureAction("next", "切歌", android.R.drawable.ic_media_next),
            )
            else -> emptyList()
        }
        val params = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, 9))
            .setActions(actions)
        if (Build.VERSION.SDK_INT >= 31) {
            params.setAutoEnterEnabled(castWindow != null).setSeamlessResizeEnabled(false)
        }
        if (Build.VERSION.SDK_INT >= 33 && castWindow != null) {
            params.setCloseAction(pictureAction("close", "停止投屏", android.R.drawable.ic_menu_close_clear_cancel))
        }
        return params.build()
    }

    internal fun updateCastWindow(mode: String?, warn: Boolean = true) {
        if (isFinishing || castWindow == mode ||
            !packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) return
        val opening = castWindow == null && mode != null
        castWindow = mode
        if (mode == null) window.decorView.removeCallbacks(confirmDismiss)
        val ready = runCatching { setPictureInPictureParams(pictureParams()) }.isSuccess
        if (opening && ready && warn) {
            val message = if (Build.VERSION.SDK_INT >= 33)
                "画中画可拖到屏幕边缘收起，点 × 将暂停并停止投屏"
            else "切换应用时请保留画中画，关闭后投屏可能卡顿"
            Toast.makeText(this, message, Toast.LENGTH_LONG).show()
        }
        if (mode == null && isInPictureInPictureMode) moveTaskToBack(true)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT < 31 && castWindow != null && !isFinishing && !isInPictureInPictureMode) {
            runCatching { enterPictureInPictureMode(pictureParams()) }
        }
    }

    override fun onPictureInPictureModeChanged(pip: Boolean, config: Configuration) {
        super.onPictureInPictureModeChanged(pip, config)
        window.decorView.removeCallbacks(confirmDismiss)
        if (Build.VERSION.SDK_INT >= 33 && inPicture && !pip && canDismissPicture()) {
            // Allow onStop and onPictureInPictureModeChanged in either order.
            window.decorView.postDelayed(confirmDismiss, 400)
        }
        inPicture = pip
        host?.policy?.pictureMode(pip)
        if (!pip) hideSystemBars()
    }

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
            host?.policy?.lan?.onFocus()
        }
    }

    override fun onResume() {
        super.onResume()
        window.decorView.removeCallbacks(confirmDismiss)
        host?.policy?.lan?.setForeground(true)
    }

    override fun onPause() {
        host?.policy?.lan?.setForeground(false)
        super.onPause()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == LanNetwork.WIFI_NAME_REQUEST) host?.policy?.lan?.refreshAccess()
    }

    private fun hideSystemBars() {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        controller.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        controller.hide(WindowInsetsCompat.Type.systemBars())
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine? = PlaybackHost.reusable?.engine

    override fun shouldDestroyEngineWithHost() = host?.retained != true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        NativeStage.ensureLoaded()
        super.configureFlutterEngine(flutterEngine)
        val owner = PlaybackHost.reusable ?: PlaybackHost(applicationContext, flutterEngine)
        host = owner
        owner.attach(this)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        window.decorView.removeCallbacks(confirmDismiss)
        host?.detach(this)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
