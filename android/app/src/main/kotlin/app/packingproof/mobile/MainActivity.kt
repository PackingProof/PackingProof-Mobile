package app.packingproof.mobile

import android.media.AudioManager
import android.os.Bundle
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var screenDim: ScreenDimPlatform? = null
    private var continuousCameraPlugin: ContinuousCameraPlugin? = null
    private var maxVolumeController: MaxVolumeController? = null
    private var systemVideoPlayerPlugin: SystemVideoPlayerPlugin? = null
    private var maxVolumeChannel: MethodChannel? = null
    private var lanBackupPlugin: LanBackupPlugin? = null
    private var videoExportPlugin: VideoExportPlugin? = null
    private var recordingThumbnailPlugin: RecordingThumbnailPlugin? = null
    private var videoWatermarkPlugin: VideoWatermarkPlugin? = null
    private var orderInfoReceiverPlugin: OrderInfoReceiverPlugin? = null
    private var integrationMediaTrackProbe: IntegrationMediaTrackProbe? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        screenDim = ScreenDimPlatform(this, flutterEngine.dartExecutor.binaryMessenger)
        continuousCameraPlugin = ContinuousCameraPlugin(
            activity = this,
            messenger = flutterEngine.dartExecutor.binaryMessenger,
            textures = flutterEngine.renderer,
        )
        lanBackupPlugin = LanBackupPlugin(this)
        videoExportPlugin = VideoExportPlugin(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        recordingThumbnailPlugin = RecordingThumbnailPlugin(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        videoWatermarkPlugin = VideoWatermarkPlugin(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        orderInfoReceiverPlugin = OrderInfoReceiverPlugin(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        if (IntegrationTestBridgePolicy.isAllowed(applicationContext.packageName)) {
            integrationMediaTrackProbe = IntegrationMediaTrackProbe(
                applicationContext,
                flutterEngine.dartExecutor.binaryMessenger,
            )
        }
        maxVolumeController = MaxVolumeController(this)
        systemVideoPlayerPlugin = SystemVideoPlayerPlugin(
            this,
            flutterEngine.dartExecutor.binaryMessenger,
        )
        registerPigeonPlatformApis(
            flutterEngine.dartExecutor.binaryMessenger,
            recordingThumbnailPlugin!!,
            orderInfoReceiverPlugin!!,
            continuousCameraPlugin!!,
            lanBackupPlugin!!,
            videoWatermarkPlugin!!,
            videoExportPlugin!!,
            systemVideoPlayerPlugin!!,
            maxVolumeController!!,
        )
        maxVolumeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "app.packingproof.mobile/system_volume",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "beginSession" -> {
                        maxVolumeController?.enable()
                        result.success(null)
                    }
                    "endSession" -> {
                        maxVolumeController?.pauseSession()
                        result.success(null)
                    }
                    "disable" -> {
                        maxVolumeController?.disable()
                        result.success(null)
                    }
                    "boost" -> {
                        maxVolumeController?.boost()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (continuousCameraPlugin?.onRequestPermissionsResult(requestCode, grantResults) == true) {
            return
        }
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    override fun onPause() {
        screenDim?.restore()
        super.onPause()
    }

    override fun onDestroy() {
        screenDim?.dispose()
        screenDim = null
        continuousCameraPlugin?.dispose()
        continuousCameraPlugin = null
        maxVolumeChannel?.setMethodCallHandler(null)
        maxVolumeChannel = null
        maxVolumeController?.dispose()
        maxVolumeController = null
        systemVideoPlayerPlugin?.dispose()
        systemVideoPlayerPlugin = null
        lanBackupPlugin?.dispose()
        lanBackupPlugin = null
        videoExportPlugin?.dispose()
        videoExportPlugin = null
        recordingThumbnailPlugin?.dispose()
        recordingThumbnailPlugin = null
        videoWatermarkPlugin?.dispose()
        videoWatermarkPlugin = null
        orderInfoReceiverPlugin?.dispose()
        orderInfoReceiverPlugin = null
        integrationMediaTrackProbe?.dispose()
        integrationMediaTrackProbe = null
        super.onDestroy()
    }

    override fun onStart() {
        super.onStart()
        lanBackupPlugin?.onHostForeground()
        lanBackupPlugin?.notifySummaryChanged()
        orderInfoReceiverPlugin?.onHostForeground()
        maxVolumeController?.resumeSession()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            maxVolumeController?.resumeSession()
        }
    }

    override fun onStop() {
        lanBackupPlugin?.onHostBackground()
        orderInfoReceiverPlugin?.onHostBackground()
        maxVolumeController?.pauseSession()
        super.onStop()
    }
}
