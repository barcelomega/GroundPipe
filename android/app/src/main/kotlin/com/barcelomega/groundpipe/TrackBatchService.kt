package com.barcelomega.groundpipe

import android.content.Intent

class TrackBatchService : ProgressService(712, "track_batch", "Track downloads and offline caching") {
    companion object {
        var instance: TrackBatchService? = null
            private set
    }

    private var batch = 0
    private var total = 0
    private var title = ""

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        batch = intent?.getIntExtra("batch", 0) ?: 0
        total = intent?.getIntExtra("total", 0) ?: 0
        title = if (intent?.getBooleanExtra("download", false) == true)
            "Downloading tracks" else "Caching tracks offline"
        return startProgress(startId, title, "0/$total tracks", total,
            { GroundPipeRuntime.trackBatchStarted(batch) },
            { error -> GroundPipeRuntime.trackBatchEnded(batch, error) })
    }

    fun update(completed: Int, current: String?) {
        val text = if (current.isNullOrBlank()) "$completed/$total tracks"
            else "$completed/$total tracks · $current"
        publishProgress(title, text, completed, total)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        GroundPipeRuntime.trackBatchEnded(batch)
        stopSelf()
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }
}
