package com.example.linmusic.core.player

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import com.example.linmusic.core.SystemFunction
import java.io.File

/**
 * Mirrors HarmonyOS package/audio_player/by_av_player.ets (Official/System kernel)
 */
class BySystemPlayer(private val context: Context) {

    private var mediaPlayer: MediaPlayer? = null
    private var prepared = false
    private var autoStart = false
    private var startTimeMs = 0L

    private var onReadyCallback: (() -> Unit)? = null
    private var onStatusUpdate: ((String) -> Unit)? = null
    private var onTimeUpdate: ((Long) -> Unit)? = null

    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focusRequest: AudioFocusRequest? = null

    private val handler = Handler(Looper.getMainLooper())
    private val timeTicker = object : Runnable {
        override fun run() {
            val mp = mediaPlayer
            if (mp != null && prepared) {
                try {
                    if (mp.isPlaying) {
                        onTimeUpdate?.invoke(mp.currentPosition.toLong())
                        handler.postDelayed(this, 250L)
                        return
                    }
                } catch (_: Exception) {
                }
            }
        }
    }

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                SystemFunction.log("av_player: 被中断了！")
                setPlayStatus(false)
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                try { mediaPlayer?.setVolume(0.3f, 0.3f) } catch (_: Exception) {}
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                try { mediaPlayer?.setVolume(1.0f, 1.0f) } catch (_: Exception) {}
            }
        }
    }

    fun setCallback(
        onReady: () -> Unit,
        onStatus: (String) -> Unit,
        onTime: (Long) -> Unit
    ) {
        onReadyCallback = onReady
        onStatusUpdate = onStatus
        onTimeUpdate = onTime
    }

    private fun requestFocus(): Boolean {
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
            .build()
        val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(attrs)
            .setOnAudioFocusChangeListener(focusChangeListener)
            .build()
        focusRequest = req
        return audioManager.requestAudioFocus(req) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
    }

    private fun abandonFocus() {
        focusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
    }

    @Synchronized
    fun audioSet(path: String, autoStart: Boolean = true, timeMs: Long = 0L): Boolean {
        this.autoStart = autoStart
        this.startTimeMs = timeMs
        if (!File(path).exists()) return false

        releaseInternal()

        return try {
            val mp = MediaPlayer()
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            mp.setDataSource(path)
            mp.setOnPreparedListener { player ->
                prepared = true
                if (startTimeMs > 0L) {
                    try { player.seekTo(startTimeMs.toInt()) } catch (_: Exception) {}
                }
                SystemFunction.log("av_player: audio准备就绪。")
                onReadyCallback?.invoke()
                if (this.autoStart) {
                    if (requestFocus()) {
                        player.start()
                        onStatusUpdate?.invoke("playing")
                        handler.removeCallbacks(timeTicker)
                        handler.post(timeTicker)
                    }
                } else {
                    onStatusUpdate?.invoke("pause")
                }
            }
            mp.setOnCompletionListener {
                handler.removeCallbacks(timeTicker)
                SystemFunction.log("av_player: audio播放完了。")
                onStatusUpdate?.invoke("complete")
            }
            mp.setOnSeekCompleteListener { player ->
                try {
                    onTimeUpdate?.invoke(player.currentPosition.toLong())
                } catch (_: Exception) {}
            }
            mp.setOnErrorListener { _, what, extra ->
                handler.removeCallbacks(timeTicker)
                SystemFunction.log("av_player出现错误: what=$what extra=$extra", "error")
                prepared = false
                true
            }
            mediaPlayer = mp
            mp.prepareAsync()
            true
        } catch (e: Exception) {
            SystemFunction.log("av_player加载失败: $e", "error")
            releaseInternal()
            false
        }
    }

    @Synchronized
    fun setPlayStatus(play: Boolean) {
        val mp = mediaPlayer ?: return
        if (!prepared) return
        try {
            if (play) {
                if (requestFocus()) {
                    mp.start()
                    onStatusUpdate?.invoke("playing")
                    handler.removeCallbacks(timeTicker)
                    handler.post(timeTicker)
                }
            } else {
                if (mp.isPlaying) {
                    mp.pause()
                }
                handler.removeCallbacks(timeTicker)
                onStatusUpdate?.invoke("pause")
            }
        } catch (e: Exception) {
            SystemFunction.log("av_player play/pause error: $e", "error")
        }
    }

    @Synchronized
    fun audioSeek(timeMs: Long) {
        val mp = mediaPlayer ?: return
        if (!prepared) return
        try {
            mp.seekTo(timeMs.toInt().coerceAtLeast(0))
            onTimeUpdate?.invoke(timeMs.coerceAtLeast(0L))
        } catch (_: Exception) {
        }
    }

    @Synchronized
    fun reset() {
        releaseInternal()
    }

    private fun releaseInternal() {
        handler.removeCallbacks(timeTicker)
        prepared = false
        try {
            mediaPlayer?.let { mp ->
                try { if (mp.isPlaying) mp.stop() } catch (_: Exception) {}
                mp.release()
            }
        } catch (_: Exception) {}
        mediaPlayer = null
        abandonFocus()
    }
}
