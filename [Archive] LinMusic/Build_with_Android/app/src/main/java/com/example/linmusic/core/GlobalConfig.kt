package com.example.linmusic.core

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.File

/**
 * Mirrors HarmonyOS package/class_global_config.ets
 */
class GlobalConfig(private val context: Context) {

    private val rootDir: File = context.filesDir
    private val configFile: File = File(rootDir, "config.json")

    var reset: Boolean = false
    var version: String by mutableStateOf("0")
    // false = 系统(官方)播放器, true = 风铃(星铃)播放器
    var playerMode: Boolean by mutableStateOf(false)
    var dsdSupport: Boolean by mutableStateOf(true)
    // 0: 个性(web), 1: 极简, 2: 灵动, 3: 液态
    var uiMode: Int by mutableIntStateOf(0)

    init {
        val tmp = DataSaveLoad.loadArray(configFile)
        if (tmp.size >= 4) {
            version = tmp[0]
            playerMode = tmp[1] == "true"
            dsdSupport = tmp[2] == "true"
            uiMode = tmp[3].toIntOrNull() ?: 0
        }
    }

    fun saveData() {
        if (!reset) {
            DataSaveLoad.saveArray(
                listOf(
                    version,
                    playerMode.toString(),
                    dsdSupport.toString(),
                    uiMode.toString()
                ),
                configFile
            )
            SystemFunction.log("global_config: 保存完成!")
        }
    }

    fun resetApp(onTerminate: () -> Unit) {
        reset = true
        rootDir.listFiles()?.forEach { child ->
            try {
                child.deleteRecursively()
            } catch (_: Exception) {
            }
        }
        onTerminate()
    }
}
