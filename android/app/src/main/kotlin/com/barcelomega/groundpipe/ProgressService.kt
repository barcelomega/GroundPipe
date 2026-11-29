package com.barcelomega.groundpipe

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

abstract class ProgressService(
    private val notificationId: Int,
    private val channelId: String,
    private val channelName: String,
) : Service() {
    private lateinit var wakeLock: PowerManager.WakeLock
    private lateinit var notifications: NotificationManager

    override fun onCreate() {
        super.onCreate()
        notifications = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(NotificationChannel(
                channelId, channelName, NotificationManager.IMPORTANCE_LOW))
        }
        wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "GroundPipe:$channelId")
    }

    protected fun startProgress(
        startId: Int,
        title: String,
        text: String,
        total: Int,
        started: () -> Boolean,
        failed: (RuntimeException) -> Unit,
    ): Int {
        try {
            startForeground(notificationId, notification(title, text, 0, total))
        } catch (error: RuntimeException) {
            failed(error)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        if (started()) {
            if (!wakeLock.isHeld) wakeLock.acquire(6 * 60 * 60 * 1000L)
        } else stopSelf(startId)
        return START_NOT_STICKY
    }

    protected fun publishProgress(title: String, text: String, done: Int, total: Int) {
        notifications.notify(notificationId, notification(title, text, done, total))
    }

    private fun notification(title: String, text: String, done: Int, total: Int): Notification {
        val launch = packageManager.getLaunchIntentForPackage(packageName)
        val open = PendingIntent.getActivity(this, notificationId, launch,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(title).setContentText(text)
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setProgress(total, done, total == 0).build()
    }

    override fun onDestroy() {
        if (wakeLock.isHeld) wakeLock.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
