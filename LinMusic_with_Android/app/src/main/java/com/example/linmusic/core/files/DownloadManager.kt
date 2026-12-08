package com.example.linmusic.core.files

import android.content.Context
import android.os.Environment
import android.provider.MediaStore
import com.example.linmusic.core.DataSaveLoad
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.NativeUtils
import com.example.linmusic.core.SystemFunction
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

/**
 * Mirrors HarmonyOS package/files_manager/download_manager.ets
 */
class DownloadManager(
    private val context: Context,
    private val globalConfig: GlobalConfig,
    private val metaManager: MetaManager
) {
    companion object {
        val SUPPORT_AUDIO_FORMAT = setOf(".m4a", ".aac", ".mp3", ".ogg", ".wav", ".flac", ".amr", ".ape", ".opus")
        val SUPPORT_DSD_FORMAT = setOf(".dff", ".dsf", ".dst")
        val HIRES_EXT = setOf(".wav", ".flac", ".ape")
        val HIRES_RATES = setOf("48khz", "64khz", "88.2khz", "96khz", "128khz", "176.4khz", "192khz", "352.8khz", "384khz")
        val HIRES_BITS = setOf("24bit", "32bit")
    }

    private val downloadManagerDir: File = File(context.filesDir, "files_manager/download").apply { mkdirs() }

    /**
     * Song directory matching UI hint "内部储存/Download/铃音"
     * (Falls back to Download/com.nekofox.linmusic if already populated)
     */
    fun getSongRootDir(): File {
        val downloads = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val linDir = File(downloads, "铃音")
        val pkgDir = File(downloads, "com.nekofox.linmusic")
        if (!linDir.exists() && pkgDir.exists()) {
            return pkgDir
        }
        if (!linDir.exists()) {
            try { linDir.mkdirs() } catch (_: Exception) {}
        }
        return linDir
    }

    var metaCache: MutableMap<String, List<List<String>>> = LinkedHashMap()
    var allSongsList: MutableList<String> = mutableListOf()
    var dsdSongsList: MutableList<String> = mutableListOf()
    var hrSongsList: MutableList<String> = mutableListOf()
    var playList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var artistList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var albumList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var albumArtistList: MutableMap<String, MutableList<String>> = LinkedHashMap()
    var genreList: MutableMap<String, MutableList<String>> = LinkedHashMap()

    private fun fileExtWithDot(path: String): String {
        val idx = path.lastIndexOf('.')
        return if (idx >= 0) path.substring(idx).lowercase(Locale.ROOT) else ""
    }

    private fun collectAudioFiles(root: File): List<String> {
        val found = LinkedHashSet<String>()
        val allowed = if (globalConfig.dsdSupport) {
            SUPPORT_AUDIO_FORMAT + SUPPORT_DSD_FORMAT
        } else {
            SUPPORT_AUDIO_FORMAT
        }

        // 1. Direct recursive filesystem traversal in Download/铃音
        if (root.exists() && root.isDirectory) {
            root.walkTopDown().forEach { f ->
                if (f.isFile) {
                    val ext = fileExtWithDot(f.name)
                    if (ext in allowed) {
                        found.add(f.absolutePath)
                    }
                }
            }
        }

        // 2. Supplement via MediaStore in case scoped storage filters direct listing
        try {
            val rootPrefix = root.absolutePath.trimEnd('/') + "/"
            val projection = arrayOf(MediaStore.Audio.Media.DATA)
            context.contentResolver.query(
                MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                projection,
                "${MediaStore.Audio.Media.DATA} LIKE ?",
                arrayOf("$rootPrefix%"),
                null
            )?.use { cursor ->
                val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
                if (dataCol >= 0) {
                    while (cursor.moveToNext()) {
                        val path = cursor.getString(dataCol) ?: continue
                        val f = File(path)
                        if (f.exists() && f.isFile && fileExtWithDot(path) in allowed) {
                            found.add(path)
                        }
                    }
                }
            }
        } catch (_: Exception) {
        }

        return found.toList()
    }

    private fun scanPlayList() {
        SystemFunction.log("files_manager: 扫描列表")
        playList = LinkedHashMap()
        val root = getSongRootDir()
        if (root.exists() && root.isDirectory) {
            root.walkTopDown()
                .filter { it.isFile && it.extension.equals("m3u", ignoreCase = true) }
                .forEach { m3uFile ->
                    try {
                        val lines = m3uFile.readText(Charsets.UTF_8)
                            .replace("\r\n", "\n")
                            .split("\n")
                            .map { it.trim() }
                            .filter { it.isNotEmpty() && !it.startsWith("#") }
                        val envDir = m3uFile.parentFile ?: root
                        val songs = mutableListOf<String>()
                        for (line in lines) {
                            val normalized = line.replace('\\', '/')
                            val candidate = if (normalized.startsWith("/")) File(normalized) else File(envDir, normalized)
                            if (!candidate.exists() || !candidate.isFile) continue
                            val ext = fileExtWithDot(candidate.name)
                            if (ext in SUPPORT_AUDIO_FORMAT) {
                                songs.add(candidate.absolutePath)
                            } else if (ext in SUPPORT_DSD_FORMAT && globalConfig.dsdSupport) {
                                songs.add(candidate.absolutePath)
                            }
                        }
                        var listName = NativeUtils.extractFilename(m3uFile.absolutePath)
                        while (playList.containsKey(listName)) {
                            listName += " "
                        }
                        playList[listName] = songs
                    } catch (_: Exception) {
                    }
                }
        }
        DataSaveLoad.saveMapCustB(playList, File(downloadManagerDir, "play_list.json"))
    }

    private fun saveData(data: Map<String, List<List<String>>>) {
        scanPlayList()

        allSongsList = mutableListOf()
        dsdSongsList = mutableListOf()
        hrSongsList = mutableListOf()
        val rawArtist = LinkedHashMap<String, MutableList<String>>()
        val rawAlbum = LinkedHashMap<String, MutableList<String>>()
        val rawAlbumArtist = LinkedHashMap<String, MutableList<String>>()
        val rawGenre = LinkedHashMap<String, MutableList<String>>()

        SystemFunction.log("files_manager: 歌曲分类中。")
        for ((key, value) in data) {
            if (value.size < 2 || value[0].size < 6 || value[1].size < 5) continue
            allSongsList.add(key)

            val ext = fileExtWithDot(key)
            if (ext in SUPPORT_DSD_FORMAT) {
                dsdSongsList.add(key)
                hrSongsList.add(key)
            }
            if (ext in HIRES_EXT && value[0][4] in HIRES_RATES && value[0][5] in HIRES_BITS) {
                if (key !in hrSongsList) hrSongsList.add(key)
            }

            rawArtist.getOrPut(value[1][1]) { mutableListOf() }.add(key)
            rawAlbum.getOrPut(value[1][2]) { mutableListOf() }.add(key)
            rawAlbumArtist.getOrPut(value[1][3]) { mutableListOf() }.add(key)
            rawGenre.getOrPut(value[1][4]) { mutableListOf() }.add(key)
        }

        allSongsList = NativeUtils.sortStringArray(allSongsList)
        dsdSongsList = NativeUtils.sortStringArray(dsdSongsList)
        hrSongsList = NativeUtils.sortStringArray(hrSongsList)

        artistList = sortMap(rawArtist)
        albumList = sortMap(rawAlbum)
        albumArtistList = sortMap(rawAlbumArtist)
        genreList = sortMap(rawGenre)

        DataSaveLoad.saveArray(allSongsList, File(downloadManagerDir, "all_songs.json"))
        DataSaveLoad.saveArray(dsdSongsList, File(downloadManagerDir, "dsd.json"))
        DataSaveLoad.saveArray(hrSongsList, File(downloadManagerDir, "hr.json"))
        DataSaveLoad.saveMapCustB(artistList, File(downloadManagerDir, "artist.json"))
        DataSaveLoad.saveMapCustB(albumList, File(downloadManagerDir, "album.json"))
        DataSaveLoad.saveMapCustB(albumArtistList, File(downloadManagerDir, "album_artist.json"))
        DataSaveLoad.saveMapCustB(genreList, File(downloadManagerDir, "genre.json"))
    }

    private fun sortMap(src: Map<String, List<String>>): MutableMap<String, MutableList<String>> {
        val out = LinkedHashMap<String, MutableList<String>>()
        for (k in NativeUtils.sortStringArray(src.keys.toList())) {
            out[k] = NativeUtils.sortStringArray(src[k].orEmpty())
        }
        return out
    }

    suspend fun scanDataFast() = withContext(Dispatchers.IO) {
        val root = getSongRootDir()
        val tmpAudio = collectAudioFiles(root)

        val tmpMeta = LinkedHashMap<String, List<List<String>>>()
        val cacheMiss = mutableListOf<String>()

        for (p in tmpAudio) {
            val cached = metaCache[p]
            val mtimeStr = File(p).lastModified().toString()
            if (cached != null && cached.isNotEmpty() && cached[0].size > 1 && cached[0][1] == mtimeStr) {
                tmpMeta[p] = cached
            } else {
                cacheMiss.add(p)
            }
        }

        val rawMeta = metaManager.getMetaBatch(cacheMiss)
        for ((k, v) in rawMeta) {
            if (v[0].isNotEmpty()) tmpMeta[k] = v
        }

        saveData(tmpMeta)
        metaCache = tmpMeta
        DataSaveLoad.saveMapCustA(metaCache, File(downloadManagerDir, "meta_cache.json"))
    }

    suspend fun scanData() = withContext(Dispatchers.IO) {
        val root = getSongRootDir()
        val tmpAudio = collectAudioFiles(root)

        SystemFunction.log("files_manager: 获取元数据 (${tmpAudio.size})")
        val tmpMeta = LinkedHashMap<String, List<List<String>>>()
        val rawMeta = metaManager.getMetaBatch(tmpAudio)
        for ((k, v) in rawMeta) {
            if (v[0].isNotEmpty()) tmpMeta[k] = v
        }

        saveData(tmpMeta)
        metaCache = tmpMeta
        DataSaveLoad.saveMapCustA(metaCache, File(downloadManagerDir, "meta_cache.json"))
    }

    fun getDir(subPath: String = ""): List<List<String>> {
        val dirs = mutableListOf<String>()
        val files = mutableListOf<String>()
        val playlists = mutableListOf<String>()
        val root = getSongRootDir()
        val target = if (subPath.isBlank()) root else File(root, subPath)

        try {
            if (target.isDirectory) {
                target.listFiles()?.forEach { child ->
                    if (child.isDirectory) {
                        val hasSupported = child.walkTopDown().any { f ->
                            if (!f.isFile) return@any false
                            val ext = fileExtWithDot(f.name)
                            ext in SUPPORT_AUDIO_FORMAT ||
                                (globalConfig.dsdSupport && ext in SUPPORT_DSD_FORMAT) ||
                                ext == ".m3u"
                        }
                        if (hasSupported) dirs.add(child.name)
                    } else if (child.isFile) {
                        val ext = fileExtWithDot(child.name)
                        if (ext in SUPPORT_AUDIO_FORMAT) {
                            files.add(child.absolutePath)
                        } else if (ext in SUPPORT_DSD_FORMAT && globalConfig.dsdSupport) {
                            files.add(child.absolutePath)
                        } else if (ext == ".m3u") {
                            playlists.add(child.absolutePath)
                        }
                    }
                }
            } else if (target.isFile && target.extension.equals("m3u", ignoreCase = true)) {
                val envDir = target.parentFile ?: root
                target.readText(Charsets.UTF_8)
                    .replace("\r\n", "\n")
                    .split("\n")
                    .map { it.trim() }
                    .filter { it.isNotEmpty() && !it.startsWith("#") }
                    .forEach { line ->
                        val norm = line.replace('\\', '/')
                        val candidate = if (norm.startsWith("/")) File(norm) else File(envDir, norm)
                        if (candidate.exists() && candidate.isFile) {
                            val ext = fileExtWithDot(candidate.name)
                            if (ext in SUPPORT_AUDIO_FORMAT || (globalConfig.dsdSupport && ext in SUPPORT_DSD_FORMAT)) {
                                files.add(candidate.absolutePath)
                            }
                        }
                    }
            }
        } catch (_: Exception) {
        }

        return listOf(
            NativeUtils.sortStringArray(dirs),
            NativeUtils.sortStringArray(files),
            NativeUtils.sortStringArray(playlists)
        )
    }

    fun loadData() {
        metaCache = DataSaveLoad.loadMapCustA(File(downloadManagerDir, "meta_cache.json"))
        allSongsList = DataSaveLoad.loadArray(File(downloadManagerDir, "all_songs.json"))
            .filter { File(it).exists() }.toMutableList()
        dsdSongsList = DataSaveLoad.loadArray(File(downloadManagerDir, "dsd.json"))
            .filter { File(it).exists() }.toMutableList()
        hrSongsList = DataSaveLoad.loadArray(File(downloadManagerDir, "hr.json"))
            .filter { File(it).exists() }.toMutableList()

        playList = filterExistingMap(DataSaveLoad.loadMapCustB(File(downloadManagerDir, "play_list.json")))
        artistList = filterExistingMap(DataSaveLoad.loadMapCustB(File(downloadManagerDir, "artist.json")))
        albumList = filterExistingMap(DataSaveLoad.loadMapCustB(File(downloadManagerDir, "album.json")))
        albumArtistList = filterExistingMap(DataSaveLoad.loadMapCustB(File(downloadManagerDir, "album_artist.json")))
        genreList = filterExistingMap(DataSaveLoad.loadMapCustB(File(downloadManagerDir, "genre.json")))
    }

    private fun filterExistingMap(src: Map<String, List<String>>): MutableMap<String, MutableList<String>> {
        val out = LinkedHashMap<String, MutableList<String>>()
        for ((k, v) in src) {
            val valid = v.filter { File(it).exists() }.toMutableList()
            if (valid.isNotEmpty()) out[k] = valid
        }
        return out
    }
}
