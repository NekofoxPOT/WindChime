package com.example.linmusic.core.files

import android.content.Context
import android.net.Uri
import com.example.linmusic.core.EventBus
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.NativeUtils
import com.example.linmusic.core.SystemFunction
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Mirrors HarmonyOS package/files_manager/class_files_manager.ets
 */
class FilesManager(
    private val context: Context,
    val globalConfig: GlobalConfig,
    val metaManager: MetaManager
) {
    private val workingFlag = AtomicBoolean(false)

    val downloadManager = DownloadManager(context, globalConfig, metaManager)
    val externalManager = ExternalManager(context, globalConfig, metaManager)

    @Volatile var allSongsList: List<String> = emptyList()
    @Volatile var externalSongsList: List<String> = emptyList()
    @Volatile var dsdSongsList: List<String> = emptyList()
    @Volatile var hrSongsList: List<String> = emptyList()
    @Volatile var playList: Map<String, List<String>> = emptyMap()
    @Volatile var artistList: Map<String, List<String>> = emptyMap()
    @Volatile var albumList: Map<String, List<String>> = emptyMap()
    @Volatile var albumArtistList: Map<String, List<String>> = emptyMap()
    @Volatile var genreList: Map<String, List<String>> = emptyMap()

    init {
        File(context.filesDir, "files_manager").mkdirs()
    }

    private fun mergeMap(
        mapA: Map<String, List<String>>,
        mapB: Map<String, List<String>>
    ): Map<String, List<String>> {
        val tmp = LinkedHashMap<String, MutableList<String>>()
        for ((k, v) in mapA) {
            tmp.getOrPut(k) { mutableListOf() }.addAll(v)
        }
        for ((k, v) in mapB) {
            tmp.getOrPut(k) { mutableListOf() }.addAll(v)
        }
        val result = LinkedHashMap<String, List<String>>()
        for (k in NativeUtils.sortStringArray(tmp.keys.toList())) {
            result[k] = NativeUtils.sortStringArray(tmp[k].orEmpty())
        }
        return result
    }

    private fun updateData() {
        allSongsList = NativeUtils.sortStringArray(downloadManager.allSongsList + externalManager.allSongsList)
        externalSongsList = externalManager.allSongsList.toList()
        dsdSongsList = downloadManager.dsdSongsList.toList()
        hrSongsList = NativeUtils.sortStringArray(downloadManager.hrSongsList + externalManager.hrSongsList)
        playList = downloadManager.playList.mapValues { it.value.toList() }
        artistList = mergeMap(downloadManager.artistList, externalManager.artistList)
        albumList = mergeMap(downloadManager.albumList, externalManager.albumList)
        albumArtistList = mergeMap(downloadManager.albumArtistList, externalManager.albumArtistList)
        genreList = mergeMap(downloadManager.genreList, externalManager.genreList)

        EventBus.emit(EventBus.EVENT_SONGS_UPDATE)
        SystemFunction.log("files_manager: 曲库列表完成 (total=${allSongsList.size})。")
    }

    suspend fun scanData(fast: Boolean = true) {
        if (!workingFlag.compareAndSet(false, true)) return
        try {
            if (fast) {
                SystemFunction.log("files_manager: 快速扫描")
                downloadManager.scanDataFast()
            } else {
                SystemFunction.log("files_manager: 完整扫描")
                downloadManager.scanData()
            }
            updateData()
            SystemFunction.log("files_manager: 扫描完成!")
            SystemFunction.notice(context, "扫描完成！")
        } catch (e: Exception) {
            SystemFunction.log("files_manager: 扫描出错: $e", "error")
        } finally {
            workingFlag.set(false)
        }
    }

    fun getDir(path: String = ""): List<List<String>> = downloadManager.getDir(path)

    suspend fun importExternalUris(uris: List<Uri>) {
        if (uris.isEmpty()) return
        if (!workingFlag.compareAndSet(false, true)) return
        try {
            externalManager.importUris(uris)
            updateData()
        } catch (e: Exception) {
            SystemFunction.log("files_manager: 外部歌曲添加出错: $e", "error")
        } finally {
            workingFlag.set(false)
        }
    }

    suspend fun delExternalSongs(delList: List<String>) {
        if (!workingFlag.compareAndSet(false, true)) return
        try {
            externalManager.delExternalSong(delList)
            updateData()
        } catch (e: Exception) {
            SystemFunction.log("files_manager: 外部歌曲删除出错: $e", "error")
        } finally {
            workingFlag.set(false)
        }
    }

    suspend fun loadData() {
        downloadManager.loadData()
        externalManager.scanData()
        updateData()
    }
}
