package moe.kirakara.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Only a receiver session runs a foreground service. */
internal class PlaybackPolicy(
    private val app: Context,
    messenger: BinaryMessenger,
    private val setCasting: (Boolean) -> Unit,
) {
    var activity: MainActivity? = null
        private set
    private var windowMode: String? = null

    private val channel = MethodChannel(messenger, "kirakara/android_session")
    private val audio = app.getSystemService(AudioManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private var castActive = false
    private var held = false
    private var closed = false
    private var multicast: WifiManager.MulticastLock? = null
    private val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
        .setAudioAttributes(AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
        .setWillPauseWhenDucked(true)
        .setOnAudioFocusChangeListener({ event ->
            if (held && !closed) {
                channel.invokeMethod(when (event) {
                    AudioManager.AUDIOFOCUS_GAIN -> "gain"
                    AudioManager.AUDIOFOCUS_LOSS -> "loss"
                    else -> "transient"
                }, null)
            }
        }, handler).build()

    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY && held)
                channel.invokeMethod("loss", null)
        }
    }
    val lan = LanNetwork(app, handler, { activity }) {
        if (!closed) channel.invokeMethod("network", null)
    }

    init {
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= 33)
            app.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
        else app.registerReceiver(noisy, filter)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> {
                    held = held ||
                        audio.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
                    if (held) activity?.window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(held)
                }
                "release" -> { release(); result.success(null) }
                "castSession" -> {
                    setCastActive(call.arguments == true)
                    result.success(null)
                }
                "castWindow" -> {
                    if (castActive) {
                        windowMode = call.arguments as? String
                        activity?.updateCastWindow(windowMode)
                    }
                    result.success(null)
                }
                "multicast" -> result.success(setMulticast(call.arguments == true))
                else -> result.notImplemented()
            }
        }
    }

    private fun setCastActive(active: Boolean) {
        if (castActive == active) return
        setCasting(active)
        if (!active) {
            windowMode = null
            activity?.updateCastWindow(null)
        }
        castActive = active
        if (active) activity?.window?.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else if (!held) activity?.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    fun pictureControl(action: String) {
        if (!castActive || closed) return
        if (action == "close") channel.invokeMethod("pictureClosed", null)
        else channel.invokeMethod("pictureControl", action)
    }

    fun pictureMode(active: Boolean) {
        if (!closed) channel.invokeMethod("pictureInPicture", active)
    }

    fun attach(controller: MainActivity) {
        activity = controller
        controller.updateCastWindow(windowMode, warn = false)
        if (castActive || held) controller.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    fun detach() {
        if (castActive || activity?.isInPictureInPictureMode == true) pictureMode(false)
        activity = null
        lan.setForeground(false)
    }

    private fun setMulticast(enabled: Boolean): Boolean = runCatching {
        if (enabled && !closed && multicast == null) {
            val wifi = app.getSystemService(WifiManager::class.java)
            multicast = wifi.createMulticastLock("Kirakara:SSDP").apply {
                setReferenceCounted(false)
                acquire()
            }
        } else if (!enabled) {
            multicast?.let { if (it.isHeld) it.release() }
            multicast = null
        }
        multicast?.isHeld == true
    }.getOrDefault(false)

    private fun release() {
        if (!held) return
        held = false
        audio.abandonAudioFocusRequest(request)
        if (!castActive) activity?.window?.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    fun close() {
        closed = true
        setCastActive(false)
        setMulticast(false)
        release()
        lan.close()
        app.unregisterReceiver(noisy)
        channel.setMethodCallHandler(null)
    }
}
