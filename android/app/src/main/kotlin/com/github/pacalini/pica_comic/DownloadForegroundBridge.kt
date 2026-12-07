package com.github.pacalini.pica_comic

import android.content.Intent
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

// Engine ownership survives Activity recreation. Only detaching the actual
// engine closes its native session; closing an obsolete engine cannot stop a new one.
class DownloadForegroundBridge : FlutterPlugin {
    private var control: MethodChannel? = null
    private var launch: MethodChannel? = null
    private var session: String? = null
    private val events: (DownloadForegroundEvent) -> Unit = { event ->
        if (event.stamp.session == session) control?.invokeMethod("event", event.toMap())
    }
    private val launchAvailable: () -> Unit = { launch?.invokeMethod("available", null) }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        DownloadForegroundRuntime.attach(binding.applicationContext)
        onLaunch = launchAvailable
        control = MethodChannel(binding.binaryMessenger, "pica_comic/download_foreground").also { channel ->
            channel.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "open" -> {
                            require(call.arguments == null)
                            session = DownloadForegroundRuntime.controller.open()
                            if (session != null) DownloadForegroundRuntime.eventListener = events
                            result.success(session)
                        }
                        "start", "update", "stop" -> {
                            val command = DownloadForegroundCommand.parse(call.method, call.arguments)
                            if (command.stamp.session != session) result.success(false)
                            else DownloadForegroundRuntime.controller.command(command) { result.success(it) }
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("download_foreground_error", "Download foreground operation failed", null)
                }
            }
        }
        launch = MethodChannel(binding.binaryMessenger, "pica_comic/download_foreground_launch").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "take") result.notImplemented()
                else if (call.arguments != null) result.error("download_foreground_error", "Invalid notification click", null)
                else result.success(launches.take())
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        if (DownloadForegroundRuntime.eventListener === events) DownloadForegroundRuntime.eventListener = null
        if (onLaunch === launchAvailable) onLaunch = null
        DownloadForegroundRuntime.controller.close(session)
        session = null
        control?.setMethodCallHandler(null)
        launch?.setMethodCallHandler(null)
        control = null
        launch = null
    }

    companion object {
        const val ACTION_OPEN = "com.github.pacalini.pica_comic.DOWNLOAD_FOREGROUND_OPEN"
        private val launches = DownloadForegroundLaunchQueue()
        private var onLaunch: (() -> Unit)? = null

        fun capture(intent: Intent?) {
            if (intent?.action != ACTION_OPEN) return
            try {
                intent.action = null
                intent.data = null
                intent.replaceExtras(null as android.os.Bundle?)
                launches.offer()
                onLaunch?.invoke()
            } catch (_: Exception) {
                Log.w("DownloadForeground", "Could not accept notification click")
            }
        }
    }
}
