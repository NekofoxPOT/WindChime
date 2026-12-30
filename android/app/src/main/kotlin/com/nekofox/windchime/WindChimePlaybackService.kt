package com.nekofox.windchime

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.view.KeyEvent
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * Thin Android Foreground Service & MediaSession host for WindChime (铃音).
 *
 * Architectural boundaries:
 * - Zero audio decoding or queue logic here (owned exclusively by Rust).
 * - Strict notification throttling: notifications are rebuilt ONLY when discrete track
 *   metadata, favorite flag, play mode, or playing/paused state changes. Never called on 200ms ticks!
 * - Handles full device & hardware media lifecycle:
 *   1. AudioFocus (pause/auto-resume on phone call / transient loss, delayed focus wait, 0.3x duck/unduck).
 *   2. ACTION_AUDIO_BECOMING_NOISY + AudioDeviceCallback (wired/USB-C DAC/Bluetooth A2DP/BLE unplug pause).
 *   3. Hardware media buttons (Bluetooth/wired/car remotes + HEADSETHOOK 1x/2x/3x click state machine).
 *   4. Control Center / Lock Screen MediaSession card (WindChime bell badge, CD.png fallback art,
 *      sakura tint, Favorite + Play Mode custom actions with verbatim rounded `glass_ui` vectors).
 *   5. Device shutdown & Partial WakeLock lifecycle.
 */
class WindChimePlaybackService : Service() {

    companion object {
        const val CHANNEL_ID = "windchime_playback"
        const val NOTIFICATION_ID = 0x5743 // "WC"

        const val ACTION_SYNC_STATE = "com.nekofox.windchime.action.SYNC_STATE"
        const val ACTION_CMD_PREV = "com.nekofox.windchime.action.PREV"
        const val ACTION_CMD_TOGGLE = "com.nekofox.windchime.action.TOGGLE"
        const val ACTION_CMD_NEXT = "com.nekofox.windchime.action.NEXT"
        const val ACTION_CMD_FAVORITE = "com.nekofox.windchime.action.FAVORITE"
        const val ACTION_CMD_CYCLE_MODE = "com.nekofox.windchime.action.CYCLE_MODE"
        const val ACTION_CMD_STOP = "com.nekofox.windchime.action.STOP"

        const val CUSTOM_ACTION_TOGGLE_FAVORITE = "com.nekofox.windchime.custom.TOGGLE_FAVORITE"
        const val CUSTOM_ACTION_CYCLE_PLAY_MODE = "com.nekofox.windchime.custom.CYCLE_PLAY_MODE"

        const val EXTRA_TRACK_ID = "track_id"
        const val EXTRA_TITLE = "title"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_ALBUM = "album"
        const val EXTRA_COVER_PATH = "cover_path"
        const val EXTRA_DURATION_MS = "duration_ms"
        const val EXTRA_POSITION_MS = "position_ms"
        const val EXTRA_IS_PLAYING = "is_playing"
        const val EXTRA_IS_FAVORITE = "is_favorite"
        const val EXTRA_PLAY_MODE = "play_mode"
        const val EXTRA_REASON = "reason"

        private const val WAKE_LOCK_TIMEOUT_MS = 4L * 60L * 60L * 1000L // 4h cap, refreshed per track
        private const val HEADSET_HOOK_WINDOW_MS = 320L
        private const val SAKURA_ACCENT_COLOR = 0xFFF4C6CE.toInt()

        @Volatile
        var commandListener: ((command: String, payload: Map<String, Any?>) -> Unit)? = null

        @Volatile
        private var activeInstance: WindChimePlaybackService? = null

        private val notifRebuildCounter = AtomicLong(0)

        fun notificationRebuildCount(): Long = notifRebuildCounter.get()

        /**
         * Delivers a state sync directly to the live in-process service instance when already
         * running, bypassing Android 12–14 background `startForegroundService()` restrictions
         * after transient focus loss (phone calls, QQ/WeChat short voice/video, Bilibili).
         */
        fun deliverSyncStateIfRunning(intent: Intent): Boolean {
            val svc = activeInstance ?: return false
            svc.mainHandler.post {
                if (activeInstance === svc) {
                    svc.handleSyncState(intent)
                }
            }
            return true
        }
    }

    private data class NotificationFingerprint(
        val trackId: Long,
        val title: String,
        val artist: String,
        val album: String,
        val coverPath: String,
        val isPlaying: Boolean,
        val isFavorite: Boolean,
        val playMode: String,
        val durationMs: Long,
    )

    private lateinit var mediaSession: MediaSession
    private lateinit var notificationManager: NotificationManager
    private lateinit var audioManager: AudioManager
    private var wakeLock: PowerManager.WakeLock? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val coverExecutor = Executors.newSingleThreadExecutor()

    private var audioFocusRequest: Any? = null
    private var hasAudioFocus = false
    private var delayedFocusPending = false
    private var resumeOnFocusGain = false
    private var isDucked = false
    private var noisyReceiverRegistered = false
    private var shutdownReceiverRegistered = false
    private var audioDeviceCallbackRegistered = false
    private var isForegroundActive = false

    private var currentFingerprint: NotificationFingerprint? = null
    private var lastNotifiedFingerprint: NotificationFingerprint? = null
    private var currentPositionMs: Long = 0L

    private var headsetHookClicks = 0
    private val headsetHookCommitRunnable = Runnable {
        val clicks = headsetHookClicks
        headsetHookClicks = 0
        when {
            clicks == 1 -> emitCommand("toggle_play_pause", mapOf("reason" to "headset_hook_single"))
            clicks == 2 -> emitCommand("next", mapOf("reason" to "headset_hook_double"))
            clicks >= 3 -> emitCommand("prev", mapOf("reason" to "headset_hook_triple"))
        }
    }

    @Volatile
    private var cachedCoverPath: String = ""
    @Volatile
    private var cachedCoverBitmap: Bitmap? = null
    @Volatile
    private var defaultCoverBitmap: Bitmap? = null

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("pause", mapOf("reason" to "becoming_noisy"))
            }
        }
    }

    private val shutdownReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == Intent.ACTION_SHUTDOWN) {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("pause", mapOf("reason" to "device_shutdown"))
                shutdownForegroundAndStop()
            }
        }
    }

    private val audioDeviceCallback = object : AudioDeviceCallback() {
        override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
            if (removedDevices.isNullOrEmpty()) return
            if (currentFingerprint?.isPlaying != true) return
            if (removedDevices.any { isExternalPlaybackRoute(it) }) {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("pause", mapOf("reason" to "audio_device_removed"))
            }
        }
    }

    private val audioFocusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
                delayedFocusPending = false
                if (isDucked) {
                    isDucked = false
                    emitCommand("unduck", mapOf("volume" to 1.0))
                }
                if (resumeOnFocusGain) {
                    resumeOnFocusGain = false
                    emitCommand("play", mapOf("reason" to "audio_focus_gain"))
                }
            }
            AudioManager.AUDIOFOCUS_LOSS -> {
                hasAudioFocus = false
                delayedFocusPending = false
                resumeOnFocusGain = false
                isDucked = false
                if (isForegroundActive && currentFingerprint?.isPlaying != true) {
                    stopForeground(STOP_FOREGROUND_DETACH)
                    isForegroundActive = false
                }
                emitCommand("pause", mapOf("reason" to "audio_focus_loss"))
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                val wasPlaying = currentFingerprint?.isPlaying == true
                // CRITICAL: Reset focus flag so manual Play tap after a phone call always re-acquires focus,
                // and OR-preserve `resumeOnFocusGain` across back-to-back transient interruptions (e.g.
                // consecutive WeChat/QQ short voices or notifications)!
                hasAudioFocus = false
                delayedFocusPending = false
                resumeOnFocusGain = resumeOnFocusGain || wasPlaying
                emitCommand("pause", mapOf("reason" to "audio_focus_loss_transient"))
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                if (currentFingerprint?.isPlaying == true) {
                    isDucked = true
                    emitCommand("duck", mapOf("volume" to 0.3))
                }
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        activeInstance = this
        notificationManager = getSystemService(NotificationManager::class.java)
        audioManager = getSystemService(AudioManager::class.java)
        val powerManager = getSystemService(PowerManager::class.java)
        wakeLock = powerManager.newWakeLock(
            PowerManager.PARTIAL_WAKE_LOCK,
            "windchime:playback",
        ).apply {
            setReferenceCounted(false)
        }

        ensureNotificationChannel()
        initMediaSession()
        registerShutdownReceiver()
        registerAudioDeviceCallback()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_SYNC_STATE -> handleSyncState(intent)
            ACTION_CMD_PREV -> emitCommand("prev", mapOf("reason" to "notification"))
            ACTION_CMD_TOGGLE -> {
                val playing = currentFingerprint?.isPlaying == true
                if (playing) {
                    resumeOnFocusGain = false
                    delayedFocusPending = false
                }
                emitCommand(if (playing) "pause" else "play", mapOf("reason" to "notification"))
            }
            ACTION_CMD_NEXT -> emitCommand("next", mapOf("reason" to "notification"))
            ACTION_CMD_FAVORITE -> emitCommand("toggle_favorite", mapOf("reason" to "notification"))
            ACTION_CMD_CYCLE_MODE -> emitCommand("cycle_play_mode", mapOf("reason" to "notification"))
            ACTION_CMD_STOP -> {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("stop", mapOf("reason" to "notification"))
                shutdownForegroundAndStop()
            }
            Intent.ACTION_MEDIA_BUTTON -> {
                extractKeyEvent(intent)?.let { handleMediaKeyEvent(it) }
            }
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Keep playing if audio is active; stop cleanly if paused/stopped.
        if (currentFingerprint?.isPlaying != true) {
            shutdownForegroundAndStop()
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (activeInstance === this) {
            activeInstance = null
        }
        mainHandler.removeCallbacks(headsetHookCommitRunnable)
        unregisterAudioDeviceCallback()
        unregisterShutdownReceiver()
        unregisterNoisyReceiver()
        abandonAudioFocus()
        releaseWakeLock()
        mediaSession.isActive = false
        mediaSession.release()
        coverExecutor.shutdownNow()
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "铃音播放控制",
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = "控制后台播放、切歌、控制中心与锁屏媒体卡片"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun initMediaSession() {
        mediaSession = MediaSession(this, "WindChimeSession").apply {
            @Suppress("DEPRECATION")
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS,
            )
            setPlaybackToLocal(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build(),
            )
            setSessionActivity(buildContentPendingIntent())
            try {
                val mediaBtnIntent = Intent(this@WindChimePlaybackService, WindChimePlaybackService::class.java).apply {
                    action = Intent.ACTION_MEDIA_BUTTON
                }
                val mutFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_MUTABLE
                } else {
                    0
                }
                val mbr = PendingIntent.getService(
                    this@WindChimePlaybackService,
                    99,
                    mediaBtnIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or mutFlag,
                )
                setMediaButtonReceiver(mbr)
            } catch (_: Throwable) {
                // Safe fallback on OEM ROMs restricting mutable media button intents
            }
            setCallback(object : MediaSession.Callback() {
                override fun onMediaButtonEvent(mediaButtonIntent: Intent): Boolean {
                    val event = extractKeyEvent(mediaButtonIntent) ?: return super.onMediaButtonEvent(mediaButtonIntent)
                    return if (handleMediaKeyEvent(event)) {
                        true
                    } else {
                        super.onMediaButtonEvent(mediaButtonIntent)
                    }
                }

                override fun onPlay() {
                    emitCommand("play", mapOf("reason" to "media_session"))
                }

                override fun onPause() {
                    resumeOnFocusGain = false
                    delayedFocusPending = false
                    emitCommand("pause", mapOf("reason" to "media_session"))
                }

                override fun onSkipToNext() {
                    emitCommand("next", mapOf("reason" to "media_session"))
                }

                override fun onSkipToPrevious() {
                    emitCommand("prev", mapOf("reason" to "media_session"))
                }

                override fun onFastForward() {
                    emitCommand("fast_forward", mapOf("reason" to "media_session"))
                }

                override fun onRewind() {
                    emitCommand("rewind", mapOf("reason" to "media_session"))
                }

                override fun onStop() {
                    resumeOnFocusGain = false
                    delayedFocusPending = false
                    emitCommand("stop", mapOf("reason" to "media_session"))
                    shutdownForegroundAndStop()
                }

                override fun onSeekTo(pos: Long) {
                    emitCommand("seek", mapOf("positionMs" to pos.coerceAtLeast(0L)))
                }

                override fun onCustomAction(action: String, extras: Bundle?) {
                    when (action) {
                        CUSTOM_ACTION_TOGGLE_FAVORITE -> {
                            emitCommand("toggle_favorite", mapOf("reason" to "media_session"))
                        }
                        CUSTOM_ACTION_CYCLE_PLAY_MODE -> {
                            emitCommand("cycle_play_mode", mapOf("reason" to "media_session"))
                        }
                    }
                }
            })
            isActive = true
        }
    }

    private fun extractKeyEvent(intent: Intent): KeyEvent? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT, KeyEvent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT)
        }
    }

    private fun handleMediaKeyEvent(event: KeyEvent): Boolean {
        val code = event.keyCode
        val isHandledKey = when (code) {
            KeyEvent.KEYCODE_MEDIA_PLAY,
            KeyEvent.KEYCODE_MEDIA_PAUSE,
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
            KeyEvent.KEYCODE_MEDIA_NEXT,
            KeyEvent.KEYCODE_MEDIA_PREVIOUS,
            KeyEvent.KEYCODE_MEDIA_STOP,
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD,
            KeyEvent.KEYCODE_MEDIA_REWIND,
            KeyEvent.KEYCODE_HEADSETHOOK -> true
            else -> false
        }
        if (!isHandledKey) return false
        if (event.action != KeyEvent.ACTION_DOWN) return true
        if (event.repeatCount > 0) return true

        when (code) {
            KeyEvent.KEYCODE_MEDIA_PLAY -> emitCommand("play", mapOf("reason" to "media_button"))
            KeyEvent.KEYCODE_MEDIA_PAUSE -> {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("pause", mapOf("reason" to "media_button"))
            }
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                if (currentFingerprint?.isPlaying == true) {
                    resumeOnFocusGain = false
                    delayedFocusPending = false
                }
                emitCommand("toggle_play_pause", mapOf("reason" to "media_button"))
            }
            KeyEvent.KEYCODE_MEDIA_NEXT -> emitCommand("next", mapOf("reason" to "media_button"))
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> emitCommand("prev", mapOf("reason" to "media_button"))
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> emitCommand("fast_forward", mapOf("reason" to "media_button"))
            KeyEvent.KEYCODE_MEDIA_REWIND -> emitCommand("rewind", mapOf("reason" to "media_button"))
            KeyEvent.KEYCODE_MEDIA_STOP -> {
                resumeOnFocusGain = false
                delayedFocusPending = false
                emitCommand("stop", mapOf("reason" to "media_button"))
                shutdownForegroundAndStop()
            }
            KeyEvent.KEYCODE_HEADSETHOOK -> {
                headsetHookClicks += 1
                mainHandler.removeCallbacks(headsetHookCommitRunnable)
                if (headsetHookClicks >= 3) {
                    headsetHookCommitRunnable.run()
                } else {
                    mainHandler.postDelayed(headsetHookCommitRunnable, HEADSET_HOOK_WINDOW_MS)
                }
            }
        }
        return true
    }

    private fun handleSyncState(intent: Intent) {
        val reason = intent.getStringExtra(EXTRA_REASON) ?: "state"
        if (reason == "stop") {
            shutdownForegroundAndStop()
            return
        }

        val trackId = intent.getLongExtra(EXTRA_TRACK_ID, -1L)
        val title = intent.getStringExtra(EXTRA_TITLE)?.ifBlank { "铃音" } ?: "铃音"
        val artist = intent.getStringExtra(EXTRA_ARTIST) ?: ""
        val album = intent.getStringExtra(EXTRA_ALBUM) ?: ""
        val coverPath = intent.getStringExtra(EXTRA_COVER_PATH) ?: ""
        val durationMs = intent.getLongExtra(EXTRA_DURATION_MS, 0L).coerceAtLeast(0L)
        val positionMs = intent.getLongExtra(EXTRA_POSITION_MS, 0L).coerceAtLeast(0L)
        val isPlaying = intent.getBooleanExtra(EXTRA_IS_PLAYING, false)
        val isFavorite = intent.getBooleanExtra(EXTRA_IS_FAVORITE, false)
        val playMode = intent.getStringExtra(EXTRA_PLAY_MODE)?.ifBlank { "listLoop" } ?: "listLoop"

        val nextFp = NotificationFingerprint(
            trackId = trackId,
            title = title,
            artist = artist,
            album = album,
            coverPath = coverPath,
            isPlaying = isPlaying,
            isFavorite = isFavorite,
            playMode = playMode,
            durationMs = durationMs,
        )
        currentFingerprint = nextFp
        currentPositionMs = positionMs

        // Always keep MediaSession PlaybackState anchored accurately (system interpolates progress).
        updateMediaSessionPlaybackState(isPlaying, isFavorite, playMode, positionMs)

        // Manage AudioFocus, BecomingNoisy receiver, and Partial WakeLock on discrete transitions.
        if (isPlaying) {
            acquireAudioFocus()
            registerNoisyReceiver()
            acquireWakeLock()
        } else {
            releaseWakeLock()
            unregisterNoisyReceiver()
        }

        // STRICT THROTTLING: seek updates PlaybackState ONLY — never rebuilds notification!
        if (reason == "seek" && lastNotifiedFingerprint == nextFp) {
            return
        }

        // Skip redundant notification rebuilds when fingerprint is unchanged.
        if (lastNotifiedFingerprint == nextFp && isForegroundActive == isPlaying) {
            return
        }

        // Update MediaMetadata & Notification immediately with cached cover (or default CD.png),
        // then asynchronously decode new cover off the main thread if path changed.
        if (coverPath != cachedCoverPath) {
            cachedCoverBitmap = null
            cachedCoverPath = coverPath
            if (coverPath.isNotEmpty()) {
                loadCoverAsync(coverPath, nextFp)
            }
        }

        publishMetadataAndNotification(nextFp, cachedCoverBitmap)
    }

    private fun getDefaultCoverBitmap(): Bitmap? {
        defaultCoverBitmap?.let { return it }
        return try {
            BitmapFactory.decodeResource(resources, R.drawable.cd_default)?.also {
                defaultCoverBitmap = it
            }
        } catch (_: Throwable) {
            null
        }
    }

    private fun loadCoverAsync(coverPath: String, expectedFp: NotificationFingerprint) {
        coverExecutor.execute {
            val bitmap = decodeScaledBitmap(coverPath, 512)
            mainHandler.post {
                if (cachedCoverPath == coverPath && currentFingerprint == expectedFp) {
                    cachedCoverBitmap = bitmap
                    publishMetadataAndNotification(expectedFp, bitmap)
                }
            }
        }
    }

    private fun decodeScaledBitmap(path: String, maxDim: Int): Bitmap? {
        val file = File(path)
        if (!file.exists() || !file.isFile) return null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, bounds)
            var sampleSize = 1
            while (bounds.outWidth / sampleSize > maxDim * 2 || bounds.outHeight / sampleSize > maxDim * 2) {
                sampleSize *= 2
            }
            val opts = BitmapFactory.Options().apply { inSampleSize = sampleSize }
            BitmapFactory.decodeFile(path, opts)
        } catch (_: Throwable) {
            null
        }
    }

    private fun playModeIconRes(playMode: String): Int = when (playMode) {
        "singleLoop" -> R.drawable.ic_notif_mode_single
        "sequential" -> R.drawable.ic_notif_mode_order
        "shuffle" -> R.drawable.ic_notif_mode_shuffle
        else -> R.drawable.ic_notif_mode_loop
    }

    private fun playModeLabel(playMode: String): String = when (playMode) {
        "singleLoop" -> "单曲循环"
        "sequential" -> "列表停止"
        "shuffle" -> "随机播放"
        else -> "列表循环"
    }

    private fun updateMediaSessionPlaybackState(
        isPlaying: Boolean,
        isFavorite: Boolean,
        playMode: String,
        positionMs: Long,
    ) {
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_FAST_FORWARD or
            PlaybackState.ACTION_REWIND or
            PlaybackState.ACTION_STOP

        val favIcon = if (isFavorite) R.drawable.ic_notif_favorite else R.drawable.ic_notif_favorite_border
        val favLabel = if (isFavorite) "取消喜欢" else "喜欢"
        val favoriteAction = PlaybackState.CustomAction.Builder(
            CUSTOM_ACTION_TOGGLE_FAVORITE,
            favLabel,
            favIcon,
        ).build()

        val modeAction = PlaybackState.CustomAction.Builder(
            CUSTOM_ACTION_CYCLE_PLAY_MODE,
            playModeLabel(playMode),
            playModeIconRes(playMode),
        ).build()

        val stateCode = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val speed = if (isPlaying) 1.0f else 0.0f

        val state = PlaybackState.Builder()
            .setActions(actions)
            .addCustomAction(modeAction)
            .addCustomAction(favoriteAction)
            .setState(stateCode, positionMs, speed, SystemClock.elapsedRealtime())
            .build()

        mediaSession.setPlaybackState(state)
    }

    private fun publishMetadataAndNotification(fp: NotificationFingerprint, cover: Bitmap?) {
        val effectiveCover = cover ?: getDefaultCoverBitmap()
        val subtitle = fp.artist.ifBlank { fp.album }

        val metaBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_MEDIA_ID, fp.trackId.toString())
            .putString(MediaMetadata.METADATA_KEY_TITLE, fp.title)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_TITLE, fp.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, fp.artist)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_SUBTITLE, subtitle)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, fp.album)
            .putString(MediaMetadata.METADATA_KEY_DISPLAY_DESCRIPTION, fp.album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, fp.durationMs)
        if (effectiveCover != null) {
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, effectiveCover)
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ART, effectiveCover)
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, effectiveCover)
        }
        mediaSession.setMetadata(metaBuilder.build())
        mediaSession.isActive = true

        val notification = buildMediaNotification(fp, effectiveCover)
        lastNotifiedFingerprint = fp
        notifRebuildCounter.incrementAndGet()

        val shouldStayForeground = fp.isPlaying || resumeOnFocusGain || delayedFocusPending
        if (fp.isPlaying) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
                isForegroundActive = true
            } catch (_: Throwable) {
                // On Android 12–14 if FGS promotion from background is temporarily disallowed,
                // keep notification & MediaSession updated without aborting handleSyncState!
                notificationManager.notify(NOTIFICATION_ID, notification)
            }
        } else if (shouldStayForeground && isForegroundActive) {
            // Keep foreground active while awaiting transient focus gain (short voice/video/call)
            // so Android 12–14 does not stop/freeze the service or block auto-resume FGS!
            notificationManager.notify(NOTIFICATION_ID, notification)
        } else {
            if (isForegroundActive) {
                stopForeground(STOP_FOREGROUND_DETACH)
                isForegroundActive = false
            }
            notificationManager.notify(NOTIFICATION_ID, notification)
        }
    }

    private fun buildContentPendingIntent(): PendingIntent {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED
        }
        return PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun buildMediaNotification(fp: NotificationFingerprint, cover: Bitmap?): Notification {
        val contentIntent = buildContentPendingIntent()

        val prevAction = Notification.Action.Builder(
            Icon.createWithResource(this, R.drawable.ic_notif_prev),
            "上一首",
            servicePendingIntent(ACTION_CMD_PREV, 1),
        ).build()

        val playPauseAction = Notification.Action.Builder(
            Icon.createWithResource(
                this,
                if (fp.isPlaying) R.drawable.ic_notif_pause else R.drawable.ic_notif_play,
            ),
            if (fp.isPlaying) "暂停" else "播放",
            servicePendingIntent(ACTION_CMD_TOGGLE, 2),
        ).build()

        val nextAction = Notification.Action.Builder(
            Icon.createWithResource(this, R.drawable.ic_notif_next),
            "下一首",
            servicePendingIntent(ACTION_CMD_NEXT, 3),
        ).build()

        val favAction = Notification.Action.Builder(
            Icon.createWithResource(
                this,
                if (fp.isFavorite) R.drawable.ic_notif_favorite else R.drawable.ic_notif_favorite_border,
            ),
            if (fp.isFavorite) "取消喜欢" else "喜欢",
            servicePendingIntent(ACTION_CMD_FAVORITE, 4),
        ).build()

        val modeAction = Notification.Action.Builder(
            Icon.createWithResource(this, playModeIconRes(fp.playMode)),
            playModeLabel(fp.playMode),
            servicePendingIntent(ACTION_CMD_CYCLE_MODE, 5),
        ).build()

        // Compact view displays indices 1, 2, 3 -> [上一首, 播放/暂停, 下一首];
        // Expanded/lock-screen 5-button row mirrors Player page verbatim:
        // [0: 播放模式, 1: 上一首, 2: 播放/暂停, 3: 下一首, 4: 喜欢].
        val style = Notification.MediaStyle()
            .setMediaSession(mediaSession.sessionToken)
            .setShowActionsInCompactView(1, 2, 3)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(R.drawable.ic_notif_music)
            .setColor(SAKURA_ACCENT_COLOR)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setContentTitle(fp.title)
            .setContentText(fp.artist.ifBlank { fp.album })
            .setSubText(fp.album.takeIf { it.isNotBlank() && fp.artist.isNotBlank() })
            .setContentIntent(contentIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(fp.isPlaying)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(modeAction)
            .addAction(prevAction)
            .addAction(playPauseAction)
            .addAction(nextAction)
            .addAction(favAction)
            .setStyle(style)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder.setColorized(true)
        }

        if (cover != null) {
            builder.setLargeIcon(cover)
        }

        return builder.build()
    }

    private fun servicePendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, WindChimePlaybackService::class.java).apply {
            this.action = action
        }
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun acquireAudioFocus() {
        if (hasAudioFocus) return
        val result = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build()
            val req = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(attrs)
                .setAcceptsDelayedFocusGain(true)
                .setOnAudioFocusChangeListener(audioFocusChangeListener, mainHandler)
                .build()
            audioFocusRequest = req
            audioManager.requestAudioFocus(req)
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                audioFocusChangeListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            )
        }
        when (result) {
            AudioManager.AUDIOFOCUS_REQUEST_GRANTED -> {
                hasAudioFocus = true
                delayedFocusPending = false
                resumeOnFocusGain = false
            }
            AudioManager.AUDIOFOCUS_REQUEST_DELAYED -> {
                hasAudioFocus = false
                delayedFocusPending = true
                resumeOnFocusGain = true
                emitCommand("pause", mapOf("reason" to "audio_focus_delayed"))
            }
            else -> {
                hasAudioFocus = false
                delayedFocusPending = false
                resumeOnFocusGain = false
                // Pause Rust cleanly if OS denied focus (e.g. active phone call) so UI & engine never desync!
                emitCommand("pause", mapOf("reason" to "audio_focus_failed"))
            }
        }
    }

    private fun abandonAudioFocus() {
        if (!hasAudioFocus && !delayedFocusPending && audioFocusRequest == null) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            (audioFocusRequest as? AudioFocusRequest)?.let {
                audioManager.abandonAudioFocusRequest(it)
            }
            audioFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(audioFocusChangeListener)
        }
        hasAudioFocus = false
        delayedFocusPending = false
        resumeOnFocusGain = false
        isDucked = false
    }

    private fun isExternalPlaybackRoute(device: AudioDeviceInfo): Boolean {
        if (!device.isSink) return false
        return when (device.type) {
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_USB_DEVICE,
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_LINE_ANALOG,
            AudioDeviceInfo.TYPE_LINE_DIGITAL -> true
            else -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                (device.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                    device.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)
        }
    }

    private fun registerAudioDeviceCallback() {
        if (audioDeviceCallbackRegistered) return
        audioManager.registerAudioDeviceCallback(audioDeviceCallback, mainHandler)
        audioDeviceCallbackRegistered = true
    }

    private fun unregisterAudioDeviceCallback() {
        if (!audioDeviceCallbackRegistered) return
        try {
            audioManager.unregisterAudioDeviceCallback(audioDeviceCallback)
        } catch (_: Throwable) {
            // Safe ignore
        }
        audioDeviceCallbackRegistered = false
    }

    private fun registerNoisyReceiver() {
        if (noisyReceiverRegistered) return
        val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(becomingNoisyReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(becomingNoisyReceiver, filter)
        }
        noisyReceiverRegistered = true
    }

    private fun unregisterNoisyReceiver() {
        if (!noisyReceiverRegistered) return
        try {
            unregisterReceiver(becomingNoisyReceiver)
        } catch (_: IllegalArgumentException) {
            // Already unregistered
        }
        noisyReceiverRegistered = false
    }

    private fun registerShutdownReceiver() {
        if (shutdownReceiverRegistered) return
        val filter = IntentFilter(Intent.ACTION_SHUTDOWN)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(shutdownReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(shutdownReceiver, filter)
        }
        shutdownReceiverRegistered = true
    }

    private fun unregisterShutdownReceiver() {
        if (!shutdownReceiverRegistered) return
        try {
            unregisterReceiver(shutdownReceiver)
        } catch (_: IllegalArgumentException) {
            // Already unregistered
        }
        shutdownReceiverRegistered = false
    }

    private fun acquireWakeLock() {
        wakeLock?.let { wl ->
            if (!wl.isHeld) {
                wl.acquire(WAKE_LOCK_TIMEOUT_MS)
            }
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let { wl ->
            if (wl.isHeld) {
                wl.release()
            }
        }
    }

    private fun shutdownForegroundAndStop() {
        unregisterNoisyReceiver()
        abandonAudioFocus()
        releaseWakeLock()
        lastNotifiedFingerprint = null
        currentFingerprint = null
        mediaSession.isActive = false
        if (isForegroundActive) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            isForegroundActive = false
        } else {
            notificationManager.cancel(NOTIFICATION_ID)
        }
        stopSelf()
    }

    private fun emitCommand(command: String, payload: Map<String, Any?> = emptyMap()) {
        mainHandler.post {
            commandListener?.invoke(command, payload)
        }
    }
}
