package com.guillaumedamiens.app

import android.app.Notification
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Foreground service (type location) running while a journey is followed in GO mode: it keeps the process, and so
 * the Flutter engine and its position stream, alive with the screen off. It carries the live journey notification,
 * which the Dart side updates through [MainActivity].
 */
class GoService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val notification = latest ?: LiveJourneyNotification.placeholder(this)
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION else 0
        try {
            ServiceCompat.startForeground(this, LiveJourneyNotification.NOTIFICATION_ID, notification, type)
            running = true
        } catch (e: Exception) {
            // Location permission missing or app in the background: GO keeps working while the app is open
            refused = true
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    /**
     * The app closed from the recent ones: its Flutter engine, which follows the journey, goes with its screen while
     * this service would stay (also from [MainActivity.cleanUpFlutterEngine], whatever closes the screen)
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        pause(this)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        stopSelf()
    }

    companion object {
        /** Last journey notification, shown when the service starts */
        @Volatile
        var latest: Notification? = null

        /** Whether it holds the foreground: a journey may be shown without it (location not allowed, or a start refused) */
        @Volatile
        var running = false
            private set

        /** Refused by the system: not asked again at each update, but once the app is back on screen */
        @Volatile
        var refused = false

        /** Whether it could be started: not from the background */
        fun start(context: Context, notification: Notification): Boolean {
            latest = notification
            return try {
                ContextCompat.startForegroundService(context, Intent(context, GoService::class.java))
                true
            } catch (e: IllegalStateException) {
                refused = true
                false
            }
        }

        /**
         * Nothing follows the journey any more until the app is opened again, which takes it up where the user is:
         * said, rather than a notification frozen on its last step and a stop missed without an alert. Nothing for a
         * departure followed without a journey, which the system counts down by itself.
         */
        fun pause(context: Context) {
            if (latest == null) {
                return
            }
            stop(context)
            LiveJourneyNotification.showPaused(context)
        }

        fun stop(context: Context) {
            latest = null
            running = false
            refused = false
            context.stopService(Intent(context, GoService::class.java))
        }
    }
}
