package com.example.gtreader.tts

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioManager
import android.os.Build
import android.os.Handler

/** audio_session 放弃焦点时会同时撤掉耳机广播。共存期间由这里接手。 */
internal class MixingInterruptions(
    private val context: Context,
    private val handler: Handler,
    private val pause: (Int) -> Unit,
) {
    private val audio = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var receiver: BroadcastReceiver? = null
    private var stopWatchingMode: (() -> Unit)? = null

    fun start(id: Int): Boolean {
        stop()
        // 系统响铃、电话、网络通话和通话筛选都使用非普通音频模式。
        if (audio.mode != AudioManager.MODE_NORMAL) return false
        val noisy = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) interrupt()
            }

            fun interrupt() {
                // 已排队的旧回调不能按住下一次播放。
                if (receiver !== this) return
                stop()
                pause(id)
            }
        }
        // 只监听系统保护广播，和普通模式使用相同的有线/蓝牙断开信号。
        context.registerReceiver(noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY))
        receiver = noisy
        try {
            if (Build.VERSION.SDK_INT >= 31) {
                val listener = AudioManager.OnModeChangedListener { mode ->
                    if (mode != AudioManager.MODE_NORMAL) noisy.interrupt()
                }
                audio.addOnModeChangedListener(context.mainExecutor, listener)
                stopWatchingMode = { audio.removeOnModeChangedListener(listener) }
            } else {
                // Android 7～11 没有模式回调。只在共存发声时检查，不申请电话权限。
                val check = object : Runnable {
                    override fun run() {
                        if (receiver !== noisy) return
                        if (audio.mode != AudioManager.MODE_NORMAL) noisy.interrupt()
                        else handler.postDelayed(this, 400)
                    }
                }
                handler.postDelayed(check, 400)
                stopWatchingMode = { handler.removeCallbacks(check) }
            }
            // 注册过程中也可能来电。此时不允许提交第一句。
            if (audio.mode == AudioManager.MODE_NORMAL) return true
            stop()
            return false
        } catch (error: RuntimeException) {
            stop()
            throw error
        }
    }

    fun stop() {
        val old = receiver ?: return
        receiver = null
        context.unregisterReceiver(old)
        stopWatchingMode?.invoke()
        stopWatchingMode = null
    }
}
