package com.example.linmusic.ui.start

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.linmusic.R
import com.example.linmusic.core.GlobalConfig
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private val AccentPink = Color(0xFFF4C6CE)
private val AccentPinkSoft = Color(0x1FF4C6CE)

/**
 * Mirrors HarmonyOS pages/start/start.ets + step_z + step_a + step_x
 */
@Composable
fun StartFlow(
    globalConfig: GlobalConfig,
    onStartReady: () -> Unit,
    onFinish: () -> Unit
) {
    var page by remember { mutableIntStateOf(0) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.White)
    ) {
        when (page) {
            0 -> StepWelcome(onNext = { page = 1 })
            1 -> StepSelectKernel(
                globalConfig = globalConfig,
                onNext = { page = 999 }
            )
            999 -> StepFinish(
                globalConfig = globalConfig,
                onStartReady = onStartReady,
                onFinish = onFinish
            )
        }
    }
}

@Composable
private fun StepWelcome(onNext: () -> Unit) {
    val scope = rememberCoroutineScope()
    var showIcon by remember { mutableStateOf(false) }
    var showButton by remember { mutableStateOf(false) }
    var exiting by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        delay(120)
        showIcon = true
        delay(440)
        showButton = true
    }

    val iconAlpha by animateFloatAsState(if (showIcon) 1f else 0f, tween(560), label = "iconAlpha")
    val iconTy by animateFloatAsState(if (showIcon) 0f else if (exiting) -60f else 60f, tween(560), label = "iconTy")
    val btnAlpha by animateFloatAsState(if (showButton) 1f else 0f, tween(560), label = "btnAlpha")
    val btnTy by animateFloatAsState(if (showButton) 0f else if (exiting) -60f else 60f, tween(560), label = "btnTy")

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.White)
            .padding(horizontal = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceAround
    ) {
        Image(
            painter = painterResource(id = R.drawable.icon_white),
            contentDescription = "铃音",
            modifier = Modifier
                .size(180.dp)
                .alpha(iconAlpha)
                .graphicsLayer { translationY = iconTy }
        )

        Button(
            onClick = {
                if (exiting) return@Button
                exiting = true
                showIcon = false
                showButton = false
                scope.launch {
                    delay(560)
                    onNext()
                }
            },
            shape = RoundedCornerShape(36.dp),
            colors = ButtonDefaults.buttonColors(containerColor = AccentPink, contentColor = Color.White),
            modifier = Modifier
                .width(144.dp)
                .height(72.dp)
                .alpha(btnAlpha)
                .graphicsLayer { translationY = btnTy }
        ) {
            Text(text = "欢迎", fontSize = 20.sp, fontWeight = FontWeight.Medium)
        }
    }
}

@Composable
private fun StepSelectKernel(
    globalConfig: GlobalConfig,
    onNext: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var selected by remember { mutableIntStateOf(-1) } // 0=系统, 1=风铃
    var showTitle by remember { mutableStateOf(false) }
    var showOptions by remember { mutableStateOf(false) }
    var showButton by remember { mutableStateOf(false) }
    var showDsdInfo by remember { mutableStateOf(false) }
    var exiting by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        delay(80)
        showTitle = true
        delay(280)
        showOptions = true
        delay(280)
        showButton = true
    }

    val titleAlpha by animateFloatAsState(if (showTitle) 1f else 0f, tween(500), label = "tA")
    val titleTy by animateFloatAsState(if (showTitle) 0f else if (exiting) -60f else 60f, tween(500), label = "tY")
    val optAlpha by animateFloatAsState(if (showOptions) 1f else 0f, tween(500), label = "oA")
    val optTy by animateFloatAsState(if (showOptions) 0f else if (exiting) -60f else 60f, tween(500), label = "oY")
    val btnAlpha by animateFloatAsState(if (showButton) 1f else 0f, tween(500), label = "bA")
    val btnTy by animateFloatAsState(if (showButton) 0f else if (exiting) -60f else 60f, tween(500), label = "bY")

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.White)
            .padding(start = 32.dp, end = 32.dp, top = 56.dp, bottom = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceAround
    ) {
        Text(
            text = "请选择播放器内核：",
            fontSize = 22.sp,
            fontWeight = FontWeight.Bold,
            color = Color(0xFF333333),
            modifier = Modifier
                .alpha(titleAlpha)
                .graphicsLayer { translationY = titleTy }
        )

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .alpha(optAlpha)
                .graphicsLayer { translationY = optTy },
            horizontalArrangement = Arrangement.Center,
            verticalAlignment = Alignment.Top
        ) {
            KernelOptionCard(
                iconRes = R.drawable.ic_official_player,
                title = "系统",
                description = "官方出品，更稳定",
                selected = selected == 0,
                onClick = { selected = 0 },
                modifier = Modifier.weight(1f)
            )
            Spacer(modifier = Modifier.width(20.dp))
            KernelOptionCard(
                iconRes = R.drawable.ic_lin_player,
                title = "风铃",
                description = "自研内核，支持更多格式，支持dsd播放。",
                selected = selected == 1,
                onClick = { selected = 1 },
                modifier = Modifier.weight(1f)
            )
        }

        // Fixed-height slot for DSD option row
        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(44.dp),
            contentAlignment = Alignment.Center
        ) {
            androidx.compose.animation.AnimatedVisibility(
                visible = selected == 0 && !exiting,
                enter = fadeIn(tween(300)),
                exit = fadeOut(tween(250))
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.Center
                ) {
                    Checkbox(
                        checked = globalConfig.dsdSupport,
                        onCheckedChange = { globalConfig.dsdSupport = it },
                        colors = CheckboxDefaults.colors(
                            checkedColor = AccentPink,
                            checkmarkColor = Color.White
                        )
                    )
                    Text(
                        text = "开启dsd文件转码播放支持。",
                        fontSize = 14.sp,
                        color = Color(0xFF666666)
                    )
                    Spacer(modifier = Modifier.width(6.dp))
                    Box(
                        modifier = Modifier
                            .size(20.dp)
                            .clip(CircleShape)
                            .border(1.dp, Color(0xFF999999), CircleShape)
                            .clickable { showDsdInfo = true },
                        contentAlignment = Alignment.Center
                    ) {
                        Text(text = "?", fontSize = 12.sp, color = Color(0xFF666666))
                    }
                }
            }
        }

        Button(
            onClick = {
                if (selected == -1 || exiting) return@Button
                globalConfig.playerMode = (selected == 1)
                exiting = true
                showTitle = false
                showOptions = false
                showButton = false
                scope.launch {
                    delay(500)
                    onNext()
                }
            },
            shape = RoundedCornerShape(36.dp),
            colors = ButtonDefaults.buttonColors(
                containerColor = if (selected != -1) AccentPink else Color(0xFFEEEEEE),
                contentColor = if (selected != -1) Color.White else Color(0xFF999999)
            ),
            modifier = Modifier
                .width(144.dp)
                .height(72.dp)
                .alpha(btnAlpha)
                .graphicsLayer { translationY = btnTy }
        ) {
            Text(text = "确定", fontSize = 20.sp)
        }
    }

    if (showDsdInfo) {
        AlertDialog(
            onDismissRequest = { showDsdInfo = false },
            title = { Text("DSD 转码说明", fontWeight = FontWeight.Bold, fontSize = 16.sp) },
            text = { Text("将dsd音频转码成高解析wav文件进行播放。", fontSize = 14.sp, color = Color(0xFF666666)) },
            confirmButton = {
                Button(
                    onClick = { showDsdInfo = false },
                    colors = ButtonDefaults.buttonColors(containerColor = AccentPink, contentColor = Color.White),
                    shape = RoundedCornerShape(20.dp)
                ) {
                    Text("我知道了")
                }
            }
        )
    }
}

@Composable
fun KernelOptionCard(
    iconRes: Int,
    title: String,
    description: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier
) {
    val scale by animateFloatAsState(if (selected) 1.06f else 1.0f, tween(300), label = "kScale")

    Column(
        modifier = modifier
            .scale(scale)
            .clip(RoundedCornerShape(12.dp))
            .background(if (selected) AccentPinkSoft else Color.Transparent)
            .border(
                width = if (selected) 1.5.dp else 0.dp,
                color = if (selected) AccentPink else Color.Transparent,
                shape = RoundedCornerShape(12.dp)
            )
            .clickable(onClick = onClick)
            .padding(12.dp),
        horizontalAlignment = Alignment.CenterHorizontally
    ) {
        Box(
            modifier = Modifier
                .size(80.dp)
                .clip(CircleShape)
                .background(Color(0xFFF5F5F5)),
            contentAlignment = Alignment.Center
        ) {
            Image(
                painter = painterResource(id = iconRes),
                contentDescription = title,
                modifier = Modifier.size(48.dp)
            )
        }
        Spacer(modifier = Modifier.height(8.dp))
        Text(
            text = title,
            fontSize = 18.sp,
            fontWeight = FontWeight.Bold,
            color = Color(0xFF333333)
        )
        Spacer(modifier = Modifier.height(4.dp))
        Text(
            text = description,
            fontSize = 12.sp,
            color = Color(0xFF999999),
            textAlign = TextAlign.Center
        )
    }
}

@Composable
private fun StepFinish(
    globalConfig: GlobalConfig,
    onStartReady: () -> Unit,
    onFinish: () -> Unit
) {
    val scope = rememberCoroutineScope()
    var showIcon by remember { mutableStateOf(false) }
    var showButton by remember { mutableStateOf(false) }
    var exiting by remember { mutableStateOf(false) }

    LaunchedEffect(Unit) {
        onStartReady()
        delay(120)
        showIcon = true
        delay(440)
        showButton = true
    }

    val iconAlpha by animateFloatAsState(if (showIcon) 1f else 0f, tween(560), label = "fIconA")
    val iconTy by animateFloatAsState(if (showIcon) 0f else if (exiting) -60f else 60f, tween(560), label = "fIconY")
    val btnAlpha by animateFloatAsState(if (showButton) 1f else 0f, tween(560), label = "fBtnA")
    val btnTy by animateFloatAsState(if (showButton) 0f else if (exiting) -60f else 60f, tween(560), label = "fBtnY")

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(Color.White)
            .padding(horizontal = 32.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.SpaceAround
    ) {
        Image(
            painter = painterResource(id = R.drawable.icon_white),
            contentDescription = "铃音",
            modifier = Modifier
                .size(180.dp)
                .alpha(iconAlpha)
                .graphicsLayer { translationY = iconTy }
        )

        Button(
            onClick = {
                if (exiting) return@Button
                globalConfig.saveData()
                exiting = true
                showIcon = false
                showButton = false
                scope.launch {
                    delay(560)
                    onFinish()
                }
            },
            shape = RoundedCornerShape(36.dp),
            colors = ButtonDefaults.buttonColors(containerColor = AccentPink, contentColor = Color.White),
            modifier = Modifier
                .width(144.dp)
                .height(72.dp)
                .alpha(btnAlpha)
                .graphicsLayer { translationY = btnTy }
        ) {
            Text(text = "开始使用", fontSize = 20.sp, fontWeight = FontWeight.Medium)
        }
    }
}
