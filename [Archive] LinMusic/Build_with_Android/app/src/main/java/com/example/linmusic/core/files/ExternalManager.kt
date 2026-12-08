package com.example.linmusic.core.files

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.NativeUtils
import com.example.linmusic.core.SystemFunction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

/**
 * Mirrors HarmonyOS package/files_manager/external_manager.ets
 */
class ExternalManager(
    private val context: Context,
    @Suppress("unused") private val globalConfig: GlobalConfig,
    private val metaManager: MetaManager
) {
    private val externalDir: File = File(context.filesDir, "files_manager/external").apply { mkdirs() }

    var allSongsList: MutableList<String> = mutableListOf()
    var hrSongsList: MutableList<String> = mutableListOf()
    var artistList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var albumList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var albumArtistList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var genreList: MutableMap<String, MutableList<String>> = LinkedHashMap()

    private fun fileExtWithDot(path: String): String {
        val idx = path.lastIndexOf('.')
        return if (idx >= 0) path.substring(idx).lowercase(Locale.ROOT) else ""
    }

    private fun saveData(data: Map<String, List<List<String>>>) {
        allSongsList = mutableListOf()
        hrSongsList = mutableListOf()
        val rawArtist = LinkedHashMap<String, MutableList<String>>()
        val rawAlbum = LinkedHashMap<String, MutableList<String>>()
        val rawAlbumArtist = LinkedHashMap<String, MutableList<String>>()
        val rawGenre = LinkedHashMap<String, MutableList<String>>()

        for ((key, value) in data) {
            if (value.size < 2 || value[0].size < 6 || value[1].size < 5) continue
            allSongsList.add(key)

            val ext = fileExtWithDot(key)
            if (ext in DownloadManager.HIRES_EXT &&
                value[0][4] in DownloadManager.HIRES_RATES &&
                value[0][5] in DownloadManager.HIRES_BITS
            ) {
                hrSongsList.add(key)
            }

            rawArtist.getOrPut(value[1][1]) { mutableListOf() }.add(key)
            rawAlbum.getOrPut(value[1][2]) { mutableListOf() }.add(key)
            rawAlbumArtist.getOrPut(value[1][3]) { mutableListOf() }.add(key)
            rawGenre.getOrPut(value[1][4]) { mutableListOf() }.add(key)
        }

        allSongsList = NativeUtils.sortStringArray(allSongsList)
        hrSongsList = NativeUtils.sortStringArray(hrSongsList)
        artistList = sortMap(rawArtist)
        albumList = sortMap(rawAlbum)
        albumArtistList = sortMap(rawAlbumArtist)
        genreList = sortMap(rawGenre)
    }

    private fun sortMap(src: Map<String, List<String>>): MutableMap<String, MutableList<String>> {
        val out = LinkedHashMap<String, MutableList<String>>()
        for (k in NativeUtils.sortStringArray(src.keys.toList())) {
            out[k] = NativeUtils.sortStringArray(src[k].orEmpty())
        }
        return out
    }

    private fun queryDisplayName(uri: Uri): String {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) {
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    val name = c.getString(idx)
                    if (!name.isNullOrBlank()) return name
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/') ?: "audio_${System.currentTimeMillis()}.mp3"
    }

    suspend fun importUris(uris: List<Uri>) = withContext(Dispatchers.IO) {
        var success = 0
        SystemFunction.log("外部添加 ${uris.size} 首歌曲")
        for (uri in uris) {
            try {
                val displayName = queryDisplayName(uri).replace(Regex("[/\\\\]"), "_")
                val destFile = File(externalDir, displayName)
                context.contentResolver.openInputStream(uri)?.use { input ->
                    destFile.outputStream().use { output ->
                        input.copyTo(output)
                    }
                }
                val meta = metaManager.getMeta(destFile.absolutePath)
                if (meta[0].isNotEmpty()) {
                    success++
                } else {
                    destFile.delete()
                }
            } catch (e: Exception) {
                SystemFunction.log("外部歌曲添加失败: $e", "error")
            }
        }

        scanData()
        SystemFunction.log("添加 $success 首")
        SystemFunction.notice(context, "成功添加 $success 首歌曲")
    }

    suspend fun delExternalSong(delList: List<String>) = withContext(Dispatchers.IO) {
        var count = 0
        for (p in delList) {
            try {
                val f = File(p)
                if (f.exists() && f.delete()) count++
            } catch (_: Exception) {
            }
        }
        scanData()
        SystemFunction.log("删除 $count 首")
        SystemFunction.notice(context, "成功删除 $count 首歌曲")
    }

    suspend fun scanData() = withContext(Dispatchers.IO) {
        externalDir.mkdirs()
        val files = externalDir.listFiles()?.filter { it.isFile }?.map { it.absolutePath }.orEmpty()
        val meta = metaManager.getMetaBatch(files)
        saveData(meta)
    }
}
