package com.example.linmusic.core.player

import com.example.linmusic.core.SystemFunction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * Pure-Kotlin DSD (.dsf / .dff) decoder with anti-aliasing biquad LPF decimation
 * to 44.1kHz / 88.2kHz PCM float, plus DSD-to-WAV cache writer for System player.
 */
class DsdDecoder(private val path: String) : AutoCloseable {

    enum class Format { DSF, DFF }

    private var raf: RandomAccessFile? = null
    var format: Format = Format.DSF
        private set
    var channels: Int = 2
        private set
    var dsdSampleRate: Int = 2822400
        private set
    var outputSampleRate: Int = 88200
        private set
    var durationMs: Long = 0L
        private set

    private var dataStartOffset: Long = 0L
    private var dataByteLength: Long = 0L
    private var blockSizePerChannel: Int = 4096 // DSF block interleave
    private var lsbFirst: Boolean = true        // DSF bitsPerSample==1 is LSB first; DFF is MSB first
    private var currentDataOffset: Long = 0L

    // 4-stage cascaded anti-aliasing biquad LPF per channel (matches ffmpeg_player.cpp concept)
    private val lpf = Array(BiquadEq.MAX_CHANNELS) { Array(4) { BiquadEq.BiquadState() } }
    private var decimationRatio: Int = 32 // e.g., 2822400 / 88200 = 32

    // Precomputed bit-to-float lookup table for fast byte processing (8 bits -> sum in [-8, +8] / 8)
    private val byteSumLut = FloatArray(256)

    init {
        for (b in 0..255) {
            var ones = 0
            for (bit in 0 until 8) {
                if (((b ushr bit) and 1) != 0) ones++
            }
            // Each 1-bit is +1, each 0-bit is -1 -> average over 8 DSD samples
            byteSumLut[b] = (ones * 2 - 8) / 8f
        }
    }

    fun open(targetOutRate: Int = 88200): Boolean {
        return try {
            val file = File(path)
            if (!file.exists()) return false
            val r = RandomAccessFile(file, "r")
            raf = r

            val magic = ByteArray(4)
            r.readFully(magic)
            val sig = String(magic, Charsets.US_ASCII)

            when (sig) {
                "DSD " -> {
                    format = Format.DSF
                    val buf = ByteArray(92)
                    r.seek(0)
                    r.readFully(buf)
                    val bb = ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN)
                    channels = bb.getInt(52).coerceIn(1, BiquadEq.MAX_CHANNELS)
                    dsdSampleRate = bb.getInt(56)
                    val bitsPerSample = bb.getInt(60)
                    lsbFirst = (bitsPerSample == 1)
                    val sampleCount = bb.getLong(64)
                    blockSizePerChannel = bb.getInt(72).coerceAtLeast(1)
                    // data chunk at offset 80: "data" + 8-byte chunkSize (includes 12-byte header)
                    val dataChunkSize = bb.getLong(84)
                    dataStartOffset = 92L
                    dataByteLength = (dataChunkSize - 12L).coerceAtMost(r.length() - dataStartOffset)
                    durationMs = if (dsdSampleRate > 0) (sampleCount * 1000L) / dsdSampleRate else 0L
                }
                "FRM8" -> {
                    format = Format.DFF
                    lsbFirst = false
                    r.seek(16)
                    val hdr = ByteArray(12)
                    while (r.filePointer + 12 <= r.length()) {
                        r.readFully(hdr)
                        val cid = String(hdr, 0, 4, Charsets.US_ASCII)
                        val csize = ByteBuffer.wrap(hdr, 4, 8).order(ByteOrder.BIG_ENDIAN).long
                        val nextPos = r.filePointer + csize + (csize and 1L)
                        if (cid == "PROP") {
                            val pt = ByteArray(4)
                            r.readFully(pt)
                            if (String(pt, Charsets.US_ASCII) == "SND ") {
                                val end = r.filePointer + csize - 4
                                while (r.filePointer + 12 <= end) {
                                    r.readFully(hdr)
                                    val sid = String(hdr, 0, 4, Charsets.US_ASCII)
                                    val ssize = ByteBuffer.wrap(hdr, 4, 8).order(ByteOrder.BIG_ENDIAN).long
                                    val snext = r.filePointer + ssize + (ssize and 1L)
                                    if (sid == "FS  " && ssize >= 4) {
                                        val b = ByteArray(4); r.readFully(b)
                                        dsdSampleRate = ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN).int
                                    } else if (sid == "CHNL" && ssize >= 2) {
                                        val b = ByteArray(2); r.readFully(b)
                                        channels = (ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN).short.toInt() and 0xFFFF)
                                            .coerceIn(1, BiquadEq.MAX_CHANNELS)
                                    }
                                    r.seek(snext)
                                }
                            }
                        } else if (cid == "DSD ") {
                            dataStartOffset = r.filePointer
                            dataByteLength = csize.coerceAtMost(r.length() - dataStartOffset)
                            break
                        }
                        if (nextPos <= r.filePointer) break
                        r.seek(nextPos)
                    }
                    if (dataStartOffset == 0L || dsdSampleRate <= 0) return false
                    val bitsPerChannel = (dataByteLength * 8L) / channels
                    durationMs = (bitsPerChannel * 1000L) / dsdSampleRate
                }
                else -> return false
            }

            // Pick integer byte-decimation factor (dsdRate / 8 = byteRate)
            val byteRate = dsdSampleRate / 8
            val byteDecim = (byteRate / targetOutRate).coerceAtLeast(1)
            outputSampleRate = (byteRate / byteDecim).coerceIn(44100, 176400)
            decimationRatio = byteDecim * 8

            initLpf()
            seekMs(0L)
            true
        } catch (e: Exception) {
            SystemFunction.log("DsdDecoder open error: $e", "error")
            false
        }
    }

    private fun initLpf() {
        val byteRate = (dsdSampleRate / 8).toFloat()
        val cutoff = (outputSampleRate * 0.42f).coerceAtMost(22000f)
        // 8th-order Butterworth Q values for 4 cascaded biquads
        val qs = floatArrayOf(0.50979558f, 0.60134489f, 0.89997622f, 2.56291545f)
        for (ch in 0 until channels) {
            for (s in 0 until 4) {
                lpf[ch][s].reset()
                lpf[ch][s].setLowPass(cutoff, byteRate, qs[s])
            }
        }
    }

    fun seekMs(timeMs: Long) {
        val r = raf ?: return
        val clamped = timeMs.coerceIn(0L, durationMs)
        val totalBytePerCh = (clamped * dsdSampleRate) / 8000L
        currentDataOffset = when (format) {
            Format.DSF -> {
                val blockIdx = totalBytePerCh / blockSizePerChannel
                (blockIdx * blockSizePerChannel * channels).coerceIn(0L, dataByteLength)
            }
            Format.DFF -> {
                (totalBytePerCh * channels).coerceIn(0L, dataByteLength)
            }
        }
        r.seek(dataStartOffset + currentDataOffset)
        for (ch in 0 until channels) {
            for (s in 0 until 4) lpf[ch][s].clearHistory()
        }
    }

    /**
     * Reads decoded interleaved float PCM frames. Returns number of output frames read, or -1 on EOF.
     */
    fun readFrames(outBuffer: FloatArray, maxFrames: Int): Int {
        val r = raf ?: return -1
        if (currentDataOffset >= dataByteLength) return -1
        val byteDecim = (decimationRatio / 8).coerceAtLeast(1)

        return when (format) {
            Format.DSF -> readDsfFrames(r, outBuffer, maxFrames, byteDecim)
            Format.DFF -> readDffFrames(r, outBuffer, maxFrames, byteDecim)
        }
    }

    private fun readDsfFrames(r: RandomAccessFile, outBuffer: FloatArray, maxFrames: Int, byteDecim: Int): Int {
        val blockBytesTotal = blockSizePerChannel * channels
        val blockBuf = ByteArray(blockBytesTotal)
        var framesWritten = 0

        while (framesWritten + (blockSizePerChannel / byteDecim) <= maxFrames &&
            currentDataOffset + blockBytesTotal <= dataByteLength
        ) {
            r.seek(dataStartOffset + currentDataOffset)
            val n = r.read(blockBuf)
            if (n < blockBytesTotal) break
            currentDataOffset += blockBytesTotal

            val framesInBlock = blockSizePerChannel / byteDecim
            for (f in 0 until framesInBlock) {
                val outBase = (framesWritten + f) * channels
                val byteStart = f * byteDecim
                for (ch in 0 until channels) {
                    val chOffset = ch * blockSizePerChannel
                    var sample = 0f
                    val stages = lpf[ch]
                    for (d in 0 until byteDecim) {
                        var v = byteSumLut[blockBuf[chOffset + byteStart + d].toInt() and 0xFF]
                        v = stages[0].process(v)
                        v = stages[1].process(v)
                        v = stages[2].process(v)
                        v = stages[3].process(v)
                        sample = v
                    }
                    outBuffer[outBase + ch] = (sample * 1.6f).coerceIn(-1f, 1f)
                }
            }
            framesWritten += framesInBlock
        }

        return if (framesWritten == 0) -1 else framesWritten
    }

    private fun readDffFrames(r: RandomAccessFile, outBuffer: FloatArray, maxFrames: Int, byteDecim: Int): Int {
        val bytesNeeded = minOf(
            maxFrames.toLong() * byteDecim * channels,
            dataByteLength - currentDataOffset
        ).toInt()
        if (bytesNeeded < byteDecim * channels) return -1
        val alignedBytes = (bytesNeeded / (byteDecim * channels)) * (byteDecim * channels)
        val raw = ByteArray(alignedBytes)
        r.seek(dataStartOffset + currentDataOffset)
        val read = r.read(raw)
        if (read < byteDecim * channels) return -1
        val actualFrames = read / (byteDecim * channels)
        currentDataOffset += actualFrames.toLong() * byteDecim * channels

        var ptr = 0
        for (f in 0 until actualFrames) {
            val outBase = f * channels
            for (d in 0 until byteDecim) {
                for (ch in 0 until channels) {
                    var v = byteSumLut[raw[ptr++].toInt() and 0xFF]
                    val stages = lpf[ch]
                    v = stages[0].process(v)
                    v = stages[1].process(v)
                    v = stages[2].process(v)
                    v = stages[3].process(v)
                    if (d == byteDecim - 1) {
                        outBuffer[outBase + ch] = (v * 1.6f).coerceIn(-1f, 1f)
                    }
                }
            }
        }
        return actualFrames
    }

    override fun close() {
        try { raf?.close() } catch (_: Exception) {}
        raf = null
    }

    companion object {
        /**
         * Transcodes DSD file to 16-bit PCM WAV cache so Android MediaPlayer can play it.
         */
        suspend fun dsdToWav(inputPath: String, outputPath: String): Boolean = withContext(Dispatchers.IO) {
            val outFile = File(outputPath)
            val tmpFile = File("$outputPath.tmp")
            try {
                outFile.parentFile?.mkdirs()
                val decoder = DsdDecoder(inputPath)
                if (!decoder.open(targetOutRate = 88200)) return@withContext false

                val ch = decoder.channels
                val sr = decoder.outputSampleRate
                val floatBuf = FloatArray(4096 * ch)
                val pcmBytes = ByteArray(4096 * ch * 2)
                var totalDataBytes = 0L

                decoder.use { dec ->
                    BufferedOutputStream(FileOutputStream(tmpFile)).use { bos ->
                        // Write placeholder 44-byte WAV header
                        bos.write(ByteArray(44))
                        while (true) {
                            val frames = dec.readFrames(floatBuf, 4096)
                            if (frames <= 0) break
                            val sampleCount = frames * ch
                            var bi = 0
                            for (i in 0 until sampleCount) {
                                val s = (floatBuf[i].coerceIn(-1f, 1f) * 32767f).toInt().toShort()
                                pcmBytes[bi++] = (s.toInt() and 0xFF).toByte()
                                pcmBytes[bi++] = ((s.toInt() shr 8) and 0xFF).toByte()
                            }
                            bos.write(pcmBytes, 0, bi)
                            totalDataBytes += bi
                        }
                    }
                }

                // Patch WAV header
                RandomAccessFile(tmpFile, "rw").use { raf ->
                    val hdr = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
                    hdr.put("RIFF".toByteArray(Charsets.US_ASCII))
                    hdr.putInt((36L + totalDataBytes).toInt())
                    hdr.put("WAVE".toByteArray(Charsets.US_ASCII))
                    hdr.put("fmt ".toByteArray(Charsets.US_ASCII))
                    hdr.putInt(16) // PCM fmt chunk size
                    hdr.putShort(1) // PCM
                    hdr.putShort(ch.toShort())
                    hdr.putInt(sr)
                    hdr.putInt(sr * ch * 2)
                    hdr.putShort((ch * 2).toShort())
                    hdr.putShort(16)
                    hdr.put("data".toByteArray(Charsets.US_ASCII))
                    hdr.putInt(totalDataBytes.toInt())
                    raf.seek(0)
                    raf.write(hdr.array())
                }

                if (outFile.exists()) outFile.delete()
                tmpFile.renameTo(outFile)
                true
            } catch (e: Exception) {
                SystemFunction.log("dsdToWav error: $e", "error")
                tmpFile.delete()
                false
            }
        }
    }
}
