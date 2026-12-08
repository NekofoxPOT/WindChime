# 04｜音频内核、DSD 与 DSP 声学管线设计策划书

> **核心主旨**：原版「铃音」在鸿蒙（C++ FFmpeg + OHAudio）与 Android（MediaCodec + 纯 Kotlin DSD + AudioTrack）两端的音频引擎彻底割裂，且在实时线程安全、DSD 转换质量、重采样与 EQ 爆音方面存在严重隐患。本策划书总结原版双内核与 DSP 设计思想，并给出 **全平台统一的 Rust 专业级无锁实时音频引擎（新一代“风铃内核”）** 详细蓝图。

---

## 一、双内核设计哲学的审视与 Rust 时代演进

### 1.1 原版为何采用「系统内核 vs 风铃自研内核」并存？
在原版 v0.8 中，用户可以在引导页和设置页切换两种播放引擎：
- **系统（官方）内核（`playerMode = false`）**：鸿蒙 `AVPlayer` / Android `MediaPlayer`。优势是官方稳定、低功耗；硬伤是不支持 DSD / APE、无法介入 PCM 流实施 10 段 EQ/PEQ，播 DSD 只能落盘转码成巨型 WAV 缓存。
- **风铃（星铃）自研内核（`playerMode = true`）**：开发者为追求**全格式解码、实时直解 DSD 与自定义 10 段 GEQ/PEQ** 而自研的 PCM 流式引擎。受限于当时尚未完全成熟，双内核并存成为极明智的“保守兜底 + 激进发烧”产品策略。

### 1.2 Rust 重构后的内核定位策略
在 Rust 重构下，我们拥有内存安全、零 GC 抖动、跨端一致的原生音视频开发能力，**新一代 Rust「风铃内核」应直接升级为全平台默认主力内核**：
- **核心优势**：一套代码在 Android、HarmonyOS、iOS、macOS、Windows 上实现**100% 一致的解码能力、DSD 音质、重采样精度与 DSP 听感**。
- **可选回退策略（极简主义 vs 兼容兜底）**：
  - 正常场景全部走 Rust 风铃内核（并内置无缝切歌 Gapless 支持、低延迟直通/独占输出）；
  - 仅在高级设置中按需保留「兼容/系统输出后端切换」（例如 Android 上在 `AAudio / Oboe` 与 `OpenSL ES / AudioTrack` 间切换，或在极端老旧机型上提供平台解码器兜底），**不再需要维护两套完全割裂的业务状态机与 DSD 转 WAV 缓存体系**。

---

## 二、新一代 Rust「风铃内核」无锁三段式实时音频架构

### 2.1 原版实时线程的致命教训
- 鸿蒙 C++ `ffmpeg_player.cpp` 在 OHAudio 的实时回调 `on_write_data` 中直接执行文件 I/O（`av_read_frame`）、FFmpeg 解码、堆分配、互斥锁等待甚至阻塞调用 `napi_tsfn_blocking` 等待 JS 线程——这是音频工程的大忌，随时导致爆音（xrun）与死锁。
- Android `ByLinPlayer.kt` 的 `stopWorker` 仅 `join(500ms)` 便强行重置标志位导致线程竞态，且缺乏设备采样率协商与重采样兜底。

### 2.2 Rust 经典三段式无锁实时管线

```mermaid
flowchart LR
    subgraph Control["控制与状态层 (Async / Command Channel)"]
        CMD["PlaybackCommand\nPlay / Pause / Seek / Load / SetEq / SetVolume"]
        EVT["Event Broadcast\nState / Position(200ms) / TrackEnd / Error"]
    end

    subgraph DecodeThread["独立解码与 DSP 线程 (High Priority, 可阻断 I/O)"]
        DEMUX["Demuxer + Decoder\nSymphonia / DSD / APE"]
        DSD["DSD 多级半带 FIR\n实时直解抽取"]
        RESAMP["高质量重采样器\nRubato (Sinc/FFT)"]
        DSP["DSP 声学处理链\nPreamp → 10段 GEQ/PEQ\n→ ReplayGain → Soft Limiter"]
    end

    subgraph LockFree["无锁桥接层 (Zero-Lock)"]
        RB["SPSC Lock-Free RingBuffer\n(rtrb / ringbuf, f32 交织帧, ~200ms 缓冲)"]
        ATOM["Atomic Parameters\nplay_state / played_frames / master_gain"]
    end

    subgraph AudioCallback["实时音频硬件回调线程 (硬实时: 零锁 / 零堆分配 / 零 I/O)"]
        OUT["Read RingBuffer → 微淡入淡出防爆音 → 硬件输出\nAndroid: Oboe(AAudio) | HM: OHAudio\niOS/macOS: CoreAudio | Win: WASAPI"]
    end

    CMD --> DecodeThread
    DEMUX --> DSD --> RESAMP --> DSP --> RB
    RB --> OUT
    ATOM <--> OUT
    DecodeThread --> EVT
```

### 2.3 硬实时安全铁律（架构红线）
1. **音频回调线程（Audio Callback）铁律**：
   - 绝对禁止：`malloc/Box/Vec` 扩容、文件 I/O、`Mutex::lock()`、日志打印、跨 FFI 回调 Dart！
   - 允许操作：仅从 SPSC `RingBuffer` 拷贝 `f32` 样本（欠载时静默填 `0.0` 并递增 `xrun_count` 原子计数），读取原子播放标志做 `5ms` 线性微淡入/淡出（彻底消除暂停/恢复/切歌瞬间的“咔哒”直流阶跃爆音！），递增 `AtomicU64` 已播帧数。
2. **无缝切歌（Gapless）与 Seek 清空机制**：
   - **Seek 时**：控制线程更新 `generation_id` 原子世代号，解码线程立即清空旧解码缓冲、重置重采样器与 IIR 延迟线、执行精准 Seek，并丢弃 RingBuffer 中的旧世代数据，杜绝原版 `perform_seek` 未清空 `pending_data` 导致的残音爆音。
   - **Gapless 预加载**：当当前曲目解码至尾部剩余 `< 3 秒` 时，解码线程自动提前打开队列中下一首曲目（支持相同或不同采样率，经重采样无缝衔接输出），彻底消除古典/Live 专辑曲间停顿。
3. **高解析输出与设备能力协商**：
   - 优先向系统查询硬件原生支持的最高无损采样率（支持 USB DAC / 手机 Hi-Fi 芯片直出 `44.1 / 48 / 88.2 / 96 / 176.4 / 192 kHz`）；
   - **44.1kHz / 48kHz 同族倍频优先原则**（继承原版 `ffmpeg_player.cpp` 的音频发烧理念！）：若源为 `352.8kHz` 而硬件上限为 `192kHz`，优先降采至同族 **`176.4kHz`**（整数倍 2:1）而非 `192kHz`，避免非整数倍重采样引入相位误差；同理 `384kHz` 降采至 **`192kHz`**。

---

## 三、全格式解码矩阵与数值化 Hi-Res 标准

### 3.1 统一音频格式支持表
| 类别 | 目标格式 | Rust 推荐解码方案 | 相比原版的提升 |
| :--- | :--- | :--- | :--- |
| **主流无损 PCM** | `.flac`, `.wav`, `.aiff`, `.alac (.m4a)` | `symphonia`（纯 Rust，极快零拷贝） | 补齐原版缺失的 ALAC 无损与 AIFF 支持 |
| **主流有损** | `.mp3`, `.aac / .m4a`, `.ogg (Vorbis)`, `.opus` | `symphonia`（含 `symphonia-codec-opus` 或 `libopus`） | 补齐鸿蒙原版缺失的 `.opus` 支持 |
| **冷门无损 / 怀旧** | `.ape` (Monkey's Audio), `.wv` (WavPack), `.amr`, `.wma` | 按需集成轻量 C 静态库（如 `mac` / `wavpack` 或裁剪版仅音频 `ffmpeg` feature flag） | 彻底解决 Android 版无法播 `.ape` 的痛点 |
| **DSD 高解析** | `.dsf`, `.dff` (DSDIFF), `.dst` (压缩 DSD) | 纯 Rust 自研 DSF/DFF 容器解析 + 多级 FIR 抽取器；`.dst` 可选对接轻量 `dstdec` 解压模块 | 真正落实白名单承诺，**双端统一零 WAV 缓存直解** |

### 3.2 严谨的数值化 Hi-Res 判定规范（取代脆弱字符串白名单）
原版依赖 `meta[0][4] in ['48khz', ...]` 字符串匹配极易误判（如 `48.0khz` 失败、漏掉 ALAC 与 `44.1kHz/24bit`）。重构后全部在 Rust 中基于强类型整数判定：

```rust
pub enum AudioQualityTier {
    Lossy,      // 有损编码 (MP3/AAC/OGG/OPUS/AMR/WMA)
    CdLossless, // 无损 PCM: 44.1kHz/16bit 或 48kHz/16bit (SQ)
    HiRes,      // 无损 PCM 且满足: (bit_depth >= 24 && sample_rate >= 44_100) || sample_rate > 48_000
    Dsd,        // 1-bit DSD (DSD64 / DSD128 / DSD256 / DSD512), 同时标记 is_hires = true
}
```
> 说明：默认将 `is_lossless && ((bit_depth >= 24 && sample_rate >= 44_100) || sample_rate > 48_000)` 判定为 Hi-Res（也可在高级设置提供“严格 JAS 标准 ≥48kHz/24bit”切换），同时保留原版「DSD 天然归属 Hi-Res」原则。

---

## 四、DSD 实时流式直解引擎设计（彻底告别 677MB WAV 缓存）

### 4.1 原版两种 DSD 路径的深度复盘
1. **鸿蒙 `dsd_to_wav.cpp`**：一首 4 分钟 DSD64 转为 352.8kHz/32-bit WAV 占用 **~677MB** 磁盘且永不清理；更致命的是 DSD128 降采时做**无低通滤波的最近邻抽点**，把 DSD 噪声整形堆在超声段的巨量量化噪声直接混叠回人耳听域。
2. **Android `DsdDecoder.kt`**：第一级 8:1 采用简单盒式均值（Sinc 滚降明显、高频衰减），后接 8 阶 Butterworth IIR（非线性相位），末级硬乘 `1.6f` 增益并硬削波，循环内还频繁分配数组造成 GC 卡顿。

### 4.2 新一代 Rust 专业级 DSD→PCM 实时流水线
在纯 Rust（SIMD / `wide` 向量化加速）中实现**发烧级线性相位多级 FIR 抽取解调**：

1. **正确处理位序（LSB vs MSB）与声道布局**：
   - `.dsf`：解析 `DSD ` / `fmt ` / `data` chunk，严格区分 `bits_per_sample`（`1 = LSB-first`, `8 = MSB-first`）与 `block_size_per_channel` 块交织，支持跳过尾部 ID3v2 标签防爆音；
   - `.dff`：解析大端 `FRM8` / `PROP` / `SND ` / `FS  ` / `CHNL` / `DSD `（字节交织 MSB-first）及 `DST ` 压缩帧头。
2. **第一级 8:1 查表多相 FIR 抽取（DSD64 2.8224MHz → 352.8kHz）**：
   - 将 64-tap 或 128-tap **线性相位低通 FIR 滤波器**按每字节 8-bit 预计算为多个 `256 × f32` 查找表（每 8 bit 只需 1 次查表 + 累加，彻底取代失真的盒式平均，同时速度极快，单核手机 CPU 占用 `< 3%`！）。
   - 精准截断 50kHz 以上的 DSD 噪声整形峰，保真保留 0–22kHz 极平坦频响与线性相位！
3. **第二级半带 FIR（Half-Band FIR）级联抽取**：
   - 视硬件支持上限做干净的 2 的幂次抽取：`352.8kHz → 176.4kHz → 88.2kHz`（DSD128 从 `705.6kHz` 多一级 2:1）；每级半带 FIR 奇数项系数几乎全零，计算量减半且阻带衰减 `> 120dB`。
4. **科学电平增益补偿（遵循 SACD Scarlet Book 标准）**：
   - SACD 规范规定 0 dB SACD = 50% 调制深度（-6 dB 相对全摆幅），因此专业 DSD 解调器统一提供 **可配置 `+0 dB ~ +6 dB` 增益（默认 `+6.0 dB` 并受 Soft Limiter 保护）**，替代原版拍脑袋的 `1.6f` 硬削波。
5. **全流程零磁盘临时文件**：Seek 直接按字节公式对齐块边界并刷新 FIR 历史滑窗，实现毫秒级 DSD 拖拽定位与 **0 MB 磁盘缓存膨胀**！

---

## 五、专业级 10 段 GEQ / PEQ 声学处理链（补完原版半成品）

原版在鸿蒙 C++ 与 Android Kotlin 都手写了 RBJ Biquad 10 段均衡器，但存在**未接通前端 UI、调参重置历史造成持续爆音、缺 Preamp/Limiter 易削波、缺预设管理**四大短板。重构版将其打造成完整的发烧级 DSP 管线：

```text
PCM f32 → [1. Preamp 预增益 (-12~+12dB) / Auto-Headroom]
        → [2. 10-Band GEQ / PEQ 级联 Biquad (Direct Form II Transposed, f64 内部精度)]
        → [3. ReplayGain (可选 Track/Album 模式)]
        → [4. Soft Clipper / Lookahead Limiter (tanh 软限幅防 >0dBFS 失真)]
        → Output f32
```

### 核心升级要点
1. **继承并完善滤波器能力**：
   - 保留 10 段 GEQ 经典频点：`31, 62, 125, 250, 500, 1k, 2k, 4k, 8k, 16k Hz`（`Q = 1.414`，`±12 dB`）；
   - PEQ 模式在原版 4 种类型（`Peaking`, `HighPass`, `LowShelf`, `Notch`）基础上**补全 `HighShelf` 与 `LowPass`**（6 种完整 RBJ 滤波器），全频点做奈奎斯特安全保护（`freq <= sr * 0.45`）；
   - **Direct Form II Transposed + `f64` 双精度状态变量**：消除低频段（31Hz/62Hz）高 Q 值在 `f32` 下极易出现的量化噪声与自激不稳定！
2. **系数平滑插值（彻底消灭调参爆音）**：
   - 原版每次修改 EQ 都 `reset_biquad()` 清零状态，导致拖动滑块“噼啪”作响；
   - 重构版采用**逐采样系数线性/指数平滑（10ms 过渡窗）**，用户实时拖动任意频段或切换预设时听感如丝绸般顺滑，零爆音！
3. **Preamp + 自动防削波 + 预设系统**：
   - 内置**自动余量补偿（Auto-Preamp）**选项（自动按正增益峰值回退 Preamp）+ 末尾 `Soft Limiter`；
   - 预置经典预设（`平直 Flat`、`温润人声`、`低频增强`、`ACG / 燃曲`、`古典大厅`、`清澈器乐`）+ 支持用户无限自定义方案及 **AutoEQ `.txt` 参数导入**（发烧友刚需！），并完整接入 Flutter 液态玻璃 EQ 曲线可视化交互界面。

---

## 六、播控调度、失败熔断、睡眠定时与系统媒体会话规范

### 6.1 播控核心逻辑（传承 + 精准修复）
1. **4 种播放模式升级**：
   - `0: SingleLoop`（单曲循环，自然播完重播；手动上/下一首仍切歌）
   - `1: ListLoop`（列表循环，末曲自然回绕并弹 `回到开头啦！_(:3 ⌒ﾞ)_`，首曲点上一首回绕弹 `重新回到末尾啦！(ゝ∀･)`）
   - `2: ListStop`（顺序播完停止，末曲停止并弹 `最后一首播放完了哦！ξ( ✿＞◡❛)`）
   - `3: Shuffle`（**升级为真 Fisher-Yates 洗牌队列**：固定当前播放曲为第 0 位，对剩余曲目生成确定性洗牌序，**真正支持随机模式下点“上一首”回到刚才听过的歌**，且一轮内绝不重复！）
2. **连续 3 次失败熔断保护（完整继承）**：
   - 任何单曲打开/解码失败递增 `consecutive_failures`；**只要有一曲成功出声立即归零**（修复鸿蒙版漏清零 Bug）；
   - `< 3` 次：推送友好提示 `歌曲加载失败了 (੭ ᐕ)੭？ 1s后切换下一首.`，1 秒后自动跳过；
   - `>= 3` 次：归零计数、停止播放并推送 `怎么失败这么多次 ΩДΩ 罢工了！` 防止死循环烧干电量。
3. **睡眠定时器双模式（完整继承 + 根治 1ms 轮询）**：
   - Rust 侧使用单一 `tokio::time::interval(Duration::from_secs(1))`（或精准 `sleep_until`），**仅在定时开启时运行**，零空转能耗；
   - 完整保留 `stop_after_current_track`（原 `timedMode`）：`false` 到点即停，`true` 等当前曲目播完拦截切歌，并推送 `计时器暂停了音乐 ╮(′～‵〞)╭`。

### 6.2 音频焦点、后台保活与低功耗媒体会话
- **多端统一系统媒体集成**：Flutter 层使用成熟抽象（如 `audio_service` 或自定义薄原生插件）对接 Android `Media3 MediaSessionService`、HarmonyOS `AVSession`、iOS `MPNowPlayingInfoCenter`、Windows `SMTC`、macOS `NowPlaying`。
- **根治 Android 通知栏刷屏 Bug**：原版 `PlaybackService.kt` 每 250ms 刷新一次完整通知与大图；重构版遵循系统规范——**仅在切歌、播放/暂停状态变更或用户主动 Seek 时更新一次媒体会话状态与通知**，进度条由系统依据 `(position, playbackSpeed, updateTime)` 自行推算，功耗骤降且无系统限流！
- **完整音频焦点响应**：来电/导航等瞬时打断支持暂停与恢复，短提示音支持平滑压低音量（Ducking 至 `0.3` 并 `200ms` 淡回 `1.0`），蓝牙/有线耳机拔出（`ACTION_AUDIO_BECOMING_NOISY`）自动暂停保护听力。
