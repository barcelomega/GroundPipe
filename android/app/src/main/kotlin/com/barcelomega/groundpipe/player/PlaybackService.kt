package com.barcelomega.groundpipe.player

import android.app.PendingIntent
import android.app.ActivityManager
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.datasource.cache.NoOpCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.CommandButton
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.SessionCommand
import androidx.media3.session.SessionResult
import com.barcelomega.groundpipe.MainActivity
import com.barcelomega.groundpipe.GroundPipeRuntime
import com.barcelomega.groundpipe.R
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.io.File
import kotlin.math.pow

@UnstableApi
class PlaybackService : MediaSessionService() {

    companion object {
        @Volatile
        var instance: PlaybackService? = null
            private set

        private val LIKE_COMMAND = SessionCommand(
            "com.barcelomega.groundpipe.action.LIKE",
            Bundle.EMPTY
        )

        private val CLOSE_COMMAND = SessionCommand(
            "com.barcelomega.groundpipe.action.CLOSE",
            Bundle.EMPTY
        )

        private val sessionCommands =
            MediaSession.ConnectionResult.DEFAULT_SESSION_COMMANDS.buildUpon()
                .add(LIKE_COMMAND).add(CLOSE_COMMAND).build()

        private fun playerCommands(): Player.Commands {
            val bridge = PlaybackBridge.instance
            val commands = MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS.buildUpon()
            if (bridge?.canSkipPrevious != true) {
                commands.remove(Player.COMMAND_SEEK_TO_PREVIOUS)
                    .remove(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
            }
            if (bridge?.canSkipNext != true) {
                commands.remove(Player.COMMAND_SEEK_TO_NEXT)
                    .remove(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
            }
            return commands.build()
        }

        private fun notificationButtons(liked: Boolean): List<CommandButton> {
            val button = CommandButton.Builder(
                if (liked) CommandButton.ICON_HEART_FILLED
                else CommandButton.ICON_HEART_UNFILLED
            )
                .setSessionCommand(LIKE_COMMAND)
                .setDisplayName(if (liked) "Unlike" else "Like")
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build()
            val closeButton = CommandButton.Builder(CommandButton.ICON_UNDEFINED)
                .setCustomIconResId(R.drawable.ic_close)
                .setSessionCommand(CLOSE_COMMAND)
                .setDisplayName("Close app")
                .setSlots(CommandButton.SLOT_OVERFLOW)
                .build()
            return listOf(button, closeButton)
        }
    }

    private var mediaSession: MediaSession? = null
    private val audioProcessor = StretchAudioProcessor()
    private var mediaCache: SimpleCache? = null
    private var liked = false
    private var closing = false

    override fun onCreate() {
        super.onCreate()

        // Keep playback data in the app cache directory. Only the current
        // track is retained; PlaybackBridge clears the previous one when the
        // user switches tracks.
        val cache = SimpleCache(
            File(cacheDir, "player_media"),
            NoOpCacheEvictor(),
            StandaloneDatabaseProvider(this)
        )
        PlaybackCache.cache = cache
        PlaybackCache.clearExcept()
        mediaCache = cache

        val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent(
                "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 " +
                    "(KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36"
            )
            .setDefaultRequestProperties(
                mapOf("Referer" to "https://www.newgrounds.com/")
            )
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(20_000)
            .setReadTimeoutMs(20_000)

        val cachedHttp = CacheDataSource.Factory()
            .setCache(cache)
            .setUpstreamDataSourceFactory(httpFactory)
            .setFlags(CacheDataSource.FLAG_IGNORE_CACHE_ON_ERROR)
        // Local pins go directly to FileDataSource; only HTTP uses SimpleCache.
        val sources = DefaultDataSource.Factory(this, cachedHttp)

        val innerPlayer = ExoPlayer.Builder(this)
            .setRenderersFactory(StretchRenderersFactory(this, audioProcessor))
            .setMediaSourceFactory(DefaultMediaSourceFactory(sources))
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC)
                    .setUsage(C.USAGE_MEDIA)
                    .build(),
                true
            )
            .setHandleAudioBecomingNoisy(true)
            .build()

        val interceptPlayer = CommandInterceptPlayer(innerPlayer).apply {
            onNextRequested = { PlaybackBridge.instance?.emitCommand("next") }
            onPrevRequested = { PlaybackBridge.instance?.emitCommand("prev") }
        }

        val pendingIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )

        liked = PlaybackBridge.instance?.isCurrentTrackLiked ?: false
        val session = MediaSession.Builder(this, interceptPlayer)
            .setSessionActivity(pendingIntent)
            .setCallback(object : MediaSession.Callback {
                override fun onConnect(
                    session: MediaSession,
                    controller: MediaSession.ControllerInfo
                ): MediaSession.ConnectionResult {
                    return MediaSession.ConnectionResult.AcceptedResultBuilder(session)
                        .setAvailableSessionCommands(sessionCommands)
                        .setAvailablePlayerCommands(playerCommands())
                        .build()
                }

                override fun onPostConnect(
                    session: MediaSession,
                    controller: MediaSession.ControllerInfo
                ) {
                    session.setMediaButtonPreferences(notificationButtons(liked))
                }

                override fun onCustomCommand(
                    session: MediaSession,
                    controller: MediaSession.ControllerInfo,
                    customCommand: SessionCommand,
                    args: Bundle
                ): ListenableFuture<SessionResult> {
                    if (customCommand.customAction == CLOSE_COMMAND.customAction) {
                        // Let Media3 finish dispatching the command before releasing
                        // the session that is handling it.
                        Handler(Looper.getMainLooper()).post { closeApplication() }
                        return Futures.immediateFuture(
                            SessionResult(SessionResult.RESULT_SUCCESS)
                        )
                    }
                    if (customCommand.customAction == LIKE_COMMAND.customAction) {
                        PlaybackBridge.instance?.emitCommand("like")
                        return Futures.immediateFuture(
                            SessionResult(SessionResult.RESULT_SUCCESS)
                        )
                    }
                    return Futures.immediateFuture(
                        SessionResult(SessionResult.RESULT_ERROR_NOT_SUPPORTED)
                    )
                }
            })
            .build()

        mediaSession = session
        instance = this
        session.setMediaButtonPreferences(notificationButtons(liked))
    }

    fun updateSkipControls() {
        val session = mediaSession ?: return
        val commands = playerCommands()
        for (controller in session.connectedControllers) {
            session.setAvailableCommands(controller, sessionCommands, commands)
        }
    }

    fun setLiked(liked: Boolean) {
        if (this.liked == liked) return
        this.liked = liked
        mediaSession?.setMediaButtonPreferences(notificationButtons(liked))
    }

    fun setSpeed(speed: Float) {
        val player = mediaSession?.player ?: return
        Log.i("PlaybackService", "setSpeed($speed)")
        // Updating the player also publishes the speed to MediaSession and its
        // controllers (notification/lock screen and Flutter's position source).
        player.playbackParameters = PlaybackParameters(
            speed.coerceIn(0.2f, 3.0f), player.playbackParameters.pitch
        )
    }

    fun setPitchShift(semitones: Float) {
        val player = mediaSession?.player ?: return
        Log.i("PlaybackService", "setPitchShift($semitones)")
        player.playbackParameters = PlaybackParameters(
            player.playbackParameters.speed,
            2.0.pow(semitones.coerceIn(-12.0f, 12.0f) / 12.0).toFloat()
        )
    }

    private fun closeApplication() {
        if (closing) return
        closing = true
        if (instance === this) instance = null

        // Unbind Flutter's controller first; a bound controller can otherwise
        // keep this service alive even after stopSelf().
        GroundPipeRuntime.close()
        releasePlayback()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()

        // Works both with the activity visible and with only background audio.
        // Finishing the task also destroys its Flutter engine and removes Recents.
        val activityManager = getSystemService(ACTIVITY_SERVICE) as ActivityManager
        activityManager.appTasks.forEach { it.finishAndRemoveTask() }
    }

    fun setTrackGain(gainDb: Int) = audioProcessor.setTrackGain(gainDb)

    private fun releasePlayback() {
        val session = mediaSession
        mediaSession = null
        if (session != null) {
            val player = session.player
            player.stop()
            player.clearMediaItems()
            if (isSessionAdded(session)) removeSession(session)
            session.release()
            player.release()
        }
        PlaybackCache.cache = null
        mediaCache?.release()
        mediaCache = null
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo) =
        if (closing) null else mediaSession

    override fun onDestroy() {
        if (instance === this) instance = null
        releasePlayback()
        super.onDestroy()
    }
}
