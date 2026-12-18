package moe.kirakara.app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var stage: StageTexture? = null
    private var policy: PlaybackPolicy? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        NativeStage.ensureLoaded()
        super.configureFlutterEngine(flutterEngine)
        val texture = StageTexture(flutterEngine.renderer)
        stage = texture
        policy = PlaybackPolicy(this, flutterEngine.dartExecutor.binaryMessenger)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kirakara/stage_texture")
            .also { it.setMethodCallHandler(texture) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        policy?.close()
        policy = null
        channel?.setMethodCallHandler(null)
        channel = null
        stage?.close()
        stage = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
