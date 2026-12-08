package com.example.linmusic.core

import org.json.JSONArray
import java.io.File

/**
 * Mirrors HarmonyOS package/data_save_load.ets
 */
object DataSaveLoad {

    private fun writeTextAtomic(file: File, content: String): Boolean {
        return try {
            file.parentFile?.mkdirs()
            val tmp = File(file.parentFile, "${file.name}.tmp")
            tmp.writeText(content, Charsets.UTF_8)
            if (file.exists()) {
                file.delete()
            }
            if (!tmp.renameTo(file)) {
                file.writeText(content, Charsets.UTF_8)
                tmp.delete()
            }
            true
        } catch (e: Exception) {
            SystemFunction.log("保存 ${file.absolutePath} 失败: $e", "error")
            false
        }
    }

    fun saveArray(data: List<String>, file: File): Boolean {
        val arr = JSONArray()
        for (item in data) {
            arr.put(item)
        }
        return writeTextAtomic(file, arr.toString())
    }

    fun loadArray(file: File): MutableList<String> {
        if (!file.exists()) return mutableListOf()
        return try {
            val json = file.readText(Charsets.UTF_8)
            val arr = JSONArray(json)
            val result = ArrayList<String>(arr.length())
            for (i in 0 until arr.length()) {
                result.add(arr.optString(i, ""))
            }
            result
        } catch (e: Exception) {
            SystemFunction.log("读取 ${file.absolutePath} 失败: $e", "error")
            mutableListOf()
        }
    }

    fun saveMapCustA(data: Map<String, List<List<String>>>, file: File): Boolean {
        val entries = JSONArray()
        for ((k, v) in data) {
            val pair = JSONArray()
            pair.put(k)
            val outer = JSONArray()
            for (innerList in v) {
                val inner = JSONArray()
                for (s in innerList) inner.put(s)
                outer.put(inner)
            }
            pair.put(outer)
            entries.put(pair)
        }
        return writeTextAtomic(file, entries.toString())
    }

    fun loadMapCustA(file: File): MutableMap<String, List<List<String>>> {
        if (!file.exists()) return LinkedHashMap()
        return try {
            val json = file.readText(Charsets.UTF_8)
            val arr = JSONArray(json)
            val result = LinkedHashMap<String, List<List<String>>>()
            for (i in 0 until arr.length()) {
                val entry = arr.optJSONArray(i) ?: continue
                if (entry.length() < 2) continue
                val key = entry.optString(0, "")
                val outerJson = entry.optJSONArray(1) ?: continue
                val outerList = ArrayList<List<String>>(outerJson.length())
                for (j in 0 until outerJson.length()) {
                    val innerJson = outerJson.optJSONArray(j) ?: continue
                    val innerList = ArrayList<String>(innerJson.length())
                    for (k in 0 until innerJson.length()) {
                        innerList.add(innerJson.optString(k, ""))
                    }
                    outerList.add(innerList)
                }
                result[key] = outerList
            }
            result
        } catch (e: Exception) {
            SystemFunction.log("读取 ${file.absolutePath} 失败: $e", "error")
            LinkedHashMap()
        }
    }

    fun saveMapCustB(data: Map<String, List<String>>, file: File): Boolean {
        val entries = JSONArray()
        for ((k, v) in data) {
            val pair = JSONArray()
            pair.put(k)
            val arr = JSONArray()
            for (s in v) arr.put(s)
            pair.put(arr)
            entries.put(pair)
        }
        return writeTextAtomic(file, entries.toString())
    }

    fun loadMapCustB(file: File): MutableMap<String, MutableList<String>> {
        if (!file.exists()) return LinkedHashMap()
        return try {
            val json = file.readText(Charsets.UTF_8)
            val arr = JSONArray(json)
            val result = LinkedHashMap<String, MutableList<String>>()
            for (i in 0 until arr.length()) {
                val entry = arr.optJSONArray(i) ?: continue
                if (entry.length() < 2) continue
                val key = entry.optString(0, "")
                val valJson = entry.optJSONArray(1) ?: continue
                val list = ArrayList<String>(valJson.length())
                for (j in 0 until valJson.length()) {
                    list.add(valJson.optString(j, ""))
                }
                result[key] = list
            }
            result
        } catch (e: Exception) {
            SystemFunction.log("读取 ${file.absolutePath} 失败: $e", "error")
            LinkedHashMap()
        }
    }
}
