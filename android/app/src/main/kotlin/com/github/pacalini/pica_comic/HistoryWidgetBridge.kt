package com.github.pacalini.pica_comic

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

class HistoryWidgetBridge(private val context: Context) {
    private var channel: MethodChannel? = null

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
