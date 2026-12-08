package com.example.linmusic.ui

import android.content.Context
import android.media.AudioManager
import android.os.Handler
import android.os.Looper
import android.webkit.JavascriptInterface
import android.webkit.WebView
import com.example.linmusic.core.DataSaveLoad
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.SystemFunction
import com.example.linmusic.core.files.FilesManager
import com.example.linmusic.core.player.AudioPlayer
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import kotlin.math.roundToInt

/**
 * Mirrors HarmonyOS pages/ui/web_ui.ets registerJavaScriptProxy("ark", [...])
 */
class ArkWebBridge(
    private val context: Context,
    private val webView: WebView,
    private val filesManager: FilesManager,
    private val audioPlayer: AudioPlayer,
    private val metaManager: MetaManager,
    private val onReady: () -> Unit,
    private val onOpenSetting: () -> Unit,
    private val onAddExternalSongs: () -> Unit,
    private val onBackDesktop: () -> Unit,
    private val onSetWindowColor: (String) -> Unit,
    private val onVolumePanelToggle: (Boolean) -> Unit
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val glassUiDataDir = File(context.filesDir, "ui/web/data/glass_ui").apply { mkdirs() }

    private fun evalJs(js: String) {
        mainHandler.post {
            try {
                webView.evaluateJavascript(js, null)
            } catch (e: Exception) {
                SystemFunction.log("evalJs error: $e", "error")
            }
        }
    }

    private fun resolveAsync(cbId: Int, jsonValue: String) {
        evalJs("window.__arkResolve($cbId, $jsonValue);")
    }

    private fun listToJson(list: List<String>): String {
        val arr = JSONArray()
        for (s in list) arr.put(s)
        return arr.toString()
    }

    private fun nestedListToJson(list: List<List<String>>): String {
        val outer = JSONArray()
        for (sub in list) {
            val inner = JSONArray()
            for (s in sub) inner.put(s)
            outer.put(inner)
        }
        return outer.toString()
    }

    private fun jsonToStringList(json: String): List<String> {
        return try {
            val arr = JSONArray(json)
            List(arr.length()) { arr.optString(it, "") }
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun getNormalizedMusicVolume(): Int {
        val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val cur = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        return ((cur.toFloat() / max.toFloat()) * 15f).roundToInt().coerceIn(0, 15)
    }

    // ---- 基础功能类 ----
    @JavascriptInterface
    fun ready() {
        SystemFunction.log("页面准备完成.")
        mainHandler.post { onReady() }
    }

    @JavascriptInterface
    fun vib() {
        SystemFunction.vib(context)
    }

    @JavascriptInterface
    fun setVol(level: Int) {
        when (level) {
            -1 -> {
                mainHandler.post { onVolumePanelToggle(true) }
                evalJs("set_vol(${getNormalizedMusicVolume()})")
            }
            -2 -> {
                mainHandler.post { onVolumePanelToggle(false) }
            }
            in 0..15 -> {
                val max = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
                val target = ((level / 15f) * max).roundToInt().coerceIn(0, max)
                audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, target, 0)
                evalJs("set_vol($level)")
                SystemFunction.vib(context)
            }
        }
    }

    @JavascriptInterface
    fun saveData(jsonData: String, name: String) {
        val list = jsonToStringList(jsonData)
        DataSaveLoad.saveArray(list, File(glassUiDataDir, "$name.json"))
    }

    @JavascriptInterface
    fun loadData(name: String): String {
        val list = DataSaveLoad.loadArray(File(glassUiDataDir, "$name.json"))
        return listToJson(list)
    }

    @JavascriptInterface
    fun backDesktop() {
        mainHandler.post { onBackDesktop() }
    }

    // ---- 播控功能类 ----
    @JavascriptInterface
    fun setPlayList(jsonList: String, index: Int) {
        val list = jsonToStringList(jsonList)
        scope.launch { audioPlayer.setPlayList(list, index) }
    }

    @JavascriptInterface
    fun switchSong(index: Int) {
        scope.launch { audioPlayer.setAudio(index) }
    }

    @JavascriptInterface
    fun playing() { audioPlayer.playing() }

    @JavascriptInterface
    fun pause() { audioPlayer.pause() }

    @JavascriptInterface
    fun previous() { audioPlayer.previous() }

    @JavascriptInterface
    fun next() { audioPlayer.next() }

    @JavascriptInterface
    fun seek(timeMs: Long) { audioPlayer.seek(timeMs) }

    @JavascriptInterface
    fun setPlayMode(mode: Int) { audioPlayer.setPlayMode(mode) }

    @JavascriptInterface
    fun toggleLike() { audioPlayer.toggleLike() }

    @JavascriptInterface
    fun switchSongs(indexA: Int, indexB: Int) { audioPlayer.switchSongs(indexA, indexB) }

    @JavascriptInterface
    fun deleteSong(index: Int) { audioPlayer.deleteSong(index) }

    // ---- 状态获取类 ----
    @JavascriptInterface
    fun getPlayingMetaAsync(cbId: Int) {
        scope.launch {
            val path = audioPlayer.playList.getOrNull(audioPlayer.playListIndex).orEmpty()
            val meta = if (path.isNotEmpty()) metaManager.getMeta(path) else listOf(emptyList(), emptyList())
            resolveAsync(cbId, nestedListToJson(meta))
        }
    }

    @JavascriptInterface
    fun getPlayingTime(): Long = audioPlayer.currentTime

    @JavascriptInterface
    fun getPlayingPlayList(): String = listToJson(audioPlayer.playList)

    @JavascriptInterface
    fun getPlayingIndex(): Int = if (audioPlayer.playList.isEmpty()) 0 else audioPlayer.playListIndex

    @JavascriptInterface
    fun getPlayingStatus(): String = audioPlayer.playStatus

    @JavascriptInterface
    fun getLike(): Boolean = audioPlayer.isLike

    @JavascriptInterface
    fun getPlayMode(): Int = audioPlayer.playMode

    // ---- 媒体管理类 ----
    @JavascriptInterface
    fun getMetaAsync(cbId: Int, path: String) {
        scope.launch {
            val meta = metaManager.getMeta(path)
            resolveAsync(cbId, nestedListToJson(meta))
        }
    }

    @JavascriptInterface
    fun getImageAsync(cbId: Int, path: String) {
        scope.launch {
            val (hasCover, b64) = metaManager.getImageBase64(path)
            resolveAsync(cbId, "[$hasCover, ${JSONObject.quote(b64)}]")
        }
    }

    @JavascriptInterface
    fun getAllSongs(): String = listToJson(filesManager.allSongsList)

    @JavascriptInterface
    fun getExternalSongs(): String = listToJson(filesManager.externalSongsList)

    @JavascriptInterface
    fun getLikeSongs(): String = listToJson(audioPlayer.likeListPath)

    @JavascriptInterface
    fun getHrSongs(): String = listToJson(filesManager.hrSongsList)

    @JavascriptInterface
    fun getDsdSongs(): String = listToJson(filesManager.dsdSongsList)

    @JavascriptInterface
    fun getDirSongs(path: String): String = nestedListToJson(filesManager.getDir(path))

    @JavascriptInterface
    fun getPlayListSongs(name: String): String {
        val list = if (name.isEmpty()) filesManager.playList.keys.toList() else filesManager.playList[name].orEmpty()
        return listToJson(list)
    }

    @JavascriptInterface
    fun getArtistSongs(name: String): String {
        val list = if (name.isEmpty()) filesManager.artistList.keys.toList() else filesManager.artistList[name].orEmpty()
        return listToJson(list)
    }

    @JavascriptInterface
    fun getAlbumSongs(name: String): String {
        val list = if (name.isEmpty()) filesManager.albumList.keys.toList() else filesManager.albumList[name].orEmpty()
        return listToJson(list)
    }

    @JavascriptInterface
    fun getAlbumArtistSongs(name: String): String {
        val list = if (name.isEmpty()) filesManager.albumArtistList.keys.toList() else filesManager.albumArtistList[name].orEmpty()
        return listToJson(list)
    }

    @JavascriptInterface
    fun getGenreSongs(name: String): String {
        val list = if (name.isEmpty()) filesManager.genreList.keys.toList() else filesManager.genreList[name].orEmpty()
        return listToJson(list)
    }

    // ---- 设置类 ----
    @JavascriptInterface
    fun openSetting() { mainHandler.post { onOpenSetting() } }

    @JavascriptInterface
    fun addExternalSongs() { mainHandler.post { onAddExternalSongs() } }

    @JavascriptInterface
    fun delExternalSongs(jsonList: String) {
        val list = jsonToStringList(jsonList)
        scope.launch { filesManager.delExternalSongs(list) }
    }

    @JavascriptInterface
    fun scanData(fast: Boolean) {
        scope.launch { filesManager.scanData(fast) }
    }

    @JavascriptInterface
    fun setTiming(timeMs: Long) { audioPlayer.setTiming(timeMs) }

    @JavascriptInterface
    fun setTimedMode(status: Boolean) { audioPlayer.timedMode = status }

    @JavascriptInterface
    fun getTiming(): Long = audioPlayer.getTiming()

    @JavascriptInterface
    fun getTimedMode(): Boolean = audioPlayer.timedMode

    // ---- 工具类 ----
    @JavascriptInterface
    fun getPixelLightAsync(cbId: Int, path: String) {
        scope.launch {
            val light = metaManager.getPixelLight(path)
            resolveAsync(cbId, light.toString())
        }
    }

    @JavascriptInterface
    fun getPixelColorAsync(cbId: Int, path: String) {
        scope.launch {
            val hex = metaManager.getPixelColor(path)
            resolveAsync(cbId, JSONObject.quote(hex))
        }
    }

    @JavascriptInterface
    fun getPixelDominantAsync(cbId: Int, path: String) {
        scope.launch {
            val colors = metaManager.getPixelDominant(path)
            resolveAsync(cbId, listToJson(colors))
        }
    }

    @JavascriptInterface
    fun setWindowColor(value: String) {
        if (Regex("^#[0-9a-fA-F]{6}$").matches(value)) {
            mainHandler.post { onSetWindowColor(value) }
        }
    }

    fun destroy() {
        scope.cancel()
    }
}
