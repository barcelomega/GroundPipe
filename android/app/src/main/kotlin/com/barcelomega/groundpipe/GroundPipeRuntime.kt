package com.barcelomega.groundpipe

import android.content.Intent
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import androidx.core.content.pm.PackageInfoCompat
import com.barcelomega.groundpipe.player.PlaybackBridge
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/** The queue and the parser live in Dart; both must outlive a detached FlutterView. */
object GroundPipeRuntime {
    private var engine: FlutterEngine? = null
    private var activity: MainActivity? = null
    private var bridge: PlaybackBridge? = null
    private var links: EventChannel.EventSink? = null
    private var pendingLink: String? = null
    private var progress: MethodChannel? = null
    private var scan: Int? = null
    private var starting: MethodChannel.Result? = null
    private var trackExport: TrackExport? = null
    private var batchProgress: MethodChannel? = null
    private var trackBatch: Int? = null
    private var startingTrackBatch: MethodChannel.Result? = null

    fun attach(host: MainActivity): FlutterEngine {
        activity = host
        engine?.let { return it }
        val context = host.applicationContext
        val runtime = FlutterEngine(context)
        engine = runtime
        val messenger = runtime.dartExecutor.binaryMessenger
        bridge = PlaybackBridge(context, messenger)
        trackExport = TrackExport(context, messenger) { activity }
        MethodChannel(messenger, "ngmusic/app-info").setMethodCallHandler { call, result ->
            if (call.method != "getVersion") {
                result.notImplemented()
            } else {
                try {
                    @Suppress("DEPRECATION")
                    val info = context.packageManager.getPackageInfo(context.packageName, 0)
                    val buildNumber = PackageInfoCompat.getLongVersionCode(info)
                    result.success(info.versionName?.let { "$it+$buildNumber" })
                } catch (error: PackageManager.NameNotFoundException) {
                    result.error("APP_INFO", error.message, null)
                }
            }
        }
        EventChannel(messenger, "ngmusic/links").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                links = events
                pendingLink?.let(events::success)
                pendingLink = null
            }
            override fun onCancel(arguments: Any?) { links = null }
        })
        progress = MethodChannel(messenger, "ngmusic/recommendation-progress").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        if (scan != null) {
                            result.error("BUSY", "A refresh is already running", null)
                            return@setMethodCallHandler
                        }
                        scan = call.arguments as Int
                        starting = result
                        try {
                            ContextCompat.startForegroundService(context,
                                Intent(context, RecommendationService::class.java))
                            activity?.requestProgressNotifications()
                        } catch (e: RuntimeException) {
                            scan = null
                            starting = null
                            result.error("BACKGROUND_START", e.message, null)
                        }
                    }
                    "progress" -> {
                        if (call.argument<Int>("scan") == scan) {
                            RecommendationService.instance?.update(
                                call.argument<Int>("completed") ?: 0,
                                call.argument<Int>("total") ?: 0,
                                call.argument<String>("author").orEmpty(),
                                call.argument<Int>("page") ?: 0)
                        }
                        result.success(null)
                    }
                    "finish" -> {
                        if (scan == call.arguments) {
                            scan = null
                            context.stopService(Intent(context, RecommendationService::class.java))
                        }
                        result.success(null)
                        releaseIfIdle()
                    }
                    else -> result.notImplemented()
                }
            }
        }
        batchProgress = MethodChannel(messenger, "ngmusic/track-batch-progress").apply {
            setMethodCallHandler { call, result ->
                val batch = call.argument<Int>("batch")
                when (call.method) {
                    "start" -> {
                        val total = call.argument<Int>("total") ?: 0
                        if (batch == null || total <= 0) {
                            result.error("INVALID_BATCH", "No tracks selected", null)
                        } else if (trackBatch != null) {
                            result.error("BUSY", "A track batch is already running", null)
                        } else {
                            trackBatch = batch
                            startingTrackBatch = result
                            try {
                                val intent = Intent(context, TrackBatchService::class.java)
                                    .putExtra("batch", batch)
                                    .putExtra("total", total)
                                    .putExtra("download", call.argument<Boolean>("download") == true)
                                ContextCompat.startForegroundService(context, intent)
                                activity?.requestProgressNotifications()
                            } catch (error: RuntimeException) {
                                trackBatchEnded(batch, error)
                            }
                        }
                    }
                    "progress" -> {
                        if (batch != null && trackBatch == batch) {
                            TrackBatchService.instance?.update(
                                call.argument<Int>("completed") ?: 0,
                                call.argument<String>("current"),
                            )
                        }
                        result.success(null)
                    }
                    "finish" -> {
                        if (batch != null && trackBatch == batch) {
                            trackBatch = null
                            context.stopService(Intent(context, TrackBatchService::class.java))
                        }
                        result.success(null)
                        releaseIfIdle()
                    }
                    else -> result.notImplemented()
                }
            }
        }
        return runtime
    }

    fun trackBatchStarted(batch: Int): Boolean {
        if (trackBatch != batch) return false
        startingTrackBatch?.success(null)
        startingTrackBatch = null
        return true
    }

    fun trackBatchEnded(batch: Int, error: RuntimeException? = null) {
        if (trackBatch != batch) return
        trackBatch = null
        val starting = startingTrackBatch
        startingTrackBatch = null
        if (starting != null) {
            starting.error("BACKGROUND_START", error?.message, null)
        } else {
            batchProgress?.invokeMethod("timeout", batch)
        }
        releaseIfIdle()
    }

    fun serviceStarted(): Boolean {
        starting?.success(null)
        starting = null
        return scan != null
    }

    fun serviceStartFailed(error: RuntimeException) {
        scan = null
        starting?.error("BACKGROUND_START", error.message, null)
        starting = null
        releaseIfIdle()
    }

    fun scanTimedOut() {
        scan = null
        progress?.invokeMethod("timeout", null)
        releaseIfIdle()
    }

    fun openLink(link: String) {
        val sink = links
        if (sink == null) pendingLink = link else sink.success(link)
    }

    fun syncPlayback() { bridge?.syncPlayback() }

    fun onExportActivityResult(host: MainActivity, requestCode: Int, resultCode: Int, data: Intent?) =
        trackExport?.onActivityResult(host, requestCode, resultCode, data) == true

    fun detach(host: MainActivity) {
        trackExport?.detachHost(host)
        if (activity !== host) return
        activity = null
        releaseIfIdle()
    }

    fun releaseIfIdle() {
        // Finish the current platform-channel reply / Activity detach first.
        Handler(Looper.getMainLooper()).post {
            if (activity != null || scan != null || trackBatch != null ||
                bridge?.hasPlayback == true) return@post
            bridge?.release()
            bridge = null
            links = null
            pendingLink = null
            progress = null
            batchProgress = null
            trackExport?.close()
            trackExport = null
            engine?.destroy()
            engine = null
        }
    }

    fun close() {
        scanTimedOut()
        RecommendationService.instance?.stopSelf()
        trackBatch?.let { trackBatchEnded(it) }
        TrackBatchService.instance?.stopSelf()
        bridge?.release()
        bridge = null
        releaseIfIdle()
    }
}
