package com.example.linmusic

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeOut
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.lifecycle.lifecycleScope
import com.example.linmusic.core.EventBus
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.MetaManager
import com.example.linmusic.core.SystemFunction
import com.example.linmusic.core.files.FilesManager
import com.example.linmusic.core.player.AudioPlayer
import com.example.linmusic.ui.WebUiScreen
import com.example.linmusic.ui.setting.SettingSheet
import com.example.linmusic.ui.start.StartFlow
import com.example.linmusic.ui.theme.LinMusicTheme
import kotlinx.coroutines.launch

/**
 * Mirrors HarmonyOS EntryAbility.ets + pages/Index.ets
 */
class MainActivity : ComponentActivity() {

    private lateinit var globalConfig: GlobalConfig
    private lateinit var metaManager: MetaManager
    private lateinit var filesManager: FilesManager
    private lateinit var audioPlayer: AudioPlayer

    // State gates mirroring Index.ets
    private var startReady by mutableStateOf(false)
    private var envReady by mutableStateOf(false)
    private var startUi by mutableStateOf(false)
    private var settingPage by mutableIntStateOf(0)
    private var envLoaded = false

    private val permissionLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        // Proceed regardless; external picker still works without storage permission
        tryLoadEnv()
    }

    private val externalAudioPicker = registerForActivityResult(
        ActivityResultContracts.OpenMultipleDocuments()
    ) { uris ->
        if (uris.isNotEmpty()) {
            lifecycleScope.launch {
                filesManager.importExternalUris(uris)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
        )

        globalConfig = GlobalConfig(this)
        metaManager = MetaManager(this)
        filesManager = FilesManager(this, globalConfig, metaManager)
        audioPlayer = AudioPlayer(this, globalConfig, metaManager)

        // First-launch version gate mirroring Index.ets + version_update.ets
        if (globalConfig.version == "0") {
            globalConfig.version = "0.8"
            globalConfig.saveData()
            startUi = true
        } else {
            startReady = true
        }

        // Back gesture dispatch mirroring Index.ets onBackPress()
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (settingPage > 0) {
                    settingPage = 0
                } else if (envReady) {
                    EventBus.emit(EventBus.EVENT_BACK_GESTURE)
                } else {
                    moveTaskToBack(true)
                }
            }
        })

        requestNecessaryPermissions()

        setContent {
            LinMusicTheme {
                LaunchedEffect(startReady) {
                    if (startReady) tryLoadEnv()
                }

                Box(modifier = Modifier.fillMaxSize()) {
                    // Main WebView UI (glass_ui)
                    if (envReady) {
                        WebUiScreen(
                            filesManager = filesManager,
                            audioPlayer = audioPlayer,
                            metaManager = metaManager,
                            onOpenSetting = { settingPage = 1 },
                            onAddExternalSongs = {
                                externalAudioPicker.launch(arrayOf("audio/*", "application/octet-stream"))
                            },
                            onBackDesktop = { moveTaskToBack(true) },
                            onSetWindowColor = { hex -> updateStatusBarIconColor(hex) }
                        )
                    }

                    // Native settings bottom sheet
                    if (settingPage > 0) {
                        SettingSheet(
                            globalConfig = globalConfig,
                            audioPlayer = audioPlayer,
                            onDismiss = { settingPage = 0 },
                            onResetApp = {
                                globalConfig.resetApp {
                                    finishAffinity()
                                    System.exit(0)
                                }
                            }
                        )
                    }

                    // First-launch onboarding flow
                    AnimatedVisibility(
                        visible = startUi,
                        exit = fadeOut(animationSpec = tween(500))
                    ) {
                        StartFlow(
                            globalConfig = globalConfig,
                            onStartReady = {
                                startReady = true
                                tryLoadEnv()
                            },
                            onFinish = { startUi = false }
                        )
                    }
                }
            }
        }
    }

    private fun requestNecessaryPermissions() {
        val needed = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_MEDIA_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.READ_MEDIA_AUDIO)
            }
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        } else {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_EXTERNAL_STORAGE) != PackageManager.PERMISSION_GRANTED) {
                needed.add(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        }
        if (needed.isNotEmpty()) {
            permissionLauncher.launch(needed.toTypedArray())
        } else {
            tryLoadEnv()
        }
    }

    private fun tryLoadEnv() {
        if (!startReady || envLoaded) return
        envLoaded = true
        lifecycleScope.launch {
            filesManager.loadData()
            audioPlayer.startUp()
            envReady = true
            SystemFunction.log("Android LinMusic 环境就绪")
        }
    }

    private fun updateStatusBarIconColor(hex: String) {
        val color = try { Color.parseColor(hex) } catch (_: Exception) { Color.BLACK }
        val luma = 0.299 * Color.red(color) + 0.587 * Color.green(color) + 0.114 * Color.blue(color)
        val isDarkText = luma < 128
        WindowCompat.getInsetsController(window, window.decorView).isAppearanceLightStatusBars = isDarkText
    }

    override fun onPause() {
        super.onPause()
        audioPlayer.saveData()
        globalConfig.saveData()
    }

    override fun onDestroy() {
        super.onDestroy()
        audioPlayer.release()
        globalConfig.saveData()
        SystemFunction.log("关机")
    }
}
