package com.example.linmusic.core

import android.graphics.Bitmap
import android.system.Os
import android.util.Base64
import java.io.ByteArrayOutputStream
import java.text.Collator
import java.util.Locale

/**
 * Kotlin port of HarmonyOS C++ native modules:
 * - extract_filename.cpp
 * - sort_manager.cpp
 * - pixel_count.cpp
 * - buffer_to_base64.cpp
 */
object NativeUtils {

    private val zhCollator: Collator = Collator.getInstance(Locale.CHINA)

    fun extractFilename(path: String): String {
        val lastSlash = maxOf(path.lastIndexOf('/'), path.lastIndexOf('\\'))
        val fileName = if (lastSlash >= 0) path.substring(lastSlash + 1) else path
        val lastDot = fileName.lastIndexOf('.')
        return if (lastDot > 0) fileName.substring(0, lastDot) else fileName
    }

    fun fileIdentityKey(path: String): String {
        return try {
            Os.stat(path).st_ino.toString()
        } catch (_: Exception) {
            path.hashCode().toString()
        }
    }

    fun msToTimes(durationMs: Long): String {
        val safe = if (durationMs < 0) 0L else durationMs
        val totalSec = safe / 1000L
        val minutes = totalSec / 60L
        val seconds = totalSec % 60L
        return "$minutes:${seconds.toString().padStart(2, '0')}"
    }

    // ---- Sort manager (mirrors sort_manager.cpp: PUNCTUATION=0, DIGIT=1, LETTER=2, CHINESE=3) ----
    private fun getCharWeight(cp: Int): Int {
        if (cp == 0) return 3
        if ((cp in 33..47) || (cp in 58..64) || (cp in 91..96) || (cp in 123..126)) return 0
        if (cp in 48..57) return 1
        if ((cp in 65..90) || (cp in 97..122)) return 2
        if ((cp in 0x4E00..0x9FFF) || (cp in 0x3400..0x4DBF) || (cp in 0x20000..0x2A6DF)) return 3
        return 0
    }

    private fun decodeCodePoints(s: String): IntArray {
        val cps = IntArray(s.codePointCount(0, s.length))
        var idx = 0
        var i = 0
        while (i < s.length) {
            val cp = s.codePointAt(i)
            cps[idx++] = cp
            i += Character.charCount(cp)
        }
        return cps
    }

    fun sortStringArray(arr: List<String>): MutableList<String> {
        if (arr.isEmpty()) return mutableListOf()
        val pairs = arr.map { decodeCodePoints(it) to it }
        val sorted = pairs.sortedWith { a, b ->
            val va = a.first
            val vb = b.first
            val minLen = minOf(va.size, vb.size)
            for (i in 0 until minLen) {
                val cpa = va[i]
                val cpb = vb[i]
                if (cpa == cpb) continue
                val wa = getCharWeight(cpa)
                val wb = getCharWeight(cpb)
                if (wa != wb) return@sortedWith wa - wb
                return@sortedWith when (wa) {
                    2 -> {
                        val la = Character.toLowerCase(cpa)
                        val lb = Character.toLowerCase(cpb)
                        if (la != lb) la - lb else cpa - cpb
                    }
                    3 -> {
                        val sa = String(Character.toChars(cpa))
                        val sb = String(Character.toChars(cpb))
                        val cmp = zhCollator.compare(sa, sb)
                        if (cmp != 0) cmp else cpa - cpb
                    }
                    else -> cpa - cpb
                }
            }
            va.size - vb.size
        }
        return sorted.mapTo(ArrayList(sorted.size)) { it.second }
    }

    // ---- Pixel analysis (mirrors pixel_count.cpp) ----
    private fun downsampleIfNeeded(bitmap: Bitmap, maxDim: Int = 128): Bitmap {
        val w = bitmap.width
        val h = bitmap.height
        if (w <= maxDim && h <= maxDim) return bitmap
        val scale = maxDim.toFloat() / maxOf(w, h).toFloat()
        val nw = (w * scale).toInt().coerceAtLeast(1)
        val nh = (h * scale).toInt().coerceAtLeast(1)
        return Bitmap.createScaledBitmap(bitmap, nw, nh, true)
    }

    fun getPixelLight(bitmap: Bitmap): Int {
        val src = downsampleIfNeeded(bitmap)
        val w = src.width
        val h = src.height
        val count = w * h
        if (count <= 0) return 0
        val pixels = IntArray(count)
        src.getPixels(pixels, 0, w, 0, 0, w, h)
        if (src !== bitmap) src.recycle()

        var sumR = 0L
        var sumG = 0L
        var sumB = 0L
        for (px in pixels) {
            sumR += (px shr 16) and 0xFF
            sumG += (px shr 8) and 0xFF
            sumB += px and 0xFF
        }
        val avgR = (sumR / count).toInt()
        val avgG = (sumG / count).toInt()
        val avgB = (sumB / count).toInt()
        return (0.299 * avgR + 0.587 * avgG + 0.114 * avgB).toInt().coerceIn(0, 255)
    }

    private fun rgbToHex(r: Int, g: Int, b: Int): String {
        return String.format(Locale.US, "#%02x%02x%02x", r and 0xFF, g and 0xFF, b and 0xFF)
    }

    fun getPixelColor(bitmap: Bitmap): String {
        val src = downsampleIfNeeded(bitmap)
        val w = src.width
        val h = src.height
        val count = w * h
        if (count <= 0) return "#000000"
        val pixels = IntArray(count)
        src.getPixels(pixels, 0, w, 0, 0, w, h)
        if (src !== bitmap) src.recycle()

        val hist = HashMap<Int, Int>()
        for (px in pixels) {
            val a = (px ushr 24) and 0xFF
            if (a < 128) continue
            val r = (px shr 16) and 0xFF
            val g = (px shr 8) and 0xFF
            val b = px and 0xFF
            if (r + g + b < 45) continue
            val key = ((r and 0xF0) shl 16) or ((g and 0xF0) shl 8) or (b and 0xF0)
            hist[key] = (hist[key] ?: 0) + 1
        }
        val best = hist.maxByOrNull { it.value }?.key ?: return "#000000"
        return rgbToHex((best shr 16) and 0xFF, (best shr 8) and 0xFF, best and 0xFF)
    }

    fun getPixelDominant(bitmap: Bitmap): List<String> {
        val src = downsampleIfNeeded(bitmap)
        val w = src.width
        val h = src.height
        val count = w * h
        if (count <= 0) return listOf("#000000", "#000000", "#000000")
        val pixels = IntArray(count)
        src.getPixels(pixels, 0, w, 0, 0, w, h)
        if (src !== bitmap) src.recycle()

        val hist = HashMap<Int, Int>()
        for (px in pixels) {
            val a = (px ushr 24) and 0xFF
            if (a < 128) continue
            val r = (px shr 16) and 0xFF
            val g = (px shr 8) and 0xFF
            val b = px and 0xFF
            if (r + g + b < 45) continue
            val key = ((r and 0xF0) shl 16) or ((g and 0xF0) shl 8) or (b and 0xF0)
            hist[key] = (hist[key] ?: 0) + 1
        }
        val sorted = hist.entries.sortedByDescending { it.value }
        val chosen = ArrayList<Int>(3)
        for ((key, _) in sorted) {
            val r = (key shr 16) and 0xFF
            val g = (key shr 8) and 0xFF
            val b = key and 0xFF
            val tooClose = chosen.any { ex ->
                val dr = r - ((ex shr 16) and 0xFF)
                val dg = g - ((ex shr 8) and 0xFF)
                val db = b - (ex and 0xFF)
                dr * dr + dg * dg + db * db < 32 * 32
            }
            if (!tooClose) {
                chosen.add(key)
                if (chosen.size >= 3) break
            }
        }
        while (chosen.size < 3) {
            chosen.add(chosen.lastOrNull() ?: 0)
        }
        return chosen.map { rgbToHex((it shr 16) and 0xFF, (it shr 8) and 0xFF, it and 0xFF) }
    }

    fun bitmapToBase64DataUrl(bitmap: Bitmap, quality: Int = 90): String {
        val baos = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, quality, baos)
        val encoded = Base64.encodeToString(baos.toByteArray(), Base64.NO_WRAP)
        return "data:image/jpeg;base64,$encoded"
    }
}
