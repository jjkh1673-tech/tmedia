package com.tmedia.app.service

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import com.tmedia.app.MainActivity
import com.tmedia.app.R
import com.tmedia.app.TmediaApp

class DownloadForegroundService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_REMOVE)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(true)
                }
                stopSelf()
                return START_NOT_STICKY
            }
            else -> {
                val title = intent?.getStringExtra(EXTRA_TITLE) ?: "tmedia download"
                val detail = intent?.getStringExtra(EXTRA_DETAIL) ?: "Downloading…"
                val pct = intent?.getIntExtra(EXTRA_PERCENT, -1) ?: -1
                startForeground(NOTIF_ID, buildNotification(title, detail, pct))
                return START_NOT_STICKY
            }
        }
    }

    private fun buildNotification(title: String, detail: String, pct: Int): Notification {
        val openIntent = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return NotificationCompat.Builder(this, TmediaApp.CHANNEL_DOWNLOADS)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(title)
            .setContentText(detail)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openIntent)
            .apply {
                if (pct in 0..100) setProgress(100, pct, false) else setProgress(0, 0, true)
            }
            .build()
    }

    companion object {
        private const val NOTIF_ID = 4102
        private const val ACTION_START = "com.tmedia.app.action.START"
        private const val ACTION_STOP = "com.tmedia.app.action.STOP"
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_DETAIL = "detail"
        private const val EXTRA_PERCENT = "pct"

        fun update(context: Context, title: String, detail: String, percent: Int) {
            val i = Intent(context, DownloadForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_DETAIL, detail)
                putExtra(EXTRA_PERCENT, percent)
            }
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(i)
                } else {
                    context.startService(i)
                }
            } catch (_: Exception) {
            }
        }

        fun stop(context: Context) {
            try {
                val i = Intent(context, DownloadForegroundService::class.java).apply {
                    action = ACTION_STOP
                }
                context.startService(i)
            } catch (_: Exception) {
            }
        }
    }
}
