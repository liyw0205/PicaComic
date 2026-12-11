package com.github.pacalini.pica_comic

import android.net.Uri
import android.webkit.CookieManager
import androidx.webkit.CookieManagerCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object WebViewCookieBridge {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "pica_comic/webview_cookies").setMethodCallHandler { call, result ->
            if (call.method != "read") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val url = call.argument<String>("url") ?: ""
            val uri = Uri.parse(url)
            if (uri.host.isNullOrEmpty() || uri.scheme !in setOf("http", "https")) {
                result.error("invalid_cookie_url", "An HTTP URL is required", null)
                return@setMethodCallHandler
            }
            try {
                val manager = CookieManager.getInstance()
                // Read the live store before optional metadata, without disk flush.
                val header = manager.getCookie(url) ?: ""
                val info = try {
                    if (WebViewFeature.isFeatureSupported(WebViewFeature.GET_COOKIE_INFO)) {
                        CookieManagerCompat.getCookieInfo(manager, url)
                    } else emptyList<String>()
                } catch (_: Exception) {
                    emptyList<String>()
                }
                result.success(mapOf("header" to header, "cookieInfo" to info))
            } catch (error: Exception) {
                result.error("cookie_read_failed", error.javaClass.simpleName, null)
            }
        }
    }
}
