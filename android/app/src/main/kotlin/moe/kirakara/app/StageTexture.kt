package moe.kirakara.app

import android.graphics.SurfaceTexture
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.view.Surface
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

internal object NativeStage {
    init { System.loadLibrary("show_host") }

    fun ensureLoaded() = check(instance() != 0L)
    external fun abi(): Int
    external fun instance(): Long
    external fun surface(host: Long, target: Surface?, generation: Long): Boolean
    external fun retire(host: Long)
    val serial = AtomicLong()
}

// Allocated on the native GL thread. The listener never calls into the engine.
internal class VideoInput(name: Int) {
    companion object {
        @JvmStatic fun hardwareAvc(width: Int, height: Int, fps: Int): String? {
            val codecs = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            return codecs.firstOrNull { codec ->
                codec.isEncoder && codec.isHardwareAccelerated && !codec.isAlias &&
                    codec.supportedTypes.any { it.equals("video/avc", true) } && runCatching {
                        val caps = codec.getCapabilitiesForType("video/avc")
                        val video = caps.videoCapabilities ?: return@runCatching false
                        // Some hardware advertises only macroblock-aligned sizes (1088).
                        // Let configure() try the actual visible height (1080).
                        val step = video.heightAlignment
                        val aligned = ((height + step - 1) / step) * step
                        caps.colorFormats.contains(MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface) &&
                            (video.areSizeAndRateSupported(width, height, fps.toDouble()) ||
                                video.areSizeAndRateSupported(width, aligned, fps.toDouble()))
                    }.getOrDefault(false)
            }?.name
        }
    }

    private val ready = AtomicBoolean()
    private val image = SurfaceTexture(name).apply {
        setOnFrameAvailableListener { ready.set(true) }
    }

    fun texture() = image
    fun take() = ready.getAndSet(false)
    fun close() {
        image.setOnFrameAvailableListener(null)
        image.release()
    }
}

internal class StageTexture(private val registry: TextureRegistry) : MethodChannel.MethodCallHandler {
    private var producer: TextureRegistry.SurfaceProducer? = null
    private var host = 0L
    private var lastHost = 0L
    private var lease = 0L
    private var active = true
    private var available = false

    private fun revoke() {
        if (lease != 0L) NativeStage.surface(host, null, lease)
        lease = 0L
    }

    private fun bind(): Boolean {
        val current = producer ?: return false
        if (!active || !available || lease != 0L) return true
        val generation = NativeStage.serial.incrementAndGet()
        if (!NativeStage.surface(host, current.surface, generation)) return false
        lease = generation
        return true
    }

    fun detach() {
        val previous = producer
        producer = null
        revoke()
        previous?.setCallback(null)
        // The producer, not this plugin, owns the Java Surface.
        previous?.release()
        host = 0L
        available = false
    }

    private fun attach(id: Long): Long {
        if (host == id && producer != null) return producer!!.id()
        detach()
        host = id
        lastHost = id
        active = true
        val next = registry.createSurfaceProducer()
        producer = next
        next.setSize(1280, 720)
        next.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceCleanup() {
                if (producer !== next) return
                available = false
                revoke()
            }

            override fun onSurfaceAvailable() {
                if (producer !== next) return
                available = true
                bind()
            }
        })
        available = true
        if (!bind()) {
            detach()
            error("Show could not attach the preview surface")
        }
        return next.id()
    }

    fun close() {
        detach()
        if (lastHost != 0L) NativeStage.retire(lastHost)
        lastHost = 0L
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> result.success(mapOf("abi" to NativeStage.abi(), "instance" to NativeStage.instance()))
            "attach" -> {
                val id = call.argument<Number>("hostHandle")?.toLong() ?: 0
                if (id <= 0) return result.error("stage", "Missing host", null)
                try {
                    result.success(attach(id))
                } catch (e: RuntimeException) {
                    detach()
                    result.error("stage", e.message, null)
                }
            }
            "setActive" -> {
                active = call.argument<Boolean>("active") == true
                if (!active) revoke() else if (!bind()) return result.error("stage", "Cannot resume", null)
                result.success(null)
            }
            "detach" -> {
                detach()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
