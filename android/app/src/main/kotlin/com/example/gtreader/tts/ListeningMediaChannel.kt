package com.example.gtreader.tts

import android.app.ActivityManager
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** 焦点仍由 audio_session 管理。共存时独立监听电话和耳机，生命周期跟随播放。 */
class ListeningMediaChannel(context: Context, messenger: BinaryMessenger, hold: () -> Unit) {
    private val channel = MethodChannel(messenger, "gtreader/listening_media")
    private val handler = Handler(Looper.getMainLooper())
    private val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
    private val interruptions = MixingInterruptions(context, handler) { id ->
        // 系统即将切到扬声器时先在本机按住，随后由同一个听书控制器暂停并保存位置。
        hold()
        channel.invokeMethod("pauseMixing", id)
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "awaitForeground" -> awaitForeground(SystemClock.elapsedRealtime() + 5000, result)
                "watchMixing" -> {
                    val id = call.arguments as Int?
                    if (id == null) {
                        interruptions.stop()
                        result.success(null)
                    } else if (interruptions.start(id)) {
                        result.success(null)
                    } else {
                        result.error("call_active", "响铃或通话期间无法开始听书", null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    @Suppress("DEPRECATION") // API 26 后仍可查询本应用服务。
    private fun awaitForeground(deadline: Long, result: MethodChannel.Result) {
        val ready = manager.getRunningServices(Int.MAX_VALUE).any {
            it.service.className == "com.ryanheise.audioservice.AudioService" && it.foreground
        }
        when {
            ready -> result.success(null)
            SystemClock.elapsedRealtime() >= deadline ->
                result.error("media_not_ready", "后台媒体服务未能启动，请回到应用重试", null)
            else -> handler.postDelayed({ awaitForeground(deadline, result) }, 25)
        }
    }

    fun dispose() {
        interruptions.stop()
        channel.setMethodCallHandler(null)
        handler.removeCallbacksAndMessages(null)
    }
}
