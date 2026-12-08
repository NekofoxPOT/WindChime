package com.example.linmusic.core.player

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.drawable.Icon
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import com.example.linmusic.MainActivity
import com.example.linmusic.R
import com.example.linmusic.core.SystemFunction

/**
 * Mirrors HarmonyOS AVSession + backgroundTaskManager AUDIO_PLAYBACK continuous task.
 * Uses built-in Android platform MediaSession & Notification.MediaStyle (minSdk = 31).
 */
class PlaybackService : Service() {

    companion object {
        private const val CHANNEL_ID = "linmusic_playback"
        private const val NOTIFICATION_ID = 712

        const val ACTION_PREV = "com.example.linmusic.ACTION_PREV"
        const val ACTION_TOGGLE = "com.example.linmusic.ACTION_TOGGLE"
        const val ACTION_NEXT = "com.example.linmusic.ACTION_NEXT"

        @Volatile
        private var instance: PlaybackService? = null

        @Volatile
        var controller: AudioPlayer? = null

        fun start(context: Context) {
            val intent = Intent(context, PlaybackService::class.java)
            try {
                context.startForegroundService(intent)
            } catch (e: Exception) {
                SystemFunction.log("PlaybackService start failed: $e", "error")
            }
        }

        fun updateMetadata(title: String, artist: String, album: String, durationMs: Long, cover: Bitmap?) {
            instance?.applyMetadata(title, artist, album, durationMs, cover)
        }

        fun updatePlaybackState(isPlaying: Boolean, positionMs: Long) {
            instance?.applyPlaybackState(isPlaying, positionMs)
        }
    }

    private var mediaSession: MediaSession? = null
    private var lastTitle = "未知歌曲"
    private var lastArtist = "未知歌手"
    private var lastAlbum = "未知专辑"
    private var lastDurationMs = 0L
    private var lastCover: Bitmap? = null
    private var lastIsPlaying = false

    override fun onCreate() {
        super.onCreate()
        instance = this
        ensureChannel()

        mediaSession = MediaSession(this, "LinMusic").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() { PlaybackService.controller?.playing() }
                override fun onPause() { PlaybackService.controller?.pause() }
                override fun onSkipToNext() { PlaybackService.controller?.next() }
                override fun onSkipToPrevious() { PlaybackService.controller?.previous() }
                override fun onSeekTo(pos: Long) { PlaybackService.controller?.seek(pos) }
            })
            isActive = true
        }

        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PREV -> controller?.previous()
            ACTION_TOGGLE -> {
                if (controller?.playStatus == "playing") controller?.pause() else controller?.playing()
            }
            ACTION_NEXT -> controller?.next()
        }
        return START_STICKY
    }

    override fun onDestroy() {
        instance = null
        mediaSession?.isActive = false
        mediaSession?.release()
        mediaSession = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun ensureChannel() {
        val nm = getSystemService(NotificationManager::class.java)
        val ch = NotificationChannel(
            CHANNEL_ID,
            "铃音播放控制",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "后台音频播放通知与锁屏控制"
            setShowBadge(false)
        }
        nm.createNotificationChannel(ch)
    }

    private fun applyMetadata(title: String, artist: String, album: String, durationMs: Long, cover: Bitmap?) {
        lastTitle = title
        lastArtist = artist
        lastAlbum = album
        lastDurationMs = durationMs
        lastCover = cover

        val meta = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, title)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, album)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
            .apply { if (cover != null) putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, cover) }
            .build()
        mediaSession?.setMetadata(meta)
        refreshNotification()
    }

    private fun applyPlaybackState(isPlaying: Boolean, positionMs: Long) {
        lastIsPlaying = isPlaying
        val state = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val pb = PlaybackState.Builder()
            .setActions(
                PlaybackState.ACTION_PLAY or
                    PlaybackState.ACTION_PAUSE or
                    PlaybackState.ACTION_PLAY_PAUSE or
                    PlaybackState.ACTION_SKIP_TO_NEXT or
                    PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                    PlaybackState.ACTION_SEEK_TO
            )
            .setState(state, positionMs, if (isPlaying) 1f else 0f)
            .build()
        mediaSession?.setPlaybackState(pb)
        refreshNotification()
    }

    private fun refreshNotification() {
        try {
            val nm = getSystemService(NotificationManager::class.java)
            nm.notify(NOTIFICATION_ID, buildNotification())
        } catch (_: Exception) {}
    }

    private fun actionIntent(action: String, reqCode: Int): PendingIntent {
        val intent = Intent(this, PlaybackService::class.java).apply { this.action = action }
        return PendingIntent.getService(
            this,
            reqCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun buildNotification(): Notification {
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val playPauseIcon = if (lastIsPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val playPauseLabel = if (lastIsPlaying) "暂停" else "播放"

        val prevAction = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_media_previous),
            "上一首",
            actionIntent(ACTION_PREV, 1)
        ).build()
        val toggleAction = Notification.Action.Builder(
            Icon.createWithResource(this, playPauseIcon),
            playPauseLabel,
            actionIntent(ACTION_TOGGLE, 2)
        ).build()
        val nextAction = Notification.Action.Builder(
            Icon.createWithResource(this, android.R.drawable.ic_media_next),
            "下一首",
            actionIntent(ACTION_NEXT, 3)
        ).build()

        val style = Notification.MediaStyle()
            .setMediaSession(mediaSession?.sessionToken)
            .setShowActionsInCompactView(0, 1, 2)

        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_lin_player)
            .setLargeIcon(lastCover)
            .setContentTitle(lastTitle)
            .setContentText(lastArtist)
            .setSubText(lastAlbum)
            .setContentIntent(contentIntent)
            .setOngoing(lastIsPlaying)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(prevAction)
            .addAction(toggleAction)
            .addAction(nextAction)
            .setStyle(style)
            .build()
    }
}
