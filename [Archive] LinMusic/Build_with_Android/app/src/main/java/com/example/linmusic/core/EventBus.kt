package com.example.linmusic.core

import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Mirrors HarmonyOS @ohos.events.emitter channel architecture:
 * 712: metadata + cover
 * 713: current time + formatted
 * 714: playing list
 * 715: playing index
 * 716: play status ("playing" | "pause" | "complete")
 * 717: play mode (0..3)
 * 718: like status
 * 719: sleep timer remaining ms
 * 812: library updated
 * 912: back gesture signal
 * 1012: ui_mode switched
 */
typealias EventBusListener = (Map<String, Any?>) -> Unit

object EventBus {
    const val EVENT_META = 712
    const val EVENT_TIME = 713
    const val EVENT_PLAY_LIST = 714
    const val EVENT_PLAY_INDEX = 715
    const val EVENT_PLAY_STATUS = 716
    const val EVENT_PLAY_MODE = 717
    const val EVENT_LIKE = 718
    const val EVENT_TIMING = 719
    const val EVENT_SONGS_UPDATE = 812
    const val EVENT_BACK_GESTURE = 912
    const val EVENT_UI_MODE = 1012

    private val listeners = ConcurrentHashMap<Int, CopyOnWriteArrayList<EventBusListener>>()

    fun on(eventId: Int, listener: EventBusListener) {
        val list = listeners.getOrPut(eventId) { CopyOnWriteArrayList() }
        list.add(listener)
    }

    fun off(eventId: Int, listener: EventBusListener) {
        listeners[eventId]?.remove(listener)
    }

    fun emit(eventId: Int, data: Map<String, Any?> = emptyMap()) {
        listeners[eventId]?.forEach { listener ->
            try {
                listener(data)
            } catch (e: Exception) {
                SystemFunction.log("EventBus($eventId) error: $e", "error")
            }
        }
    }
}
