package com.barcelomega.groundpipe

import android.content.Intent

class RecommendationService : ProgressService(710, "recommendation_refresh", "Recommendation updates") {
    companion object {
        private const val TITLE = "Updating recommendations"
        var instance: RecommendationService? = null
            private set
    }
    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int =
        startProgress(startId, TITLE, "Preparing recommendations", 0,
            GroundPipeRuntime::serviceStarted, GroundPipeRuntime::serviceStartFailed)

    fun update(completed: Int, total: Int, author: String, page: Int) {
        publishProgress(TITLE, "$completed/$total artists · $author · page $page", completed, total)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        GroundPipeRuntime.scanTimedOut()
        stopSelf()
    }

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }
}
