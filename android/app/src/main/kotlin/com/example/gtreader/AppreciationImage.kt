package com.example.gtreader

import android.app.Activity
import android.content.ContentValues
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread

/** 只保存读者主动点选的赞赏码。一次写完原图，和备份、安装包导出互不占用文件流。 */
class AppreciationImage(private val activity: Activity, engine: FlutterEngine) {
    private val resolver = activity.contentResolver
    private var pending: MethodChannel.Result? = null
    private var picture: ByteArray? = null

    init {
        MethodChannel(engine.dartExecutor.binaryMessenger, "gtreader/appreciation_image")
            .setMethodCallHandler { call, result ->
                when {
                    call.method != "save" -> result.notImplemented()
                    pending != null -> result.error("busy", "正在保存赞赏码", null)
                    else -> {
                        val bytes = call.arguments as ByteArray
                        pending = result
                        picture = bytes
                        thread(name = "appreciation-save") {
                            val path = saveToGallery(bytes)
                            activity.runOnUiThread {
                                if (path != null) finish(path) else chooseDocument()
                            }
                        }
                    }
                }
            }
    }

    private fun saveToGallery(bytes: ByteArray): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        val directory = "${Environment.DIRECTORY_PICTURES}/TaleTin"
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, NAME)
            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
            put(MediaStore.Images.Media.RELATIVE_PATH, directory)
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        var inserted: Uri? = null
        return try {
            val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: return null
            inserted = uri
            write(uri, bytes)
            // 图片完整关闭后才让相册和微信看见。重名时以系统分配的文件名为准。
            val name = displayName(uri)
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            check(resolver.update(uri, values, null, null) == 1)
            if (name == null) directory else "$directory/$name"
        } catch (_: Exception) {
            inserted?.let { runCatching { resolver.delete(it, null, null) } }
            null
        }
    }

    private fun chooseDocument() {
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "image/jpeg"
            putExtra(Intent.EXTRA_TITLE, NAME)
        }
        try {
            activity.startActivityForResult(intent, REQUEST)
        } catch (error: Exception) {
            finish(null, error)
        }
    }

    fun onResult(request: Int, result: Int, data: Intent?): Boolean {
        if (request != REQUEST) return false
        val uri = data?.data
        val bytes = picture
        if (result != Activity.RESULT_OK || uri == null || bytes == null) {
            finish(null)
            return true
        }
        thread(name = "appreciation-export") {
            try {
                write(uri, bytes)
                val name = displayName(uri) ?: NAME
                activity.runOnUiThread { finish("所选位置/$name") }
            } catch (error: Exception) {
                // ACTION_CREATE_DOCUMENT 创建的是新文档，只清理本次未写完的文件。
                runCatching { DocumentsContract.deleteDocument(resolver, uri) }
                activity.runOnUiThread { finish(null, error) }
            }
        }
        return true
    }

    private fun write(uri: Uri, bytes: ByteArray) {
        val stream = resolver.openOutputStream(uri, "w") ?: error("无法打开图片")
        stream.use { it.write(bytes) }
    }

    private fun displayName(uri: Uri): String? = runCatching {
        resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
    }.getOrNull()

    private fun finish(destination: String?, error: Exception? = null) {
        val reply = pending
        pending = null
        picture = null
        if (error == null) reply?.success(destination)
        else reply?.error("save_failed", error.message, null)
    }

    companion object {
        private const val NAME = "TaleTin-罐头的微信赞赏码.jpg"
        private const val REQUEST = 8216
    }
}
