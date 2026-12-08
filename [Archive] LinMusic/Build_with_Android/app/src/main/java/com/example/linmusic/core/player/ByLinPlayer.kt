package com.example.linmusic.core.player

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.example.linmusic.core.SystemFunction
import java.io.File
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Mirrors HarmonyOS package/audio_player/by_ffmpeg_player.ets + ffmpeg_player.cpp ("风铃内核").
 * Streams decoded PCM (MediaCodec for PCM/lossless/lossy OR DsdDecoder for .dsf/.dff)
 * through BiquadEq (10-band GEQ/PEQ) directly into Android AudioTrack.
 */
class ByLinPlayer(private val context: Context) {

    val eq = BiquadEq()

    private var onReadyCallback: (() -> Unit)? = null
    private var onStatusUpdate: ((String) -> Unit)? = null
    private var onTimeUpdate: ((Long) -> Unit)? = null

    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var focusRequest: AudioFocusRequest? = null

    private val stopRequested = AtomicBoolean(false)
    private val isPlayingFlag = AtomicBoolean(false)
    private val seekTargetMs = AtomicLong(-1L)
    private val currentPosMs = AtomicLong(0L)

    @Volatile private var workerThread: Thread? = null
    @Volatile private var activeTrack: AudioTrack? = null
    private val pauseLock = Object()

    private val focusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_LOSS,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> pause()
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                try { activeTrack?.setVolume(0.3f) } catch (_: Exception) {}
            }
            AudioManager.AUDIOFOCUS_GAIN -> {
                try { activeTrack?.setVolume(1.0f) } catch (_: Exception) {}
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
    fun setAudio(path: String, autoStart: Boolean = true, timeMs: Long = 0L): Boolean {
        val file = File(path)
        if (!file.exists()) return false

        stopWorker()

        stopRequested.set(false)
        seekTargetMs.set(if (timeMs > 0L) timeMs else -1L)
        currentPosMs.set(timeMs.coerceAtLeast(0L))
        isPlayingFlag.set(autoStart)

        val ext = file.extension.lowercase(Locale.ROOT)
        val isDsd = ext == "dsf" || ext == "dff"

        // Quick probe before starting thread
        if (isDsd) {
            val probe = DsdDecoder(path)
            if (!probe.open()) return false
            probe.close()
        } else {
            val probeExtractor = MediaExtractor()
            val ok = try {
                probeExtractor.setDataSource(path)
                (0 until probeExtractor.trackCount).any {
                    (probeExtractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME) ?: "").startsWith("audio/")
                }
            } catch (_: Exception) {
                false
            } finally {
                try { probeExtractor.release() } catch (_: Exception) {}
            }
            if (!ok) return false
        }

        val thread = Thread({
            if (isDsd) {
                runDsdLoop(path, autoStart, timeMs)
            } else {
                runMediaCodecLoop(path, autoStart, timeMs)
            }
        }, "LinPlayerThread")
        workerThread = thread
        thread.start()
        return true
    }

    private fun createAudioTrack(sampleRate: Int, channels: Int): AudioTrack {
        val channelMask = when (channels) {
            1 -> AudioFormat.CHANNEL_OUT_MONO
            2 -> AudioFormat.CHANNEL_OUT_STEREO
            4 -> AudioFormat.CHANNEL_OUT_QUAD
            6 -> AudioFormat.CHANNEL_OUT_5POINT1
            else -> AudioFormat.CHANNEL_OUT_STEREO
        }
        val minBuf = AudioTrack.getMinBufferSize(sampleRate, channelMask, AudioFormat.ENCODING_PCM_FLOAT)
        val bufSize = maxOf(minBuf * 2, sampleRate * channels * 4 / 10)
        return AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_FLOAT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(channelMask)
                    .build()
            )
            .setBufferSizeInBytes(bufSize)
            .setTransferMode(AudioTrack.MODE_STREAM)
            .build()
    }

    private fun waitWhilePaused(track: AudioTrack?) {
        synchronized(pauseLock) {
            while (!isPlayingFlag.get() && !stopRequested.get()) {
                try {
                    if (track?.playState == AudioTrack.PLAYSTATE_PLAYING) {
                        track.pause()
                    }
                } catch (_: Exception) {}
                try {
                    pauseLock.wait(100L)
                } catch (_: InterruptedException) {
                    break
                }
            }
        }
        if (!stopRequested.get() && isPlayingFlag.get()) {
            try {
                if (track?.playState != AudioTrack.PLAYSTATE_PLAYING) {
                    track?.play()
                }
            } catch (_: Exception) {}
        }
    }

    private fun runDsdLoop(path: String, autoStart: Boolean, startTimeMs: Long) {
        val decoder = DsdDecoder(path)
        var track: AudioTrack? = null
        try {
            if (!decoder.open(targetOutRate = 88200)) return
            val sr = decoder.outputSampleRate
            val ch = decoder.channels
            track = createAudioTrack(sr, ch)
            activeTrack = track

            if (startTimeMs > 0L) decoder.seekMs(startTimeMs)
            var framesPlayed = (startTimeMs * sr) / 1000L
            seekTargetMs.set(-1L)

            eq.resetHistory()
            onReadyCallback?.invoke()

            if (autoStart) {
                requestFocus()
                track.play()
                onStatusUpdate?.invoke("playing")
            } else {
                onStatusUpdate?.invoke("pause")
            }

            val floatBuf = FloatArray(2048 * ch)
            var lastReport = 0L
            var endedNaturally = false

            while (!stopRequested.get()) {
                waitWhilePaused(track)
                if (stopRequested.get()) break

                val seekMs = seekTargetMs.getAndSet(-1L)
                if (seekMs >= 0L) {
                    track.pause()
                    track.flush()
                    decoder.seekMs(seekMs)
                    eq.resetHistory()
                    framesPlayed = (seekMs * sr) / 1000L
                    currentPosMs.set(seekMs)
                    onTimeUpdate?.invoke(seekMs)
                    if (isPlayingFlag.get()) track.play()
                }

                val frames = decoder.readFrames(floatBuf, 2048)
                if (frames <= 0) {
                    endedNaturally = true
                    break
                }

                eq.processInterleaved(floatBuf, frames, ch, sr)
                track.write(floatBuf, 0, frames * ch, AudioTrack.WRITE_BLOCKING)
                framesPlayed += frames

                val posMs = (framesPlayed * 1000L) / sr
                currentPosMs.set(posMs)
                val now = System.currentTimeMillis()
                if (now - lastReport >= 250L) {
                    lastReport = now
                    onTimeUpdate?.invoke(posMs)
                }
            }

            if (endedNaturally && !stopRequested.get()) {
                onStatusUpdate?.invoke("complete")
            }
        } catch (e: Exception) {
            SystemFunction.log("LinPlayer DSD error: $e", "error")
        } finally {
            decoder.close()
            try {
                track?.stop()
                track?.release()
            } catch (_: Exception) {}
            if (activeTrack === track) activeTrack = null
            abandonFocus()
        }
    }

    private fun runMediaCodecLoop(path: String, autoStart: Boolean, startTimeMs: Long) {
        var extractor: MediaExtractor? = null
        var codec: MediaCodec? = null
        var track: AudioTrack? = null

        try {
            extractor = MediaExtractor()
            extractor.setDataSource(path)
            var audioTrackIndex = -1
            var format: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val f = extractor.getTrackFormat(i)
                val mime = f.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    format = f
                    break
                }
            }
            if (audioTrackIndex < 0 || format == null) return
            extractor.selectTrack(audioTrackIndex)

            val mime = format.getString(MediaFormat.KEY_MIME) ?: return
            var sampleRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, BiquadEq.MAX_CHANNELS)
            var pcmEncoding = if (format.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                format.getInteger(MediaFormat.KEY_PCM_ENCODING)
            } else {
                AudioFormat.ENCODING_PCM_16BIT
            }

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(format, null, null, 0)
            codec.start()

            if (startTimeMs > 0L) {
                extractor.seekTo(startTimeMs * 1000L, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
            }
            seekTargetMs.set(-1L)

            track = createAudioTrack(sampleRate, channels)
            activeTrack = track
            eq.resetHistory()
            onReadyCallback?.invoke()

            if (autoStart) {
                requestFocus()
                track.play()
                onStatusUpdate?.invoke("playing")
            } else {
                onStatusUpdate?.invoke("pause")
            }

            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var floatWork = FloatArray(8192)
            var lastReport = 0L

            while (!stopRequested.get() && !outputDone) {
                waitWhilePaused(track)
                if (stopRequested.get()) break

                val seekMs = seekTargetMs.getAndSet(-1L)
                if (seekMs >= 0L) {
                    track?.pause()
                    track?.flush()
                    codec.flush()
                    extractor.seekTo(seekMs * 1000L, MediaExtractor.SEEK_TO_CLOSEST_SYNC)
                    inputDone = false
                    eq.resetHistory()
                    currentPosMs.set(seekMs)
                    onTimeUpdate?.invoke(seekMs)
                    if (isPlayingFlag.get()) track?.play()
                }

                if (!inputDone) {
                    val inIdx = codec.dequeueInputBuffer(10_000L)
                    if (inIdx >= 0) {
                        val inBuf = codec.getInputBuffer(inIdx)
                        if (inBuf != null) {
                            val sampleSize = extractor.readSampleData(inBuf, 0)
                            if (sampleSize < 0) {
                                codec.queueInputBuffer(inIdx, 0, 0, 0L, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                val pts = extractor.sampleTime
                                codec.queueInputBuffer(inIdx, 0, sampleSize, pts, 0)
                                extractor.advance()
                            }
                        }
                    }
                }

                val outIdx = codec.dequeueOutputBuffer(bufferInfo, 10_000L)
                when {
                    outIdx >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIdx)
                        if (outBuf != null && bufferInfo.size > 0) {
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            val slice = outBuf.slice().order(ByteOrder.LITTLE_ENDIAN)

                            val totalSamples: Int
                            when (pcmEncoding) {
                                AudioFormat.ENCODING_PCM_FLOAT -> {
                                    totalSamples = bufferInfo.size / 4
                                    if (floatWork.size < totalSamples) floatWork = FloatArray(totalSamples)
                                    slice.asFloatBuffer().get(floatWork, 0, totalSamples)
                                }
                                AudioFormat.ENCODING_PCM_24BIT_PACKED -> {
                                    totalSamples = bufferInfo.size / 3
                                    if (floatWork.size < totalSamples) floatWork = FloatArray(totalSamples)
                                    for (i in 0 until totalSamples) {
                                        val b0 = slice.get().toInt() and 0xFF
                                        val b1 = slice.get().toInt() and 0xFF
                                        val b2 = slice.get().toInt()
                                        val v = (b2 shl 16) or (b1 shl 8) or b0
                                        floatWork[i] = v / 8388608f
                                    }
                                }
                                AudioFormat.ENCODING_PCM_32BIT -> {
                                    totalSamples = bufferInfo.size / 4
                                    if (floatWork.size < totalSamples) floatWork = FloatArray(totalSamples)
                                    val ib = slice.asIntBuffer()
                                    for (i in 0 until totalSamples) {
                                        floatWork[i] = ib.get(i) / 2147483648f
                                    }
                                }
                                else -> { // 16-bit PCM
                                    totalSamples = bufferInfo.size / 2
                                    if (floatWork.size < totalSamples) floatWork = FloatArray(totalSamples)
                                    val sb = slice.asShortBuffer()
                                    for (i in 0 until totalSamples) {
                                        floatWork[i] = sb.get(i) / 32768f
                                    }
                                }
                            }

                            val frameCount = totalSamples / channels
                            eq.processInterleaved(floatWork, frameCount, channels, sampleRate)
                            track?.write(floatWork, 0, frameCount * channels, AudioTrack.WRITE_BLOCKING)

                            val posMs = bufferInfo.presentationTimeUs / 1000L
                            if (posMs >= 0L) {
                                currentPosMs.set(posMs)
                                val now = System.currentTimeMillis()
                                if (now - lastReport >= 250L) {
                                    lastReport = now
                                    onTimeUpdate?.invoke(posMs)
                                }
                            }
                        }
                        codec.releaseOutputBuffer(outIdx, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                            outputDone = true
                        }
                    }
                    outIdx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val outFmt = codec.outputFormat
                        val newSr = outFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        val newCh = outFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT).coerceIn(1, BiquadEq.MAX_CHANNELS)
                        if (outFmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            pcmEncoding = outFmt.getInteger(MediaFormat.KEY_PCM_ENCODING)
                        }
                        if (newSr != sampleRate || newCh != channels) {
                            sampleRate = newSr
                            channels = newCh
                            try { track?.stop(); track?.release() } catch (_: Exception) {}
                            track = createAudioTrack(sampleRate, channels)
                            activeTrack = track
                            if (isPlayingFlag.get()) track.play()
                        }
                    }
                }
            }

            if (outputDone && !stopRequested.get()) {
                onStatusUpdate?.invoke("complete")
            }
        } catch (e: Exception) {
            SystemFunction.log("LinPlayer MediaCodec error: $e", "error")
        } finally {
            try { codec?.stop(); codec?.release() } catch (_: Exception) {}
            try { extractor?.release() } catch (_: Exception) {}
            try { track?.stop(); track?.release() } catch (_: Exception) {}
            if (activeTrack === track) activeTrack = null
            abandonFocus()
        }
    }

    fun playing() {
        if (workerThread == null || !workerThread!!.isAlive) return
        if (requestFocus()) {
            isPlayingFlag.set(true)
            synchronized(pauseLock) { pauseLock.notifyAll() }
            onStatusUpdate?.invoke("playing")
        }
    }

    fun pause() {
        isPlayingFlag.set(false)
        try { activeTrack?.pause() } catch (_: Exception) {}
        synchronized(pauseLock) { pauseLock.notifyAll() }
        onStatusUpdate?.invoke("pause")
    }

    fun seek(timeMs: Long) {
        seekTargetMs.set(timeMs.coerceAtLeast(0L))
        synchronized(pauseLock) { pauseLock.notifyAll() }
    }

    fun reset() {
        stopWorker()
    }

    private fun stopWorker() {
        stopRequested.set(true)
        isPlayingFlag.set(false)
        try { activeTrack?.pause(); activeTrack?.flush() } catch (_: Exception) {}
        synchronized(pauseLock) { pauseLock.notifyAll() }
        try {
            workerThread?.join(500L)
        } catch (_: Exception) {}
        workerThread = null
    }
}
