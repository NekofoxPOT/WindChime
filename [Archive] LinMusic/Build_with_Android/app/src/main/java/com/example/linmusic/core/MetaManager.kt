package com.example.linmusic.core

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioFormat
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.util.LruCache
import com.example.linmusic.R
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import java.io.File
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale

/**
 * Mirrors HarmonyOS package/meta_manager.ets + cpp/package/ffmpeg_manager/get_meta.cpp
 *
 * Output format: List<List<String>>
 * [0] base_data: [file_name, mtime, file_type, channels, "${sampleRate}khz", "${bitDepth}bit", "${bitrate}kbps", "$durationMs", durationFormat]
 * [1] meta_data: [title, artist, album, album_artist, genre]
 */
class MetaManager(private val context: Context) {

    private val lossyExtensions = setOf("mp3", "mp2", "aac", "m4a", "ogg", "opus", "wma", "amr")
    private val dsdExtensions = setOf("dsf", "dff", "dst")

    private val metaMemCache = LruCache<String, List<List<String>>>(1000)
    private val coverBase64Cache = LruCache<String, Pair<Boolean, String>>(250)

    @Volatile
    private var defaultCoverBitmap: Bitmap? = null

    private fun getDefaultCover(): Bitmap {
        defaultCoverBitmap?.let { if (!it.isRecycled) return it }
        val bmp = BitmapFactory.decodeResource(context.resources, R.drawable.cd_default)
            ?: Bitmap.createBitmap(128, 128, Bitmap.Config.ARGB_8888)
        defaultCoverBitmap = bmp
        return bmp
    }

    suspend fun getMeta(path: String): List<List<String>> = withContext(Dispatchers.IO) {
        if (path.isBlank()) return@withContext listOf(emptyList(), emptyList())
        val file = File(path)
        if (!file.exists() || !file.isFile) return@withContext listOf(emptyList(), emptyList())

        val cacheKey = "${path}#${file.lastModified()}"
        metaMemCache.get(cacheKey)?.let { return@withContext it }

        val result = extractMetaSync(file)
        if (result[0].isNotEmpty()) {
            metaMemCache.put(cacheKey, result)
        }
        result
    }

    suspend fun getMetaBatch(paths: List<String>): Map<String, List<List<String>>> = coroutineScope {
        val semaphore = Semaphore(6)
        val resultMap = LinkedHashMap<String, List<List<String>>>()
        val deferred = paths.map { p ->
            async(Dispatchers.IO) {
                semaphore.withPermit {
                    p to getMeta(p)
                }
            }
        }
        for ((p, meta) in deferred.awaitAll()) {
            if (meta[0].isNotEmpty()) {
                resultMap[p] = meta
            }
        }
        resultMap
    }

    private fun extractMetaSync(file: File): List<List<String>> {
        return try {
            val path = file.absolutePath
            val fileName = NativeUtils.extractFilename(path)
            val ext = file.extension.lowercase(Locale.ROOT)
            val mtime = file.lastModified()

            if (ext in dsdExtensions) {
                return extractDsdMeta(file, fileName, ext, mtime)
            }

            var channels = 2
            var sampleRate = 44100
            var bitDepth = 16
            var bitrate = 0L
            var durationMs = 0L

            var rawTitle: String? = null
            var rawArtist: String? = null
            var rawComposer: String? = null
            var rawAlbum: String? = null
            var rawAlbumArtist: String? = null
            var rawGenre: String? = null

            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(path)
                durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L
                bitrate = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull() ?: 0L
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_SAMPLERATE)?.toIntOrNull()?.let {
                    if (it > 0) sampleRate = it
                }
                retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_BITS_PER_SAMPLE)?.toIntOrNull()?.let {
                    if (it > 0) bitDepth = it
                }

                rawTitle = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_TITLE)
                rawArtist = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ARTIST)
                rawComposer = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_COMPOSER)
                rawAlbum = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUM)
                rawAlbumArtist = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_ALBUMARTIST)
                rawGenre = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_GENRE)
            } catch (_: Exception) {
            } finally {
                try { retriever.release() } catch (_: Exception) {}
            }

            // Refine technical audio format via MediaExtractor
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(path)
                for (i in 0 until extractor.trackCount) {
                    val fmt = extractor.getTrackFormat(i)
                    val mime = fmt.getString(MediaFormat.KEY_MIME) ?: ""
                    if (mime.startsWith("audio/")) {
                        if (fmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                        if (fmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (durationMs <= 0L && fmt.containsKey(MediaFormat.KEY_DURATION)) {
                            durationMs = fmt.getLong(MediaFormat.KEY_DURATION) / 1000L
                        }
                        if (bitrate <= 0L && fmt.containsKey(MediaFormat.KEY_BIT_RATE)) {
                            bitrate = fmt.getInteger(MediaFormat.KEY_BIT_RATE).toLong()
                        }
                        if (fmt.containsKey(MediaFormat.KEY_PCM_ENCODING)) {
                            bitDepth = when (fmt.getInteger(MediaFormat.KEY_PCM_ENCODING)) {
                                AudioFormat.ENCODING_PCM_8BIT -> 8
                                AudioFormat.ENCODING_PCM_16BIT -> 16
                                AudioFormat.ENCODING_PCM_24BIT_PACKED -> 24
                                AudioFormat.ENCODING_PCM_32BIT, AudioFormat.ENCODING_PCM_FLOAT -> 32
                                else -> bitDepth
                            }
                        }
                        break
                    }
                }
            } catch (_: Exception) {
            } finally {
                try { extractor.release() } catch (_: Exception) {}
            }

            // Exact bitDepth & sampleRate header inspection for lossless FLAC / WAV
            if (ext == "flac") {
                parseFlacStreamInfo(file)?.let { info ->
                    if (info.sampleRate > 0) sampleRate = info.sampleRate
                    if (info.channels > 0) channels = info.channels
                    if (info.bitsPerSample > 0) bitDepth = info.bitsPerSample
                    if (durationMs <= 0L && info.durationMs > 0L) durationMs = info.durationMs
                }
            } else if (ext == "wav") {
                parseWavHeader(file)?.let { info ->
                    if (info.sampleRate > 0) sampleRate = info.sampleRate
                    if (info.channels > 0) channels = info.channels
                    if (info.bitsPerSample > 0) bitDepth = info.bitsPerSample
                    if (durationMs <= 0L && info.durationMs > 0L) durationMs = info.durationMs
                }
            }

            if (ext in lossyExtensions) {
                bitDepth = 16
            }

            if (bitrate <= 0L && durationMs > 0L) {
                bitrate = (file.length() * 8L * 1000L) / durationMs
            }

            if (durationMs <= 0L && sampleRate <= 0) {
                return listOf(emptyList(), emptyList())
            }

            val sampleRateKhz = formatKhz(sampleRate)
            val bitRateKbps = String.format(Locale.US, "%.1f", bitrate / 1000.0)
            val durationFormat = NativeUtils.msToTimes(durationMs)

            var title = fileName
            var artist = "未知歌手"
            var album = "未知专辑"
            var albumArtist = "未知专辑作家"
            var genre = "未知流派"

            if (!rawTitle.isNullOrBlank()) {
                title = rawTitle.trim()
                if (!rawArtist.isNullOrBlank()) {
                    artist = rawArtist.trim()
                } else if (!rawComposer.isNullOrBlank()) {
                    artist = rawComposer.trim()
                }
            } else if (!rawArtist.isNullOrBlank()) {
                artist = rawArtist.trim()
            }
            if (!rawAlbum.isNullOrBlank()) album = rawAlbum.trim()
            if (!rawAlbumArtist.isNullOrBlank()) albumArtist = rawAlbumArtist.trim()
            if (!rawGenre.isNullOrBlank()) genre = rawGenre.trim()

            val baseData = listOf(
                fileName,
                mtime.toString(),
                ext,
                channels.toString(),
                "${sampleRateKhz}khz",
                "${bitDepth}bit",
                "${bitRateKbps}kbps",
                durationMs.toString(),
                durationFormat
            )
            val metaData = listOf(title, artist, album, albumArtist, genre)
            listOf(baseData, metaData)
        } catch (e: Exception) {
            SystemFunction.log("getMeta 失败 (${file.name}): $e", "error")
            listOf(emptyList(), emptyList())
        }
    }

    private fun formatKhz(sampleRate: Int): String {
        val khz = sampleRate / 1000.0
        return if (sampleRate % 1000 == 0) {
            (sampleRate / 1000).toString()
        } else {
            String.format(Locale.US, "%.1f", khz).trimEnd('0').trimEnd('.')
        }
    }

    private data class AudioHeaderInfo(
        val sampleRate: Int,
        val channels: Int,
        val bitsPerSample: Int,
        val durationMs: Long
    )

    private fun parseFlacStreamInfo(file: File): AudioHeaderInfo? {
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val head = ByteArray(4)
                if (raf.read(head) < 4) return null
                // Skip optional ID3v2 header
                if (head[0] == 'I'.code.toByte() && head[1] == 'D'.code.toByte() && head[2] == '3'.code.toByte()) {
                    raf.seek(6)
                    val sz = ByteArray(4)
                    raf.readFully(sz)
                    val tagSize = ((sz[0].toInt() and 0x7F) shl 21) or
                        ((sz[1].toInt() and 0x7F) shl 14) or
                        ((sz[2].toInt() and 0x7F) shl 7) or
                        (sz[3].toInt() and 0x7F)
                    raf.seek(10L + tagSize)
                    raf.readFully(head)
                }
                if (String(head, Charsets.US_ASCII) != "fLaC") return null
                val blockHead = ByteArray(4)
                raf.readFully(blockHead)
                val blockType = blockHead[0].toInt() and 0x7F
                if (blockType != 0) return null // STREAMINFO must be first
                val info = ByteArray(34)
                raf.readFully(info)
                // Bytes 10..17 hold sampleRate(20b), channels-1(3b), bps-1(5b), totalSamples(36b)
                val b10 = info[10].toInt() and 0xFF
                val b11 = info[11].toInt() and 0xFF
                val b12 = info[12].toInt() and 0xFF
                val b13 = info[13].toInt() and 0xFF
                val sampleRate = (b10 shl 12) or (b11 shl 4) or (b12 ushr 4)
                val channels = ((b12 ushr 1) and 0x07) + 1
                val bps = (((b12 and 0x01) shl 4) or (b13 ushr 4)) + 1
                val totalSamples = ((b13.toLong() and 0x0F) shl 32) or
                    ((info[14].toLong() and 0xFF) shl 24) or
                    ((info[15].toLong() and 0xFF) shl 16) or
                    ((info[16].toLong() and 0xFF) shl 8) or
                    (info[17].toLong() and 0xFF)
                val durationMs = if (sampleRate > 0 && totalSamples > 0) (totalSamples * 1000L) / sampleRate else 0L
                AudioHeaderInfo(sampleRate, channels, bps, durationMs)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun parseWavHeader(file: File): AudioHeaderInfo? {
        return try {
            RandomAccessFile(file, "r").use { raf ->
                val riff = ByteArray(12)
                raf.readFully(riff)
                if (String(riff, 0, 4, Charsets.US_ASCII) != "RIFF") return null
                if (String(riff, 8, 4, Charsets.US_ASCII) != "WAVE") return null
                var channels = 0
                var sampleRate = 0
                var bps = 0
                var byteRate = 0
                var dataSize = 0L
                val chunkHead = ByteArray(8)
                while (raf.filePointer + 8 <= raf.length()) {
                    raf.readFully(chunkHead)
                    val id = String(chunkHead, 0, 4, Charsets.US_ASCII)
                    val size = ByteBuffer.wrap(chunkHead, 4, 4).order(ByteOrder.LITTLE_ENDIAN).int.toLong() and 0xFFFFFFFFL
                    if (id == "fmt " && size >= 16) {
                        val fmt = ByteArray(16)
                        raf.readFully(fmt)
                        val bb = ByteBuffer.wrap(fmt).order(ByteOrder.LITTLE_ENDIAN)
                        bb.short // audioFormat
                        channels = bb.short.toInt() and 0xFFFF
                        sampleRate = bb.int
                        byteRate = bb.int
                        bb.short // blockAlign
                        bps = bb.short.toInt() and 0xFFFF
                        if (size > 16) raf.skipBytes((size - 16).toInt())
                    } else if (id == "data") {
                        dataSize = size
                        break
                    } else {
                        val skip = size + (size and 1L)
                        raf.seek(raf.filePointer + skip)
                    }
                }
                val durationMs = if (byteRate > 0 && dataSize > 0) (dataSize * 1000L) / byteRate else 0L
                AudioHeaderInfo(sampleRate, channels, bps, durationMs)
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun extractDsdMeta(file: File, fileName: String, ext: String, mtime: Long): List<List<String>> {
        var channels = 2
        var sampleRate = 2822400
        var durationMs = 0L
        var title = fileName
        var artist = "未知歌手"
        var album = "未知专辑"
        var albumArtist = "未知专辑作家"
        var genre = "未知流派"

        try {
            RandomAccessFile(file, "r").use { raf ->
                val magic = ByteArray(4)
                raf.readFully(magic)
                val sig = String(magic, Charsets.US_ASCII)
                if (sig == "DSD ") {
                    // DSF header (little-endian)
                    val buf = ByteArray(76)
                    raf.seek(0)
                    raf.readFully(buf)
                    val bb = ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN)
                    val metadataOffset = bb.getLong(20)
                    // fmt chunk starts at offset 28
                    channels = bb.getInt(52)
                    sampleRate = bb.getInt(56)
                    val sampleCount = bb.getLong(64)
                    if (sampleRate > 0 && sampleCount > 0) {
                        durationMs = (sampleCount * 1000L) / sampleRate
                    }
                    // Parse ID3v2 tags at metadataOffset if present
                    if (metadataOffset > 0 && metadataOffset < raf.length()) {
                        val tags = parseSimpleId3v2(raf, metadataOffset)
                        tags["TIT2"]?.takeIf { it.isNotBlank() }?.let { title = it }
                        tags["TPE1"]?.takeIf { it.isNotBlank() }?.let { artist = it }
                        tags["TALB"]?.takeIf { it.isNotBlank() }?.let { album = it }
                        tags["TPE2"]?.takeIf { it.isNotBlank() }?.let { albumArtist = it }
                        tags["TCON"]?.takeIf { it.isNotBlank() }?.let { genre = it }
                    }
                } else if (sig == "FRM8") {
                    // DSDIFF (.dff) big-endian
                    raf.seek(16)
                    val hdr = ByteArray(12)
                    var dsdDataBytes = 0L
                    while (raf.filePointer + 12 <= raf.length()) {
                        raf.readFully(hdr)
                        val cid = String(hdr, 0, 4, Charsets.US_ASCII)
                        val csize = ByteBuffer.wrap(hdr, 4, 8).order(ByteOrder.BIG_ENDIAN).long
                        val nextPos = raf.filePointer + csize + (csize and 1L)
                        if (cid == "PROP") {
                            val propType = ByteArray(4)
                            raf.readFully(propType)
                            if (String(propType, Charsets.US_ASCII) == "SND ") {
                                val propEnd = raf.filePointer + csize - 4
                                while (raf.filePointer + 12 <= propEnd) {
                                    raf.readFully(hdr)
                                    val subId = String(hdr, 0, 4, Charsets.US_ASCII)
                                    val subSize = ByteBuffer.wrap(hdr, 4, 8).order(ByteOrder.BIG_ENDIAN).long
                                    val subNext = raf.filePointer + subSize + (subSize and 1L)
                                    if (subId == "FS  " && subSize >= 4) {
                                        val b = ByteArray(4)
                                        raf.readFully(b)
                                        sampleRate = ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN).int
                                    } else if (subId == "CHNL" && subSize >= 2) {
                                        val b = ByteArray(2)
                                        raf.readFully(b)
                                        channels = ByteBuffer.wrap(b).order(ByteOrder.BIG_ENDIAN).short.toInt() and 0xFFFF
                                    }
                                    raf.seek(subNext)
                                }
                            }
                        } else if (cid == "DSD ") {
                            dsdDataBytes = csize
                            break
                        }
                        if (nextPos <= raf.filePointer) break
                        raf.seek(nextPos)
                    }
                    if (sampleRate > 0 && channels > 0 && dsdDataBytes > 0) {
                        val totalBitsPerChannel = (dsdDataBytes * 8L) / channels
                        durationMs = (totalBitsPerChannel * 1000L) / sampleRate
                    }
                }
            }
        } catch (e: Exception) {
            SystemFunction.log("DSD meta parse error: $e", "error")
        }

        val bitrate = sampleRate.toLong() * channels.toLong()
        val baseData = listOf(
            fileName,
            mtime.toString(),
            ext,
            channels.toString(),
            "${formatKhz(sampleRate)}khz",
            "1bit",
            String.format(Locale.US, "%.1fkbps", bitrate / 1000.0),
            durationMs.toString(),
            NativeUtils.msToTimes(durationMs)
        )
        return listOf(baseData, listOf(title, artist, album, albumArtist, genre))
    }

    private fun parseSimpleId3v2(raf: RandomAccessFile, offset: Long): Map<String, String> {
        val result = HashMap<String, String>()
        try {
            raf.seek(offset)
            val header = ByteArray(10)
            if (raf.read(header) < 10) return result
            if (header[0] != 'I'.code.toByte() || header[1] != 'D'.code.toByte() || header[2] != '3'.code.toByte()) {
                return result
            }
            val version = header[3].toInt() and 0xFF
            val tagSize = ((header[6].toInt() and 0x7F) shl 21) or
                ((header[7].toInt() and 0x7F) shl 14) or
                ((header[8].toInt() and 0x7F) shl 7) or
                (header[9].toInt() and 0x7F)
            val end = minOf(raf.length(), offset + 10L + tagSize)
            val frameHdr = ByteArray(10)
            while (raf.filePointer + 10 <= end) {
                raf.readFully(frameHdr)
                val frameId = String(frameHdr, 0, 4, Charsets.US_ASCII)
                if (frameId[0] == '\u0000') break
                val size = if (version == 4) {
                    ((frameHdr[4].toInt() and 0x7F) shl 21) or
                        ((frameHdr[5].toInt() and 0x7F) shl 14) or
                        ((frameHdr[6].toInt() and 0x7F) shl 7) or
                        (frameHdr[7].toInt() and 0x7F)
                } else {
                    ByteBuffer.wrap(frameHdr, 4, 4).order(ByteOrder.BIG_ENDIAN).int
                }
                if (size <= 0 || raf.filePointer + size > end) break
                if (frameId in setOf("TIT2", "TPE1", "TALB", "TPE2", "TCON")) {
                    val data = ByteArray(size)
                    raf.readFully(data)
                    if (data.size > 1) {
                        val enc = data[0].toInt() and 0xFF
                        val text = when (enc) {
                            0 -> String(data, 1, data.size - 1, Charsets.ISO_8859_1)
                            1 -> String(data, 1, data.size - 1, Charsets.UTF_16)
                            2 -> String(data, 1, data.size - 1, Charsets.UTF_16BE)
                            else -> String(data, 1, data.size - 1, Charsets.UTF_8)
                        }.trim('\u0000', ' ')
                        result[frameId] = text
                    }
                } else {
                    raf.seek(raf.filePointer + size)
                }
            }
        } catch (_: Exception) {
        }
        return result
    }

    suspend fun getImage(path: String): Pair<Boolean, Bitmap> = withContext(Dispatchers.IO) {
        if (path.isBlank() || !File(path).exists()) {
            return@withContext false to getDefaultCover()
        }
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(path)
            val pic = retriever.embeddedPicture
            if (pic != null && pic.isNotEmpty()) {
                val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(pic, 0, pic.size, opts)
                var sample = 1
                while (opts.outWidth / sample > 720 || opts.outHeight / sample > 720) {
                    sample *= 2
                }
                val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sample }
                val bmp = BitmapFactory.decodeByteArray(pic, 0, pic.size, decodeOpts)
                if (bmp != null) {
                    return@withContext true to bmp
                }
            }
        } catch (_: Exception) {
        } finally {
            try { retriever.release() } catch (_: Exception) {}
        }
        false to getDefaultCover()
    }

    suspend fun getImageBase64(path: String): Pair<Boolean, String> = withContext(Dispatchers.IO) {
        if (path.isBlank()) {
            return@withContext false to NativeUtils.bitmapToBase64DataUrl(getDefaultCover(), 85)
        }
        coverBase64Cache.get(path)?.let { return@withContext it }
        val (hasCover, bmp) = getImage(path)
        val b64 = NativeUtils.bitmapToBase64DataUrl(bmp, 85)
        val pair = hasCover to b64
        coverBase64Cache.put(path, pair)
        pair
    }

    suspend fun getPixelLight(path: String): Int = withContext(Dispatchers.IO) {
        val (_, bmp) = getImage(path)
        NativeUtils.getPixelLight(bmp)
    }

    suspend fun getPixelColor(path: String): String = withContext(Dispatchers.IO) {
        val (_, bmp) = getImage(path)
        NativeUtils.getPixelColor(bmp)
    }

    suspend fun getPixelDominant(path: String): List<String> = withContext(Dispatchers.IO) {
        val (_, bmp) = getImage(path)
        NativeUtils.getPixelDominant(bmp)
    }
}
