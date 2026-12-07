package com.github.pacalini.pica_comic

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log

class DownloadForegroundService : Service() {
    private var promoted: DownloadForegroundStamp? = null
    private var lastStartId = 0
    var canPublish = true
        private set

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        DownloadForegroundRuntime.created(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        canPublish = true
        // Intents only wake the service. The fenced controller, not a delayed
        // Intent snapshot, supplies the current download and its progress.
        DownloadForegroundRuntime.started(this)
        return START_NOT_STICKY
    }

    fun publish(stamp: DownloadForegroundStamp, progress: DownloadForegroundProgress): Boolean {
        if (!canPublish) return false
        val notification = notification(progress)
        promoted = stamp
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else startForeground(NOTIFICATION_ID, notification)
        return true
    }

    @Suppress("DEPRECATION")
    fun remove(): Boolean {
        canPublish = false
        if (promoted != null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) stopForeground(STOP_FOREGROUND_REMOVE)
            else stopForeground(true)
            promoted = null
        }
        stopSelf()
        return true
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        if (startId != lastStartId || fgsType and ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC == 0) return
        val stamp = promoted ?: return
        DownloadForegroundRuntime.timeout(this, stamp)
    }

    override fun onDestroy() {
        val stamp = promoted
        try {
            remove()
            DownloadForegroundRuntime.destroyed(this, stamp)
        } catch (_: Exception) {
            Log.w("DownloadForeground", "Could not confirm foreground notification removal")
        } finally {
            super.onDestroy()
        }
    }

    private fun notification(progress: DownloadForegroundProgress): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL_ID, getString(R.string.download_foreground_channel), NotificationManager.IMPORTANCE_LOW).apply {
                description = getString(R.string.download_foreground_description)
            })
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this).setPriority(Notification.PRIORITY_LOW)
        }
        val intent = checkNotNull(packageManager.getLaunchIntentForPackage(packageName)).apply {
            action = DownloadForegroundBridge.ACTION_OPEN
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            data = null
            replaceExtras(null as android.os.Bundle?)
        }
        val click = PendingIntent.getActivity(this, NOTIFICATION_ID, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return builder.setSmallIcon(R.drawable.notification)
            .setContentTitle(progress.title).setContentText(progress.content)
            .setContentIntent(click).setCategory(Notification.CATEGORY_PROGRESS)
            .setOngoing(true).setAutoCancel(false).setOnlyAlertOnce(true)
            .setProgress(progress.total, progress.completed, progress.total == 0).build()
    }

    companion object {
        const val CHANNEL_ID = "download"
        const val NOTIFICATION_ID = 72382
    }
}

object DownloadForegroundRuntime {
    private var context: Context? = null
    private var service: DownloadForegroundService? = null
    private val handler = Handler(Looper.getMainLooper())
    var eventListener: ((DownloadForegroundEvent) -> Unit)? = null

    private val driver = object : DownloadForegroundDriver {
        override fun available(): Boolean = service?.canPublish == true
        override fun launch() {
            val app = checkNotNull(context)
            val intent = Intent(app, DownloadForegroundService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) app.startForegroundService(intent)
            else app.startService(intent)
        }
        override fun publish(stamp: DownloadForegroundStamp, progress: DownloadForegroundProgress): Boolean = service?.publish(stamp, progress) ?: false
        override fun remove(): Boolean {
            val removed = service?.remove() ?: true
            context?.let { it.stopService(Intent(it, DownloadForegroundService::class.java)) }
            return removed
        }
        override fun after(milliseconds: Long, action: () -> Unit): () -> Unit {
            val task = Runnable(action)
            check(handler.postDelayed(task, milliseconds))
            return { handler.removeCallbacks(task) }
        }
    }
    val controller = DownloadForegroundController(driver, { eventListener?.invoke(it) }, {
        Log.w("DownloadForeground", "Lifecycle operation failed: ${it.javaClass.simpleName}")
    })

    fun attach(context: Context) { this.context = context.applicationContext }
    fun created(service: DownloadForegroundService) { attach(service); this.service = service }
    fun started(service: DownloadForegroundService) { if (this.service === service) controller.started() }
    fun timeout(service: DownloadForegroundService, stamp: DownloadForegroundStamp) { if (this.service === service) controller.timeout(stamp) }
    fun destroyed(service: DownloadForegroundService, stamp: DownloadForegroundStamp?) {
        if (this.service !== service) return
        this.service = null
        controller.destroyed(stamp)
    }
}
