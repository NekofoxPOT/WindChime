# 07｜Rust + Flutter 重构总体架构、FFI 协议与实施路线图

> **核心主旨**：将前 6 篇策划书的产品灵魂、液态玻璃美学、手势物理学、无锁音频引擎与 SQLite 媒体库，收敛为一套清晰、解耦、高内聚、可渐进交付的 **Rust + Flutter 全原生跨平台工程落地方案**。

---

## 一、总体分层架构蓝图

彻底告别旧版「原生宿主 + WebView + 3 iframe + 字符串拼 JS」的割裂架构，升级为 **「Flutter 全原生表达层 + `flutter_rust_bridge` v2 强类型零拷贝桥接 + Rust 核心工作空间」**：

```mermaid
flowchart TB
    subgraph Flutter["Flutter 原生应用层 (Dart / Impeller GPU)"]
        direction TB
        UI["多态皮肤与交互层 (Presentation)\nGlass UI (默认) | Simple | Agile | Fluid\nCustomPainter 内发光 · GLSL 折射水珠 · 物理弹簧手势"]
        STATE["状态管理层 (Riverpod)\nPlayerNotifier · QueueNotifier · LibraryNotifier · GlassThemeNotifier"]
        MEDIA["平台薄集成插件 (Platform Glue)\nMedia3 / AVSession / NowPlaying / SMTC\n硬件音量监听 · 触觉反馈 · 文件选择器"]
    end

    subgraph Bridge["FFI 强类型契约层 (flutter_rust_bridge v2)"]
        CMD_API["异步 Command API (Future<T>)\n播控 · 扫库 · 分页查询 · EQ · 歌单"]
        EVT_STREAM["实时响应式事件流 (StreamSink)\nPlaybackEvent · LibraryEvent · ScanProgress"]
        IMG_BUS["零拷贝封面通道\n磁盘分级缩略图路径 / Uint8List 字节流"]
    end

    subgraph Rust["Rust 核心引擎工作空间 (Cargo Workspace)"]
        CORE["lin_core\n应用门面 · 状态机 · 3次熔断 · 睡眠定时 · 洗牌队列"]
        AUDIO["lin_audio\n解码线程 · Symphonia · DSD FIR 直解 · SPSC RingBuffer · Oboe/OHAudio/CoreAudio/WASAPI"]
        DSP["lin_dsp\nPreamp · 10段 GEQ/PEQ (f64+系数平滑) · Rubato 重采样 · Soft Limiter"]
        LIB["lin_library\nSQLite (WAL) · 多目录增量扫描 · .m3u · 多值歌手 · 自然拼音 sort_key"]
        META["lin_metadata\nLofty 标签 · DSF ID3v2 · 内容指纹 BLAKE3 · LRC 歌词解析"]
        VIS["lin_visual\n封面缩放缓存 · BT.601 亮度 · 4-bit 主色 · 三分色 · 离屏快速模糊"]
    end

    UI <--> STATE
    STATE <--> MEDIA
    STATE <--> CMD_API
    EVT_STREAM --> STATE
    IMG_BUS --> UI

    CMD_API --> CORE
    CORE --> EVT_STREAM
    CORE --> AUDIO
    AUDIO --> DSP
    CORE --> LIB
    LIB --> META
    LIB --> VIS
    VIS --> IMG_BUS
```

---

## 二、工程目录拓扑设计

### 2.1 Rust Workspace（`rust/`）— 7 大职责单一 Crate
采用 Cargo Workspace 解耦编译与测试，核心音频与算法 Crate 做到**100% 纯 Rust 可在桌面端独立跑单测与基准测试**：

```text
rust/
├── Cargo.toml                     # Workspace 配置 (release: lto="thin", opt-level=3)
└── crates/
    ├── lin_dsp/                   # 纯算法零 I/O: Biquad 10段 GEQ/PEQ(f64+平滑), DSD 多级 FIR 抽取, Rubato 封装, Soft Limiter
    ├── lin_audio/                 # 解码器适配 (Symphonia/DSD/APE), SPSC RingBuffer, 无锁音频引擎, 跨端音频输出后端
    ├── lin_metadata/              # Lofty 元数据, DSF/DFF 头与内嵌封面, BLAKE3 局部内容指纹, LRC 歌词解析
    ├── lin_visual/                # 封面分级缩略图生成, BT.601 亮度, 4-bit 主色/三分主色, 快速离屏高斯模糊
    ├── lin_library/               # SQLite(WAL) 迁移与 DAO, 多目录并行扫描, .m3u 解析, 多值艺术家拆分, 真自然+拼音 sort_key
    ├── lin_core/                  # 业务编排总控: PlaybackController, Queue/Fisher-Yates Shuffle, 3次熔断, 睡眠定时, 持久化
    └── lin_bridge/                # 极薄 flutter_rust_bridge v2 导出层: DTO 定义, Command 接口与 StreamSink 注册
```

### 2.2 Flutter 应用层（`lib/`）— Feature-First 清晰分层

```text
lib/
├── main.dart                      # 启动入口、FRB 初始化、全局 ProviderScope
├── app/
│   ├── theme/
│   │   ├── lin_glass_theme.dart   # ThemeExtension: 樱花粉/亮暗前景色/模糊度/二级毛玻璃策略
│   │   ├── lin_motion.dart        # 统一 SpringDescription 与 4 套标准缓动曲线
│   │   └── lin_copywriting.dart   # 「铃音」猫狐人格化文案、颜文字与 ASCII 小猫词典
│   ├── widgets/
│   │   ├── lin_glass_container.dart   # 通用胶囊内发光 CustomPainter (1px 冰白 + 3层内发光 + 自适应模糊)
│   │   ├── lin_liquid_lens.dart       # GLSL FragmentShader 液态玻璃放大镜水珠 (含降级 9 层阴影)
│   │   ├── lin_feather_mask.dart      # 30px / 25px / 8px 边缘渐隐 ShaderMask 封装
│   │   ├── lin_capsule_slider.dart    # 对称无畸变胶囊进度/模糊/音量滑块 CustomPainter
│   │   └── lin_toast.dart             # 液态玻璃颜文字轻提示胶囊
│   └── shell/
│       ├── main_shell_page.dart       # 4 屏 PageView 容器 + 全局模糊封面交叉淡入底座 + 返回手势栈
│       └── floating_taskbar.dart      # 单/双/隐藏三态悬浮底座 + 导航扫掠 + Mini 栏三合一复合手势
├── features/
│   ├── onboarding/                # 4 步首次启动引导 (欢迎 / 权限目录 / 交互式手势体验卡 / 预热启程)
│   ├── player/                    # Page 1: 黑胶旋转与回正变方 / 播控 / 音量物理键双向同步 / 3D 睡眠滚轮 / 歌词切换
│   ├── queue/                     # Page 0: 虚拟化播放队列 / 单手柄 8px 方向分流 (左滑 65px 删 + FLIP 排序)
│   ├── library/                   # Page 2: 11 维自由定制分类栏 / 泛型列表 / 文件夹面包屑 / 三态形变菜单 / 歌曲详情弹窗
│   ├── settings/                  # Page 3: 三页横滑 / 无柄模糊调节 / HSV+封面推荐色拾色器 / 音频与内核 / 关于彩蛋
│   └── equalizer/                 # 新增闭环: 10 段 GEQ/PEQ 液态曲线编辑 / Preamp / 预设 / AutoEQ 导入
└── bridge/                        # flutter_rust_bridge 自动生成的强类型 Dart API 与 Rust 模型
```

---

## 三、强类型 Rust ↔ Flutter 契约设计（全面取代 `window.ark` 与 `712~1012`）

### 3.1 响应式事件流（Rust → Flutter，按变化粒度拆分，杜绝无谓重绘）

| Stream 名称 | 替代原通道 | 推送频率与内容 | 性能保障 |
| :--- | :---: | :--- | :--- |
| `playbackStateStream` | `716`, `717`, `718` | `PlaybackStatus`（Playing/Paused/Buffering/Ended）、`PlayMode`、`isFavorite` | 仅状态跃迁时触发 |
| `nowPlayingStream` | `712`, `715` | `TrackDetail`（全量强类型元数据 + 封面哈希/路径 + `avgLight` + `dominantColors[3]` + 歌词标记）+ `queueIndex` + `generationId` | 携带 `generationId` 彻底杜绝快速切歌亮暗配色乱序 |
| `positionStream` | `713` | `positionMs`, `durationMs` | 仅播放态每 **200ms** 推送（暂停零推送），拖动进度条时 UI 局部锁定不抖动 |
| `queueStream` | `714` | `QueueDelta`（全量快照或精准增量事件：`Reordered(from, to)` / `Removed(idx)`） | **告别 `_skip_next_render=2` 黑魔法**，精准驱动局部动画不闪屏 |
| `sleepTimerStream` | `719` | `remainingSec`, `stopAfterCurrent` | 仅定时激活时 1Hz 推送 |
| `libraryEventStream` | `812` | `ScanProgress(done, total, currentFile)` / `LibraryUpdated(changedScopes)` | 实时可视化扫库进度，按需局部刷新 |
| `toastStream` | `SystemFunction.notice` | `LinToastCode`（结构化事件码：如 `CircuitBreaker`, `WrapToStart`, `SleepPaused`） | 由 Flutter `lin_copywriting.dart` 映射为可爱猫狐颜文字或国际化文案 |

### 3.2 零拷贝封面图像管线（彻底消灭 Base64 字符串）
1. Rust `lin_visual` 在曲库扫描提取封面时，按 `cover_hash` 去重落盘两档静态文件：
   - 列表缩略图：`{cacheDir}/covers/thumb/{hash}.webp`（`128×128`，单张仅 ~4KB）；
   - 播放高清图：`{cacheDir}/covers/medium/{hash}.webp`（`720×720`，单张 ~35KB）。
2. Flutter 列表与播放页直接通过 `FileImage`（或带 `ResizeImage` 的内存 LRU 缓存）加载本地文件，**完全绕过 FFI 序列化与 Dart 字符串堆拷贝**，滚动时离屏任务自动取消，千首列表封面瞬间铺满且零 GC 抖动！

---

## 四、性能、稳定性与体验验收红线

重构完成的每一个里程碑均须通过以下可量化验收指标：

| 指标维度 | 验收红线目标 | 对比原版痛点 |
| :--- | :--- | :--- |
| **冷启动至首帧可交互** | `< 350ms`（万首 SQLite 曲库不阻塞首屏） | 原版启动全盘校验 JSON + 外部重扫 + WebView/3 iframe 握手常需 1.5–3s |
| **大曲库列表滚动帧率** | **5,000+ 曲目列表稳定 60/120fps**，掉帧率 `< 0.5%` | 原版 3,000 首因滚容器 Bug 直接卡死 |
| **音频实时稳定性** | 后台息屏连续播放 2 小时无损/DSD **0 xrun 爆音、0 异常中断** | 根治鸿蒙回调内 I/O 爆音与 Android 250ms 通知刷屏 |
| **DSD 播放响应与占用** | DSD64/128 点击开播 `< 150ms`、拖拽 Seek `< 120ms`、**额外磁盘占用 `0 MB`** | 告别鸿蒙每首 ~677MB WAV 转码与漫长等待 |
| **切歌与主题切换流畅度** | 切歌封面模糊底图 + 亮暗前景色 + 状态栏反色 **300–600ms 丝滑过渡无闪烁** | 告别全站 DOM 遍历改色卡顿与旧歌亮度反写乱序 |
| **音频功耗与内存** | 息屏播放 FLAC 内存 `< 120MB`，后台零空转定时器 | 根治 1ms 忙轮询与全尺寸封面 OOM |

---

## 五、分阶段实施路线图（M0 → M4）

建议采取**「先立内核契约，再精雕液态玻璃灵魂，最后补全发烧生态」**的五阶段迭代节奏：

```mermaid
flowchart LR
    M0["M0: 工程脚手架与契约\n1~2 周"] --> M1["M1: Rust 音频+曲库 MVP\n3~4 周"]
    M1 --> M2["M2: Flutter 液态玻璃四屏复刻\n3~4 周"]
    M2 --> M3["M3: 物理手势、Shader 与触感精雕\n2~3 周"]
    M3 --> M4["M4: 发烧生态补完与多端发布\n3~4 周"]
```

### Phase M0｜工程脚手架与契约锁定
- 初始化 Flutter 工程 + Rust Cargo Workspace（7 Crate）+ `flutter_rust_bridge` v2 自动化代码生成管线；
- 配置 Android（NDK + Oboe/AAudio）、HarmonyOS（如同期规划）、Windows/macOS 桌面调试目标（桌面调试 Rust 核心与 Flutter UI 效率提升 5 倍！）；
- 定义全部 FFI DTO、Event Stream 与 SQLite 初始 Schema v1。

### Phase M1｜Rust 音频与媒体库内核 MVP（纯 Rust 单元测试验收）
- 完成 `lin_metadata`（`lofty` + DSF/DFF 解析 + BLAKE3 内容指纹）、`lin_visual`（缩略图 + BT.601 亮度 + 三分主色）、`lin_library`（SQLite WAL + 多目录并行扫描 + `.m3u` + 多值歌手 + 真自然拼音 `sort_key`）；
- 完成 `lin_dsp`（10 段 f64 平滑 GEQ/PEQ + DSD 多级 FIR 抽取 + `rubato` 重采样 + Soft Limiter）与 `lin_audio`（无锁 SPSC 实时播放引擎 + Gapless）；
- 完成 `lin_core`（播控状态机、Fisher-Yates 洗牌队列、3 次熔断、双模式睡眠定时）并通过完备的 `cargo test` 基准测试。

### Phase M2｜Flutter「液态玻璃」四屏主体 1:1 复刻
- 构建 `LinGlassTheme`（封面亮度自适应、`blur <= 10` 二级自适应毛玻璃、樱花粉默认色）与 `LinGlassContainer` 内发光原子组件；
- 实现四屏 `PageView` + 单/双/隐藏三态悬浮 `FloatingTaskbar`；
- 完成 Page 1 主播放页（黑胶圆方变形与 360° 平滑回正、对称胶囊进度条、2.5% 修正播放/暂停、播放模式飞入飞出、点赞 1.2x 弹跳、音量胶囊 + 实体音量键双向同步、3D 透视循环睡眠滚轮）；
- 完成 Page 0 虚拟化队列、Page 2 11 维泛型曲库（含 HR/DSD、文件夹面包屑、外部导入、歌曲详情玻璃卡）、Page 3 三页设置滑轨（含模糊滑块、HSV+封面推荐色拾色器、二次确认弹窗与关于彩蛋）；
- 接通平台后台服务与系统媒体会话（Media3 / AVSession）。

### Phase M3｜交互手感、GLSL 液态折射与细节打磨
- 深度调校全部核心复合手势：导航条单指扫掠 + 100ms 水珠放大 + 跨 Tab 触感；Mini 栏三合一（轻点 / 传送带切歌 / 500ms 原地全屏精调）；队列单手柄 8px 方向分流（左滑 65px 双向触感坍缩删除 + FLIP 排序）；右上角三态原位形变菜单；
- 上线 Flutter **Impeller GLSL `FragmentShader` 真光学凸透镜液态水珠**（中低端机自动平滑降级至 9 层阴影）；
- 接入全新 4 步引导流（含可试滑的真机互动手势教学卡）与全套猫狐颜文字 Toast 体系；
- 执行 5,000+ 首大曲库压力测试与长时间后台息屏音频稳定度压测。

### Phase M4｜发烧生态补完与多端/多态 UI 演进
- 上线 **10 段 GEQ / PEQ 液态玻璃可视化曲线调音台**（含 Preamp、预设、AutoEQ 导入）；
- 上线 **LRC / 双语 / 逐字沉浸玻璃歌词视图**（点击主播放页黑胶无缝切换）；
- 补齐**横屏 / 折叠屏 / 平板 / Windows & macOS 桌面双栏自适应布局**；
- 按需拓展 `ui_mode = 1/2/3`（极简 / 灵动 / 流态）多态主题皮肤，真正兑现原版「铃音」的终极愿景。
