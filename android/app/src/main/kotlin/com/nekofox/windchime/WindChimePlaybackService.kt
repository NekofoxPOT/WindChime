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
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * Thin Android Foreground Service & MediaSession host for WindChime (铃音).
 *
 * Architectural boundaries:
 * - Zero audio decoding or queue logic here (owned exclusively by Rust).
 * - Strict notification throttling: notifications are rebuilt ONLY when discrete track
 *   metadata, favorite flag, or playing/paused state changes. Never called on 200ms ticks!
 * - Handles AudioFocus (pause/resume on transient loss, duck to 0.3 on duckable loss)
 *   and ACTION_AUDIO_BECOMING_NOISY (auto-pause when wired/Bluetooth headphones disconnect).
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
        const val ACTION_CMD_STOP = "com.nekofox.windchime.action.STOP"

        const val CUSTOM_ACTION_TOGGLE_FAVORITE = "com.nekofox.windchime.custom.TOGGLE_FAVORITE"

        const val EXTRA_TRACK_ID = "track_id"
        const val EXTRA_TITLE = "title"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_ALBUM = "album"
        const val EXTRA_COVER_PATH = "cover_path"
        const val EXTRA_DURATION_MS = "duration_ms"
        const val EXTRA_POSITION_MS = "position_ms"
        const val EXTRA_IS_PLAYING = "is_playing"
        const val EXTRA_IS_FAVORITE = "is_favorite"
        const val EXTRA_REASON = "reason"

        private const val WAKE_LOCK_TIMEOUT_MS = 4L * 60L * 60L * 1000L // 4h cap, refreshed per track

        @Volatile
        var commandListener: ((command: String, payload: Map<String, Any?>) -> Unit)? = null

        private val notifRebuildCounter = AtomicLong(0)

        fun notificationRebuildCount(): Long = notifRebuildCounter.get()
    }

    private data class NotificationFingerprint(
        val trackId: Long,
        val title: String,
        val artist: String,
        val album: String,
        val coverPath: String,
        val isPlaying: Boolean,
        val isFavorite: Boolean,
        val durationMs: Long,
    )

    private lateinit var mediaSession: MediaSession
    private lateinit var notificationManager: NotificationManager
    private lateinit var audioManager: AudioManager
    private var wakeLock: PowerManager.WakeLock? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val coverExecutor = Executors.newSingleThreadExecutor()

    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus = false
    private var resumeOnFocusGain = false
    private var isDucked = false
    private var noisyReceiverRegistered = false
    private var isForegroundActive = false

    private var currentFingerprint: NotificationFingerprint? = null
    private var lastNotifiedFingerprint: NotificationFingerprint? = null
    private var currentPositionMs: Long = 0L

    @Volatile
    private var cachedCoverPath: String = ""
    @Volatile
    private var cachedCoverBitmap: Bitmap? = null

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                resumeOnFocusGain = false
                emitCommand("pause", mapOf("reason" to "becoming_noisy"))
            }
        }
    }

    private val audioFocusChangeListener = AudioManager.OnAudioFocusChangeListener { focusChange ->
        when (focusChange) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                hasAudioFocus = true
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
                resumeOnFocusGain = false
                isDucked = false
                emitCommand("pause", mapOf("reason" to "audio_focus_loss"))
            }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                val wasPlaying = currentFingerprint?.isPlaying == true
                resumeOnFocusGain = wasPlaying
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
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_SYNC_STATE -> handleSyncState(intent)
            ACTION_CMD_PREV -> emitCommand("prev")
            ACTION_CMD_TOGGLE -> {
                val playing = currentFingerprint?.isPlaying == true
                emitCommand(if (playing) "pause" else "play", mapOf("reason" to "notification"))
            }
            ACTION_CMD_NEXT -> emitCommand("next")
            ACTION_CMD_FAVORITE -> emitCommand("toggle_favorite")
            ACTION_CMD_STOP -> {
                emitCommand("stop", mapOf("reason" to "notification"))
                shutdownForegroundAndStop()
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
                description = "控制后台播放、切歌与锁屏媒体卡片"
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun initMediaSession() {
        mediaSession = MediaSession(this, "WindChimeSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    emitCommand("play", mapOf("reason" to "media_session"))
                }

                override fun onPause() {
                    resumeOnFocusGain = false
                    emitCommand("pause", mapOf("reason" to "media_session"))
                }

                override fun onSkipToNext() {
                    emitCommand("next", mapOf("reason" to "media_session"))
                }

                override fun onSkipToPrevious() {
                    emitCommand("prev", mapOf("reason" to "media_session"))
                }

                override fun onStop() {
                    resumeOnFocusGain = false
                    emitCommand("stop", mapOf("reason" to "media_session"))
                    shutdownForegroundAndStop()
                }

                override fun onSeekTo(pos: Long) {
                    emitCommand("seek", mapOf("positionMs" to pos.coerceAtLeast(0L)))
                }

                override fun onCustomAction(action: String, extras: Bundle?) {
                    if (action == CUSTOM_ACTION_TOGGLE_FAVORITE) {
                        emitCommand("toggle_favorite", mapOf("reason" to "media_session"))
                    }
                }
            })
            isActive = true
        }
    }

    private fun handleSyncState(intent: Intent) {
        val reason = intent.getStringExtra(EXTRA_REASON) ?: "state"
        if (reason == "stop") {
            shutdownForegroundAndStop()
            return
        }

        val trackId = intent.getLongExtra(EXTRA_TRACK_ID, -1L)
        val title = intent.getStringExtra(EXTRA_TITLE)?.ifBlank { "铃音 WindChime" } ?: "铃音 WindChime"
        val artist = intent.getStringExtra(EXTRA_ARTIST) ?: ""
        val album = intent.getStringExtra(EXTRA_ALBUM) ?: ""
        val coverPath = intent.getStringExtra(EXTRA_COVER_PATH) ?: ""
        val durationMs = intent.getLongExtra(EXTRA_DURATION_MS, 0L).coerceAtLeast(0L)
        val positionMs = intent.getLongExtra(EXTRA_POSITION_MS, 0L).coerceAtLeast(0L)
        val isPlaying = intent.getBooleanExtra(EXTRA_IS_PLAYING, false)
        val isFavorite = intent.getBooleanExtra(EXTRA_IS_FAVORITE, false)

        val nextFp = NotificationFingerprint(
            trackId = trackId,
            title = title,
            artist = artist,
            album = album,
            coverPath = coverPath,
            isPlaying = isPlaying,
            isFavorite = isFavorite,
            durationMs = durationMs,
        )
        currentFingerprint = nextFp
        currentPositionMs = positionMs

        // Always keep MediaSession PlaybackState anchored accurately (system interpolates progress).
        updateMediaSessionPlaybackState(isPlaying, isFavorite, positionMs)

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

        // Update MediaMetadata & Notification immediately with cached cover (or null),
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

    private fun updateMediaSessionPlaybackState(
        isPlaying: Boolean,
        isFavorite: Boolean,
        positionMs: Long,
    ) {
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_SEEK_TO or
            PlaybackState.ACTION_STOP

        val favIcon = if (isFavorite) R.drawable.ic_notif_favorite else R.drawable.ic_notif_favorite_border
        val favLabel = if (isFavorite) "取消喜欢" else "喜欢"
        val favoriteAction = PlaybackState.CustomAction.Builder(
            CUSTOM_ACTION_TOGGLE_FAVORITE,
            favLabel,
            favIcon,
        ).build()

        val stateCode = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val speed = if (isPlaying) 1.0f else 0.0f

        val state = PlaybackState.Builder()
            .setActions(actions)
            .addCustomAction(favoriteAction)
            .setState(stateCode, positionMs, speed, SystemClock.elapsedRealtime())
            .build()

        mediaSession.setPlaybackState(state)
    }

    private fun publishMetadataAndNotification(fp: NotificationFingerprint, cover: Bitmap?) {
        val metaBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, fp.title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, fp.artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, fp.album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, fp.durationMs)
        if (cover != null) {
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, cover)
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ART, cover)
        }
        mediaSession.setMetadata(metaBuilder.build())
        mediaSession.isActive = true

        val notification = buildMediaNotification(fp, cover)
        lastNotifiedFingerprint = fp
        notifRebuildCounter.incrementAndGet()

        if (fp.isPlaying) {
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
        } else {
            if (isForegroundActive) {
                stopForeground(STOP_FOREGROUND_DETACH)
                isForegroundActive = false
            }
            notificationManager.notify(NOTIFICATION_ID, notification)
        }
    }

    private fun buildMediaNotification(fp: NotificationFingerprint, cover: Bitmap?): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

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

        val style = Notification.MediaStyle()
            .setMediaSession(mediaSession.sessionToken)
            .setShowActionsInCompactView(0, 1, 2)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(R.drawable.ic_notif_music)
            .setContentTitle(fp.title)
            .setContentText(fp.artist.ifBlank { fp.album })
            .setSubText(fp.album.takeIf { it.isNotBlank() && fp.artist.isNotBlank() })
            .setContentIntent(contentIntent)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOngoing(fp.isPlaying)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .addAction(prevAction)
            .addAction(playPauseAction)
            .addAction(nextAction)
            .addAction(favAction)
            .setStyle(style)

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
        hasAudioFocus = (result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
    }

    private fun abandonAudioFocus() {
        if (!hasAudioFocus) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { audioManager.abandonAudioFocusRequest(it) }
            audioFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            audioManager.abandonAudioFocus(audioFocusChangeListener)
        }
        hasAudioFocus = false
        resumeOnFocusGain = false
        isDucked = false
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
