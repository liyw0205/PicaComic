package com.github.pacalini.pica_comic

import android.content.Context
import android.content.Intent
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class HistoryWidgetBridge(private val context: Context) {
    private var channel: MethodChannel? = null

    companion object {
        // Retain only the latest unconsumed click across Activity recreation.
        private val launches = HistoryWidgetLaunchQueue()
    }

    fun capture(intent: Intent?) {
        if (intent?.action != HistoryWidgetLaunchProtocol.ACTION) return
        try {
            // AppLinks reads data for every action; do not publish this private URI.
            intent.action = null
            intent.data = null
            val encoded = intent.getStringExtra(HistoryWidgetLaunchProtocol.EXTRA_IDENTITY)
            if (encoded == null) return
            launches.offer(encoded)
            channel?.invokeMethod("launchAvailable", null)
        } catch (_: Exception) {
            Log.w("HistoryWidget", "Could not accept history widget click")
        } finally {
            try {
                intent.removeExtra(HistoryWidgetLaunchProtocol.EXTRA_IDENTITY)
            } catch (_: Exception) {
                Log.w("HistoryWidget", "Could not clear history widget click")
            }
        }
    }

    fun register(messenger: BinaryMessenger) {
        close()
        channel = MethodChannel(messenger, "pica_comic/history_widget").also { methodChannel ->
            methodChannel.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "directory" -> {
                            val directory = HistoryWidget.directory(context)
                            check(directory.isDirectory || directory.mkdirs())
                            result.success(directory.path)
                        }
                        "refresh" -> {
                            result.success(HistoryWidget.refresh(context))
                        }
                        "takeLaunch" -> {
                            require(call.arguments == null)
                            result.success(launches.take()?.toMap())
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("history_widget_error", "History widget is unavailable", null)
                }
            }
        }
    }

    fun close() {
        channel?.setMethodCallHandler(null)
        channel = null
    }
}
