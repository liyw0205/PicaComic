package com.github.pacalini.pica_comic

import android.content.Context
import android.util.Base64
import java.io.File
import java.security.KeyStore
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.TrustManagerFactory
import javax.net.ssl.X509TrustManager

object NativeCurl {
    private val cancellations = ConcurrentHashMap<String, AtomicBoolean>()
    @Volatile private var caBundlePath: String? = null

    fun registerRequest(id: String): Boolean =
        cancellations.putIfAbsent(id, AtomicBoolean(false)) == null

    fun releaseRequest(id: String) {
        cancellations.remove(id)
    }

    fun cancelRequest(id: String) {
        cancellations[id]?.set(true)
    }

    private val loaded: Boolean = try {
        System.loadLibrary("pica_curl")
        availableNative()
    } catch (_: Throwable) {
        false
    }

    @JvmStatic
    private external fun availableNative(): Boolean

    @JvmStatic
    private external fun fetchNative(
        method: String,
        url: String,
        proxy: String?,
        caInfo: String,
        headers: Map<String, String>,
        body: ByteArray?,
        timeoutMs: Int,
        attempts: Int,
        maxResponseBytes: Int,
        cancelled: AtomicBoolean,
    ): Map<String, Any?>

    fun isAvailable(): Boolean = loaded

    fun fetch(arguments: Map<*, *>, context: Context): Map<String, Any?> {
        val headers = mutableMapOf<String, String>()
        val rawHeaders = arguments["headers"]
        if (rawHeaders is Map<*, *>) {
            for ((key, value) in rawHeaders) {
                if (key != null && value != null) {
                    headers[key.toString()] = value.toString()
                }
            }
        }
        val id = arguments["requestId"]?.toString() ?: ""
        val cancelled = cancellations[id] ?: AtomicBoolean(false)
        try {
            if (!loaded) return mapOf("error" to "native curl unavailable")
            val caInfo = try {
                androidCaBundlePath(context)
            } catch (_: Exception) {
                return mapOf("error" to "Unable to prepare Android CA certificates")
            }
            return fetchNative(
                arguments["method"]?.toString() ?: "GET",
                arguments["url"]?.toString() ?: "",
                arguments["proxy"]?.toString(),
                caInfo,
                headers,
                arguments["body"] as? ByteArray,
                arguments["timeoutMs"] as? Int ?: 15000,
                arguments["attempts"] as? Int ?: 3,
                arguments["maxResponseBytes"] as? Int ?: 64 * 1024 * 1024,
                cancelled,
            )
        } finally {
            cancellations.remove(id)
        }
    }

    private fun androidCaBundlePath(context: Context): String {
        caBundlePath?.let { if (File(it).isFile) return it }
        synchronized(this) {
            caBundlePath?.let { if (File(it).isFile) return it }
            val factory = TrustManagerFactory.getInstance(
                TrustManagerFactory.getDefaultAlgorithm()
            )
            factory.init(null as KeyStore?)
            val trustManager = factory.trustManagers
                .filterIsInstance<X509TrustManager>()
                .firstOrNull() ?: error("Android X.509 trust manager unavailable")
            val issuers = trustManager.acceptedIssuers
            check(issuers.isNotEmpty()) { "Android trust store is empty" }

            val pem = buildString {
                for (certificate in issuers) {
                    append("-----BEGIN CERTIFICATE-----\n")
                    append(
                        Base64.encodeToString(certificate.encoded, Base64.NO_WRAP)
                            .chunked(64)
                            .joinToString("\n")
                    )
                    append("\n-----END CERTIFICATE-----\n")
                }
            }
            val target = File(context.filesDir, "native-curl-ca.pem")
            val temporary = File(context.filesDir, "native-curl-ca.pem.tmp")
            temporary.writeText(pem, Charsets.US_ASCII)
            if (!temporary.renameTo(target)) {
                temporary.copyTo(target, overwrite = true)
                temporary.delete()
            }
            return target.absolutePath.also { caBundlePath = it }
        }
    }
}
