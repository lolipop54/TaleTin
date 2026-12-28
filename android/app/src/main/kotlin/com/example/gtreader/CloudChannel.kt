package com.example.gtreader

import android.app.Activity
import android.content.Context
import android.view.View
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.platform.PlatformView
import android.graphics.Bitmap
import android.net.Uri
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.view.WindowManager
import android.webkit.WebView
import android.webkit.WebViewClient
import android.webkit.CookieManager
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import androidx.webkit.ProfileStore
import java.util.UUID
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.json.JSONTokener
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** 授权页独立于原书排版插件。仅返回 OpenList 回调，不读取百度密码和 Cookie。 */
class CloudChannel(activity: Activity, engine: FlutterEngine) {
    private val messenger = engine.dartExecutor.binaryMessenger
    private val channel = MethodChannel(messenger, "taletin/cloud")

    init {
        engine.platformViewsController.registry.registerViewFactory("taletin/baidu", object: PlatformViewFactory(null) {
            override fun create(context: Context, id: Int, args: Any?): PlatformView =
                BaiduLoginView(context, activity, messenger, id)
        })
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "seal","unseal" -> result.success(protect(call.arguments as ByteArray, call.method == "seal"))
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                result.error("cloud", "无法访问网盘授权", null)
            }
        }
    }
    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    private fun protect(input: ByteArray, seal: Boolean): ByteArray {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val alias = "taletin.cloud.v1"
        val key = store.getKey(alias, null) as SecretKey? ?: run {
            check(seal)
            val generator = KeyGenerator.getInstance("AES", "AndroidKeyStore")
            generator.init(KeyGenParameterSpec.Builder(alias,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes("GCM").setEncryptionPaddings("NoPadding").build())
            generator.generateKey()
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        if (seal) {
            cipher.init(Cipher.ENCRYPT_MODE, key)
            return cipher.iv + cipher.doFinal(input)
        }
        cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, input, 0, 12))
        return cipher.doFinal(input, 12, input.size - 12)
    }

}

/** 在 Flutter 的在线连接面板里显示授权页，不启动额外 Activity 或全屏对话框。 */
private class BaiduLoginView(context: Context, private val activity: Activity, messenger: BinaryMessenger, id: Int) : PlatformView {
    private val channel = MethodChannel(messenger, "taletin/baidu/$id")
    private val web = WebView(context)
    private val profile = if (WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) {
        "taletin_baidu_" + UUID.randomUUID().toString()
    } else null
    private var pending: MethodChannel.Result? = null
    private val secure = activity.window.attributes.flags and WindowManager.LayoutParams.FLAG_SECURE != 0

    init {
        // 必须在首次访问 settings 或发起导航之前分配。不能复用上次百度的会话。
        if (profile != null) WebViewCompat.setProfile(web, profile)
        channel.setMethodCallHandler { call, result ->
            if (call.method == "show") {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                result.success(null)
                return@setMethodCallHandler
            }
            val start = call.arguments as? String
            if (call.method != "login" || start == null || !start.startsWith("https://api.oplist.org/baiduyun/requests?")) {
                result.notImplemented()
            } else {
                pending = result
                login(start)
            }
        }
    }
    override fun getView(): View = web

    private fun finish(url: String?) {
        val receiver = pending ?: return
        pending = null
        receiver.success(url)
    }

    override fun dispose() {
        finish(null)
        channel.setMethodCallHandler(null)
        web.stopLoading()
        web.destroy()
        profile?.let { name -> runCatching { ProfileStore.getInstance().deleteProfile(name) } }
        if (!secure) activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
    }

    @Suppress("SetJavaScriptEnabled")
    private fun login(start: String) {
        fun capture(url: String?): Boolean {
            val u = Uri.parse(url ?: return false)
            if (u.scheme != "https" || u.authority != "api.oplist.org" || u.path != "/" || u.fragment.isNullOrEmpty()) return false
            finish(url)
            return true
        }
        web.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
        }
        web.webViewClient = object : WebViewClient() {
            @Deprecated("Used on all supported WebView versions")
            override fun shouldOverrideUrlLoading(view: WebView, url: String): Boolean =
                capture(url) || Uri.parse(url).scheme != "https"
            override fun onPageStarted(view: WebView, url: String, icon: Bitmap?) { capture(url) }
            override fun doUpdateVisitedHistory(view: WebView, url: String?, reload: Boolean) { capture(url) }
            override fun onPageFinished(view: WebView, url: String) {
                if (capture(url) || url != start || pending == null) return
                view.evaluateJavascript("document.body.innerText") { raw ->
                    if (pending == null || view.url != start) return@evaluateJavascript
                    val target = runCatching {
                        JSONObject(JSONTokener(raw).nextValue() as String).getString("text")
                    }.getOrNull()
                    val uri = target?.let { Uri.parse(it) }
                    if (uri?.scheme == "https" && uri.host?.endsWith(".baidu.com") == true) {
                        view.loadUrl(uri.toString())
                    } else {
                        finish("error")
                    }
                }
            }
        }
        if (profile != null) {
            web.loadUrl(start)
            return
        }
        // 老版 WebView 没有 Profile。只过期百度站点的会话，保留其他站点数据。
        val cookies = CookieManager.getInstance()
        val changes = mutableListOf<Pair<String,String>>()
        for (host in listOf("baidu.com", "openapi.baidu.com", "passport.baidu.com", "pan.baidu.com", "www.baidu.com")) {
            val url = "https://$host/"
            cookies.getCookie(url)?.split(';')?.forEach { pair ->
                val name = pair.substringBefore('=').trim()
                if (name.isNotEmpty()) {
                    changes.add(url to "$name=; Max-Age=0; Path=/; Secure")
                    changes.add(url to "$name=; Max-Age=0; Domain=.baidu.com; Path=/; Secure")
                }
            }
        }
        var remaining = changes.size
        if (remaining == 0) web.loadUrl(start)
        for ((url, value) in changes) {
            cookies.setCookie(url, value) {
                remaining--
                if (remaining == 0 && pending != null) web.loadUrl(start)
            }
        }
    }
}
