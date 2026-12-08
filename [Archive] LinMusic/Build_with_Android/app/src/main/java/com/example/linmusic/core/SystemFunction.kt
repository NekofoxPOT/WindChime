package com.example.linmusic.core

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.util.Log
import android.widget.Toast

object SystemFunction {
    private const val TAG = "[LinMusic]"
    private val mainHandler = Handler(Looper.getMainLooper())

    fun log(msg: String, level: String = "info") {
        if (level == "error") {
            Log.e(TAG, msg)
        } else {
            Log.i(TAG, msg)
        }
    }

    fun notice(context: Context, msg: String) {
        mainHandler.post {
            try {
                Toast.makeText(context.applicationContext, msg, Toast.LENGTH_SHORT).show()
            } catch (e: Exception) {
                log("通知失效: $e", "error")
            }
        }
    }

    fun vib(context: Context) {
        try {
            val vibrator = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val manager = context.getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
                manager?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                context.getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
            }
            vibrator?.vibrate(VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK))
        } catch (e: Exception) {
            log("马达震动失败: $e", "error")
        }
    }
}
