package com.example.linmusic.ui

import android.annotation.SuppressLint
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Color
import android.media.AudioManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.ConsoleMessage
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import com.example.linmusic.R
import com.example.linmusic.core.EventBus
import com.example.linmusic.core.EventBusListener
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.SystemFunction
import com.example.linmusic.core.files.FilesManager
import com.example.linmusic.core.player.AudioPlayer
import org.json.JSONArray
import org.json.JSONObject
import java.util.Locale

private const val ASSET_HOST = "appassets.androidplatform.net"
private const val ASSET_PREFIX = "/assets/"

private fun guessMimeType(path: String): String {
    return when (path.substringAfterLast('.', "").lowercase(Locale.ROOT)) {
        "html", "htm" -> "text/html"
        "js", "mjs" -> "application/javascript"
        "css" -> "text/css"
        "svg" -> "image/svg+xml"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "gif" -> "image/gif"
        "webp" -> "image/webp"
        "json" -> "application/json"
        "woff" -> "font/woff"
        "woff2" -> "font/woff2"
        "ttf" -> "font/ttf"
        else -> "application/octet-stream"
    }
}

private fun serveAsset(context: Context, uri: Uri): WebResourceResponse? {
    if (uri.host != ASSET_HOST) return null
    val rawPath = uri.path ?: return null
    if (!rawPath.startsWith(ASSET_PREFIX)) return null
    val assetPath = Uri.decode(rawPath.removePrefix(ASSET_PREFIX)).trimStart('/')
    return try {
        val stream = context.assets.open(assetPath)
        val mime = guessMimeType(assetPath)
        val encoding = if (mime.startsWith("text/") || mime == "application/javascript" || mime == "application/json" || mime == "image/svg+xml") "UTF-8" else null
        WebResourceResponse(mime, encoding, stream)
    } catch (e: Exception) {
        SystemFunction.log("Asset load failed ($assetPath): $e", "error")
        null
    }
}

/**
 * Mirrors HarmonyOS pages/ui/web_ui.ets
 * Hosts glass_ui WebView with same-origin asset interceptor, ArkWebBridge, EventBus push, and hardware volume sync.
 */
@SuppressLint("SetJavaScriptEnabled")
@Composable
fun WebUiScreen(
    filesManager: FilesManager,
    audioPlayer: AudioPlayer,
    metaManager: MetaManager,
    onOpenSetting: () -> Unit,
    onAddExternalSongs: () -> Unit,
    onBackDesktop: () -> Unit,
    onSetWindowColor: (String) -> Unit
) {
    val context = LocalContext.current
    val mainHandler = remember { Handler(Looper.getMainLooper()) }
    var ready by remember { mutableStateOf(false) }
    var listenVolume by remember { mutableStateOf(false) }

    val webViewHolder = remember { arrayOfNulls<WebView>(1) }
    val bridgeHolder = remember { arrayOfNulls<ArkWebBridge>(1) }

    fun pushJs(js: String) {
        mainHandler.post {
            webViewHolder[0]?.evaluateJavascript(js, null)
        }
    }

    // EventBus subscriptions mirroring web_ui.ets switch_emitter
    DisposableEffect(Unit) {
        val onMeta: EventBusListener = { data ->
            @Suppress("UNCHECKED_CAST")
            val meta = data["meta"] as? List<List<String>>
            val imgB64 = data["imageBase64"] as? String
            if (meta != null) {
                val outer = JSONArray()
                for (sub in meta) {
                    val inner = JSONArray()
                    for (s in sub) inner.put(s)
                    outer.put(inner)
                }
                pushJs("set_meta($outer)")
            }
            if (imgB64 != null) {
                pushJs("set_image(${JSONObject.quote(imgB64)})")
            }
        }
        val onTime: EventBusListener = { data ->
            val t = (data["current_time"] as? Number)?.toLong() ?: 0L
            val fmt = (data["current_time_format"] as? String) ?: "0:00"
            pushJs("set_current_time($t); set_current_time_format(${JSONObject.quote(fmt)});")
        }
        val onPlayList: EventBusListener = { data ->
            @Suppress("UNCHECKED_CAST")
            val list = data["play_list"] as? List<String> ?: emptyList()
            val arr = JSONArray()
            for (s in list) arr.put(s)
            pushJs("set_playing_list($arr)")
        }
        val onPlayIndex: EventBusListener = { data ->
            val idx = (data["index"] as? Number)?.toInt() ?: 0
            pushJs("set_playing_index($idx)")
        }
        val onStatus: EventBusListener = { data ->
            val st = (data["status"] as? String) ?: "pause"
            pushJs("set_play_status(${JSONObject.quote(st)})")
        }
        val onMode: EventBusListener = { data ->
            val mode = (data["play_mode"] as? Number)?.toInt() ?: 2
            pushJs("set_play_mode($mode)")
        }
        val onLike: EventBusListener = { data ->
            val liked = (data["like"] as? Boolean) ?: false
            pushJs("set_like($liked)")
        }
        val onTiming: EventBusListener = { data ->
            val time = (data["time"] as? Number)?.toLong() ?: 0L
            pushJs("set_timing_time($time)")
        }
        val onSongsUpdate: EventBusListener = {
            pushJs("songs_update()")
        }
        val onBackGesture: EventBusListener = {
            SystemFunction.log("收到手势信号")
            pushJs("back_gesture_signal()")
        }

        EventBus.on(EventBus.EVENT_META, onMeta)
        EventBus.on(EventBus.EVENT_TIME, onTime)
        EventBus.on(EventBus.EVENT_PLAY_LIST, onPlayList)
        EventBus.on(EventBus.EVENT_PLAY_INDEX, onPlayIndex)
        EventBus.on(EventBus.EVENT_PLAY_STATUS, onStatus)
        EventBus.on(EventBus.EVENT_PLAY_MODE, onMode)
        EventBus.on(EventBus.EVENT_LIKE, onLike)
        EventBus.on(EventBus.EVENT_TIMING, onTiming)
        EventBus.on(EventBus.EVENT_SONGS_UPDATE, onSongsUpdate)
        EventBus.on(EventBus.EVENT_BACK_GESTURE, onBackGesture)

        onDispose {
            EventBus.off(EventBus.EVENT_META, onMeta)
            EventBus.off(EventBus.EVENT_TIME, onTime)
            EventBus.off(EventBus.EVENT_PLAY_LIST, onPlayList)
            EventBus.off(EventBus.EVENT_PLAY_INDEX, onPlayIndex)
            EventBus.off(EventBus.EVENT_PLAY_STATUS, onStatus)
            EventBus.off(EventBus.EVENT_PLAY_MODE, onMode)
            EventBus.off(EventBus.EVENT_LIKE, onLike)
            EventBus.off(EventBus.EVENT_TIMING, onTiming)
            EventBus.off(EventBus.EVENT_SONGS_UPDATE, onSongsUpdate)
            EventBus.off(EventBus.EVENT_BACK_GESTURE, onBackGesture)
            bridgeHolder[0]?.destroy()
            webViewHolder[0]?.destroy()
        }
    }

    // Listen to system hardware volume button changes when volume slider is expanded
    DisposableEffect(listenVolume) {
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (listenVolume && intent?.action == "android.media.VOLUME_CHANGED_ACTION") {
                    val streamType = intent.getIntExtra("android.media.EXTRA_VOLUME_STREAM_TYPE", -1)
                    if (streamType == AudioManager.STREAM_MUSIC) {
                        val norm = bridgeHolder[0]?.getNormalizedMusicVolume() ?: 0
                        pushJs("set_vol($norm)")
                        SystemFunction.vib(context)
                    }
                }
            }
        }
        val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
        context.registerReceiver(receiver, filter)
        onDispose {
            try { context.unregisterReceiver(receiver) } catch (_: Exception) {}
        }
    }

    Box(modifier = Modifier.fillMaxSize()) {
        AndroidView(
            modifier = Modifier.fillMaxSize(),
            factory = { ctx ->
                WebView(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                    setBackgroundColor(Color.BLACK)
                    overScrollMode = WebView.OVER_SCROLL_NEVER
                    isVerticalScrollBarEnabled = false
                    isHorizontalScrollBarEnabled = false

                    settings.apply {
                        javaScriptEnabled = true
                        domStorageEnabled = true
                        allowFileAccess = false
                        allowContentAccess = false
                        builtInZoomControls = false
                        displayZoomControls = false
                        setSupportZoom(false)
                        mediaPlaybackRequiresUserGesture = false
                        cacheMode = WebSettings.LOAD_DEFAULT
                    }

                    val bridge = ArkWebBridge(
                        context = ctx,
                        webView = this,
                        filesManager = filesManager,
                        audioPlayer = audioPlayer,
                        metaManager = metaManager,
                        onReady = { ready = true },
                        onOpenSetting = onOpenSetting,
                        onAddExternalSongs = onAddExternalSongs,
                        onBackDesktop = onBackDesktop,
                        onSetWindowColor = onSetWindowColor,
                        onVolumePanelToggle = { active -> listenVolume = active }
                    )
                    bridgeHolder[0] = bridge
                    addJavascriptInterface(bridge, "_arkNative")

                    webViewClient = object : WebViewClient() {
                        override fun shouldInterceptRequest(
                            view: WebView,
                            request: WebResourceRequest
                        ): WebResourceResponse? {
                            return serveAsset(ctx, request.url)
                        }
                    }

                    webChromeClient = object : WebChromeClient() {
                        override fun onConsoleMessage(consoleMessage: ConsoleMessage): Boolean {
                            SystemFunction.log(
                                "[WebUI] ${consoleMessage.message()} (${consoleMessage.sourceId()}:${consoleMessage.lineNumber()})"
                            )
                            return true
                        }
                    }

                    webViewHolder[0] = this
                    loadUrl("https://$ASSET_HOST${ASSET_PREFIX}ui/web_ui/glass_ui/play_taskbar_index.html")
                }
            }
        )

        // Splash overlay matching web_ui.ets (!ready)
        AnimatedVisibility(
            visible = !ready,
            exit = fadeOut(animationSpec = tween(500))
        ) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(androidx.compose.ui.graphics.Color.White),
                contentAlignment = Alignment.Center
            ) {
                Image(
                    painter = painterResource(id = R.drawable.icon_white),
                    contentDescription = "铃音",
                    modifier = Modifier.size(120.dp)
                )
            }
        }
    }
}
