package com.github.pacalini.pica_comic

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.security.MessageDigest

class UpdateFileProvider : FileProvider()

internal fun updateSignerStatus(target: Set<String>, expected: String?, current: Set<String>,
                                lineage: Set<String>): String? {
    if (target.size != 1 || target.single() != expected?.uppercase()) return "invalid"
    if (current == target || (current.size == 1 && current.single() in lineage)) return null
    return "signature"
}

@Suppress("DEPRECATION")
class UpdateInstaller(private val activity: Activity) {
    private val directory = File(activity.cacheDir, "release-updates")
    private val pm = activity.packageManager
    private var pending: File? = null
    private val requestId = 0x5043

    fun register(messenger: BinaryMessenger) {
        val channel = MethodChannel(messenger, "pica_comic/update", StandardMethodCodec.INSTANCE,
            messenger.makeBackgroundTaskQueue())
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "cleanup" -> {
                        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
                        directory.listFiles()?.filter {
                            it.name.startsWith("download-") && it.lastModified() < cutoff
                        }?.forEach { it.deleteRecursively() }
                        result.success(null)
                    }
                    "permission" -> activity.runOnUiThread {
                        try {
                            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:${activity.packageName}")))
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("permission", e.message, null)
                        }
                    }
                    "install" -> {
                        val file = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                        require(file.name == "update.apk" && file.isFile &&
                            file.parentFile?.parentFile == directory.canonicalFile &&
                            file.parentFile!!.name.startsWith("download-"))
                        val status = inspect(file, call.argument<String>("version"), call.argument<String>("signer"))
                        if (status != null) result.success(status)
                        else activity.runOnUiThread { open(file, result) }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("invalid_apk", e.message, null)
            }
        }
    }

    private fun inspect(file: File, version: String?, expectedSigner: String?): String? {
        val modern = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
        val flags = if (modern) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val apk = pm.getPackageArchiveInfo(file.path, flags) ?: return "invalid"
        if (apk.packageName != activity.packageName || apk.versionName != version) return "invalid"
        val installed = pm.getPackageInfo(activity.packageName, flags)
        if (versionCode(apk) < versionCode(installed)) return "downgrade"
        val history = if (modern) apk.signingInfo?.signingCertificateHistory else null
        val lineage = history.orEmpty().map { fingerprint(it.toByteArray()) }.toSet()
        updateSignerStatus(signers(apk), expectedSigner, signers(installed), lineage)?.let { return it }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && !pm.canRequestPackageInstalls())
            return "permission"
        return null
    }

    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) info.longVersionCode else info.versionCode.toLong()

    private fun signers(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P)
            info.signingInfo?.apkContentsSigners else info.signatures
        return signatures.orEmpty().map { fingerprint(it.toByteArray()) }.toSet()
    }

    private fun fingerprint(bytes: ByteArray) =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02X".format(it) }

    private fun open(file: File, result: MethodChannel.Result) {
        try {
            check(pending == null)
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.release_updates", file)
            val intent = Intent(Intent.ACTION_INSTALL_PACKAGE, uri)
                .putExtra(Intent.EXTRA_RETURN_RESULT, true)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            activity.startActivityForResult(intent, requestId)
            pending = file
            result.success("opened")
        } catch (e: Exception) {
            result.error("installer", e.message, null)
        }
    }

    fun onResult(requestCode: Int) {
        if (requestCode == requestId) {
            pending?.parentFile?.deleteRecursively()
            pending = null
        }
    }
}
