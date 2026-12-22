package com.example.gtreader

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class UpdateFileProvider : FileProvider()

/** 只有主动点击安装才会进入此通道。选择导出走原有的系统文档选择器。 */
class UpdateInstaller(private val activity: Activity, engine: FlutterEngine) {
    private var permissionResult: MethodChannel.Result? = null
    private val requestPermission = 8214
    private val pm get() = activity.packageManager

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "gtreader/update_installer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "install" -> install(call.argument<String>("name").orEmpty(), result)
                    "requestSource" -> requestSource(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun permitted() = Build.VERSION.SDK_INT < 26 || pm.canRequestPackageInstalls()

    private fun requestSource(result: MethodChannel.Result) {
        if (permitted()) return result.success(true)
        if (permissionResult != null) return result.success(false)
        try {
            permissionResult = result
            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${activity.packageName}"))
            activity.startActivityForResult(intent, requestPermission)
        } catch (_: Exception) {
            permissionResult = null
            result.success(false)
        }
    }

    fun onResult(request: Int): Boolean {
        if (request != requestPermission) return false
        val pending = permissionResult
        permissionResult = null
        pending?.success(permitted())
        return true
    }

    private fun install(name: String, result: MethodChannel.Result) {
        if (!Regex("[a-f0-9]{64}-[a-f0-9]{64}\\.apk").matches(name)) return result.success("invalid")
        thread(name = "TaleTin-apk-verify") {
            val file = File(activity.cacheDir, "updates/packages/$name")
            val error = try {
                if (!file.isFile || file.canonicalFile != file.absoluteFile) "invalid" else validate(file)
            } catch (_: Exception) { "invalid" }
            activity.runOnUiThread {
                if (error != null) result.success(error)
                else if (!permitted()) result.success("permission")
                else try {
                    val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
                    activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        clipData = ClipData.newRawUri("TaleTin", uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    })
                    result.success("opened")
                } catch (_: Exception) {
                    result.success("unavailable")
                }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun validate(file: File): String? {
        val modern = Build.VERSION.SDK_INT >= 28
        val flags = if (modern) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val apk = pm.getPackageArchiveInfo(file.path, flags) ?: return "invalid"
        if (apk.packageName != activity.packageName) return "package"
        val current = pm.getPackageInfo(activity.packageName, flags)
        fun code(info: PackageInfo) = if (modern) info.longVersionCode else info.versionCode.toLong()
        if (code(apk) < code(current)) return "older"

        // 多签名要求签名集合一致。单签名允许新包携带系统已验证的签名轮换历史。
        val compatible = if (modern) {
            val from = current.signingInfo ?: return "signature"
            val to = apk.signingInfo ?: return "signature"
            if (from.hasMultipleSigners() || to.hasMultipleSigners()) {
                from.apkContentsSigners.toSet() == to.apkContentsSigners.toSet()
            } else {
                to.signingCertificateHistory?.contains(from.apkContentsSigners.single()) == true
            }
        } else {
            val from = current.signatures?.toSet()
            !from.isNullOrEmpty() && from == apk.signatures?.toSet()
        }
        return if (compatible) null else "signature"
    }
}
