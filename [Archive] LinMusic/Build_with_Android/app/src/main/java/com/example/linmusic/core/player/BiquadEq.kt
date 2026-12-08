package com.example.linmusic.core.player

import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Direct Kotlin port of the 10-band GEQ / PEQ & anti-aliasing LPF biquads in
 * HarmonyOS cpp/package/ffmpeg_manager/ffmpeg_player.cpp
 */
class BiquadEq {
    companion object {
        const val EQ_OFF = 0
        const val EQ_GEQ = 1
        const val EQ_PEQ = 2

        const val PEQ_PEAK = 0
        const val PEQ_HIGHPASS = 1
        const val PEQ_LOWSHELF = 2
        const val PEQ_NOTCH = 3

        val GEQ_FREQS = floatArrayOf(
            31f, 62f, 125f, 250f, 500f,
            1000f, 2000f, 4000f, 8000f, 16000f
        )
        const val MAX_BANDS = 10
        const val MAX_CHANNELS = 8
    }

    data class PeqBand(
        var enabled: Boolean = false,
        var freq: Float = 1000f,
        var gain: Float = 0f,
        var q: Float = 1f,
        var type: Int = PEQ_PEAK
    )

    class BiquadState {
        var b0 = 1f; var b1 = 0f; var b2 = 0f
        var a1 = 0f; var a2 = 0f
        var x1 = 0f; var x2 = 0f
        var y1 = 0f; var y2 = 0f

        fun reset() {
            b0 = 1f; b1 = 0f; b2 = 0f
            a1 = 0f; a2 = 0f
            x1 = 0f; x2 = 0f
            y1 = 0f; y2 = 0f
        }

        fun clearHistory() {
            x1 = 0f; x2 = 0f; y1 = 0f; y2 = 0f
        }

        fun process(x: Float): Float {
            val y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            x2 = x1
            x1 = x
            y2 = y1
            y1 = y
            return y
        }

        fun setPeak(freq: Float, sampleRate: Float, gainDb: Float, q: Float) {
            val a = 10.0.pow(gainDb / 40.0).toFloat()
            val w0 = (2.0 * PI * freq / sampleRate).toFloat()
            val cosW0 = cos(w0)
            val sinW0 = sin(w0)
            val alpha = sinW0 / (2f * q)
            val a0 = 1f + alpha / a
            b0 = (1f + alpha * a) / a0
            b1 = (-2f * cosW0) / a0
            b2 = (1f - alpha * a) / a0
            a1 = (-2f * cosW0) / a0
            a2 = (1f - alpha / a) / a0
        }

        fun setHighPass(freq: Float, sampleRate: Float, q: Float) {
            val w0 = (2.0 * PI * freq / sampleRate).toFloat()
            val cosW0 = cos(w0)
            val sinW0 = sin(w0)
            val alpha = sinW0 / (2f * q)
            val a0 = 1f + alpha
            b0 = ((1f + cosW0) / 2f) / a0
            b1 = (-(1f + cosW0)) / a0
            b2 = ((1f + cosW0) / 2f) / a0
            a1 = (-2f * cosW0) / a0
            a2 = (1f - alpha) / a0
        }

        fun setLowShelf(freq: Float, sampleRate: Float, gainDb: Float, q: Float) {
            val a = 10.0.pow(gainDb / 40.0).toFloat()
            val w0 = (2.0 * PI * freq / sampleRate).toFloat()
            val cosW0 = cos(w0)
            val sinW0 = sin(w0)
            val alpha = sinW0 / (2f * q)
            val twoSqrtAAlpha = 2f * sqrt(a) * alpha
            val a0 = (a + 1f) + (a - 1f) * cosW0 + twoSqrtAAlpha
            b0 = (a * ((a + 1f) - (a - 1f) * cosW0 + twoSqrtAAlpha)) / a0
            b1 = (2f * a * ((a - 1f) - (a + 1f) * cosW0)) / a0
            b2 = (a * ((a + 1f) - (a - 1f) * cosW0 - twoSqrtAAlpha)) / a0
            a1 = (-2f * ((a - 1f) + (a + 1f) * cosW0)) / a0
            a2 = ((a + 1f) + (a - 1f) * cosW0 - twoSqrtAAlpha) / a0
        }

        fun setLowPass(freq: Float, sampleRate: Float, q: Float) {
            val w0 = (2.0 * PI * freq / sampleRate).toFloat()
            val cosW0 = cos(w0)
            val sinW0 = sin(w0)
            val alpha = sinW0 / (2f * q)
            val a0 = 1f + alpha
            b0 = ((1f - cosW0) / 2f) / a0
            b1 = (1f - cosW0) / a0
            b2 = ((1f - cosW0) / 2f) / a0
            a1 = (-2f * cosW0) / a0
            a2 = (1f - alpha) / a0
        }

        fun setNotch(freq: Float, sampleRate: Float, q: Float) {
            val w0 = (2.0 * PI * freq / sampleRate).toFloat()
            val cosW0 = cos(w0)
            val sinW0 = sin(w0)
            val alpha = sinW0 / (2f * q)
            val a0 = 1f + alpha
            b0 = 1f / a0
            b1 = (-2f * cosW0) / a0
            b2 = 1f / a0
            a1 = (-2f * cosW0) / a0
            a2 = (1f - alpha) / a0
        }
    }

    @Volatile var mode: Int = EQ_OFF
        private set

    private val geqGains = FloatArray(MAX_BANDS)
    private val peqBands = Array(MAX_BANDS) { PeqBand() }
    private val channelStates = Array(MAX_CHANNELS) { Array(MAX_BANDS) { BiquadState() } }
    private var lastSampleRate = 0
    @Volatile private var dirty = true

    @Synchronized
    fun switchEq(newMode: Int) {
        mode = newMode.coerceIn(EQ_OFF, EQ_PEQ)
        dirty = true
    }

    @Synchronized
    fun setGeq(gains: FloatArray) {
        for (i in 0 until minOf(MAX_BANDS, gains.size)) {
            geqGains[i] = gains[i].coerceIn(-12f, 12f)
        }
        dirty = true
    }

    @Synchronized
    fun getGeq(): FloatArray = geqGains.copyOf()

    @Synchronized
    fun setPeq(bands: List<PeqBand>) {
        for (i in 0 until minOf(MAX_BANDS, bands.size)) {
            peqBands[i] = bands[i].copy(
                gain = bands[i].gain.coerceIn(-12f, 12f),
                q = bands[i].q.coerceIn(0.1f, 20f)
            )
        }
        dirty = true
    }

    @Synchronized
    fun getPeq(): List<PeqBand> = peqBands.map { it.copy() }

    @Synchronized
    fun resetHistory() {
        for (ch in 0 until MAX_CHANNELS) {
            for (b in 0 until MAX_BANDS) {
                channelStates[ch][b].clearHistory()
            }
        }
    }

    @Synchronized
    private fun rebuildIfNeeded(sampleRate: Int, channels: Int) {
        if (!dirty && sampleRate == lastSampleRate) return
        lastSampleRate = sampleRate
        dirty = false
        val chCount = channels.coerceAtMost(MAX_CHANNELS)
        val nyquist = sampleRate * 0.48f
        for (ch in 0 until chCount) {
            for (b in 0 until MAX_BANDS) {
                val st = channelStates[ch][b]
                when (mode) {
                    EQ_GEQ -> {
                        val freq = GEQ_FREQS[b]
                        val gain = geqGains[b]
                        if (freq < nyquist && kotlin.math.abs(gain) > 0.01f) {
                            st.setPeak(freq, sampleRate.toFloat(), gain, 1.414f)
                        } else {
                            st.reset()
                        }
                    }
                    EQ_PEQ -> {
                        val p = peqBands[b]
                        if (p.enabled && p.freq in 10f..nyquist) {
                            when (p.type) {
                                PEQ_HIGHPASS -> st.setHighPass(p.freq, sampleRate.toFloat(), p.q)
                                PEQ_LOWSHELF -> st.setLowShelf(p.freq, sampleRate.toFloat(), p.gain, p.q)
                                PEQ_NOTCH -> st.setNotch(p.freq, sampleRate.toFloat(), p.q)
                                else -> st.setPeak(p.freq, sampleRate.toFloat(), p.gain, p.q)
                            }
                        } else {
                            st.reset()
                        }
                    }
                    else -> st.reset()
                }
            }
        }
    }

    fun processInterleaved(samples: FloatArray, frameCount: Int, channels: Int, sampleRate: Int) {
        if (mode == EQ_OFF || channels <= 0 || frameCount <= 0) return
        rebuildIfNeeded(sampleRate, channels)
        val chCount = channels.coerceAtMost(MAX_CHANNELS)
        for (f in 0 until frameCount) {
            val base = f * channels
            for (ch in 0 until chCount) {
                var s = samples[base + ch]
                val bands = channelStates[ch]
                for (b in 0 until MAX_BANDS) {
                    s = bands[b].process(s)
                }
                samples[base + ch] = s.coerceIn(-1f, 1f)
            }
        }
    }
}
