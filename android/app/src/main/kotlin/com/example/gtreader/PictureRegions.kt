package com.example.gtreader

import android.graphics.Bitmap
import android.graphics.BitmapRegionDecoder
import android.graphics.Rect
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.nio.ByteBuffer

/** 后台队列串行解码第一个图像帧的指定行，避免连续甩动同时分配多张大图。 */
internal object PictureRegions {
    fun register(engine: FlutterEngine) {
        val messenger = engine.dartExecutor.binaryMessenger
        MethodChannel(
            messenger, "taletin/picture_regions",
            StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
        ).setMethodCallHandler { call, result ->
            if (call.method != "read") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                val path = call.argument<String>("path")!!
                val top = call.argument<Int>("top")!!
                val bottom = call.argument<Int>("bottom")!!
                val width = call.argument<Int>("width")!!
                val height = call.argument<Int>("height")!!
                result.success(read(path, top, bottom, width, height))
            } catch (_: Exception) {
                // 系统不支持区域解码的格式仍可使用有尺寸限制的预览图。
                result.success(null)
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun read(path: String, top: Int, bottom: Int, width: Int, height: Int): ByteArray? {
        require(width in 1..8192 && height in 1..8192 && width * height <= 8388608)
        val decoder = BitmapRegionDecoder.newInstance(path, false) ?: return null
        try {
            require(top >= 0 && bottom > top && bottom <= decoder.height)
            var sample = 1
            while (decoder.width / (sample * 2) >= width &&
                (bottom - top) / (sample * 2) >= height) {
                sample *= 2
            }
            if ((decoder.width.toLong() / sample + 1) * ((bottom - top) / sample + 1) > 16777216) {
                sample *= 2
            }
            val options = android.graphics.BitmapFactory.Options().apply {
                inSampleSize = sample
                inPreferredConfig = Bitmap.Config.ARGB_8888
            }
            val tile = decoder.decodeRegion(Rect(0, top, decoder.width, bottom), options) ?: return null
            try {
                val out = Bitmap.createScaledBitmap(tile, width, height, true)
                try {
                    if (out.config != Bitmap.Config.ARGB_8888 || out.rowBytes != width * 4) return null
                    val bytes = ByteArray(width * height * 4)
                    out.copyPixelsToBuffer(ByteBuffer.wrap(bytes))
                    return bytes
                } finally {
                    if (out !== tile) out.recycle()
                }
            } finally {
                tile.recycle()
            }
        } finally {
            decoder.recycle()
        }
    }
}
