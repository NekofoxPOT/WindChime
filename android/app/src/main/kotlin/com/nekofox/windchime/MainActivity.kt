package com.nekofox.windchime

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.database.ContentObserver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.fonts.SystemFonts
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.ExifInterface
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.DocumentsContract
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.provider.Settings
import android.system.Os
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.min

class MainActivity : FlutterActivity() {

    companion object {
        private const val PLATFORM_CHANNEL = "com.nekofox.windchime/platform"
        private const val REQ_CODE_PERMISSIONS = 2001
        private const val REQ_CODE_PICK_DIRECTORY = 2002
        private const val REQ_CODE_ALL_FILES_ACCESS = 2003
        private const val REQ_CODE_PICK_AVATAR = 2004
        private const val REQ_CODE_SAVE_DOCUMENT = 2005
        private const val REQ_CODE_PICK_DOCUMENT = 2006
        private const val REQ_CODE_PICK_SAVE_TARGET = 2007
        private const val AVATAR_FILE_PREFIX = "settings_avatar_"
        private const val AVATAR_SRC_PREFIX = "avatar_crop_src_"
    }

    private var platformChannel: MethodChannel? = null
    private lateinit var audioManager: AudioManager
    private var vibrator: Vibrator? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()

    private var volumeObservationEnabled = false
    private var volumeObserver: ContentObserver? = null
    private var volumeBroadcastReceiver: BroadcastReceiver? = null
    private var volumeDeviceCallback: AudioDeviceCallback? = null
    private var routeDeviceCallback: AudioDeviceCallback? = null
    private var lastAppVolumeSetMs: Long = 0L
    private var lastEmittedVolumeKey: Triple<Int, Int, Int>? = null
    private val observedStepUnitsBySpan = HashMap<Int, Int>()
    private val isMiuiOrHyperOs: Boolean by lazy { detectMiuiOrHyperOs() }
    @Volatile
    private var initialSystemFontSignature: String? = null
    @Volatile
    private var initialHadCustomThemeFont: Boolean = false
    @Volatile
    private var lastEmittedSystemFontSignature: String? = null

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var pendingAllFilesResult: MethodChannel.Result? = null
    private var pendingAvatarResult: MethodChannel.Result? = null
    private var pendingSaveDocResult: MethodChannel.Result? = null
    private var pendingSaveDocSourcePath: String? = null
    private var pendingPickSaveTargetResult: MethodChannel.Result? = null
    private var pendingPickDocResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        audioManager = getSystemService(AudioManager::class.java)
        vibrator = resolveSystemVibrator()
        // True full-bleed edge-to-edge so ambient blurred cover fills behind status/nav bars
        // across Android 7 (API 24) through Android 14+ (API 34+).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        @Suppress("DEPRECATION")
        run {
            window.addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS)
            window.clearFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_STATUS)
            window.statusBarColor = Color.TRANSPARENT
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                // Flutter's SystemUiMode.edgeToEdge is a no-op below API 29, and API 24-25
                // lacks dark nav-bar icons. FLAG_TRANSLUCENT_NAVIGATION makes Android 7-9
                // render full-bleed blurred glass behind the 3-button nav bar with crisp
                // contrast while keeping MediaQuery.padding.bottom accurate.
                window.addFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION)
            } else {
                window.clearFlags(WindowManager.LayoutParams.FLAG_TRANSLUCENT_NAVIGATION)
                window.navigationBarColor = Color.TRANSPARENT
            }
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                window.decorView.systemUiVisibility =
                    View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                    View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                    View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!::audioManager.isInitialized) {
            audioManager = getSystemService(AudioManager::class.java)
        }
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PLATFORM_CHANNEL)
        platformChannel = channel

        channel.setMethodCallHandler { call, result ->
            handleMethodCall(call, result)
        }

        WindChimePlaybackService.commandListener = { command, payload ->
            val args = HashMap<String, Any?>(payload)
            args["command"] = command
            platformChannel?.invokeMethod("onMediaCommand", args)
        }

        if (routeDeviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    mainHandler.postDelayed({
                        platformChannel?.invokeMethod("onAudioOutputRouteChanged", readAudioOutputRouteMap())
                    }, 120L)
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                    mainHandler.postDelayed({
                        platformChannel?.invokeMethod("onAudioOutputRouteChanged", readAudioOutputRouteMap())
                    }, 120L)
                }
            }
            audioManager.registerAudioDeviceCallback(cb, mainHandler)
            routeDeviceCallback = cb
        }
    }

    override fun onResume() {
        super.onResume()
        if (volumeObservationEnabled) {
            platformChannel?.invokeMethod("onHardwareVolumeChanged", readHardwareVolumeMap())
        }
        checkAndEmitSystemFontChange()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        checkAndEmitSystemFontChange()
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            checkAndEmitSystemFontChange()
        }
    }

    override fun onDestroy() {
        setVolumeObservation(false)
        routeDeviceCallback?.let { cb ->
            try {
                audioManager.unregisterAudioDeviceCallback(cb)
            } catch (_: Throwable) {
                // Safe ignore
            }
        }
        routeDeviceCallback = null
        WindChimePlaybackService.commandListener = null
        platformChannel?.setMethodCallHandler(null)
        platformChannel = null
        ioExecutor.shutdownNow()
        super.onDestroy()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        // When Page 1 volume capsule is expanded, intercept hardware volume keys silently (doc/03 §2.4).
        if (volumeObservationEnabled) {
            when (keyCode) {
                KeyEvent.KEYCODE_VOLUME_UP -> {
                    adjustHardwareVolume(1)
                    return true
                }
                KeyEvent.KEYCODE_VOLUME_DOWN -> {
                    adjustHardwareVolume(-1)
                    return true
                }
            }
        }
        // Forward foreground hardware media keys (Bluetooth keyboards, USB DAC inline keys, car remotes).
        if (event != null && event.repeatCount == 0) {
            val mediaCmd = when (keyCode) {
                KeyEvent.KEYCODE_MEDIA_PLAY -> "play"
                KeyEvent.KEYCODE_MEDIA_PAUSE -> "pause"
                KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> "toggle_play_pause"
                KeyEvent.KEYCODE_MEDIA_NEXT -> "next"
                KeyEvent.KEYCODE_MEDIA_PREVIOUS -> "prev"
                KeyEvent.KEYCODE_MEDIA_STOP -> "stop"
                KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> "fast_forward"
                KeyEvent.KEYCODE_MEDIA_REWIND -> "rewind"
                else -> null
            }
            if (mediaCmd != null) {
                platformChannel?.invokeMethod(
                    "onMediaCommand",
                    mapOf("command" to mediaCmd, "reason" to "hardware_key"),
                )
                return true
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "syncMediaState" -> {
                syncMediaState(call)
                result.success(null)
            }
            "getMediaServiceDiagnostics" -> {
                result.success(
                    mapOf(
                        "notificationRebuildCount" to WindChimePlaybackService.notificationRebuildCount(),
                    ),
                )
            }
            "getDeviceCapabilities" -> {
                result.success(
                    mapOf(
                        "sdkInt" to Build.VERSION.SDK_INT,
                        "supportsAAudio" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O),
                        "hasAmplitudeControl" to hasVibratorAmplitudeControl(),
                    ),
                )
            }
            "getAudioOutputRouteInfo" -> {
                result.success(readAudioOutputRouteMap())
            }
            "getSystemFontInfo" -> {
                if (ioExecutor.isShutdown) {
                    result.success(
                        mapOf(
                            "signature" to "default",
                            "paths" to emptyList<String>(),
                            "isCustomThemeFont" to false,
                        ),
                    )
                } else {
                    ioExecutor.execute {
                        val info = readSystemFontInfoMap()
                        val sig = info["signature"] as? String ?: "default"
                        lastEmittedSystemFontSignature = sig
                        mainHandler.post { result.success(info) }
                    }
                }
            }
            "triggerHaptic" -> {
                val durationMs = (call.argument<Number>("durationMs")?.toLong() ?: 16L).coerceIn(5L, 80L)
                val amplitude = (call.argument<Number>("amplitude")?.toInt() ?: 165).coerceIn(1, 255)
                triggerNativeHaptic(durationMs, amplitude)
                result.success(null)
            }
            "pickAvatarSourceImage" -> {
                launchAvatarPicker(result)
            }
            "cropAndSaveAvatar" -> {
                val sourcePath = call.argument<String>("sourcePath") ?: ""
                val cropLeft = call.argument<Number>("cropLeft")?.toInt() ?: 0
                val cropTop = call.argument<Number>("cropTop")?.toInt() ?: 0
                val cropSide = call.argument<Number>("cropSide")?.toInt() ?: 0
                cropAndSaveAvatarAsync(sourcePath, cropLeft, cropTop, cropSide, result)
            }
            "discardAvatarSource" -> {
                val sourcePath = call.argument<String>("sourcePath") ?: ""
                discardAvatarSourceFile(sourcePath)
                result.success(null)
            }
            "clearAvatarImage" -> {
                clearSavedAvatarFiles()
                result.success(null)
            }
            "shareFiles" -> {
                val paths = call.argument<List<String>>("paths") ?: emptyList()
                result.success(shareLocalFiles(paths))
            }
            "saveDocumentWithSaf" -> {
                val suggestedName = call.argument<String>("suggestedName") ?: "playlist.m3u"
                val mimeType = call.argument<String>("mimeType") ?: "audio/x-mpegurl"
                val sourceFilePath = call.argument<String>("sourceFilePath") ?: ""
                launchSaveDocument(suggestedName, mimeType, sourceFilePath, result)
            }
            "pickSaveDocumentTarget" -> {
                val suggestedName = call.argument<String>("suggestedName") ?: "playlist.m3u"
                val mimeType = call.argument<String>("mimeType") ?: "audio/x-mpegurl"
                launchPickSaveTarget(suggestedName, mimeType, result)
            }
            "writeFileToSafUri" -> {
                val uriStr = call.argument<String>("uri") ?: ""
                val sourceFilePath = call.argument<String>("sourceFilePath") ?: ""
                writeFileToSafUri(uriStr, sourceFilePath, result)
            }
            "pickDocumentWithSaf" -> {
                val mimeTypes = call.argument<List<String>>("mimeTypes") ?: emptyList()
                launchPickDocument(mimeTypes, result)
            }
            "setHardwareVolumeObservation" -> {
                val enabled = call.argument<Boolean>("enabled") ?: false
                setVolumeObservation(enabled)
                result.success(readHardwareVolumeMap())
            }
            "getSystemVolume" -> {
                result.success(readHardwareVolumeMap())
            }
            "setSystemVolume" -> {
                val level = call.argument<Int>("level") ?: 0
                val rawMin = streamMinVolume()
                val rawMax = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(rawMin + 1)
                val stepUnit = detectVolumeStepUnit(rawMin, rawMax)
                val rawTarget = (level * stepUnit).coerceIn(rawMin, rawMax)
                // Record timestamp BEFORE mutating OS stream so ContentObserver / BroadcastReceiver
                // self-echoes are suppressed and NEVER fight active finger dragging.
                lastAppVolumeSetMs = SystemClock.uptimeMillis()
                // flags = 0 suppresses system HUD popup while glass capsule is visible
                audioManager.setStreamVolume(AudioManager.STREAM_MUSIC, rawTarget, 0)
                val snap = readHardwareVolumeMap()
                lastEmittedVolumeKey = Triple(
                    snap["min"] ?: 0,
                    snap["current"] ?: 0,
                    snap["max"] ?: 15,
                )
                result.success(snap)
            }
            "checkPermissions" -> {
                result.success(readPermissionsMap())
            }
            "requestAudioPermissions" -> {
                requestAudioPermissions(result)
            }
            "requestAllFilesAccess" -> {
                requestAllFilesAccess(result)
            }
            "pickDirectory" -> {
                launchDirectoryPicker(result)
            }
            "getSuggestedMusicDirs" -> {
                result.success(collectSuggestedMusicDirs())
            }
            "moveToBackground" -> {
                // Page 1 root Back gesture sends app to background without killing playback.
                moveTaskToBack(true)
                result.success(null)
            }
            "exitApp" -> {
                // Used after Reset App: tear down playback service, remove task, and exit cleanly
                // so the next launch performs a pristine cold start into Welcome onboarding.
                try {
                    stopService(Intent(this, WindChimePlaybackService::class.java))
                } catch (_: Throwable) {
                    // Safe ignore
                }
                result.success(null)
                mainHandler.postDelayed({
                    finishAndRemoveTask()
                    kotlin.system.exitProcess(0)
                }, 80L)
            }
            "openExternalUrl" -> {
                val url = call.argument<String>("url") ?: ""
                val fallbackUrl = call.argument<String>("fallbackUrl")
                result.success(openExternalUrl(url, fallbackUrl))
            }
            else -> result.notImplemented()
        }
    }

    private fun syncMediaState(call: MethodCall) {
        val reason = call.argument<String>("reason") ?: "state"
        val isPlaying = call.argument<Boolean>("isPlaying") ?: false
        val intent = Intent(this, WindChimePlaybackService::class.java).apply {
            action = WindChimePlaybackService.ACTION_SYNC_STATE
            putExtra(WindChimePlaybackService.EXTRA_TRACK_ID, (call.argument<Number>("trackId")?.toLong()) ?: -1L)
            putExtra(WindChimePlaybackService.EXTRA_TITLE, call.argument<String>("title") ?: "")
            putExtra(WindChimePlaybackService.EXTRA_ARTIST, call.argument<String>("artist") ?: "")
            putExtra(WindChimePlaybackService.EXTRA_ALBUM, call.argument<String>("album") ?: "")
            putExtra(WindChimePlaybackService.EXTRA_COVER_PATH, call.argument<String>("coverPath") ?: "")
            putExtra(WindChimePlaybackService.EXTRA_DURATION_MS, (call.argument<Number>("durationMs")?.toLong()) ?: 0L)
            putExtra(WindChimePlaybackService.EXTRA_POSITION_MS, (call.argument<Number>("positionMs")?.toLong()) ?: 0L)
            putExtra(WindChimePlaybackService.EXTRA_IS_PLAYING, isPlaying)
            putExtra(WindChimePlaybackService.EXTRA_IS_FAVORITE, call.argument<Boolean>("isFavorite") ?: false)
            putExtra(WindChimePlaybackService.EXTRA_PLAY_MODE, call.argument<String>("playMode") ?: "listLoop")
            putExtra(WindChimePlaybackService.EXTRA_REASON, reason)
        }
        // If the in-process playback service is already alive, deliver directly so Android 12–14
        // background ForegroundServiceStartNotAllowedException can NEVER drop resume state!
        if (WindChimePlaybackService.deliverSyncStateIfRunning(intent)) {
            return
        }
        try {
            if (isPlaying && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (_: Throwable) {
            // Fallback to regular startService if OS temporarily blocks background FGS promotion
            try {
                startService(intent)
            } catch (_: Throwable) {
                // Safe ignore
            }
        }
    }

    private fun streamMinVolume(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            audioManager.getStreamMinVolume(AudioManager.STREAM_MUSIC)
        } else {
            0
        }
    }

    /**
     * Resolves the real discrete hardware volume step unit following official Android
     * `AudioManager` volume-index semantics (`getStreamMinVolume` .. `getStreamMaxVolume`):
     *
     * - Standard AOSP & Hi-Fi DAPs (including Moondrop MIAD01's 15-step speaker and 100-step
     *   wired headphone DAC modes): step unit is strictly `1`, honoring every native index 1:1.
     * - Xiaomi MIUI / HyperOS (`ro.miui.ui.version.code` / `ro.miui.ui.version.name`): `STREAM_MUSIC`
     *   uses a 10× internal table (`0..150` while each hardware key notch steps by `+10` -> 15 steps).
     * - Live self-calibration: whenever a physical volume key press triggers `adjustHardwareVolume`,
     *   the observed real delta `|after - before|` overrides the default for that `rawSpan`.
     */
    private fun detectVolumeStepUnit(rawMin: Int, rawMax: Int): Int {
        val rawSpan = (rawMax - rawMin).coerceAtLeast(1)
        observedStepUnitsBySpan[rawSpan]?.let { return it }
        if (isMiuiOrHyperOs && rawSpan >= 150 && rawSpan % 10 == 0) {
            return 10
        }
        return 1
    }

    private fun detectMiuiOrHyperOs(): Boolean {
        return try {
            val sp = Class.forName("android.os.SystemProperties")
            val get = sp.getMethod("get", String::class.java, String::class.java)
            val code = (get.invoke(null, "ro.miui.ui.version.code", "") as? String).orEmpty().trim()
            val name = (get.invoke(null, "ro.miui.ui.version.name", "") as? String).orEmpty().trim()
            code.isNotEmpty() || name.isNotEmpty()
        } catch (_: Throwable) {
            false
        }
    }

    private fun resolveSystemVibrator(): Vibrator? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                getSystemService(VibratorManager::class.java)?.defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Vibrator::class.java)
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun hasVibratorAmplitudeControl(): Boolean {
        val vib = vibrator ?: return false
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && vib.hasAmplitudeControl()
    }

    private fun triggerNativeHaptic(durationMs: Long, amplitude: Int) {
        val vib = vibrator ?: return
        if (!vib.hasVibrator()) return
        val enabled = try {
            Settings.System.getInt(contentResolver, Settings.System.HAPTIC_FEEDBACK_ENABLED, 1) != 0
        } catch (_: Throwable) {
            true
        }
        if (!enabled) return
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val effectiveAmp = if (vib.hasAmplitudeControl()) {
                    amplitude
                } else {
                    VibrationEffect.DEFAULT_AMPLITUDE
                }
                val effect = VibrationEffect.createOneShot(durationMs, effectiveAmp)
                val attrs = VibrationAttributes.Builder()
                    .setUsage(VibrationAttributes.USAGE_TOUCH)
                    .build()
                vib.vibrate(effect, attrs)
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val effectiveAmp = if (vib.hasAmplitudeControl()) {
                    amplitude
                } else {
                    VibrationEffect.DEFAULT_AMPLITUDE
                }
                val effect = VibrationEffect.createOneShot(durationMs, effectiveAmp)
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                @Suppress("DEPRECATION")
                vib.vibrate(effect, attrs)
            } else {
                @Suppress("DEPRECATION")
                vib.vibrate(durationMs)
            }
        } catch (_: Throwable) {
            // Best-effort haptic; never crash UI on restricted OEM power states
        }
    }

    private fun readAudioOutputRouteMap(): Map<String, Any> {
        return try {
            val outputs = audioManager.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
            val usbTypes = mutableSetOf(
                AudioDeviceInfo.TYPE_USB_DEVICE,
                AudioDeviceInfo.TYPE_USB_ACCESSORY,
            )
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                usbTypes.add(AudioDeviceInfo.TYPE_USB_HEADSET)
            }
            val btTypes = mutableSetOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                btTypes.add(AudioDeviceInfo.TYPE_BLE_HEADSET)
                btTypes.add(AudioDeviceInfo.TYPE_BLE_SPEAKER)
            }
            val wiredTypes = setOf(
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_LINE_ANALOG,
                AudioDeviceInfo.TYPE_LINE_DIGITAL,
            )

            val selected = outputs.firstOrNull { it.type in usbTypes }
                ?: outputs.firstOrNull { it.type in btTypes }
                ?: outputs.firstOrNull { it.type in wiredTypes }
                ?: outputs.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                ?: outputs.firstOrNull()

            val routeKind = when {
                selected == null -> "speaker"
                selected.type in usbTypes -> "usb_system"
                selected.type in btTypes -> "bluetooth"
                selected.type in wiredTypes -> "wired"
                else -> "speaker"
            }

            val rawName = selected?.productName?.toString()?.trim().orEmpty()
            val deviceName = if (rawName.isNotEmpty()) {
                rawName
            } else {
                when (routeKind) {
                    "usb_system" -> "USB Audio"
                    "bluetooth" -> "Bluetooth"
                    "wired" -> "Wired Headset"
                    else -> "Speaker"
                }
            }

            val btCodec = if (routeKind == "bluetooth") detectBluetoothCodecBestEffort() else ""
            val rates = selected?.sampleRates?.toList()?.filter { it > 0 } ?: emptyList()

            mapOf(
                "deviceName" to deviceName,
                "routeKind" to routeKind,
                "bluetoothCodec" to btCodec,
                "supportedRates" to rates,
            )
        } catch (_: Throwable) {
            mapOf(
                "deviceName" to "Speaker",
                "routeKind" to "speaker",
                "bluetoothCodec" to "",
                "supportedRates" to emptyList<Int>(),
            )
        }
    }

    private fun detectBluetoothCodecBestEffort(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return ""
        return try {
            val adapter = android.bluetooth.BluetoothAdapter.getDefaultAdapter() ?: return ""
            val method = adapter.javaClass.getMethod("getCodecStatus")
            val status = method.invoke(adapter) ?: return ""
            val cfg = status.javaClass.getMethod("getCodecConfig").invoke(status) ?: return ""
            val codecType = cfg.javaClass.getMethod("getCodecType").invoke(cfg) as? Int ?: return ""
            when (codecType) {
                0 -> "SBC"
                1 -> "AAC"
                2 -> "aptX"
                3 -> "aptX HD"
                4 -> "LDAC"
                5, 6, 7 -> "LHDC"
                else -> ""
            }
        } catch (_: Throwable) {
            ""
        }
    }

    private fun readHardwareVolumeMap(): Map<String, Int> {
        val rawMin = streamMinVolume()
        val rawMax = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(rawMin + 1)
        val stepUnit = detectVolumeStepUnit(rawMin, rawMax)
        val min = rawMin / stepUnit
        val max = (rawMax / stepUnit).coerceAtLeast(min + 1)
        val rawCurrent = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC).coerceIn(rawMin, rawMax)
        val current = ((rawCurrent + stepUnit / 2) / stepUnit).coerceIn(min, max)
        return mapOf(
            "min" to min,
            "current" to current,
            "max" to max,
            "stepUnit" to stepUnit,
        )
    }

    private fun emitHardwareVolumeIfChanged(force: Boolean = false) {
        if (!volumeObservationEnabled) return
        if (!force && (SystemClock.uptimeMillis() - lastAppVolumeSetMs) < 350L) {
            // Suppress asynchronous OS echo from our own setSystemVolume / adjustHardwareVolume calls.
            return
        }
        val snap = readHardwareVolumeMap()
        val key = Triple(snap["min"] ?: 0, snap["current"] ?: 0, snap["max"] ?: 15)
        if (!force && key == lastEmittedVolumeKey) return
        lastEmittedVolumeKey = key
        platformChannel?.invokeMethod("onHardwareVolumeChanged", snap)
    }

    private fun adjustHardwareVolume(delta: Int) {
        // Use Android's native ADJUST_RAISE/LOWER with flags=0 so devices with 15, 30, 100, or 150
        // (15x10) steps advance by their exact authentic native hardware notch, and self-calibrate
        // `observedStepUnitsBySpan` from the real OS delta!
        lastAppVolumeSetMs = SystemClock.uptimeMillis()
        val rawMin = streamMinVolume()
        val rawMax = audioManager.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(rawMin + 1)
        val rawSpan = (rawMax - rawMin).coerceAtLeast(1)
        val rawBefore = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val dir = if (delta >= 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
        audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, dir, 0)
        val rawAfter = audioManager.getStreamVolume(AudioManager.STREAM_MUSIC)
        val observedDelta = abs(rawAfter - rawBefore)
        if (observedDelta > 0 && rawSpan % observedDelta == 0) {
            observedStepUnitsBySpan[rawSpan] = observedDelta
        }
        emitHardwareVolumeIfChanged(force = true)
    }

    private fun setVolumeObservation(enabled: Boolean) {
        volumeObservationEnabled = enabled
        if (enabled) {
            val snap = readHardwareVolumeMap()
            lastEmittedVolumeKey = Triple(
                snap["min"] ?: 0,
                snap["current"] ?: 0,
                snap["max"] ?: 15,
            )
        } else {
            lastEmittedVolumeKey = null
        }
        if (enabled && volumeObserver == null) {
            val observer = object : ContentObserver(mainHandler) {
                override fun onChange(selfChange: Boolean) {
                    super.onChange(selfChange)
                    emitHardwareVolumeIfChanged(force = false)
                }
            }
            contentResolver.registerContentObserver(
                Settings.System.CONTENT_URI,
                true,
                observer,
            )
            volumeObserver = observer
        } else if (!enabled && volumeObserver != null) {
            contentResolver.unregisterContentObserver(volumeObserver!!)
            volumeObserver = null
        }

        if (enabled && volumeBroadcastReceiver == null) {
            val receiver = object : BroadcastReceiver() {
                override fun onReceive(context: Context?, intent: Intent?) {
                    if (!volumeObservationEnabled) return
                    val stream = intent?.getIntExtra("android.media.EXTRA_VOLUME_STREAM_TYPE", -1) ?: -1
                    if (stream == AudioManager.STREAM_MUSIC || stream == -1) {
                        emitHardwareVolumeIfChanged(force = false)
                    }
                }
            }
            val filter = IntentFilter().apply {
                addAction("android.media.VOLUME_CHANGED_ACTION")
                addAction("android.media.STREAM_DEVICES_CHANGED_ACTION")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("DEPRECATION")
                registerReceiver(receiver, filter)
            }
            volumeBroadcastReceiver = receiver
        } else if (!enabled && volumeBroadcastReceiver != null) {
            try {
                unregisterReceiver(volumeBroadcastReceiver!!)
            } catch (_: IllegalArgumentException) {
                // Already unregistered
            }
            volumeBroadcastReceiver = null
        }

        // Track output route changes (e.g. MIAD01 speaker 15-step <-> 3.5mm/4.4mm 100-step switch)
        if (enabled && volumeDeviceCallback == null) {
            val cb = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                    mainHandler.postDelayed({ emitHardwareVolumeIfChanged(force = true) }, 120L)
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                    mainHandler.postDelayed({ emitHardwareVolumeIfChanged(force = true) }, 120L)
                }
            }
            audioManager.registerAudioDeviceCallback(cb, mainHandler)
            volumeDeviceCallback = cb
        } else if (!enabled && volumeDeviceCallback != null) {
            try {
                audioManager.unregisterAudioDeviceCallback(volumeDeviceCallback!!)
            } catch (_: Throwable) {
                // Safe ignore
            }
            volumeDeviceCallback = null
        }
    }

    private fun openExternalUrl(url: String, fallbackUrl: String?): Boolean {
        if (url.isBlank()) return false
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Throwable) {
            if (!fallbackUrl.isNullOrBlank()) {
                try {
                    val fbIntent = Intent(Intent.ACTION_VIEW, Uri.parse(fallbackUrl)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    startActivity(fbIntent)
                    return true
                } catch (_: Throwable) {
                    return false
                }
            }
            false
        }
    }

    private fun readPermissionsMap(): Map<String, Boolean> {
        val hasAudio = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            checkSelfPermission(Manifest.permission.READ_MEDIA_AUDIO) == PackageManager.PERMISSION_GRANTED
        } else {
            checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) == PackageManager.PERMISSION_GRANTED
        }
        val hasNotifications = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
        val hasAllFiles = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            hasAudio
        }
        return mapOf(
            "audio" to hasAudio,
            "notifications" to hasNotifications,
            "allFiles" to hasAllFiles,
        )
    }

    private fun requestAudioPermissions(result: MethodChannel.Result) {
        val toRequest = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (checkSelfPermission(Manifest.permission.READ_MEDIA_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                toRequest.add(Manifest.permission.READ_MEDIA_AUDIO)
            }
            if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                toRequest.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        } else {
            if (checkSelfPermission(Manifest.permission.READ_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                toRequest.add(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        }

        if (toRequest.isEmpty()) {
            result.success(readPermissionsMap())
            return
        }
        pendingPermissionResult?.success(readPermissionsMap())
        pendingPermissionResult = result
        requestPermissions(toRequest.toTypedArray(), REQ_CODE_PERMISSIONS)
    }

    private fun requestAllFilesAccess(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()) {
            result.success(readPermissionsMap())
            return
        }
        pendingAllFilesResult?.success(readPermissionsMap())
        pendingAllFilesResult = result
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:$packageName"),
            )
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CODE_ALL_FILES_ACCESS)
        } catch (_: Throwable) {
            val fallback = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
            @Suppress("DEPRECATION")
            startActivityForResult(fallback, REQ_CODE_ALL_FILES_ACCESS)
        }
    }

    private fun launchAvatarPicker(result: MethodChannel.Result) {
        pendingAvatarResult?.success(null)
        pendingAvatarResult = result
        val launched = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val photoPicker = Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                    type = "image/*"
                }
                @Suppress("DEPRECATION")
                startActivityForResult(photoPicker, REQ_CODE_PICK_AVATAR)
                true
            } else {
                false
            }
        } catch (_: Throwable) {
            false
        }
        if (launched) return

        try {
            val fallback = Intent(Intent.ACTION_GET_CONTENT).apply {
                type = "image/*"
                addCategory(Intent.CATEGORY_OPENABLE)
            }
            @Suppress("DEPRECATION")
            startActivityForResult(fallback, REQ_CODE_PICK_AVATAR)
        } catch (_: Throwable) {
            pendingAvatarResult = null
            result.success(null)
        }
    }

    private fun clearSavedAvatarFiles() {
        try {
            filesDir.listFiles()?.forEach { f ->
                if (f.isFile && f.name.startsWith(AVATAR_FILE_PREFIX)) {
                    f.delete()
                }
            }
            clearStagedAvatarSources()
        } catch (_: Throwable) {
            // Safe ignore
        }
    }

    private fun clearStagedAvatarSources() {
        try {
            cacheDir.listFiles()?.forEach { f ->
                if (f.isFile && f.name.startsWith(AVATAR_SRC_PREFIX)) {
                    f.delete()
                }
            }
        } catch (_: Throwable) {
            // Safe ignore
        }
    }

    private fun discardAvatarSourceFile(sourcePath: String) {
        if (sourcePath.isBlank()) return
        try {
            val target = File(sourcePath).canonicalFile
            val cacheRoot = cacheDir.canonicalFile
            if (target.parentFile == cacheRoot && target.name.startsWith(AVATAR_SRC_PREFIX)) {
                target.delete()
            }
        } catch (_: Throwable) {
            // Safe ignore
        }
    }

    private fun stagePickedAvatarSourceAsync(uri: Uri, pending: MethodChannel.Result?) {
        ioExecutor.execute {
            val staged = decodeAndStageAvatarSource(uri)
            mainHandler.post {
                pending?.success(staged)
            }
        }
    }

    private fun decodeAndStageAvatarSource(uri: Uri): Map<String, Any>? {
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null

            var sampleSize = 1
            while (bounds.outWidth / sampleSize > 1600 || bounds.outHeight / sampleSize > 1600) {
                sampleSize *= 2
            }
            val decodeOpts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            val rawBitmap = contentResolver.openInputStream(uri)?.use {
                BitmapFactory.decodeStream(it, null, decodeOpts)
            } ?: return null

            val rotationDegrees = readExifRotationDegrees(uri)
            val oriented = if (rotationDegrees != 0) {
                val matrix = Matrix().apply { postRotate(rotationDegrees.toFloat()) }
                val rotated = Bitmap.createBitmap(
                    rawBitmap,
                    0,
                    0,
                    rawBitmap.width,
                    rawBitmap.height,
                    matrix,
                    true,
                )
                if (rotated !== rawBitmap) rawBitmap.recycle()
                rotated
            } else {
                rawBitmap
            }

            // Cap largest edge to 1600px preserving exact aspect ratio so Flutter preview stays snappy
            val maxEdge = maxOf(oriented.width, oriented.height)
            val stagedBitmap = if (maxEdge > 1600) {
                val ratio = 1600.0 / maxEdge.toDouble()
                val dstW = (oriented.width * ratio).toInt().coerceAtLeast(1)
                val dstH = (oriented.height * ratio).toInt().coerceAtLeast(1)
                val scaled = Bitmap.createScaledBitmap(oriented, dstW, dstH, true)
                if (scaled !== oriented) oriented.recycle()
                scaled
            } else {
                oriented
            }

            val width = stagedBitmap.width
            val height = stagedBitmap.height
            clearStagedAvatarSources()
            val outFile = File(cacheDir, "${AVATAR_SRC_PREFIX}${System.currentTimeMillis()}.jpg")
            FileOutputStream(outFile).use { fos ->
                stagedBitmap.compress(Bitmap.CompressFormat.JPEG, 94, fos)
            }
            stagedBitmap.recycle()
            mapOf(
                "path" to outFile.absolutePath,
                "width" to width,
                "height" to height,
            )
        } catch (_: Throwable) {
            null
        }
    }

    private fun cropAndSaveAvatarAsync(
        sourcePath: String,
        cropLeft: Int,
        cropTop: Int,
        cropSide: Int,
        result: MethodChannel.Result,
    ) {
        ioExecutor.execute {
            val savedPath = cropAndSaveAvatarSync(sourcePath, cropLeft, cropTop, cropSide)
            mainHandler.post {
                result.success(savedPath)
            }
        }
    }

    private fun cropAndSaveAvatarSync(
        sourcePath: String,
        cropLeft: Int,
        cropTop: Int,
        cropSide: Int,
    ): String? {
        if (sourcePath.isBlank()) return null
        return try {
            val srcFile = File(sourcePath).canonicalFile
            if (!srcFile.isFile) return null
            val srcBitmap = BitmapFactory.decodeFile(srcFile.absolutePath) ?: return null
            val maxSide = min(srcBitmap.width, srcBitmap.height).coerceAtLeast(1)
            val side = if (cropSide > 0) cropSide.coerceIn(1, maxSide) else maxSide
            val left = cropLeft.coerceIn(0, (srcBitmap.width - side).coerceAtLeast(0))
            val top = cropTop.coerceIn(0, (srcBitmap.height - side).coerceAtLeast(0))

            val squared = Bitmap.createBitmap(srcBitmap, left, top, side, side)
            if (squared !== srcBitmap) srcBitmap.recycle()

            val targetDim = min(side, 512)
            val scaled = if (side > targetDim) {
                val out = Bitmap.createScaledBitmap(squared, targetDim, targetDim, true)
                if (out !== squared) squared.recycle()
                out
            } else {
                squared
            }

            clearSavedAvatarFiles()
            val outFile = File(filesDir, "${AVATAR_FILE_PREFIX}${System.currentTimeMillis()}.jpg")
            FileOutputStream(outFile).use { fos ->
                scaled.compress(Bitmap.CompressFormat.JPEG, 92, fos)
            }
            scaled.recycle()
            outFile.absolutePath
        } catch (_: Throwable) {
            null
        }
    }

    private fun readExifRotationDegrees(uri: Uri): Int {
        return try {
            val orientation = contentResolver.openInputStream(uri)?.use { stream ->
                ExifInterface(stream).getAttributeInt(
                    ExifInterface.TAG_ORIENTATION,
                    ExifInterface.ORIENTATION_NORMAL,
                )
            } ?: ExifInterface.ORIENTATION_NORMAL
            when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90
                ExifInterface.ORIENTATION_ROTATE_180 -> 180
                ExifInterface.ORIENTATION_ROTATE_270 -> 270
                else -> 0
            }
        } catch (_: Throwable) {
            0
        }
    }

    private fun shareLocalFiles(paths: List<String>): Boolean {
        val uris = ArrayList<Uri>()
        var singleMime = "audio/*"
        for (raw in paths) {
            val f = File(raw)
            if (!f.isFile) continue
            try {
                val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", f)
                uris.add(uri)
                if (uris.size == 1) {
                    val ext = f.extension.lowercase()
                    singleMime = when (ext) {
                        "lrc" -> "text/plain"
                        "dsf", "dff" -> "audio/*"
                        else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "audio/*"
                    }
                }
            } catch (_: Throwable) {
                // Skip unresolvable paths
            }
        }
        if (uris.isEmpty()) return false

        return try {
            val intent = if (uris.size == 1) {
                Intent(Intent.ACTION_SEND).apply {
                    type = singleMime
                    putExtra(Intent.EXTRA_STREAM, uris[0])
                    clipData = ClipData.newUri(contentResolver, "share", uris[0])
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            } else {
                val clip = ClipData.newUri(contentResolver, "share", uris[0])
                for (i in 1 until uris.size) {
                    clip.addItem(ClipData.Item(uris[i]))
                }
                Intent(Intent.ACTION_SEND_MULTIPLE).apply {
                    type = "*/*"
                    putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
                    clipData = clip
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                }
            }
            val chooser = Intent.createChooser(intent, null).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(chooser)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun launchSaveDocument(
        suggestedName: String,
        mimeType: String,
        sourceFilePath: String,
        result: MethodChannel.Result,
    ) {
        if (sourceFilePath.isBlank() || !File(sourceFilePath).isFile) {
            result.success(false)
            return
        }
        pendingSaveDocResult?.success(false)
        pendingSaveDocResult = result
        pendingSaveDocSourcePath = sourceFilePath
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType.ifBlank { "application/octet-stream" }
            putExtra(Intent.EXTRA_TITLE, suggestedName)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CODE_SAVE_DOCUMENT)
        } catch (_: Throwable) {
            pendingSaveDocResult = null
            pendingSaveDocSourcePath = null
            result.success(false)
        }
    }

    private fun launchPickSaveTarget(
        suggestedName: String,
        mimeType: String,
        result: MethodChannel.Result,
    ) {
        pendingPickSaveTargetResult?.success(null)
        pendingPickSaveTargetResult = result
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mimeType.ifBlank { "application/octet-stream" }
            putExtra(Intent.EXTRA_TITLE, suggestedName)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CODE_PICK_SAVE_TARGET)
        } catch (_: Throwable) {
            pendingPickSaveTargetResult = null
            result.success(null)
        }
    }

    private fun writeFileToSafUri(
        uriStr: String,
        sourceFilePath: String,
        result: MethodChannel.Result,
    ) {
        if (uriStr.isBlank() || sourceFilePath.isBlank() || !File(sourceFilePath).isFile) {
            result.success(false)
            return
        }
        ioExecutor.execute {
            val ok = try {
                val uri = Uri.parse(uriStr)
                val srcFile = File(sourceFilePath)
                contentResolver.openOutputStream(uri, "wt")?.use { out ->
                    srcFile.inputStream().use { inp -> inp.copyTo(out) }
                }
                if (srcFile.canonicalFile.parentFile == cacheDir.canonicalFile) {
                    srcFile.delete()
                }
                true
            } catch (_: Throwable) {
                false
            }
            mainHandler.post { result.success(ok) }
        }
    }

    private fun resolveDocumentUriToParentDir(docUri: Uri): String? {
        return try {
            if (!DocumentsContract.isDocumentUri(this, docUri)) return null
            val docId = DocumentsContract.getDocumentId(docUri)
            if (docId.startsWith("raw:", ignoreCase = true)) {
                return File(docId.substring(4)).parent?.takeIf { it.isNotBlank() }
            }
            val parts = docId.split(":", limit = 2)
            val volume = parts.getOrNull(0) ?: return null
            val relPath = parts.getOrNull(1)?.trim('/') ?: ""
            val base = when {
                volume.equals("primary", ignoreCase = true) -> {
                    @Suppress("DEPRECATION")
                    Environment.getExternalStorageDirectory().absolutePath
                }
                volume.equals("home", ignoreCase = true) -> {
                    @Suppress("DEPRECATION")
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_DOCUMENTS,
                    ).absolutePath
                }
                else -> "/storage/$volume"
            }
            val fullPath = if (relPath.isEmpty()) base else "$base/$relPath"
            File(fullPath).parent?.takeIf { it.isNotBlank() }
        } catch (_: Throwable) {
            null
        }
    }

    private fun launchPickDocument(
        mimeTypes: List<String>,
        result: MethodChannel.Result,
    ) {
        pendingPickDocResult?.success(null)
        pendingPickDocResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            if (mimeTypes.isNotEmpty()) {
                putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toTypedArray())
            }
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CODE_PICK_DOCUMENT)
        } catch (_: Throwable) {
            pendingPickDocResult = null
            result.success(null)
        }
    }

    private fun queryDisplayName(uri: Uri): String {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else null
                }?.takeIf { it.isNotBlank() } ?: "import_file"
        } catch (_: Throwable) {
            "import_file"
        }
    }

    private fun launchDirectoryPicker(result: MethodChannel.Result) {
        pendingDirectoryResult?.success(null)
        pendingDirectoryResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_CODE_PICK_DIRECTORY)
        } catch (_: Throwable) {
            pendingDirectoryResult = null
            result.success(null)
        }
    }

    private fun collectSuggestedMusicDirs(): List<Map<String, String>> {
        val extRoot = Environment.getExternalStorageDirectory()
        val candidates = listOf(
            Triple(File(extRoot, "Download/铃音"), "下载 / 铃音", "legacy_download_dir"),
            Triple(File(extRoot, "Music"), "音乐 (Music)", "user_folder"),
            Triple(File(extRoot, "Download"), "下载 (Download)", "user_folder"),
        )
        return candidates.map { (dir, label, kind) ->
            mapOf(
                "path" to dir.absolutePath,
                "displayName" to label,
                "kind" to kind,
                "exists" to dir.exists().toString(),
            )
        }
    }

    private fun resolveTreeUriToFilePath(treeUri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(treeUri)
            if (docId.startsWith("raw:", ignoreCase = true)) {
                return docId.substring(4).ifBlank { null }
            }
            val parts = docId.split(":", limit = 2)
            val volume = parts.getOrNull(0) ?: return null
            val relPath = parts.getOrNull(1)?.trim('/') ?: ""
            val base = when {
                volume.equals("primary", ignoreCase = true) -> {
                    @Suppress("DEPRECATION")
                    Environment.getExternalStorageDirectory().absolutePath
                }
                volume.equals("home", ignoreCase = true) -> {
                    @Suppress("DEPRECATION")
                    Environment.getExternalStoragePublicDirectory(
                        Environment.DIRECTORY_DOCUMENTS,
                    ).absolutePath
                }
                else -> "/storage/$volume"
            }
            if (relPath.isEmpty()) base else "$base/$relPath"
        } catch (_: Throwable) {
            null
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_CODE_PERMISSIONS) {
            pendingPermissionResult?.success(readPermissionsMap())
            pendingPermissionResult = null
        }
    }

    @Deprecated("Required for FlutterActivity compatibility without ComponentActivity")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_CODE_PICK_DIRECTORY -> {
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null) {
                    try {
                        contentResolver.takePersistableUriPermission(
                            uri,
                            Intent.FLAG_GRANT_READ_URI_PERMISSION,
                        )
                    } catch (_: SecurityException) {
                        // Best-effort persistable grant
                    }
                    val resolvedPath = resolveTreeUriToFilePath(uri)
                    pendingDirectoryResult?.success(resolvedPath)
                } else {
                    pendingDirectoryResult?.success(null)
                }
                pendingDirectoryResult = null
            }
            REQ_CODE_ALL_FILES_ACCESS -> {
                pendingAllFilesResult?.success(readPermissionsMap())
                pendingAllFilesResult = null
            }
            REQ_CODE_PICK_AVATAR -> {
                val pending = pendingAvatarResult
                pendingAvatarResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null) {
                    stagePickedAvatarSourceAsync(uri, pending)
                } else {
                    pending?.success(null)
                }
            }
            REQ_CODE_SAVE_DOCUMENT -> {
                val pending = pendingSaveDocResult
                val srcPath = pendingSaveDocSourcePath
                pendingSaveDocResult = null
                pendingSaveDocSourcePath = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null && !srcPath.isNullOrBlank()) {
                    ioExecutor.execute {
                        val ok = try {
                            val srcFile = File(srcPath)
                            contentResolver.openOutputStream(uri)?.use { out ->
                                srcFile.inputStream().use { inp -> inp.copyTo(out) }
                            }
                            if (srcFile.canonicalFile.parentFile == cacheDir.canonicalFile) {
                                srcFile.delete()
                            }
                            true
                        } catch (_: Throwable) {
                            false
                        }
                        mainHandler.post { pending?.success(ok) }
                    }
                } else {
                    pending?.success(false)
                }
            }
            REQ_CODE_PICK_SAVE_TARGET -> {
                val pending = pendingPickSaveTargetResult
                pendingPickSaveTargetResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null) {
                    val parentDir = resolveDocumentUriToParentDir(uri)
                    pending?.success(
                        mapOf(
                            "uri" to uri.toString(),
                            "parentDir" to parentDir,
                        ),
                    )
                } else {
                    pending?.success(null)
                }
            }
            REQ_CODE_PICK_DOCUMENT -> {
                val pending = pendingPickDocResult
                pendingPickDocResult = null
                val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (uri != null) {
                    ioExecutor.execute {
                        val stagedPath = try {
                            val rawName = queryDisplayName(uri)
                            val safeName = rawName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
                            val outFile = File(cacheDir, "saf_import_${System.currentTimeMillis()}_$safeName")
                            contentResolver.openInputStream(uri)?.use { inp ->
                                FileOutputStream(outFile).use { out -> inp.copyTo(out) }
                            }
                            if (outFile.isFile && outFile.length() >= 0) outFile.absolutePath else null
                        } catch (_: Throwable) {
                            null
                        }
                        mainHandler.post { pending?.success(stagedPath) }
                    }
                } else {
                    pending?.success(null)
                }
            }
        }
    }

    private fun checkAndEmitSystemFontChange() {
        val channel = platformChannel ?: return
        if (ioExecutor.isShutdown) return
        try {
            ioExecutor.execute {
                val info = readSystemFontInfoMap()
                val sig = info["signature"] as? String ?: "default"
                if (sig != lastEmittedSystemFontSignature) {
                    lastEmittedSystemFontSignature = sig
                    mainHandler.post {
                        if (platformChannel === channel) {
                            channel.invokeMethod("onSystemFontChanged", info)
                        }
                    }
                }
            }
        } catch (_: Throwable) {
            // Ignore shutdown races
        }
    }

    /// Discovers readable active OEM custom theme fonts (Xiaomi HyperOS/MIUI, Huawei
    /// HarmonyOS/EMUI, Honor MagicOS, OPPO/OnePlus ColorOS, vivo OriginOS, Android 12+
    /// FontManager) using strictly read-only file checks so Flutter follows system fonts
    /// on both cold start and live theme-store font switches without restarting the app.
    private fun readSystemFontInfoMap(): Map<String, Any?> {
        val seenCanonical = LinkedHashSet<String>()
        val resolvedPaths = ArrayList<String>()
        val sigParts = ArrayList<String>()

        fun tryAddFont(path: String, requireOutsideSystemDir: Boolean = false) {
            if (resolvedPaths.size >= 4) return
            try {
                val f = File(path)
                if (!f.exists() || !f.canRead()) return
                val canonical = f.canonicalFile
                if (!canonical.isFile || !canonical.canRead()) return
                val canonPath = canonical.absolutePath
                if (requireOutsideSystemDir &&
                    (canonPath.startsWith("/system/fonts/") ||
                        canonPath.startsWith("/product/fonts/"))
                ) {
                    return
                }
                val len = canonical.length()
                if (len < 16_384L || len > 64L * 1024L * 1024L) return
                if (!seenCanonical.add(canonPath)) return
                if (!hasValidFontMagic(canonical)) {
                    seenCanonical.remove(canonPath)
                    return
                }
                val inode = try {
                    Os.stat(canonPath).st_ino
                } catch (_: Throwable) {
                    0L
                }
                resolvedPaths.add(canonPath)
                sigParts.add("$canonPath:$len:${canonical.lastModified()}:$inode")
            } catch (_: Throwable) {
                // Unreadable or restricted OEM path — skip cleanly
            }
        }

        // 1. Xiaomi HyperOS / MIUI theme fonts
        tryAddFont("/data/system/theme/fonts/Roboto-Regular.ttf")
        tryAddFont("/data/system/theme/fonts/Roboto-Bold.ttf")
        tryAddFont("/data/system/theme/fonts/Miui-Regular.ttf")
        tryAddFont("/data/system/theme/fonts/Miui-Bold.ttf")
        tryAddFont("/data/system/fonts/theme_webview/Roboto-Regular.ttf")
        tryAddFont("/system/fonts/MiSansVF_Overlay.ttf", requireOutsideSystemDir = true)

        // 2. Huawei HarmonyOS / EMUI & Honor MagicOS theme fonts
        tryAddFont("/data/skin/fonts/DroidSansChinese.ttf")
        tryAddFont("/data/skin/fonts/Roboto-Regular.ttf")
        tryAddFont("/data/skin/fonts/Roboto-Bold.ttf")
        tryAddFont("/data/themes/0/fonts/DroidSansChinese.ttf")
        tryAddFont("/data/themes/0/fonts/Roboto-Regular.ttf")

        // 3. OPPO / OnePlus / Realme ColorOS theme fonts
        tryAddFont("/data/format_unclear/font/ColorOSUI-VF.ttf")
        tryAddFont("/data/system/font/ColorOS-Regular.ttf")
        tryAddFont("/data/theme/applying/font/ColorOSUI-VF.ttf")

        // 4. vivo / iQOO OriginOS / FuntouchOS theme fonts
        tryAddFont("/data/vfonts/DroidSansFallbackMonster.ttf")
        tryAddFont("/data/vfonts/Roboto-Regular.ttf")

        // 5. Android 12+ official SystemFonts API for FontManager-updated user fonts
        if (resolvedPaths.isEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                for (font in SystemFonts.getAvailableFonts()) {
                    val file = font.file ?: continue
                    val p = file.absolutePath
                    if (!p.startsWith("/data/fonts/files/")) continue
                    val lower = file.name.lowercase()
                    if (lower.contains("emoji") || lower.contains("symbol")) continue
                    tryAddFont(p)
                }
            } catch (_: Throwable) {
                // Safe fallback
            }
        }

        val hasCustomNow = resolvedPaths.isNotEmpty()
        if (initialSystemFontSignature == null) {
            initialHadCustomThemeFont = hasCustomNow
            initialSystemFontSignature = if (hasCustomNow) sigParts.joinToString("|") else "default"
        }

        // If the app launched while a custom theme font was active (so Skia cached the old
        // deleted inode in `sans-serif`) and the user later reverted to stock system font,
        // load the stock primary system font dynamically so the revert takes effect live!
        if (!hasCustomNow && initialHadCustomThemeFont) {
            val stockCandidates = listOf(
                "/product/fonts/MiSansVF.ttf",
                "/system/fonts/MiSansVF.ttf",
                "/system/fonts/HarmonyOS_Sans_SC_Regular.ttf",
                "/system/fonts/RobotoFlex-Regular.ttf",
                "/system/fonts/Roboto-Regular.ttf",
            )
            for (candidate in stockCandidates) {
                tryAddFont(candidate)
                if (resolvedPaths.isNotEmpty()) break
            }
            if (resolvedPaths.isNotEmpty()) {
                return mapOf(
                    "signature" to "reverted:${sigParts.joinToString("|")}",
                    "paths" to resolvedPaths,
                    "isCustomThemeFont" to true,
                )
            }
        }

        return mapOf(
            "signature" to if (hasCustomNow) sigParts.joinToString("|") else "default",
            "paths" to resolvedPaths,
            "isCustomThemeFont" to hasCustomNow,
        )
    }

    private fun hasValidFontMagic(file: File): Boolean {
        return try {
            val header = ByteArray(4)
            file.inputStream().use { inp ->
                if (inp.read(header) != 4) return false
            }
            val b0 = header[0].toInt() and 0xFF
            val b1 = header[1].toInt() and 0xFF
            val b2 = header[2].toInt() and 0xFF
            val b3 = header[3].toInt() and 0xFF
            // TrueType (00 01 00 00 / 'true'), OpenType CFF ('OTTO'), TrueType Collection ('ttcf')
            (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) ||
                (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) ||
                (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) ||
                (b0 == 0x74 && b1 == 0x74 && b2 == 0x63 && b3 == 0x66)
        } catch (_: Throwable) {
            false
        }
    }
}
