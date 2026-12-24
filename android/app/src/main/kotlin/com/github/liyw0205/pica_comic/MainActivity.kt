package com.github.liyw0205.pica_comic

import android.os.Build
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Bundle
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Environment
import android.os.Debug
import android.Manifest
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import androidx.core.content.ContextCompat
import com.google.android.gms.common.GoogleApiAvailability
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity: FlutterFragmentActivity() {
    var volumeListen = VolumeListen()
    var listening = false
    private val nativeCurlExecutor = NativeCurlExecutor(4, 64)
    private val updates by lazy { UpdateInstaller(this) }
    private val localDocuments by lazy { LocalLibraryDocuments(this) }
    private val historyWidget by lazy { HistoryWidgetBridge(this) }

    override fun onCreate(savedInstanceState: Bundle?) {
        DownloadForegroundBridge.capture(intent)
        historyWidget.capture(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        DownloadForegroundBridge.capture(intent)
        historyWidget.capture(intent)
        super.onNewIntent(intent)
        setIntent(intent)
    }


    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        GeneratedPluginRegistrant.registerWith(flutterEngine)
        if (!flutterEngine.plugins.has(DownloadForegroundBridge::class.java)) {
            flutterEngine.plugins.add(DownloadForegroundBridge())
        }
        updates.register(flutterEngine.dartExecutor.binaryMessenger)
        localDocuments.register(flutterEngine.dartExecutor.binaryMessenger)
        historyWidget.register(flutterEngine.dartExecutor.binaryMessenger)
        WebViewCookieBridge.register(flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pica_comic/reader_status")
            .setMethodCallHandler { call, result ->
                if (call.method == "battery") result.success(readerBatteryStatus())
                else result.notImplemented()
            }

        val channel = EventChannel(flutterEngine.dartExecutor.binaryMessenger, "com.github.pacalini.pica_comic/volume")
        channel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    listening = true
                    volumeListen.whenUp = {
                        events.success(1)
                    }
                    volumeListen.whenDown = {
                        events.success(2)
                    }
                }
                override fun onCancel(arguments: Any?) {
                    listening = false
                }
        })
        //拦截屏幕截图
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/screenshot").setMethodCallHandler{
                _, _ ->
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/secure").setMethodCallHandler{
                _, _ ->
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        }
        //获取cpu架构
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/device").setMethodCallHandler{
                _, res ->
            res.success(getDeviceInfo())
        }
        //获取http代理
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/proxy").setMethodCallHandler{
                call, res ->
            when (call.method) {
                "getProxy" -> res.success(getProxy())
                "isVpnActive" -> res.success(isVpnActive())
                "isOnWifi" -> res.success(isOnWifi())
                else -> res.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/native_curl").setMethodCallHandler{
                call, res ->
            when (call.method) {
                "available" -> res.success(NativeCurl.isAvailable())
                "cancel" -> {
                    nativeCurlExecutor.cancel(call.arguments?.toString() ?: "")
                    res.success(null)
                }
                "fetch" -> {
                    val arguments = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                    val id = arguments["requestId"]?.toString() ?: ""
                    if (id.isEmpty() || !NativeCurl.registerRequest(id)) {
                        res.error("native_curl_error", "Invalid or duplicate request ID", null)
                        return@setMethodCallHandler
                    }
                    val completed = AtomicBoolean(false)
                    fun complete(result: Map<String, Any?>) {
                        runOnUiThread {
                            if (completed.compareAndSet(false, true)) res.success(result)
                        }
                    }
                    try {
                        nativeCurlExecutor.submit(id, (arguments["priority"] as? Int ?: 0).coerceIn(0, 2), {
                            try {
                                complete(NativeCurl.fetch(arguments, applicationContext))
                            } catch (e: Throwable) {
                                runOnUiThread {
                                    if (completed.compareAndSet(false, true)) {
                                        res.error("native_curl_error", e.message, e.stackTraceToString())
                                    }
                                }
                            }
                        }, {
                            NativeCurl.cancelRequest(id)
                            complete(mapOf("error" to "Native curl request cancelled", "curlCode" to 42))
                        }, { NativeCurl.releaseRequest(id) })
                    } catch (_: RejectedExecutionException) {
                        NativeCurl.releaseRequest(id)
                        complete(mapOf("error" to "Native curl queue is full or closed", "curlCode" to 89))
                    }
                }
                else -> res.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"pica_comic/runtime_memory").setMethodCallHandler{
                call, res ->
            when (call.method) {
                "sample" -> res.success(sampleRuntimeMemory())
                else -> res.notImplemented()
            }
        }
        //保持屏幕常亮
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"com.github.pacalini.pica_comic/keepScreenOn").setMethodCallHandler{
                call, _ ->
            if(call.method == "set")
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            else
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"pica_comic/playServer").setMethodCallHandler{
                _, res ->
            val flag = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(this) == com.google.android.gms.common.ConnectionResult.SUCCESS
            res.success(flag)
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,"pica_comic/settings").setMethodCallHandler{
                call, res ->
            if(call.method == "link") {
                val intent = Intent(
                    android.provider.Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS,
                    Uri.parse("package:$packageName"),
                )
                startActivity(intent)
                res.success(null)
            } else if(call.method == "files") {
                val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    Intent(android.provider.Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION)
                } else {
                    Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                }
                intent.data = Uri.parse("package:$packageName")
                startActivity(intent)
                res.success(null)
            } else if(call.method == "files_check") {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    res.success(Environment.isExternalStorageManager())
                } else {
                    res.success(
                        ContextCompat.checkSelfPermission(this, Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
                            && ContextCompat.checkSelfPermission(this, Manifest.permission.WRITE_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED)
                }
            }

        }

        val mcpChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "pica_comic/mcp_debug",
        )
        McpDebugBridge.attach(mcpChannel)
        mcpChannel.setMethodCallHandler { call, result ->
            val address = (call.arguments as? Map<*, *>)?.get("address") as? String
            when (call.method) {
                "init" -> result.success(true)
                "start" -> {
                    if (address.isNullOrBlank()) {
                        result.error("invalid_address", "Missing MCP address", null)
                    } else {
                        McpDebugService.start(applicationContext, address)
                        result.success(true)
                    }
                }
                "update" -> {
                    if (address.isNullOrBlank()) {
                        result.error("invalid_address", "Missing MCP address", null)
                    } else {
                        McpDebugService.update(applicationContext, address)
                        result.success(true)
                    }
                }
                "stop" -> {
                    McpDebugService.stop(applicationContext)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun readerBatteryStatus(): Map<String, Any>? {
        val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return null
        if (!battery.getBooleanExtra(BatteryManager.EXTRA_PRESENT, false)) return null
        val level = battery.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = battery.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
        if (scale <= 0 || level !in 0..scale) return null
        val status = battery.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        return mapOf(
            "level" to (level.toDouble() * 100 / scale).toInt().coerceIn(0, 100),
            "charging" to (status == BatteryManager.BATTERY_STATUS_CHARGING ||
                status == BatteryManager.BATTERY_STATUS_FULL),
        )
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        if(listening){
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    volumeListen.down()
                    return true
                }
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    volumeListen.up()
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        updates.onResult(requestCode)
        localDocuments.onResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        historyWidget.close()
        localDocuments.close()
        nativeCurlExecutor.close()
        super.onDestroy()
    }

    private fun getDeviceInfo(): String{
        //获取cpu架构从而找到应当下载的app版本
        return Build.SUPPORTED_ABIS[0]
    }

    private fun sampleRuntimeMemory(): Map<String, Long> {
        val memory = Debug.MemoryInfo()
        Debug.getMemoryInfo(memory)
        val runtime = Runtime.getRuntime()
        return mapOf(
            "totalPssKb" to memory.totalPss.toLong(),
            "privateDirtyKb" to memory.totalPrivateDirty.toLong(),
            "nativePssKb" to memory.nativePss.toLong(),
            "dalvikPssKb" to memory.dalvikPss.toLong(),
            "otherPssKb" to memory.otherPss.toLong(),
            "javaHeapUsedKb" to ((runtime.totalMemory() - runtime.freeMemory()) / 1024L),
            "javaHeapMaxKb" to (runtime.maxMemory() / 1024L),
        )
    }

    private fun getProxy(): String{
        val host = System.getProperty("http.proxyHost")
        val port = System.getProperty("http.proxyPort")
        return if(host!=null&&port!=null){
            "$host:$port"
        }else{
            "No Proxy"
        }
    }

    @Suppress("DEPRECATION")
    private fun isVpnActive(): Boolean {
        return try {
            val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                manager.allNetworks.any { network ->
                    manager.getNetworkCapabilities(network)
                        ?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                }
            } else {
                false
            }
        } catch (_: Throwable) {
            false
        }
    }
    private fun isOnWifi(): Boolean {
        return try {
            val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
            val caps = manager.getNetworkCapabilities(manager.activeNetwork) ?: return false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        } catch (_: Exception) {
            false
        }
    }

}

class VolumeListen{
    var whenUp = fun() {}
    var whenDown = fun() {}
    fun up(){
        whenUp()
    }
    fun down(){
        whenDown()
    }
}
