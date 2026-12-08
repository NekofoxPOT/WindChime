package com.example.linmusic.ui.setting

import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.linmusic.R
import com.example.linmusic.core.GlobalConfig
import com.example.linmusic.core.SystemFunction
import com.example.linmusic.core.player.AudioPlayer
import com.example.linmusic.ui.start.KernelOptionCard

private val SheetBg = Color(0xFFF1F3F5)
private val AccentPink = Color(0xFFF4C6CE)

/**
 * Mirrors HarmonyOS pages/setting/setting_index.ets + setting_about.ets + setting_more.ets
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingSheet(
    globalConfig: GlobalConfig,
    audioPlayer: AudioPlayer,
    onDismiss: () -> Unit,
    onResetApp: () -> Unit
) {
    val context = LocalContext.current
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)

    // 1=主页, 2=音频设置, 3=播放器切换, 4=关于, 5=更多设置
    var setPage by remember { mutableIntStateOf(1) }
    var aboutEmoji by remember { mutableStateOf(false) }
    var showResetDialog by remember { mutableStateOf(false) }
    var playerSelected by remember { mutableIntStateOf(if (globalConfig.playerMode) 1 else 0) }

    val pageTitle = when (setPage) {
        2 -> "音频设置"
        3 -> "音频播放器切换"
        4 -> "关于"
        5 -> "更多设置"
        else -> "设置"
    }

    ModalBottomSheet(
        onDismissRequest = {
            when {
                setPage == 4 || setPage == 5 -> setPage = 1
                setPage > 1 -> setPage -= 1
                else -> onDismiss()
            }
        },
        sheetState = sheetState,
        containerColor = SheetBg
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .fillMaxHeight(0.85f)
                .background(SheetBg)
                .padding(horizontal = 16.dp)
        ) {
            // Header with back button on subpages
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 16.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                if (setPage > 1) {
                    Text(
                        text = "‹",
                        fontSize = 28.sp,
                        fontWeight = FontWeight.Bold,
                        color = Color(0xFF1A1A1A),
                        modifier = Modifier
                            .clickable {
                                setPage = if (setPage == 4 || setPage == 5) 1 else setPage - 1
                            }
                            .padding(end = 12.dp)
                    )
                }
                Text(
                    text = pageTitle,
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = Color(0xFF1A1A1A),
                    modifier = Modifier.weight(1f)
                )
                Text(
                    text = "✕",
                    fontSize = 18.sp,
                    color = Color(0xFF666666),
                    modifier = Modifier
                        .clickable { onDismiss() }
                        .padding(8.dp)
                )
            }

            when (setPage) {
                1 -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        SettingMenuCard(label = "音频设置", onClick = { setPage = 2 })
                        SettingMenuCard(label = "更多设置", onClick = { setPage = 5 })
                        SettingMenuCard(
                            label = if (aboutEmoji) "ヽ(=^･ω･^=)丿" else "关于",
                            onClick = {
                                aboutEmoji = true
                                setPage = 4
                            }
                        )
                        SettingMenuCard(
                            label = "加入唠嗑组织",
                            onClick = {
                                try {
                                    val intent = Intent(
                                        Intent.ACTION_VIEW,
                                        Uri.parse("mqqapi://card/show_pslcard?src_type=internal&version=1&uin=1062329769&card_type=group")
                                    )
                                    context.startActivity(intent)
                                } catch (_: Exception) {
                                    SystemFunction.notice(context, "QQ群：1062329769 / 1080024537")
                                }
                            }
                        )
                        SettingMenuCard(
                            label = "访问项目Github",
                            onClick = {
                                try {
                                    val intent = Intent(
                                        Intent.ACTION_VIEW,
                                        Uri.parse("https://github.com/Nekofox-POT/LinMusic")
                                    )
                                    context.startActivity(intent)
                                } catch (_: Exception) {
                                    SystemFunction.notice(context, "无法打开浏览器")
                                }
                            }
                        )
                        Spacer(modifier = Modifier.height(24.dp))
                    }
                }

                2 -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState()),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        SettingValueCard(
                            label = "音频播放器切换",
                            value = if (globalConfig.playerMode) "星铃播放器" else "官方播放器",
                            onClick = {
                                playerSelected = if (globalConfig.playerMode) 1 else 0
                                setPage = 3
                            }
                        )

                        if (!globalConfig.playerMode) {
                            Row(
                                modifier = Modifier
                                    .fillMaxWidth()
                                    .height(64.dp)
                                    .clip(RoundedCornerShape(16.dp))
                                    .background(Color.White)
                                    .padding(horizontal = 16.dp),
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Text(
                                    text = "开启 DSD 支持",
                                    fontSize = 16.sp,
                                    color = Color(0xFF1A1A1A),
                                    modifier = Modifier.weight(1f)
                                )
                                Switch(
                                    checked = globalConfig.dsdSupport,
                                    onCheckedChange = { audioPlayer.setDsd(it) },
                                    colors = SwitchDefaults.colors(
                                        checkedThumbColor = Color.White,
                                        checkedTrackColor = AccentPink
                                    )
                                )
                            }
                        }

                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .height(64.dp)
                                .clip(RoundedCornerShape(16.dp))
                                .background(Color.White)
                                .clickable { showResetDialog = true }
                                .padding(horizontal = 16.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            Text(
                                text = "清除所有数据",
                                fontSize = 16.sp,
                                color = Color(0xFFE85C5C),
                                modifier = Modifier.weight(1f)
                            )
                        }
                    }
                }

                3 -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f)
                            .padding(horizontal = 16.dp, vertical = 24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.SpaceAround
                    ) {
                        Text(
                            text = "请选择播放器内核：",
                            fontSize = 22.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color(0xFF333333)
                        )

                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.Center
                        ) {
                            KernelOptionCard(
                                iconRes = R.drawable.ic_official_player,
                                title = "系统",
                                description = "官方出品，更稳定",
                                selected = playerSelected == 0,
                                onClick = { playerSelected = 0 },
                                modifier = Modifier.weight(1f)
                            )
                            Spacer(modifier = Modifier.width(20.dp))
                            KernelOptionCard(
                                iconRes = R.drawable.ic_lin_player,
                                title = "风铃",
                                description = "自研内核，支持更多格式。",
                                selected = playerSelected == 1,
                                onClick = { playerSelected = 1 },
                                modifier = Modifier.weight(1f)
                            )
                        }

                        Button(
                            onClick = {
                                audioPlayer.setPlayerMode(playerSelected == 1)
                                setPage = 2
                            },
                            shape = RoundedCornerShape(36.dp),
                            colors = ButtonDefaults.buttonColors(containerColor = AccentPink, contentColor = Color.White),
                            modifier = Modifier
                                .width(144.dp)
                                .height(64.dp)
                        ) {
                            Text("确定", fontSize = 20.sp)
                        }
                    }
                }

                4 -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState()),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Spacer(modifier = Modifier.height(48.dp))
                        Image(
                            painter = painterResource(id = R.drawable.icon_round),
                            contentDescription = "铃音",
                            modifier = Modifier
                                .size(80.dp)
                                .clip(RoundedCornerShape(18.dp))
                        )
                        Spacer(modifier = Modifier.height(16.dp))
                        Text(
                            text = "铃音",
                            fontSize = 24.sp,
                            fontWeight = FontWeight.Bold,
                            color = Color(0xFF1A1A1A)
                        )
                        Spacer(modifier = Modifier.height(6.dp))
                        Text(
                            text = "版本 ${globalConfig.version}",
                            fontSize = 14.sp,
                            color = Color(0xFF999999)
                        )
                        Spacer(modifier = Modifier.height(24.dp))
                        Text(
                            text = "一个播放器，没什么好说的。",
                            fontSize = 14.sp,
                            color = Color(0xFF999999),
                            textAlign = TextAlign.Center
                        )
                        Spacer(modifier = Modifier.height(32.dp))
                        AsciiCat()
                        Spacer(modifier = Modifier.height(48.dp))
                    }
                }

                5 -> {
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .verticalScroll(rememberScrollState()),
                        horizontalAlignment = Alignment.CenterHorizontally
                    ) {
                        Spacer(modifier = Modifier.height(56.dp))
                        Text(
                            text = "还没想好设置什么",
                            fontSize = 18.sp,
                            fontWeight = FontWeight.Medium,
                            color = Color(0xFF999999)
                        )
                        Spacer(modifier = Modifier.height(24.dp))
                        AsciiCat()
                    }
                }
            }
        }
    }

    if (showResetDialog) {
        AlertDialog(
            onDismissRequest = { showResetDialog = false },
            title = { Text("确认清除") },
            text = { Text("清除后所有数据将被删除，\n应用将自动关闭。") },
            dismissButton = {
                TextButton(onClick = { showResetDialog = false }) {
                    Text("取消")
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    showResetDialog = false
                    onResetApp()
                }) {
                    Text("确认清除", color = Color(0xFFE85C5C))
                }
            }
        )
    }
}

@Composable
private fun SettingMenuCard(label: String, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(64.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(Color.White)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            fontSize = 16.sp,
            color = Color(0xFF1A1A1A),
            modifier = Modifier.weight(1f)
        )
        Text(text = "›", fontSize = 20.sp, color = Color(0xFF999999))
    }
}

@Composable
private fun SettingValueCard(label: String, value: String, onClick: () -> Unit) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .height(64.dp)
            .clip(RoundedCornerShape(16.dp))
            .background(Color.White)
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp),
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(
            text = label,
            fontSize = 16.sp,
            color = Color(0xFF1A1A1A),
            modifier = Modifier.weight(1f)
        )
        Text(text = value, fontSize = 14.sp, color = Color(0xFF999999))
        Spacer(modifier = Modifier.width(8.dp))
        Text(text = "›", fontSize = 20.sp, color = Color(0xFF999999))
    }
}

@Composable
private fun AsciiCat() {
    Column(horizontalAlignment = Alignment.Start) {
        Text("╱|、", fontSize = 14.sp, color = Color(0xFF999999), lineHeight = 18.sp)
        Text("(˚ˎ 。7  ", fontSize = 14.sp, color = Color(0xFF999999), lineHeight = 18.sp)
        Text("  |、˜〵", fontSize = 14.sp, color = Color(0xFF999999), lineHeight = 18.sp)
        Text("  じしˍ,)ノ", fontSize = 14.sp, color = Color(0xFF999999), lineHeight = 18.sp)
    }
}
