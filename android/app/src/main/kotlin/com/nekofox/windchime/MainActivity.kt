package com.nekofox.windchime

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.graphics.Color
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.KeyEvent
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {

    companion object {
        private const val PLATFORM_CHANNEL = "com.nekofox.windchime/platform"
        private const val REQ_CODE_PERMISSIONS = 2001
        private const val REQ_CODE_PICK_DIRECTORY = 2002
        private const val REQ_CODE_ALL_FILES_ACCESS = 2003
    }

    private var platformChannel: MethodChannel? = null
    private lateinit var audioManager: AudioManager
    private val mainHandler = Handler(Looper.getMainLooper())

    private var volumeObservationEnabled = false
    private var volumeObserver: ContentObserver? = null
    private var volumeBroadcastReceiver: BroadcastReceiver? = null
    private var lastAppVolumeSetMs: Long = 0L
    private var lastEmittedVolumeKey: Triple<Int, Int, Int>? = null

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingDirectoryResult: MethodChannel.Result? = null
    private var pendingAllFilesResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        audioManager = getSystemService(AudioManager::class.java)
        // True full-bleed edge-to-edge so ambient blurred cover fills behind status/nav bars
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }
        @Suppress("DEPRECATION")
        run {
            window.statusBarColor = Color.TRANSPARENT
            window.navigationBarColor = Color.TRANSPARENT
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
    }

    override fun onResume() {
        super.onResume()
        if (volumeObservationEnabled) {
            platformChannel?.invokeMethod("onHardwareVolumeChanged", readHardwareVolumeMap())
        }
    }

    override fun onDestroy() {
        setVolumeObservation(false)
        WindChimePlaybackService.commandListener = null
        platformChannel?.setMethodCallHandler(null)
        platformChannel = null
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
            "getAndroidApiLevel" -> {
                result.success(Build.VERSION.SDK_INT)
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
        try {
            if (isPlaying && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(intent)
            } else {
                startService(intent)
            }
        } catch (_: Throwable) {
            // Avoid crashing if OS blocks background foreground-service start while app is backgrounded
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
     * Normalizes OEM fine-grained volume tables (e.g. Xiaomi MIUI/HyperOS `0..150` where each
     * hardware volume key press steps by `+10` across 15 discrete levels, or `0..250`/`0..300`)
     * into authentic discrete hardware volume steps so UI matches physical keys 1:1 without jitter.
     */
    private fun detectVolumeStepUnit(rawMin: Int, rawMax: Int): Int {
        val rawSpan = (rawMax - rawMin).coerceAtLeast(1)
        return if (rawSpan >= 100 && rawSpan % 10 == 0) 10 else 1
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
        // Use Android's native ADJUST_RAISE/LOWER with flags=0 so devices with 15, 30, or 150
        // (15x10) steps advance by their exact authentic native hardware notch!
        lastAppVolumeSetMs = SystemClock.uptimeMillis()
        val dir = if (delta >= 0) AudioManager.ADJUST_RAISE else AudioManager.ADJUST_LOWER
        audioManager.adjustStreamVolume(AudioManager.STREAM_MUSIC, dir, 0)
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
            val filter = IntentFilter("android.media.VOLUME_CHANGED_ACTION")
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

    private fun launchDirectoryPicker(result: MethodChannel.Result) {
        pendingDirectoryResult?.success(null)
        pendingDirectoryResult = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        @Suppress("DEPRECATION")
        startActivityForResult(intent, REQ_CODE_PICK_DIRECTORY)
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
            val parts = docId.split(":", limit = 2)
            val volume = parts.getOrNull(0) ?: return null
            val relPath = parts.getOrNull(1)?.trim('/') ?: ""
            val base = if (volume.equals("primary", ignoreCase = true)) {
                Environment.getExternalStorageDirectory().absolutePath
            } else {
                "/storage/$volume"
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
        }
    }
}
