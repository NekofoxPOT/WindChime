package com.example.linmusic.core.player

import android.content.Context
import com.example.linmusic.core.DataSaveLoad
import com.example.linmusic.core.EventBus
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.NativeUtils
import com.example.linmusic.core.SystemFunction
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import java.io.File
import java.util.Locale
import kotlin.random.Random

/**
 * Mirrors HarmonyOS package/audio_player/class_audio_player.ets
 */
class AudioPlayer(
    private val context: Context,
    val globalConfig: GlobalConfig,
    private val metaManager: MetaManager
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val audioPlayerDir = File(context.filesDir, "audio_player").apply { mkdirs() }
    private val dsdCacheDir = File(audioPlayerDir, "dsd_cache").apply { mkdirs() }
    private val supportDsdFormat = setOf(".dff", ".dsf", ".dst")

    private val systemPlayer = BySystemPlayer(context)
    val linPlayer = ByLinPlayer(context)

    @Volatile private var playerReady = false
    private val likeIdList = mutableListOf<String>()
    private var failedCount = 0
    @Volatile private var targetTimed: Long = 0L
    @Volatile private var writing = false

    // Shared state (matching class_audio_player.ets)
    @Volatile var timedMode: Boolean = false
    @Volatile var playList: MutableList<String> = mutableListOf()
    @Volatile var playListIndex: Int = 0
    @Volatile var playStatus: String = "pause"
    @Volatile var currentTime: Long = 0L
    // 0: 单曲循环, 1: 列表循环, 2: 列表停止, 3: 随机
    @Volatile var playMode: Int = 2
        private set
    @Volatile var isLike: Boolean = false
    @Volatile var likeListPath: MutableList<String> = mutableListOf()

    private fun extWithDot(path: String): String {
        val idx = path.lastIndexOf('.')
        return if (idx >= 0) path.substring(idx).lowercase(Locale.ROOT) else ""
    }

    private fun registerCallbacks() {
        val onReady = { playerReady = true }
        val onStatus: (String) -> Unit = { status -> sendPlayStatus(status) }
        val onTime: (Long) -> Unit = { time -> sendCurrentTime(time) }

        systemPlayer.setCallback(onReady, onStatus, onTime)
        linPlayer.setCallback(onReady, onStatus, onTime)
    }

    suspend fun startUp() {
        audioPlayerDir.mkdirs()
        dsdCacheDir.mkdirs()
        PlaybackService.controller = this
        PlaybackService.start(context)

        registerCallbacks()
        loadData(autoStart = false)
        startTimers()
        SystemFunction.log("音频管理器就绪.")
    }

    private fun startTimers() {
        // Sleep timer loop (1000ms instead of HarmonyOS's 1ms busy interval)
        scope.launch {
            while (isActive) {
                delay(1000L)
                val target = targetTimed
                if (target != 0L) {
                    if (!timedMode && target <= System.currentTimeMillis()) {
                        targetTimed = 0L
                        pause()
                        SystemFunction.notice(context, "计时器暂停了音乐 ╮(′～‵〞)╭")
                    }
                    sendTiming()
                }
            }
        }
        // Auto-save every 30s
        scope.launch {
            while (isActive) {
                delay(30_000L)
                saveData()
            }
        }
    }

    // ---- Broadcasts (712..719) ----
    private fun sendMetadata() {
        val path = playList.getOrNull(playListIndex) ?: return
        scope.launch {
            val meta = metaManager.getMeta(path)
            val (hasCover, coverBmp) = metaManager.getImage(path)
            val (_, coverB64) = metaManager.getImageBase64(path)
            if (meta[0].isNotEmpty()) {
                EventBus.emit(
                    EventBus.EVENT_META,
                    mapOf("meta" to meta, "hasCover" to hasCover, "imageBase64" to coverB64)
                )
                PlaybackService.updateMetadata(
                    title = meta[1][0],
                    artist = meta[1][1],
                    album = meta[1][2],
                    durationMs = meta[0][7].toLongOrNull() ?: 0L,
                    cover = coverBmp
                )
            }
        }
    }

    private fun sendCurrentTime(timeMs: Long) {
        currentTime = timeMs
        EventBus.emit(
            EventBus.EVENT_TIME,
            mapOf("current_time" to timeMs, "current_time_format" to NativeUtils.msToTimes(timeMs))
        )
        PlaybackService.updatePlaybackState(playStatus == "playing", timeMs)
    }

    private fun sendPlayList() {
        EventBus.emit(EventBus.EVENT_PLAY_LIST, mapOf("play_list" to playList.toList()))
    }

    private fun sendPlayListIndex() {
        val idx = if (playList.isEmpty()) 0 else playListIndex
        EventBus.emit(EventBus.EVENT_PLAY_INDEX, mapOf("index" to idx))
    }

    private fun sendPlayStatus(status: String) {
        playStatus = status
        EventBus.emit(EventBus.EVENT_PLAY_STATUS, mapOf("status" to status))
        when (status) {
            "playing" -> PlaybackService.updatePlaybackState(true, currentTime)
            "pause" -> PlaybackService.updatePlaybackState(false, currentTime)
            "complete" -> {
                PlaybackService.updatePlaybackState(false, currentTime)
                complete()
            }
        }
    }

    private fun sendPlayMode(mode: Int) {
        playMode = mode
        EventBus.emit(EventBus.EVENT_PLAY_MODE, mapOf("play_mode" to playMode))
        if (playerReady) {
            val msg = when (playMode) {
                0 -> "单曲循环"
                1 -> "列表循环"
                2 -> "列表停止"
                3 -> "随机"
                else -> ""
            }
            if (msg.isNotEmpty()) SystemFunction.notice(context, msg)
        }
    }

    private fun sendCheckLike() {
        val path = playList.getOrNull(playListIndex) ?: return
        val key = NativeUtils.fileIdentityKey(path)
        val liked = likeIdList.contains(key)
        isLike = liked
        EventBus.emit(EventBus.EVENT_LIKE, mapOf("like" to liked))
    }

    private fun sendTiming() {
        val remaining = if (targetTimed == 0L) 0L else (targetTimed - System.currentTimeMillis()).coerceAtLeast(0L)
        EventBus.emit(EventBus.EVENT_TIMING, mapOf("time" to remaining))
    }

    // ---- Completion logic ----
    private fun complete(next: Boolean = true) {
        if (!next) return
        if (timedMode && targetTimed != 0L && targetTimed <= System.currentTimeMillis()) {
            targetTimed = 0L
            SystemFunction.notice(context, "计时器暂停了音乐 ╮(′～‵〞)╭")
            sendTiming()
            return
        }
        when (playMode) {
            0 -> scope.launch { setAudio(playListIndex) }
            2 -> {
                if (playListIndex >= playList.size - 1) {
                    SystemFunction.notice(context, "最后一首播放完了哦！ξ( ✿＞◡❛)")
                } else {
                    next()
                }
            }
            else -> next()
        }
    }

    // ---- Load & Save ----
    fun saveData() {
        if (globalConfig.reset || writing) return
        writing = true
        try {
            DataSaveLoad.saveArray(playList, File(audioPlayerDir, "play_list.json"))
            DataSaveLoad.saveArray(
                listOf(
                    playListIndex.toString(),
                    currentTime.toString(),
                    playMode.toString(),
                    timedMode.toString(),
                    playStatus
                ),
                File(audioPlayerDir, "audio_player.json")
            )
            SystemFunction.log("audio_player: 数据保存完成!")
        } finally {
            writing = false
        }
    }

    private suspend fun loadData(autoStart: Boolean = false) {
        SystemFunction.log("加载播放数据")
        val tmpPlayList = DataSaveLoad.loadArray(File(audioPlayerDir, "play_list.json"))

        likeIdList.clear()
        likeListPath.clear()
        for (p in DataSaveLoad.loadArray(File(audioPlayerDir, "like.json"))) {
            if (File(p).exists()) {
                likeIdList.add(NativeUtils.fileIdentityKey(p))
                likeListPath.add(p)
            }
        }
        DataSaveLoad.saveArray(likeListPath, File(audioPlayerDir, "like.json"))

        val tmp = DataSaveLoad.loadArray(File(audioPlayerDir, "audio_player.json"))
        if (tmp.size >= 5) {
            sendPlayMode(tmp[2].toIntOrNull() ?: 2)
            timedMode = tmp[3] == "true"
            val savedIdx = tmp[0].toIntOrNull() ?: 0
            val savedTime = if (tmp[4] == "complete") 0L else (tmp[1].toLongOrNull() ?: 0L)
            setStartAudio(tmpPlayList, savedIdx, autoStart, savedTime)
        }
    }

    private suspend fun setStartAudio(list: List<String>, index: Int, autoStart: Boolean, timeMs: Long): Boolean {
        val valid = mutableListOf<String>()
        for (p in list) {
            if (!File(p).exists()) continue
            if (extWithDot(p) in supportDsdFormat && !globalConfig.dsdSupport) continue
            valid.add(p)
        }
        playList = valid
        if (playList.isEmpty()) return false

        val safeIndex = index.coerceIn(0, playList.lastIndex)
        playListIndex = safeIndex
        sendPlayList()
        sendPlayListIndex()

        return loadTrackInternal(safeIndex, autoStart, timeMs)
    }

    private suspend fun loadTrackInternal(index: Int, autoStart: Boolean, timeMs: Long): Boolean {
        val path = playList.getOrNull(index) ?: return false
        if (!File(path).exists()) return false

        // Pause inactive kernel first
        if (globalConfig.playerMode) {
            systemPlayer.reset()
        } else {
            linPlayer.reset()
        }

        val ok: Boolean = if (globalConfig.playerMode) {
            linPlayer.setAudio(path, autoStart, timeMs)
        } else {
            if (extWithDot(path) in supportDsdFormat) {
                if (globalConfig.dsdSupport) {
                    val key = NativeUtils.fileIdentityKey(path)
                    val wavFile = File(dsdCacheDir, "$key.wav")
                    if (!wavFile.exists()) {
                        SystemFunction.notice(context, "这首歌需要加载一下，请耐心等待^v^.")
                        DsdDecoder.dsdToWav(path, wavFile.absolutePath)
                        if (index != playListIndex) return false
                    }
                    systemPlayer.audioSet(wavFile.absolutePath, autoStart, timeMs)
                } else {
                    false
                }
            } else {
                systemPlayer.audioSet(path, autoStart, timeMs)
            }
        }

        if (ok) {
            failedCount = 0
            sendMetadata()
            sendCheckLike()
            sendCurrentTime(timeMs)
        } else {
            SystemFunction.log("$path 播放失败.", "error")
            failedCount++
            if (failedCount >= 3) {
                failedCount = 0
                SystemFunction.notice(context, "怎么失败这么多次 ΩДΩ 罢工了！")
                if (index == playListIndex) complete(false)
            } else {
                SystemFunction.notice(context, "歌曲加载失败了 (੭ ᐕ)੭？ 1s后切换下一首.")
                scope.launch {
                    delay(1000L)
                    if (index == playListIndex) complete(true)
                }
            }
        }
        return ok
    }

    // ---- Public Playback APIs ----
    suspend fun setAudio(index: Int = playListIndex): Boolean {
        if (playList.isEmpty()) return false
        val safe = index.coerceIn(0, playList.lastIndex)
        playListIndex = safe
        sendPlayListIndex()
        return loadTrackInternal(safe, autoStart = true, timeMs = 0L)
    }

    suspend fun setPlayList(list: List<String>, index: Int) {
        if (list.isEmpty()) return
        val valid = mutableListOf<String>()
        for (p in list) {
            if (!File(p).exists()) continue
            if (extWithDot(p) in supportDsdFormat && !globalConfig.dsdSupport) continue
            valid.add(p)
        }
        playList = valid
        if (playList.isEmpty()) return
        val safe = index.coerceIn(0, playList.lastIndex)
        playListIndex = safe
        sendPlayList()
        setAudio(safe)
    }

    fun playing() {
        if (playList.isEmpty()) return
        if (globalConfig.playerMode) linPlayer.playing() else systemPlayer.setPlayStatus(true)
    }

    fun pause(all: Boolean = false) {
        if (playList.isEmpty() && !all) return
        if (all) {
            linPlayer.pause()
            systemPlayer.setPlayStatus(false)
            return
        }
        if (globalConfig.playerMode) linPlayer.pause() else systemPlayer.setPlayStatus(false)
    }

    fun previous() {
        if (playList.isEmpty()) return
        scope.launch {
            if (playMode == 3) {
                if (playList.size == 1) { setAudio(0); return@launch }
                var rnd: Int
                do { rnd = Random.nextInt(playList.size) } while (rnd == playListIndex)
                setAudio(rnd)
            } else {
                if (playListIndex == 0) {
                    SystemFunction.notice(context, "重新回到末尾啦！(ゝ∀･)")
                    setAudio(playList.lastIndex)
                } else {
                    setAudio(playListIndex - 1)
                }
            }
        }
    }

    fun next() {
        if (playList.isEmpty()) return
        scope.launch {
            if (playMode == 3) {
                if (playList.size == 1) { setAudio(0); return@launch }
                var rnd: Int
                do { rnd = Random.nextInt(playList.size) } while (rnd == playListIndex)
                setAudio(rnd)
            } else {
                if (playListIndex >= playList.lastIndex) {
                    SystemFunction.notice(context, "回到开头啦！_(:3 ⌒ﾞ)_")
                    setAudio(0)
                } else {
                    setAudio(playListIndex + 1)
                }
            }
        }
    }

    fun seek(timeMs: Long) {
        if (playList.isEmpty()) return
        if (globalConfig.playerMode) linPlayer.seek(timeMs) else systemPlayer.audioSeek(timeMs)
    }

    fun switchSongs(indexA: Int, indexB: Int) {
        if (indexA !in playList.indices || indexB !in playList.indices) return
        val tmp = playList[indexA]
        playList[indexA] = playList[indexB]
        playList[indexB] = tmp
        if (playListIndex == indexA) playListIndex = indexB
        else if (playListIndex == indexB) playListIndex = indexA
        sendPlayList()
        sendPlayListIndex()
    }

    fun deleteSong(index: Int) {
        if (index !in playList.indices) return
        playList.removeAt(index)
        if (index < playListIndex) {
            playListIndex--
        } else if (index == playListIndex) {
            if (playListIndex >= playList.size) {
                playListIndex = (playList.size - 1).coerceAtLeast(0)
            }
            if (playList.isNotEmpty()) {
                sendPlayList()
                scope.launch { setAudio(playListIndex) }
                return
            } else {
                pause(all = true)
            }
        }
        sendPlayList()
        sendPlayListIndex()
    }

    fun setPlayMode(mode: Int) {
        sendPlayMode(mode)
    }

    fun toggleLike() {
        val path = playList.getOrNull(playListIndex) ?: return
        val key = NativeUtils.fileIdentityKey(path)
        val idx = likeIdList.indexOf(key)
        if (idx >= 0) {
            likeIdList.removeAt(idx)
            likeListPath.removeAt(idx)
        } else {
            SystemFunction.notice(context, "(*´∀`)~♥")
            likeIdList.add(key)
            likeListPath.add(path)
        }
        sendCheckLike()
        DataSaveLoad.saveArray(likeListPath, File(audioPlayerDir, "like.json"))
    }

    fun setTiming(timeMs: Long) {
        if (timeMs <= 0L) {
            targetTimed = 0L
            sendTiming()
            return
        }
        targetTimed = System.currentTimeMillis() + timeMs
        sendTiming()
    }

    fun getTiming(): Long {
        if (targetTimed == 0L) return 0L
        return (targetTimed - System.currentTimeMillis()).coerceAtLeast(0L)
    }

    suspend fun resetData() {
        val wasPlaying = playStatus == "playing"
        pause(all = true)
        saveData()
        loadData(autoStart = wasPlaying)
    }

    fun setPlayerMode(mode: Boolean) {
        globalConfig.playerMode = mode
        globalConfig.saveData()
        scope.launch { resetData() }
    }

    fun setDsd(enabled: Boolean) {
        globalConfig.dsdSupport = enabled
        globalConfig.saveData()
        scope.launch { resetData() }
    }

    fun release() {
        saveData()
        systemPlayer.reset()
        linPlayer.reset()
    }
}
