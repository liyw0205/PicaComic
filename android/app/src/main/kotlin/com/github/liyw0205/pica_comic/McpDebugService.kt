package com.github.liyw0205.pica_comic

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.widget.Toast
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Keeps the local MCP debug address visible while the Flutter HTTP server is
 * running. The server itself lives in Dart; this service only owns the
 * ongoing notification and its copy action.
 */
class McpDebugService : Service() {
    private var address: String = ""
    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        ensureChannel()
        // Keep the Dart isolate responsive while the app is in the background
        // so MCP clients do not time out waiting for the next request.
        val power = getSystemService(PowerManager::class.java)
        wakeLock = power.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "pica_comic:mcp_debug",
        ).apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val next = intent?.getStringExtra(EXTRA_ADDRESS).orEmpty()
        if (next.isNotBlank()) address = next
        publish()
        return START_NOT_STICKY
    }

    fun updateAddress(value: String) {
        address = value
        publish()
    }

    private fun publish() {
        if (address.isBlank()) return
        val notification = buildNotification(address)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(value: String) =
        NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.notification)
            .setContentTitle(getString(R.string.mcp_debug_notification_title))
            .setContentText(value)
            .setStyle(NotificationCompat.BigTextStyle().bigText(value))
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .setAutoCancel(false)
            .setOnlyAlertOnce(true)
            .setContentIntent(openIntent())
            .addAction(
                R.drawable.ic_mcp_copy,
                getString(R.string.mcp_debug_copy_action),
                actionIntent(ACTION_COPY, value),
            )
            .addAction(
                R.drawable.ic_mcp_close,
                getString(R.string.mcp_debug_close_action),
                actionIntent(ACTION_STOP, value),
            )
            .build()

    private fun openIntent(): PendingIntent {
        val intent = (packageManager.getLaunchIntentForPackage(packageName)
            ?: Intent(this, MainActivity::class.java)).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            this,
            NOTIFICATION_ID,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun actionIntent(action: String, value: String): PendingIntent {
        val intent = Intent(this, McpDebugActionReceiver::class.java).apply {
            this.action = action
            putExtra(EXTRA_ADDRESS, value)
        }
        val requestCode = if (action == ACTION_COPY) COPY_REQUEST_CODE else STOP_REQUEST_CODE
        return PendingIntent.getBroadcast(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.mcp_debug_notification_channel),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = getString(R.string.mcp_debug_notification_description)
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    override fun onDestroy() {
        if (instance === this) instance = null
        wakeLock?.let {
            if (it.isHeld) it.release()
        }
        wakeLock = null
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    companion object {
        const val CHANNEL_ID = "mcp_debug"
        const val NOTIFICATION_ID = 72383
        const val COPY_REQUEST_CODE = 72384
        const val STOP_REQUEST_CODE = 72385
        const val ACTION_COPY = "com.github.liyw0205.pica_comic.MCP_DEBUG_COPY"
        const val ACTION_STOP = "com.github.liyw0205.pica_comic.MCP_DEBUG_STOP"
        const val EXTRA_ADDRESS = "mcp_address"

        @Volatile
        private var instance: McpDebugService? = null

        fun start(context: Context, address: String) {
            val intent = Intent(context, McpDebugService::class.java).apply {
                putExtra(EXTRA_ADDRESS, address)
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun update(context: Context, address: String) {
            val current = instance
            if (current != null) {
                current.updateAddress(address)
            }
        }

        fun stop(context: Context) {
            instance?.let {
                it.stopForeground(Service.STOP_FOREGROUND_REMOVE)
                it.stopSelf()
            }
            context.stopService(Intent(context, McpDebugService::class.java))
        }
    }
}

class McpDebugActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        collapseShade(context)
        when (intent.action) {
            McpDebugService.ACTION_COPY -> {
                val address =
                    intent.getStringExtra(McpDebugService.EXTRA_ADDRESS).orEmpty()
                if (address.isBlank()) return
                val clipboard = context.getSystemService(ClipboardManager::class.java)
                clipboard.setPrimaryClip(ClipData.newPlainText("MCP 地址", address))
                Toast.makeText(context, "MCP 地址已复制", Toast.LENGTH_SHORT).show()
            }
            McpDebugService.ACTION_STOP -> {
                McpDebugBridge.requestStop(context)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun collapseShade(context: Context) {
        // Best effort: notification actions normally collapse the shade on
        // their own, and older Android versions honor this broadcast.
        try {
            context.sendBroadcast(Intent(Intent.ACTION_CLOSE_SYSTEM_DIALOGS))
        } catch (_: Exception) {
        }
    }
}

/** Connects notification actions to the Dart-side MCP server lifecycle. */
object McpDebugBridge {
    @Volatile
    private var channel: io.flutter.plugin.common.MethodChannel? = null

    fun attach(value: io.flutter.plugin.common.MethodChannel) {
        channel = value
    }

    fun requestStop(context: Context) {
        val current = channel
        if (current == null) {
            McpDebugService.stop(context)
            return
        }
        Handler(Looper.getMainLooper()).post {
            try {
                current.invokeMethod("stop", null)
            } catch (_: Exception) {
                McpDebugService.stop(context)
            }
        }
    }
}
