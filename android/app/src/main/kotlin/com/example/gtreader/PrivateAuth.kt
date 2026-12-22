@file:Suppress("DEPRECATION")
package com.example.gtreader

import android.app.Activity
import android.app.KeyguardManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.hardware.fingerprint.FingerprintManager
import android.os.Build
import android.os.CancellationSignal
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** 系统负责采集凭据，只把本次验证是否成功交给 Flutter。 */
class PrivateAuth(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "taletin/private")
    private var pending: MethodChannel.Result? = null
    private var signal: CancellationSignal? = null
    private val requestCode = 5341

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "secure" -> {
                        val flag = WindowManager.LayoutParams.FLAG_SECURE
                        if (call.arguments == true) activity.window.addFlags(flag)
                        else activity.window.clearFlags(flag)
                        result.success(true)
                    }
                    "available" -> result.success(available())
                    "biometric", "recover" -> {
                        if (pending != null) result.success(false)
                        else {
                            pending = result
                            authenticate(call.method == "recover", result)
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: RuntimeException) {
                if (pending === result) finish(result, false) else result.success(false)
            }
        }
    }

    private fun available(): Boolean {
        if (Build.VERSION.SDK_INT >= 29) {
            return activity.getSystemService(BiometricManager::class.java)?.canAuthenticate() ==
                BiometricManager.BIOMETRIC_SUCCESS
        }
        return activity.getSystemService(FingerprintManager::class.java)?.hasEnrolledFingerprints() == true
    }

    private fun authenticate(recover: Boolean, result: MethodChannel.Result) {
        if (recover && Build.VERSION.SDK_INT < 29) {
            val intent = activity.getSystemService(KeyguardManager::class.java)
                ?.createConfirmDeviceCredentialIntent("重设分组密码", null)
            if (intent == null) finish(result, false)
            else activity.startActivityForResult(intent, requestCode)
            return
        }
        val cancel = CancellationSignal()
        signal = cancel
        if (Build.VERSION.SDK_INT >= 28) {
            val builder = BiometricPrompt.Builder(activity)
                .setTitle(if (recover) "重设分组密码" else "解锁分组")
            if (recover && Build.VERSION.SDK_INT >= 30) {
                builder.setAllowedAuthenticators(BiometricManager.Authenticators.BIOMETRIC_WEAK or
                    BiometricManager.Authenticators.DEVICE_CREDENTIAL)
            } else if (recover && Build.VERSION.SDK_INT == 29) {
                builder.setDeviceCredentialAllowed(true)
            } else {
                builder.setNegativeButton("取消", activity.mainExecutor) { _, _ -> finish(result, false) }
            }
            builder.build().authenticate(cancel, activity.mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(auth: BiometricPrompt.AuthenticationResult) =
                        finish(result, true)
                    override fun onAuthenticationError(code: Int, message: CharSequence) =
                        finish(result, false)
                })
        } else {
            val sensor = activity.getSystemService(FingerprintManager::class.java)
                ?: return finish(result, false)
            val dialog = android.app.AlertDialog.Builder(activity).setTitle("请验证指纹")
                .setNegativeButton("取消") { _, _ -> cancel.cancel() }
                .setOnCancelListener { cancel.cancel() }.show()
            sensor.authenticate(null, cancel, 0, object : FingerprintManager.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(auth: FingerprintManager.AuthenticationResult) {
                    dialog.dismiss()
                    finish(result, true)
                }
                override fun onAuthenticationError(code: Int, message: CharSequence) {
                    dialog.dismiss()
                    finish(result, false)
                }
            }, null)
        }
    }

    private fun finish(result: MethodChannel.Result, success: Boolean) {
        if (pending !== result) return
        pending = null
        signal = null
        result.success(success)
    }

    fun onResult(code: Int, status: Int): Boolean {
        if (code != requestCode) return false
        pending?.let { finish(it, status == Activity.RESULT_OK) }
        return true
    }

    fun dispose() {
        signal?.cancel()
        pending?.let { finish(it, false) }
        channel.setMethodCallHandler(null)
    }
}
