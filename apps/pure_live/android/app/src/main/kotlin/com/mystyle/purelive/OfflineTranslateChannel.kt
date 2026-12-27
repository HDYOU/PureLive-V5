package com.mystyle.purelive

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import com.google.mlkit.common.model.DownloadConditions
import com.google.mlkit.common.model.RemoteModelManager
import com.google.mlkit.nl.translate.TranslateLanguage
import com.google.mlkit.nl.translate.TranslateRemoteModel
import com.google.mlkit.nl.translate.Translation
import com.google.mlkit.nl.translate.Translator
import com.google.mlkit.nl.translate.TranslatorOptions
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.ProxySelector
import java.net.SocketAddress
import java.net.URI
import java.util.concurrent.ConcurrentHashMap

/**
 * Zero-IPC pre-warmed on-device offline neural translation backed by Google ML Kit
 * (`pure_live/offline_translate`).
 *
 * Optimizations for near-0ms perceived latency:
 * - In-memory cached installed model set (eliminates 10-25ms Play Services IPC per translate call).
 * - Explicit `warmUp(from, to)` on room entry to keep SentencePiece/NMT weights resident in RAM.
 * - Reusable thread-safe `Translator` cache keyed by `from->to`.
 *
 * The model download is the one thing this class cannot do itself: ML Kit asks
 * Play services for the pack. `setDownloadProxy` points that request at the
 * app's own local relay (the same one the open-source packs use), so the pack
 * download obeys 设置 → 代理 instead of the system route; everything else the
 * process sends stays direct.
 */
internal class OfflineTranslateChannel {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val modelManager by lazy { RemoteModelManager.getInstance() }
    private val translators = ConcurrentHashMap<String, Translator>()
    private val installedCache = ConcurrentHashMap.newKeySet<String>()
    private var previousProxySelector: ProxySelector? = null
    private var previousProxyProperties: Map<String, String?> = emptyMap()
    private var proxyInstalled = false
    @Volatile
    private var cacheInitialized = false

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(true)
            "setDownloadProxy" -> {
                val host = call.argument<String>("host")
                val port = call.argument<Int>("port") ?: 0
                result.success(applyDownloadProxy(host, port))
            }
            "listInstalled" -> listInstalled(result)
            "downloadModel" -> {
                val lang = call.argument<String>("lang").orEmpty()
                downloadModel(lang, result)
            }
            "deleteModel" -> {
                val lang = call.argument<String>("lang").orEmpty()
                deleteModel(lang, result)
            }
            "warmUp" -> {
                val from = call.argument<String>("from") ?: "en"
                val to = call.argument<String>("to") ?: "zh"
                warmUp(from, to, result)
            }
            "translate" -> {
                val text = call.argument<String>("text").orEmpty()
                val from = call.argument<String>("from") ?: "auto"
                val to = call.argument<String>("to") ?: "zh"
                val autoDownload = call.argument<Boolean>("autoDownload") ?: false
                translate(text, from, to, autoDownload, result)
            }
            else -> result.notImplemented()
        }
    }

    private fun normalizeLang(raw: String): String? {
        val code = raw.trim().lowercase().substringBefore('-').substringBefore('_')
        return when (code) {
            "zh", "cn", "chs", "cht" -> TranslateLanguage.CHINESE
            "en" -> TranslateLanguage.ENGLISH
            "ja", "jp" -> TranslateLanguage.JAPANESE
            "ko", "kr" -> TranslateLanguage.KOREAN
            "es" -> TranslateLanguage.SPANISH
            "fr" -> TranslateLanguage.FRENCH
            "de" -> TranslateLanguage.GERMAN
            "ru" -> TranslateLanguage.RUSSIAN
            "th" -> TranslateLanguage.THAI
            "vi" -> TranslateLanguage.VIETNAMESE
            "id" -> TranslateLanguage.INDONESIAN
            "pt" -> TranslateLanguage.PORTUGUESE
            "it" -> TranslateLanguage.ITALIAN
            "tr" -> TranslateLanguage.TURKISH
            else -> TranslateLanguage.fromLanguageTag(code)
        }
    }

    private fun detectScriptLang(text: String, targetLang: String): String {
        var kana = 0
        var hangul = 0
        var cyrillic = 0
        var thai = 0
        var cjk = 0
        var latin = 0
        for (ch in text) {
            val code = ch.code
            when {
                code in 0x3040..0x30FF -> kana++
                code in 0xAC00..0xD7AF || code in 0x1100..0x11FF -> hangul++
                code in 0x0400..0x04FF -> cyrillic++
                code in 0x0E00..0x0E7F -> thai++
                code in 0x4E00..0x9FFF -> cjk++
                code in 0x0041..0x007A -> latin++
            }
        }
        return when {
            kana > 0 -> TranslateLanguage.JAPANESE
            hangul > 0 -> TranslateLanguage.KOREAN
            thai > 0 -> TranslateLanguage.THAI
            cyrillic > 0 -> TranslateLanguage.RUSSIAN
            cjk > latin && targetLang != TranslateLanguage.CHINESE -> TranslateLanguage.CHINESE
            else -> TranslateLanguage.ENGLISH
        }
    }

    private fun getTranslator(fromLang: String, toLang: String): Translator {
        val key = "$fromLang->$toLang"
        return translators.computeIfAbsent(key) {
            val options = TranslatorOptions.Builder()
                .setSourceLanguage(fromLang)
                .setTargetLanguage(toLang)
                .build()
            Translation.getClient(options)
        }
    }

    /**
     * Routes pack downloads through `host:port`, or back to the system route
     * when either is missing.
     *
     * Only the market hosts ML Kit fetches from are sent to the proxy: installing
     * a process-wide [ProxySelector] would otherwise reroute unrelated Java HTTP
     * clients (other plugins' `HttpURLConnection`/OkHttp traffic).
     */
    private fun applyDownloadProxy(host: String?, port: Int): Boolean {
        if (host.isNullOrBlank() || port !in 1..65535) {
            restoreDownloadProxy()
            return false
        }
        try {
            if (!proxyInstalled) {
                previousProxySelector = ProxySelector.getDefault()
                previousProxyProperties = PROXY_KEYS.associateWith { System.getProperty(it) }
                ProxySelector.setDefault(MarketProxySelector(host, port))
                proxyInstalled = true
            } else {
                (ProxySelector.getDefault() as? MarketProxySelector)?.update(host, port)
            }
            // Some downloaders read the classic Java properties instead of the
            // selector; keep both in step.
            System.setProperty("http.proxyHost", host)
            System.setProperty("http.proxyPort", port.toString())
            System.setProperty("https.proxyHost", host)
            System.setProperty("https.proxyPort", port.toString())
            return true
        } catch (e: Throwable) {
            // A runtime that refuses a selector keeps downloading on the system
            // route; the Dart side reports the pack as still missing.
            restoreDownloadProxy()
            return false
        }
    }

    private fun restoreDownloadProxy() {
        if (!proxyInstalled) return
        try {
            ProxySelector.setDefault(previousProxySelector ?: ProxySelector.getDefault())
        } catch (_: Throwable) {
        }
        proxyInstalled = false
        previousProxySelector = null
        // Whatever the process had before us, not just "nothing".
        val previous = previousProxyProperties
        previousProxyProperties = emptyMap()
        for (key in PROXY_KEYS) {
            val value = previous[key]
            if (value == null) System.clearProperty(key) else System.setProperty(key, value)
        }
    }

    /**
     * The HTTP proxy for the hosts a pack comes from, direct for everything else.
     */
    private class MarketProxySelector(host: String, port: Int) : ProxySelector() {
        private var proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved(host, port))

        fun update(host: String, port: Int) {
            proxy = Proxy(Proxy.Type.HTTP, InetSocketAddress.createUnresolved(host, port))
        }

        override fun select(uri: URI): List<Proxy> {
            val host = uri.host?.lowercase() ?: return DIRECT
            return if (HOSTS.any { host == it || host.endsWith(".$it") }) listOf(proxy) else DIRECT
        }

        override fun connectFailed(uri: URI, sa: SocketAddress, ioe: IOException) {}

        companion object {
            private val DIRECT = listOf(Proxy.NO_PROXY)
            private val HOSTS = listOf(
                "dl.google.com",
                "redirector.gvt1.com",
                "googleapis.com",
                "gstatic.com",
                "googleusercontent.com",
            )
        }
    }

    private fun listInstalled(result: MethodChannel.Result) {
        modelManager.getDownloadedModels(TranslateRemoteModel::class.java)
            .addOnSuccessListener { models ->
                val langs = models.map { it.language }.sorted()
                installedCache.clear()
                installedCache.addAll(langs)
                installedCache.add(TranslateLanguage.ENGLISH)
                cacheInitialized = true
                postSuccess(result, langs)
            }
            .addOnFailureListener { err ->
                postError(result, "list_failed", err.message ?: "Failed to list offline models")
            }
    }

    private fun downloadModel(rawLang: String, result: MethodChannel.Result) {
        val lang = normalizeLang(rawLang)
        if (lang == null) {
            postError(result, "unsupported_lang", "Unsupported offline language: $rawLang")
            return
        }
        val model = TranslateRemoteModel.Builder(lang).build()
        val conditions = DownloadConditions.Builder().build()
        modelManager.download(model, conditions)
            .addOnSuccessListener {
                installedCache.add(lang)
                cacheInitialized = true
                postSuccess(result, mapOf("lang" to lang, "installed" to true))
            }
            .addOnFailureListener { err ->
                postError(result, "download_failed", err.message ?: "Failed to download offline model ($lang)")
            }
    }

    private fun deleteModel(rawLang: String, result: MethodChannel.Result) {
        val lang = normalizeLang(rawLang)
        if (lang == null) {
            postError(result, "unsupported_lang", "Unsupported offline language: $rawLang")
            return
        }
        translators.entries.removeIf { (k, v) ->
            val match = k.startsWith("$lang->") || k.endsWith("->$lang")
            if (match) v.close()
            match
        }
        val model = TranslateRemoteModel.Builder(lang).build()
        modelManager.deleteDownloadedModel(model)
            .addOnSuccessListener {
                installedCache.remove(lang)
                postSuccess(result, mapOf("lang" to lang, "deleted" to true))
            }
            .addOnFailureListener { err ->
                postError(result, "delete_failed", err.message ?: "Failed to delete offline model ($lang)")
            }
    }

    private fun warmUp(rawFrom: String, rawTo: String, result: MethodChannel.Result) {
        val toLang = normalizeLang(rawTo) ?: TranslateLanguage.CHINESE
        val fromLang = normalizeLang(rawFrom) ?: TranslateLanguage.ENGLISH
        if (fromLang == toLang) {
            postSuccess(result, true)
            return
        }
        fun doWarm() {
            val missing = listOf(fromLang, toLang).filter {
                it != TranslateLanguage.ENGLISH && !installedCache.contains(it)
            }
            if (missing.isNotEmpty()) {
                postSuccess(result, false)
                return
            }
            val translator = getTranslator(fromLang, toLang)
            translator.translate("ok")
                .addOnSuccessListener { postSuccess(result, true) }
                .addOnFailureListener { postSuccess(result, false) }
        }
        if (cacheInitialized) {
            doWarm()
        } else {
            modelManager.getDownloadedModels(TranslateRemoteModel::class.java)
                .addOnSuccessListener { models ->
                    installedCache.clear()
                    installedCache.addAll(models.map { it.language })
                    installedCache.add(TranslateLanguage.ENGLISH)
                    cacheInitialized = true
                    doWarm()
                }
                .addOnFailureListener { postSuccess(result, false) }
        }
    }

    private fun translate(
        text: String,
        rawFrom: String,
        rawTo: String,
        autoDownload: Boolean,
        result: MethodChannel.Result,
    ) {
        val clean = text.trim()
        if (clean.isEmpty()) {
            postSuccess(result, mapOf("text" to "", "sourceLang" to rawFrom, "latencyMs" to 0))
            return
        }
        val toLang = normalizeLang(rawTo) ?: TranslateLanguage.CHINESE
        val fromLang = if (rawFrom.isBlank() || rawFrom.equals("auto", ignoreCase = true)) {
            detectScriptLang(clean, toLang)
        } else {
            normalizeLang(rawFrom) ?: detectScriptLang(clean, toLang)
        }
        if (fromLang == toLang) {
            postSuccess(result, mapOf("text" to clean, "sourceLang" to fromLang, "latencyMs" to 0))
            return
        }

        val startMs = SystemClock.elapsedRealtime()
        val translator = getTranslator(fromLang, toLang)

        fun runInference() {
            translator.translate(clean)
                .addOnSuccessListener { translated ->
                    val elapsed = (SystemClock.elapsedRealtime() - startMs).coerceAtLeast(1)
                    postSuccess(
                        result,
                        mapOf("text" to translated, "sourceLang" to fromLang, "latencyMs" to elapsed.toInt()),
                    )
                }
                .addOnFailureListener { err ->
                    postError(result, "translate_failed", err.message ?: "Offline translation failed")
                }
        }

        if (autoDownload) {
            translator.downloadModelIfNeeded(DownloadConditions.Builder().build())
                .addOnSuccessListener {
                    installedCache.add(fromLang)
                    installedCache.add(toLang)
                    cacheInitialized = true
                    runInference()
                }
                .addOnFailureListener { err ->
                    postError(result, "model_download_failed", err.message ?: "Failed to prepare offline model")
                }
            return
        }

        if (cacheInitialized) {
            val missing = listOf(fromLang, toLang).filter {
                it != TranslateLanguage.ENGLISH && !installedCache.contains(it)
            }
            if (missing.isNotEmpty()) {
                postError(
                    result,
                    "model_not_downloaded",
                    "缺少离线语言包：${missing.joinToString(", ")}，请先在离线模型管理中下载",
                )
            } else {
                runInference()
            }
            return
        }

        modelManager.getDownloadedModels(TranslateRemoteModel::class.java)
            .addOnSuccessListener { models ->
                installedCache.clear()
                installedCache.addAll(models.map { it.language })
                installedCache.add(TranslateLanguage.ENGLISH)
                cacheInitialized = true
                val missing = listOf(fromLang, toLang).filter {
                    it != TranslateLanguage.ENGLISH && !installedCache.contains(it)
                }
                if (missing.isNotEmpty()) {
                    postError(
                        result,
                        "model_not_downloaded",
                        "缺少离线语言包：${missing.joinToString(", ")}，请先在离线模型管理中下载",
                    )
                } else {
                    runInference()
                }
            }
            .addOnFailureListener { err ->
                postError(result, "check_failed", err.message ?: "Failed to check installed models")
            }
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String) {
        mainHandler.post { result.error(code, message, null) }
    }

    private companion object {
        val PROXY_KEYS = listOf("http.proxyHost", "http.proxyPort", "https.proxyHost", "https.proxyPort")
    }

    fun dispose() {
        restoreDownloadProxy()
        translators.values.forEach { it.close() }
        translators.clear()
        installedCache.clear()
        cacheInitialized = false
    }
}
