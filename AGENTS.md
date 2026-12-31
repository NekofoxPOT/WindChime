---
description: WindChime（铃音）Rust + 纯原生 Flutter 重构项目持久记忆点、核心约束与当前工作内容。
---

# AGENTS.md — WindChime（铃音）项目记忆点与工作台

> **最后更新**：2026-12-31（**已落地灵动 UI 独立物理弹簧列表引擎 `AgileSpringPhysicsList`（队列与文件管理全覆盖、流体双点手柄排序/掀盖垃圾桶左滑删除、当前曲主题边框）、全主题按 `theme_id` 隔离的满载触感开关 `WindChimeHapticTuner`、灵动播放页进度拖动与点击自动展开开关、零抽搐切歌跑马灯、歌词模式展开封面/进度环/底栏统一弹性起落，以及 0.25× 预烘焙虚化底图 + 叶子 `RepaintBoundary` 零 `saveLayer` 60 FPS 渲染优化；Flutter **83/83** 全绿、架构守卫与 Redmi K20 Pro SurfaceFlinger 60.3 FPS 真机验证全通过**）
> **冲突裁决规则**：一切设计规格冲突以 [`doc/08_Rust与Flutter重构实施规划书.md`](doc/08_Rust与Flutter重构实施规划书.md) §9 决策日志（D1–D10、D20–D21）及下方新增拍板决策（D9 修订、D11–D21）为准；视觉、布局与动效细节以 `[Archive] LinMusic/Build_with_Android/app/build/intermediates/assets/debug/mergeDebugAssets/ui/web_ui/glass_ui/` 实码为 1:1 基准。

---

## 一、项目记忆点（核心身份与「留魂换骨」原则）

- **官方命名与双语显示铁律**：中文界面严格显示 **`铃音`**，英文界面严格显示 **`WindChime`**（**弃用旧英文名 `LinMusic`**，且 UI 标题不混写；仅在指向历史归档目录 `[Archive] LinMusic/` 或旧版数据迁移路径时保留历史引用）。
- **产品本质**：「铃音（WindChime）」是一台为本地无损/DSD 发烧友与手感控打造的、具有猫狐人文温度的**液态玻璃随身音乐机**（零云端、零广告、零推荐流）。
- **重构目标**：用 **Rust 核心引擎 + 100% 纯原生 Flutter UI** 替代旧版「HarmonyOS/Android 宿主 + HTML/WebView + 3 iframe + 9 个冗余 JSON + 双端割裂音频管线」，实现**留魂换骨**（**严禁把旧版 HTML/CSS/JS 套壳进 WebView**）。
- **四条不可动摇的成功定义**：
  1. **能替代**：连续 14 天只用新版听歌，0 次因功能缺失回退旧版。
  2. **能迁移**：旧版收藏 / 队列 / 播放进度 / 主题色 100% 迁移，零丢失。
  3. **能保真**：四屏空间 + 三态底座 + 果冻弹性曲线 + 黑胶 360° 回正变方 + 全屏模糊封面，视觉与手感并排录屏比对通过。
  4. **不倒退**：旧版能播的格式（含 DSF/DFF）新版都能播，后台播放与媒体会话稳定不刷屏。

### 关键文档与参考实现地图

| 路径 | 角色 |
| :--- | :--- |
| `doc/01_产品定位与人文灵魂策划书.md` | 产品基因、樱花粉 `#F4C6CE`、13 条猫狐颜文字文案、四行 ASCII 小猫、关于页彩蛋 |
| `doc/02_液态玻璃UI美学与动效设计规范.md` | 光学 Design Tokens、4 种玻璃材质、`blur<=10` 二级毛玻璃、4 套缓动曲线、黑胶回正与双倍胶囊进度条 |
| `doc/03_空间交互与核心手势体验策划书.md` | 四屏拓扑、三态 Taskbar（50/105/hidden）、手势状态机与精确阈值、返回分层消费栈 |
| `doc/04_音频内核、DSD与DSP引擎设计策划书.md` | Rust 无锁三段式音频管线、多级 FIR 实时直解 DSD、f64 系数平滑 10 段 EQ、3 次失败熔断、睡眠定时 |
| `doc/05_媒体库索引、元数据与原生算法策划书.md` | SQLite WAL Schema、BLAKE3 复合内容指纹、封面 BT.601 亮度与三分主色、真自然+拼音 `sort_key` |
| `doc/06_历史代码审阅与架构债务清单.md` | 双端差异与 P0/P1/P2 源码级 Bug 红线档案（严禁移植历史缺陷） |
| `doc/07_Rust与Flutter重构总体架构与实施路线图.md` | 7 Crate Workspace、Flutter Feature-First 分层、7 条响应式事件流、零拷贝封面管线 |
| `doc/08_Rust与Flutter重构实施规划书.md` | **最高优先级执行总纲**：交付面、范围表、G0–G6 能力门禁、迁移对账、风险 R1–R12、决策 D1–D10 |
| `doc/09_FFI契约与事件流规范.md` | FRB v2 正式 FFI 契约、DTO、错误码与 7 条响应式事件流规范 |
| `doc/10_v0.8.3功能演进与多主题底座工程规划书.md` | **v0.8.3 当前执行蓝图**：D14–D19、四形态多主题 UI 底座、9 项功能增强、设置页 5 大板块重组、Schema v2、`.nwce` 规范与 W31–W39 路线图 |
| `[Archive] LinMusic/` | 已归档的旧版双端参考实现源码快照：HarmonyOS NEXT v0.8 原版（`AppScope/`、`entry/`、`hvigor/`）+ Android 移植版（`Build_with_Android/`，含 `ArkWebBridge.kt` 44 个 `@JavascriptInterface`、`glass_ui` 资产与常量基线）；预编译 `.so`/`.so.*` 与构建产物由 `.gitignore` 排除 |
| `reference/README.md` + `scripts/fetch-reference.ps1` | HarmonyOS v0.8 上游独立仓库指针（sha1 仓库，不嵌子模块；如需完整 git 历史可按需拉取到被忽略的 `reference/LinMusic/`） |

---

## 二、已锁定决策（D1–D10）与六条工程红线

### 核心决策速查
- **D1 / D10（平台定位）**：**Android 是 v1 唯一交付平台**；**Windows 仅作开发靶场**（领域 Crate 必须保持跨平台可编译/可跑 `cargo test`，视觉签署必须在 Android 真机）；本期不做 iOS/macOS/Linux/HarmonyOS。
- **D2（单一形态 → 已由 D14 修订）**：v1 仅交付 `fluid_ui`（液态玻璃）；v0.8.3 起按 **D14** 搭好多主题扩展底座。
- **D3（单一主力内核）**：删除用户可见「双内核」引导选择题，Rust 风铃内核唯一主力，仅在高级设置保留输出后端回退；**新概念计数 = 0**。
- **D4 / D5（发烧后置项）**：EQ 引擎先内建在 DSP 链（默认 Flat），EQ 界面与基础 LRC 歌词后置至 R3；AutoEQ / 逐字歌词 / DST 不进 v1。
- **D6（最小迁移面）**：只迁移 4 份不可再生数据（`like.json`、`play_list.json`、`audio_player.json`、`config.json` + `web_ui` 偏好），不迁 8 个扫描缓存 JSON（靠 rescan 重建）。
- **D7（最小搜索进 v1）**：补齐旧版缺失的搜索（标题/歌手/专辑单字段 SQL `LIKE`）。
- **D8 / D9（Android 现实约束与目录模型修订）**：
  - D8：不承诺 bit-perfect，改为上报设备真实输出采样率。
  - **D9（2026-12-08 用户拍板修订）**：解除原 HarmonyOS 平台限制导致的「锁定 `Download/铃音`」约束，**v1 直接支持用户自由添加/管理多个本地音乐文件夹**（SQLite Schema v1 内建 `library_roots` 表；`Download/铃音` 仅作可选快捷/迁移兼容源，同时保留外部单曲导入沙盒）；Android 侧需确保 `.dsf/.dff/.m3u/cover.jpg` 等非 MediaStore 默认索引文件可直读。
- **D11（2026-12-08 用户拍板：包名、目标 API 与 Android 7 分支预留）**：
  - Android `applicationId` 定为 **`com.nekofox.windchime`**，工程/桥接包名去 `_tmp`（`windchime` / `rust_lib_windchime`），应用显示名保持 `铃音`。
  - Android 主干目标平台为 **Android 12（API 31）**；同时架构必须为**未来最低 Android 7（API 24）兼容分支**预留退路：音频 Crate 以 `AudioSink` trait 抽象音频输出（不将仅 API 27+ 可用的 AAudio 硬耦合进领域层，预留 OpenSL ES / `AudioTrack` 回退），Android 权限与存储适配按 `SDK_INT` 分支隔离。
  - Flutter 统一使用 **`stable`** 通道（不依赖 `master` 特性）。
- **D12（2026-12-08 用户拍板：统一命名、纯原生 Flutter 前端与 64 位 Android）**：
  - **正式命名**：中文名 **`铃音`**，英文名 **`WindChime`**；**彻底弃用 `LinMusic`**（仅历史归档目录 `[Archive] LinMusic/` 及迁移旧数据说明保留历史名）。
  - **100% 纯原生 Flutter 前端（严禁 WebView / HTML 套壳）**：旧版前端为 HTML/CSS/JS（`glass_ui`），本次重构**必须彻底用 Flutter 原生 Widget + CustomPainter + Shader + ThemeExtension + Riverpod 重写前端**，严禁通过 WebView 将旧版 HTML 套壳到 Flutter 中；旧版 `glass_ui` 仅作视觉、光学参数与交互手势的对照基线。
  - **放弃 32 位 `armv7`**：Android 仅面向 64 位（`arm64-v8a`，开发辅助可留 `x86_64`），不再维护过时的 `armv7-linux-androideabi` 工具链与产物。
- **D13（2026-12-09 用户真机对比拍板：1:1 `glass_ui` 还原、去鸿蒙残留与视觉/交互定案）**：
  - **原版素材沿用**：默认封面/氛围图 `CD.png`、关于页图标 `icon_round.png`、启动图标及 `glass_ui` 全套 SVG 矢量路径均直接沿用原项目，不重造新素材。
  - **曲库精简**：**彻底移除「外部歌曲」**（鸿蒙历史残留，Android 多目录模型不再需要）；曲库右上角四点弹窗**移除「音乐目录」**（统一在设置页管理目录），但**保留「四点原地展开小菜单 → 点列表选项再展开」两段式交互**以预留后续扩展功能；**暂时屏蔽曲库右上角搜索入口**（保留底层 SQL DAO，等后续搜索大改再开放）。
  - **全局高亮色统一**：队列当前曲目标题、导航栏激活图标、进度条、喜欢心形、标签激活项与开关统一使用纯 `active_color`（默认 `#F4C6CE`），不再在不同页面变色割裂；音频参数 3 行小字在亮暗封面上均保持统一中性色（原版规格，kbps 保留 1 位小数）。
  - **导航栏与播放页关键 1:1 规则**：
    - 底部水滴选中器（`.taskbar_page_screen`）**严禁加 `BackdropFilter` 模糊或乳白填充**，保持 100% 透明玻璃 + 9 层精确光学阴影；
    - 迷你栏标题显示**去后缀文件名**（含 `歌手 - 歌名`，原版 `meta[0][0]`），播放页显示歌曲名 + 歌手；
    - 播放页切歌时保持圆形**短暂回正至最近 360°**（`<=1.0s`）再继续旋转；切换播放模式弹原版提示（`列表循环`/`单曲循环`/`随机`/`列表停止`）；Toast 提高底色不透明度确保清晰；
    - 播放队列顶部栏去掉左右图标、仅居中 `当前 / 总数`，并**新增点击顶部栏平滑定位到当前播放歌曲**。
  - **120fps 渲染性能红线（根治「不如原 HTML 流畅」）**：
    - 拆分独立 5Hz 进度 Provider，**严禁**在 `MainShellPage` / `PlayerPage` / `FloatingTaskbar` 顶层无筛选 `ref.watch(playbackProvider)` 引发 5Hz 全屏重建；
    - 严禁在 `build()` 主线程调用 `File.existsSync()`；全屏模糊背景与旋转黑胶必须用 `RepaintBoundary` + `ValueNotifier` 隔离（背景降采样 `cacheWidth: 160`，隐藏态停转迷你黑胶 `Ticker`）；
    - 曲库歌曲行对齐原版平铺（去掉每行独立 `MaskFilter.blur` 玻璃盒），`WindChimeTactileButton` 改原始 `Listener` 消除 `100ms` 点击延迟并隔离 `RepaintBoundary`。
- **D14–D19（2026-12-24 · v0.8.3 演进锁定决策，详见 [`doc/10`](doc/10_v0.8.3功能演进与多主题底座工程规划书.md)）**：
  - **D14（多主题 UI 底座，修订 D2）**：按前身 `pages/ui/` 建立 `lib/core/` + `lib/ui/{shared,fluid_ui,simple_ui,agile_ui,web_ui}/` 架构（`fluid_ui` 液态为主力、`simple_ui` 简约 / `agile_ui` 灵动 / `web_ui` 个性化 HTML 主题占位）；**本期严禁引入 WebView 依赖**，零 WebView 红线不变。
  - **D15（队列打乱与无记忆随机）**：播放列表顶栏新增一键打乱（短按打乱一次，长按锁定/解锁每次载入新列表自动打乱）；`PlayMode::Shuffle` 移除 `shuffle_order` 记忆列表改为无记忆防连重实时随机。
  - **D16（播放列表双区隔离 · Schema v2）**：`playlists` 表新增 `kind ('internal'|'external')`；快扫仅同步外部 `.m3u/.m3u8`（显示「来自 xxx」），用户自建/导入的内部播放列表永久独立。
  - **D17（明暗字体与自动主题色引擎 · W40 修订）**：`windchime_visual` 保留 WCAG 2.1 感知亮度 + 上/中/下分区亮度 + `luma_std`，支持「字体显示：自动/浅色/深色」与封面自动主题色；**严禁给文字加白色/黑色描边光晕（`adaptiveTextShadows` 保持空）**，低饱和度/黑白封面（`sat < 0.12`）自动回退到用户主题色防全界面泛灰。
  - **D18（四级音频链路诚实上报）**：进度条中部简报与长按 PowerAmp 风格展开面板诚实上报 `音频 → 音轨 → 输出接口 → 硬件输出`（含蓝牙协议与 USB 系统路由；为未来 USB 独占驱动预留枚举槽，不虚假宣称独占）。
  - **D19（`.nwce` 备份格式）**：导出/导入后缀 `.nwce`，包含 `app_kv`、指纹收藏、内部播放列表与可选头像，带版本与 SHA-256 校验，不含音频本体与封面缓存。
- **D20–D21（2026-12-30 · 多主题隔离与内核脱节架构铁律，同步写入 [`doc/08`](doc/08_Rust与Flutter重构实施规划书.md) & [`doc/10`](doc/10_v0.8.3功能演进与多主题底座工程规划书.md)）**：
  - **D20（UI 设置按主题物理隔离，禁止全局串味 · 2026-12-31 修订）**：**主题色（`active_color`）、触感开关（`haptic_enabled`）及所有 UI 外观/交互设置均属于各个主题各自独立的配置域**（`app_kv` 持久化采用 `ui.theme.<theme_id>.*` 命名空间，如 `ui.theme.fluid.active_color`、`ui.theme.agile.haptic_enabled`、`ui.theme.agile.auto_open_player_on_tap`、`ui.theme.native.active_color`，并对旧版无前缀 `ui.*` 键做一次性平滑回退迁移）；修改任意主题的主题色、封面取色、模糊强度、字体明暗、动效、触感开关、封面手势、进度条风格、歌词排版、点击自动展开或曲库标签等 UI 设置，**严禁影响其他主题**；**设置页头像（`ui.theme.fluid.settings_avatar_path`）为流体主题 `fluid_ui` 独有**（灵动/简约主题不展示头像设置，`.nwce` 备份兼容保留流体头像）；**触感震动永久锁定默认最大强度**（移除全主题强度滑条，通过共享组件 `WindChimeHapticTuner` 仅暴露按主题隔离的开关接口）；全局配置仅保留跨主题共享的当前主题标识、语言、音频/DSP 内核设置、曲库目录与扫描策略、睡眠定时/队列打乱锁定、歌词源优先级与数据备份项。
  - **D21（播放内核与 UI 交互严格脱节，面向未来可插拔主题）**：
    - Rust 核心（6 领域 Crate + FRB v2 命令/7 条响应式事件流）与 Android 后台服务（`WindChimePlaybackService` / `MediaSession`）保持 100% 主题无关，切主题不断流、不重启音频管线；
    - Flutter 侧 `lib/core/` **严禁反向依赖** `lib/ui/*`（主题注册表收口至 `lib/ui/windchime_ui_registry.dart`），各主题目录（`fluid_ui / native_ui / agile_ui / web_ui / 未来新主题`）**严禁跨主题横向 import**，跨主题复用的纯格式化/无样式基础组件与可复用震动调参组件一律收敛至 `lib/ui/shared/` 或 `lib/core/`；
    - 主题装配（`ThemeData` 构建、默认首页、默认主题级 UI 设置、设置面板扩展）下放给 `WindChimeThemeEntry` 自描述，避免接入新主题时修改 `WindChimeApp` / `WindChimeUiHostRouter` 核心分支，并纳入 `scripts/check-architecture.{ps1,sh}` 自动化守卫。

### 不可逾越的工程红线
1. **纯原生 Flutter UI 铁律（零 WebView 套壳）**：严禁引入 WebView 或把旧版 `glass_ui` 的 HTML/CSS/JS 直接嵌入运行；一切液态玻璃视觉、黑胶动画、四屏拓扑与手势必须用 Flutter 原生渲染管线实现。
2. **音频回调硬实时铁律**：音频输出回调线程内严禁锁（`Mutex`）、堆分配、文件 I/O、日志与跨 FFI 调用，仅通过 SPSC `rtrb` 与原子量交互。
3. **强类型与边界铁律**：
   - 桥接入口 Crate 之外的领域 Crate **严禁** `use flutter_rust_bridge`，且公开 API 不得出现 Android 专属类型。
   - 消灭 `meta[0][5]`、字符串格式匹配、数字频道号、`_skip_next_render` 等脆弱约定。
4. **零 Base64 跨桥大图**：封面按 BLAKE3 哈希去重落盘两档 WebP（`128×128` 列表缩略 + `720×720` 播放高清），Flutter 侧直接 `FileImage` 读取。
5. **真虚拟化 + O(1) 换肤**：长列表一律使用 `SliverFixedExtentList` / builder；亮暗主题切换用 `ThemeExtension` + `AnimatedTheme`，禁止重建列表。
6. **手势精确保真与仲裁**：内容区**不做**横滑切页（仅底部导航图标区 `touchstart` 绝对吸附切页）；队列单手柄 8px 先分轴再锁定；Mini 条 500ms 长按 / 10px 死区 / ±50px 切歌；返回键严格按 12 态分层消费。
7. **测试与漂移守卫**：DSP 等核心纯函数全覆盖 `cargo test`；每次修改 FFI 后必须重跑 codegen 并保证 `git diff` 零漂移。
8. **主题设置与边界物理隔离铁律（D20/D21）**：所有 UI 设置（含主题色）必须按 `theme_id` 独立隔离存储，严禁污染其他主题；`lib/core/` 与各主题实现严格单向解耦、主题间零横向依赖。

---

## 三、仓库现状与环境记忆点（2026-12-08 实测）

### 代码基线
- 当前分支：`main`，已完成：
  1. `8ee859a`：地基建设（归档双端参考源码至 `[Archive] LinMusic/`、补全 `.gitignore`、`AGENTS.md`）
  2. `c5f3e2c`：W1 工程改名与双端工具链打通（`windchime` / `rust_lib_windchime` / `com.nekofox.windchime` / `android:label="铃音"`，Flutter 3.50.2 `stable` + Android ARM64 真机冷启 + Windows x64 靶场均通过）
  3. **G0 Spike 1/2 代码已完成并打通 NDK 交叉编译**：已引入 `rusqlite 0.43 (bundled)` + `path_provider 2.1.6`，实现 `rust/src/api/g0_spike.rs`（WAL 模式 10 行 SQLite 探针 + 10Hz `StreamSink` 心跳流）与 `lib/main.dart` G0 验证台，重跑 FRB 2.13.0 codegen，Rust 单测通过（`cargo test` 1 passed），且 Android Release AOT + `libsqlite3-sys` NDK 交叉编译已验证通过；已于 `android/app/build.gradle.kts` 关闭 Google Play 专属 `ExpiredTargetSdkVersion` Lint（因本产品明确目标 `targetSdk = 31`）。
- **包名策略（已拍板）**：Android `applicationId` 定为 `com.nekofox.windchime`（旧版 HarmonyOS 原版为 `com.nekofox.linmusic`，旧版 Android 移植版为 `com.example.linmusic`，旧数据通过迁移器只读导入，不采用覆盖安装）。
- **Flutter 3.50+ 编码记忆点**：`package:flutter/material.dart` 在 Flutter 3.47+ 已弃用，UI 统一导入 `package:material_ui/material_ui.dart`。

### 本机环境实测状态（2026-12-08，`E:\Project\WindChime`）
- ✅ **仓库位于 NTFS 分区**：`E:\Project\WindChime`（`NTFS`，完整性级别已恢复默认 `Medium`），Windows 插件符号链接与 `flutter build windows --debug` 实测通过（`build\windows\x64\runner\Debug\windchime.exe`）。
- ✅ **Flutter `stable` 通道就绪**：`Flutter 3.50.2 stable` / `Dart 3.14.2`，`flutter analyze` 零警告。
- ✅ **Rust、64 位 Android 目标与 FRB Codegen 全量就绪**：`rustc / cargo 1.100.1`、`clippy`、`rustfmt`，已安装 `x86_64-pc-windows-msvc` + `aarch64/x86_64/i686-linux-android`（不装过时的 `armv7`）；`flutter_rust_bridge_codegen 2.13.0` 与 `cargo-expand` 就绪，重跑 codegen 零漂移。
- ✅ **Android 构建链与真机打通**：Gradle `9.5.0` + AGP `9.3.1` + Kotlin `2.4.20` + NDK `30.0.16248370` + `cargokit` 全链路验证通过；`compileSdk = 36`（Flutter/AndroidX 编译期要求），`minSdk = 31`、`targetSdk = 31`（Android 12 运行时目标）；已在带 Root 真机 **Redmi K20 Pro（`raphael`，Android 17 / `arm64-v8a`）** 安装 ARM64 Release APK（17.7 MB）并冷启验收通过。

---

## 四、当前工作内容与阶段目标（按执行顺序）

> **当前检查点（2026-12-09 18:10 · W16–W19 全部闭环并真机验收通关）**：
> - **v1.0 核心底座（W1–W15 + `21dfff3` + `a6e0ea0`）与 `glass_ui` 1:1 复刻专项（W16–W19）已全部落地并推送 `origin/main`**。
> - **`glass_ui` 1:1 复刻与 120fps 专项（W16–W19）完成台账**：
>   - [x] **W16（`0ee1142`）· 120fps 性能底盘 + 0ms 触控引擎 + 全局视觉令牌统一**：拆分 `playbackPositionProvider` 消灭 5Hz 全屏重建；移除 `existsSync()`、隔离全屏模糊（`RepaintBoundary` + `cacheWidth: 160`）与零重建 `ValueNotifier` 黑胶；解析式零离屏模糊玻璃绘制；`WindChimeTactileButton` 改原始 `Listener` 0ms 按压 + `300ms ease` 变色 + 精确圆形命中区 + `fit-content`；`WindChimeGlassToggle` `300ms ease` 轨道渐变；`WindChimeMarqueeText` `8s linear infinite` 连续单向滚动 + `textScaler`；高可读磨砂 Toast 隐藏卸载 `BackdropFilter`；统一全局 `active_color`。
>   - [x] **W17（`3b51534`）· 导航栏（Taskbar / 迷你栏）+ 播放页 1:1 复刻**：水滴选中器零模糊 9 层阴影 + `space-evenly` 精准吸附；长按精调松手 `300ms ease` 完整淡出；迷你栏双倍胶囊进度条 + 去后缀文件名标题 + 隐藏态停转小黑胶；设置所有二级/三级页 Taskbar 仅下沉 `125px` / 水滴延时 `50ms` 下沉 `70px`；播放页大封面 `min(W, 0.90*halfH)` + 切歌圆形短暂回正；Title/Subtitle 自适应宽 + 滚动字幕；五大键 `90%` 居中留白 + 圆形精确命中；Play/Pause 外圆裁切 `250%` 滑轨；切换模式原版提示；进度条 `100ms ease` 点按跳转与归零过渡 + 拖拽 0ms 跟手。
>   - [x] **W18（`d5111d2`）· 播放队列页 + 文件浏览页 1:1 复刻**：Rust `QueueItemDto` 补齐 `sample_rate_hz / bit_depth / bitrate_bps` 并重跑 FRB 零漂移；修复切歌时 `queueProvider` 实时同步；队列顶栏去左右图标 + 点击平滑定位当前曲目；队列行 `50px` 胶囊 + 3 行中性色 1 位小数参数 + 独立 `50×50` 圆形垃圾桶 `1:1` 弹簧跟随左滑删除；曲库屏蔽搜索、移除「外部歌曲」与「音乐目录」、保留四点两段式原地变形菜单（小菜单 → FLIP 原地交换排序列表选项）；分类栏双层按压弹动（`0.95`）+ 双卡片同时纵向底部弹入/滑出（`300ms cubic-bezier(0.34, 1.56, 0.64, 1)`）；无外框平铺 `62px` 歌曲行 + `30×30` 圆形三点按钮；卡内局部模糊无图无按钮极简 4+7 行详情弹窗。
>   - [x] **W19（`da0558d`）· 设置页 1:1 水平滑轨过渡 + `windchime_metadata` 元数据加固 + 真机双 App 同库逐屏验收 & 5 处像素精修**：
>     1. `lib/features/settings/settings_page.dart`：一级 → 二级 → 三级改为纯水平连续 3 列滑轨 `translateX(0 / -100% / -200%)`（`300ms jelly` 无淡入缩放 + `RepaintBoundary` + 离屏列自动卸载）联动 Taskbar 隐藏；
>     2. `rust/crates/windchime_metadata/src/extractor.rs`：`Probe::guess_file_type` + `ParsingMode::Relaxed` + 多标签回退 + DSDIFF `DIIN`/`DITI`/`DIAR` 解析与单测；
>     3. 真机实拍对比 `/sdcard/小月库`（`com.nekofox.windchime` vs `com.example.linmusic`，冷启 `376ms`）后落地 5 处像素级精修：手柄图标改原版竖排两点 `:`、10/11 阶超密解析内发光消除深色底液态玻璃同心阶梯环、迷你栏 3px 樱花粉双倍胶囊进度条提至玻璃高光之上、曲库分类栏非对称羽化保护「所有歌曲」首字清晰度、播放队列顶栏下方增加呼吸间距与垂直羽化。
>   - [x] **W20 · 鸿蒙 ArkTS / `glass_ui` 行为深研与 14 项实机微交互/逻辑修复**：
>     1. **播放列表（5 项）**：顶栏左「播放列表」右 `当前 / 总数`（保持点击定位）；替换原版双竖槽垃圾桶 SVG；根治 `QueueNotifier` 乐观排序被 Rust `Reordered` 事件二次换回 Bug 并补齐 `SliverChildBuilderDelegate.findChildIndexCallback` + 250ms 双向 FLIP 连续多行拖拽排序；队列/曲库行与按钮改用原生手势竞技场 + 滚屏状态守护杜绝慢滑/刹停误触；Rust `remove_queue_item` 按 ArkTS/Kotlin 逻辑实现删除当前播放曲自动切下一首、删空停播复位；
>     2. **播放页面（4 项）**：`QueueNavigator::next(manual)` 按 ArkTS `class_audio_player.ets:688-694` 实现列表停止模式末尾曲手动下一首回绕开头 + `WrappedToStart` 提示（自然播完仍停播）；音量图标 `strokeBoostRatio` 加粗对齐睡眠定时视觉重量，统一 `300ms ease` 同步变色与按压弹动；音量条用 `LayoutBuilder` 实时宽度 + `48px` 左出血消除 `jelly` 过冲左侧露空；
>     3. **文件浏览与真渐变模糊（5 项）**：曲库主卡改为 `145ms easeInCubic` 先出 + `270ms snappyPress` 后入（零叠影）；Rust 提取器与 DAO 查询双层过滤空/占位歌名回退无后缀文件名；所有子项（文件夹/播放列表/专辑/歌手/专辑歌手/流派）路径与返回头内嵌到主玻璃卡片内部上方；右上角四点菜单、曲目详情与迷你栏长按精调均改为 `TweenAnimationBuilder` 实时驱动 `ImageFilter.blur(sigma: 0 ↔ 10)` 真渐变模糊。

### Phase 0 · 环境就绪（已完成）
- [x] **E1**：仓库位于 `E:\Project\WindChime`（NTFS），Windows 插件符号链接与 `flutter build windows --debug` 验证通过。
- [x] **E2**：`flutter_rust_bridge_codegen@2.13.0` 与 `cargo-expand` 就绪，重新生成绑定零漂移。
- [x] **E3**：Rust 64 位 Android 目标（`aarch64` / `x86_64`，放弃 `armv7`）、NDK `30.0.16248370` + `android-36` + API 31 运行时目标对齐。
- [x] **E4**：Flutter `3.50.2 stable`，ARM64 Release APK 构建并在 Redmi K20 Pro 真机安装启动通过。

### Phase 1 · G0 骨架与桥（当前目标门禁）
- [x] **W1（原子提交 `c5f3e2c`）**：一次性完成工程改名（`windchime_tmp` → `windchime`、`rust_lib_windchime_tmp` → `rust_lib_windchime`、`applicationId` → `com.nekofox.windchime`、`android:label` → `铃音`）、Android API 31 目标对齐、重跑 codegen 并双端全量编译通过。
- [x] **W2（G0 Spike 1 — 真机验收通过）**：`rusqlite 0.43 (bundled)` WAL 模式 10 行 SQLite 探针已在 Redmi K20 Pro ARM64 Release 包真机运行通过，实机生成 `g0_probe.db` 并渲染全部 10 行记录。
- [x] **W3（G0 Spike 2 — 真机 30 分钟观测通关）**：2026-12-08 21:47–22:18 在 Redmi K20 Pro（`PID 26064`）连续运行 10Hz `StreamSink` **30 分 14 秒（18,108 ticks，9.98 Hz）**，`TOTAL RSS` 从 `263,188 KB` 到 `264,624 KB`（仅 `+1.40 MB`，远低于 `<5 MB` 红线），`Native Heap RSS` `-0.18 MB`（零泄漏）。
- [x] **W4（7-Crate Workspace + 架构守卫 + CI 完成，`480b43e`）**：已落地 `rust/crates/windchime_{dsp,audio,metadata,visual,library,core,bridge}`（彻底告别 `lin_*` 旧前缀；`windchime_audio` 已定义 `AudioSink` trait 预留 Android 7 回退；`windchime_library` 已实现 SQLite WAL 迁移器与 `library_roots` 多文件夹表；`windchime_core` 实现 3 次失败熔断器）；已新增 `scripts/check-architecture.{ps1,sh}`（零 FRB / 零 Android 泄漏 / 零 WebView 守卫）与 `.github/workflows/ci.yml`（Job A/B/C），本地单测、`fmt`、`clippy -D warnings`、FRB 零漂移与 ARM64 Release APK（17.6 MB）全数通过。
- [x] **W5（正式 FFI 契约与强类型 Dart 绑定完成，`22ed0d3`）**：已定稿 [doc/09_FFI契约与事件流规范.md](doc/09_FFI契约与事件流规范.md)，按域落地 `rust/src/api/{dto.rs,streams.rs,commands/{app,playback,library,settings,migrate}.rs}`（`api/mod.rs` 纯 re-export）与内部 `EngineRuntime`，覆盖 7 条响应式事件流、`ApiErrorCode`、严格单调 `generation_id` 与 D9 多文件夹管理/`app_kv` 真实 SQLite 持久化；生成 `freezed` 强类型 Dart 绑定。

### Phase 2 · 后续门禁总览（严格按门禁出口推进）
| 门禁 | 核心目标 | 当前状态 |
| :--- | :--- | :--- |
| **G0 骨架与桥** | 改名、API 31 对齐、`rusqlite` bundled 真机验证、10Hz 流稳定性（+1.40MB/30min）、Workspace + CI + FFI 契约 | ✅ **已通关**（W1–W5 全数实测并提交） |
| **G1 声音** | 解码线程 + `rtrb` 环形缓冲 + AAudio / `cpal` 输出 + Seek 世代号 + Gapless | ✅ **已通关**（W9 DSP/DSD/EQ/重采样 + W10 无锁三段式音频引擎/AAudio NDK 实编/Fisher-Yates 队列/100 次随机 Seek+Gapless 0 xrun 实测通过） |
| **G2 曲库与迁移** | SQLite WAL Schema v1 + 双级并行扫描 + 指纹/色彩/排序 + v0.8 两阶段迁移器与对账 | ✅ **已通关**（W6 Schema/DAO + W7 扫描/视觉/DSF-DFF/M3U + W8 迁移器与 3 夹具对账全数通过并提交） |
| **G6a 后台骨架** | Android 前台服务 + MediaSession 骨架（必须在 G3 前置完成） | ✅ **已通关**（W11 `WindChimePlaybackService` 通知指纹节流 + MediaSession + AudioFocus 压低/恢复 + 拔耳机暂停 + `MainActivity` 双向平台桥接 + ARM64 Release APK 实编通过） |
| **G3 壳层** | 四屏 + 三态底座 + 播放/队列/曲库/设置只读 + 12 态返回栈 + 最小搜索 | ✅ **已通关**（W12 液态玻璃 Theme/光学原子组件/Riverpod 7流 + W13 四屏 `NeverScrollableScrollPhysics` 壳层/三态底座/12 态返回栈/播放/队列/曲库11维+D7搜索+D9多目录/设置+关于小猫彩蛋 + 11/11 Flutter 测试 + ARM64 Release APK 24.4MB 实编通过） |
| **G4 手感** | 手势矩阵全阈值 + 黑胶 360° 回正 + 双倍胶囊进度条 + 玻璃材质降级 + 3 处触感 | ✅ **已通关**（W14 Impeller GLSL 凸透镜水珠着色器 `shaders/liquid_lens.frag` + Android 全面屏无黑边 + 3 步交互手势小课堂 + 16/16 Flutter 全手势/黑胶回正/Mini条500ms全屏精调/队列8px分流回归测试 + ARM64 Release APK 24.4MB 实编通过） |
| **G5 发烧** | DSD 多相 FIR 实时直解（0MB 缓存）+ 10 段 f64 平滑 EQ 引擎 + 采样率协商 | ✅ **已通关**（W9–W10 DSP/DSD/EQ 单测全绿 + W15 Redmi K20 Pro 真机实播 96kHz/24-bit & DSD64 含尾部 ID3v2 + `AAudio` 实报 `48000 Hz` + 首帧预填 **`xrun == 0`**） |
| **G6 产品壳** | 息屏 2h 0 xrun、通知节流、音频焦点/拔耳机暂停、冷启 <350ms、睡眠定时校验 | ✅ **核心功能已真机闭环**（W11/W15 前台服务 `mediaPlayback` + `WindChimeSession` 通知重建 3 次零刷屏 + AudioFocus/拔耳机/睡眠定时 + 冷启 `453–490ms` @ SD855；剩余 2h 息屏长烤随日常使用检验） |

---

## 五、跨设备交接记忆包（换机即续指南）

> 任何新设备拉取 `main` 后，只需阅读本节即可**零上下文丢失**无缝继续推进。

### 5.1 用户协作约定与安全红线（必须遵守）
1. **每完成一步 `W` 立即原子 `commit` 一次**（每次提交前须通过架构守卫 + `clippy` / `test` / `flutter analyze`；严禁 `git add .`，务必显式列路径，排除 `.vscode/` 与构建产生的 `windows/flutter/generated_*`）。
2. **顺利即连续推进**：进展顺利时无需每步停下等用户确认，持续推进下一个 `W` 里程碑；仅在遇阻或需要新架构决策时询问用户；**发版 / `git push` 须等用户明确指令**。
3. **测试机与隐私安全红线**：
   - 仅构建 64 位 **`android-arm64`**（`minSdk = 24`、`targetSdk = 34`，放弃 `armv7`）；Android 7（API 24–26）自动置灰 AAudio 并回退 OpenSL ES。
   - **隐私红线**：在 Redmi K20 Pro 上调试时**严禁**点击设置页头像入口或打开系统相册/选图器（调试头像裁切改用 MIAD01 等其他设备）。
   - **密钥安全红线**：**严禁**读取或打印 `android/key.properties` 及工作区外 Release 签名密钥路径/口令。

### 5.2 已落地提交台账（W1–W15，v1.0 核心重构全量闭环，切勿重复造轮子）
- `c5f3e2c`（W1–W3）：工程改名 `windchime` / `com.nekofox.windchime` / `铃音`、API 31 对齐、SQLite WAL 探针与真机 30 分钟 10Hz 流稳定性验证（`+1.40 MB`）。
- `480b43e`（W4）：7-Crate Workspace（`rust/crates/windchime_{dsp,audio,metadata,visual,library,core,bridge}`）、架构守卫（`scripts/check-architecture.{ps1,sh}`）与 `.github/workflows/ci.yml`。
- `22ed0d3`（W5）：[doc/09_FFI契约与事件流规范.md](doc/09_FFI契约与事件流规范.md)、7 条响应式事件流（`rust/src/api/streams.rs`）、强类型命令与 `freezed` Dart 绑定（`lib/src/rust/**`）。
- `f8cd0c2`（W6）：`windchime_library` SQLite WAL Schema v1（11 表 + 索引）、`windchime_metadata` BLAKE3 复合内容指纹与歌手白名单拆分、四层自然数字+纯 Rust 拼音 `sort_key`、完整分页/分组/D7 搜索 SQL DAO（5,000 曲 `<100ms`）。
- `3d9fb19`（W7）：`windchime_visual`（BT.601 亮度、三分主色、BLAKE3 去重两档 WebP 磁盘缓存）、`lofty` + 原生 DSF/DFF 提取器、`.m3u` 解析、两级并行增量扫描器（二次扫描 `decoded == 0`）。
- `5fcf8f8`（W8）：`windchime_core/src/migrate.rs` v0.8 两阶段只读幂等迁移器与 3 套对账夹具单测。
- `c4300e1`（W9）：`windchime_dsp`（10 段 f64 10ms 系数平滑 EQ、Soft Limiter、44.1k/48k 同族重采样、5ms 微淡入淡出、DSD64/128/256 多级线性相位 FIR 零缓存实时直解）。
- `061575c`（W10）：`windchime_audio`（`Symphonia` + 流式 DSF/DFF 解码、`rtrb` 无锁 SPSC 单调游标防快速 Seek 竞态、`AudioEngine` 100 次随机 Seek + `<3s` Gapless 0 xrun、手写 Android NDK `libaaudio.so` 绑定 + 桌面 `cpal 0.18` 输出）、`windchime_core::queue`（真 Fisher-Yates 随机与回溯历史）、接通 `EngineRuntime`（200ms 播放期进度推送 + 1Hz 按需睡眠定时）。
- `dd9b32d`（W11）：G6a Android 前台服务 `WindChimePlaybackService`（通知指纹节流、`MediaSession`、AudioFocus 压低/暂停恢复、`ACTION_AUDIO_BECOMING_NOISY` 拔耳机暂停）+ `MainActivity` 双向平台桥接（实体音量静默同步、SAF 选目录、权限分级检查、`moveToBackground`）+ `lib/app/platform/platform_bridge.dart`。
- `1444c80`（W12）：纯原生 Flutter 液态玻璃基础层（`WindChimeGlassTheme` O(1) `ThemeExtension`、4 套果冻曲线、13 条猫狐文案 + 4 行 ASCII 小猫、4 种 `CustomPainter` 光学材质、对称双倍胶囊进度条、4 类羽化遮罩、凹槽开关、跑马灯、全屏氛围封面、Riverpod 7 条 FRB 流状态与 `generation_id` 防乱序）。
- `410c1a2`（W13）：G3 纯原生四屏壳层（`NeverScrollableScrollPhysics` 四屏 + 三态悬浮底座 + 12 态 `PopScope` 返回栈 + Page 0 队列单手柄 8px 分流 / Page 1 黑胶播控+3D 睡眠滚轮+音量胶囊 / Page 2 11 维曲库+D7 搜索+文件夹面包屑与 `.m3u` / Page 3 设置+HSV 拾色含封面推荐色+D9 多目录+v0.8 两阶段迁移+关于小猫彩蛋）。
- `4889304`（W14）：G4 手感收口（Impeller GLSL 凸透镜水珠着色器 `shaders/liquid_lens.frag` + 自动降级、Android 全面屏无黑边、三步交互式手势引导、16/16 全手势与黑胶回正回归测试）。
- `fcaf4fd`（W15）：G5/G6 真机端到端收口（`windchime_audio` 首帧预填零启动 `xrun == 0`、亮色封面 `readableAccentColor` 深樱花对比度增强、Redmi K20 Pro 实播 96kHz/24-bit WAV & 真 DSD64 + 前台服务通知节流 3 次验证通过）。
- `21dfff3`（R1 音频/曲库修复）：清理失效目录死记录、拦截缺失文件防假播 `0:00`、保留无 Xing 头 MP3 时长与 `SeekMode::Coarse` 回退、Seek 后首帧预填零 xrun 门控（3×38/38 Rust 单测全绿）。
- `a6e0ea0`（R1 原版素材回归与初轮光学对齐）：引入原版 `CD.png` / `icon_round.png` / 启动图标与 23 个原版 SVG 矢量路径、修复 `BlurStyle.outer` 消除玻璃发灰、修复跑马灯定时器泄漏与设置子页重载。
- `0ee1142`（W16）：120fps 性能底座（`playbackPositionProvider` 隔离 5Hz、零 `existsSync`、解析式零离屏模糊玻璃、零重建黑胶、0ms `Listener` 触控引擎、`300ms ease` 开关渐变、连续单向 `8s` 跑马灯、高可读磨砂 Toast、统一纯 `active_color`）。
- `3b51534`（W17）：导航栏与播放页 1:1 复刻（水滴零模糊 + `space-evenly`、长按精调 `300ms ease` 淡出、迷你栏双倍胶囊 2.5px 进度条 + 文件名去后缀标题、设置二级精准下沉 `125px/70px`、大封面 + 切歌短暂回正、自适应 Title/Subtitle、五大键留白与圆形命中、外圆裁切 Play-Pause、模式切换提示、进度条 `100ms ease` 点按与归零过渡）。
- `d5111d2`（W18）：播放队列页与文件浏览页 1:1 复刻（`QueueItemDto` 音频参数 + 切歌实时同步、队列顶栏去图标点击定位当前曲、独立 `50×50` 圆形垃圾桶 `1:1` 弹簧跟随删除、曲库屏蔽搜索/去外部歌曲与音乐目录、四点两段式原地变形菜单 + FLIP 原地重排、双卡片同时底部垂直换卡、无框平铺 62px 曲目行 + 卡内局部模糊极简 4+7 行详情）。
- `da0558d`（W19）：设置页 1:1 三列纯水平连续滑轨（`translateX(0 / -100% / -200%)`）+ `windchime_metadata` `Relaxed` 嗅探与 DSDIFF `DIIN`/`DITI`/`DIAR` 加固 + Redmi K20 Pro 同库逐屏对比 5 处像素级精修（竖排两点手柄、深色底零阶梯液态玻璃内发光、前景层 3px 樱花粉迷你进度条、分类栏左缘护字羽化、队列顶栏呼吸间距与垂直羽化）。
- `8bbb5ee`（W20）：对照鸿蒙 ArkTS 与 `glass_ui` 原码落地 14 项实机微交互与逻辑修复（播放列表顶栏/原版垃圾桶/FLIP 多行连续拖拽排序/滚动防误触/删当前曲自动切下首、播放页列表停止手动回绕/音量加粗同步变色与过冲零露空、曲库先出后入换卡/未知歌名回退文件名/内嵌路径头/真 `0↔10px` 模糊渐变，冷启 `346ms`）。
- `0ed347f`（W21）：20 项实机体验精修 + 无限虚拟化队列 + 中英双语完整支持（无曲拦截播放与未知歌曲/歌手空闲显示；修复 `WindChimeTactileButton` `double.infinity` 铺满排版根治睡眠定时/拾色器/设置多处按钮变形；Rust `set_queue_from_filter` + `query_queue_page` + 轻量 `Vec<i64>` 队列突破 200 首上限支持 1k/10k/1M+ 零截断；启动同步自定义曲库首分类；子分类钻取零大卡切换动画且根目录常驻内嵌路径指示器；设置页去迁移/手势小课堂、合并快/全扫描进曲库目录管理、去权限/推荐/开关换圆形玻璃垃圾桶、Rust 强校验路径存在与可读性、背景模糊值去高亮及去下方提示、主题色显示 `#RRGGBB` 十六进制、修正关于页小猫对齐并去除引擎宣传段、新增中英切换 `ui.language` 持久化与全界面双语）。
- `c3aa23a`（W22）：新增 120fps 零重建可拖拽液态玻璃胶囊滑块组件 `WindChimeGlassScrollbar` 并接入播放列表页与文件浏览页；`PageView` 四屏独立 `ClipRect` + `_PlayModeFlyCarousel` 静止态单图标渲染根治切页时四播放模式图标重合问题。
- W23（Version 0.8.1 专项收口）：
  - **全局与 CI**：版本升至 `Version 0.8.1`（`0.8.1+81`）；Rust 引擎新增每 10s 自动持久化播放队列/索引/进度/模式/音量快照并在冷启自动恢复（含 `pending_resume_position_ms` 精确续播）及 `reset_app_data` 一键重置；诊断并修复 `.github/workflows/ci.yml` 因仓库使用 Git SHA-256 对象格式导致 `actions/checkout@v4` 检出失败问题（改用原生 `git init --object-format=sha256`）。
  - **迷你栏 & 播放页**：迷你栏支持 3 槽水平滑动实时预览上一首/下一首封面与文件名（过 50px 阈值触觉与强调色提示，松手 0ms 音频切换 + 无缝滑入）；根治播放页音量条展开后内部二次向左弹动问题。
  - **播放列表 & 文件浏览页**：`WindChimeGlassScrollbar` 改用原生 `WindChimeGlassContainer` 液态玻璃材质（统一毛玻璃折射/内发光/天光斜切/外阴影，按压平滑过渡强调色/宽度/凹槽轨道，越界限位压缩）；文件浏览页改用独立水平多卡 `PageView.builder` 并配 `WindChimeMotion.boundedSlideCurve` 按跨度限幅（无论跨 1 页或 7 页均柔和缓冲 ~10px，消除远距过度回弹）；右上四点菜单先向右滑出消失再展现「列表选项 + 快速扫描」，扫描时在四点左侧显示旋转圆圈。
  - **CI 完整打通**：`.github/workflows/ci.yml` 除 SHA-256 仓库检出外，同步补齐 Ubuntu `libasound2-dev pkg-config`（`cpal/alsa-sys`）、`cargo-expand` 与 `ANDROID_NDK_VERSION` 环境变量支持。
  - **设置页**：关于铃音项及页内显示 `Version 0.8.1`，制作署名改为「笙尘 x 洛铃 共同制作」/ `Build with "Nekofox POT" and "Nekofox LIN"`，新增 QQ 群 `1080024537`、GitHub 项目地址与「讨点吃的」（含 `assets/images/save.jpg` 图文弹窗），新增带确认弹窗的「重置软件」。

### 5.3 v0.8.3 演进与精修台账（W31–W42，全部已落地并真机验收通关）
- [x] **W31（`01b512b`）**：多主题 UI 与接口底座重组（`lib/core/` + `lib/ui/{shared,fluid_ui,simple_ui,agile_ui,web_ui}/`），零 WebView（`46/46` Flutter 测试通过）。
- [x] **W32（`cdca0ad`）**：速赢体验项（Taskbar 气泡放大去震动、歌词字号中心锚定缩放动效、睡眠定时「开始计时」主题色流光动效、列表选项拖拽排序去掉半透明主题色遮罩）。
- [x] **W33（`a60c390`）**：队列一键打乱 / 长按锁定、随机播放去记忆列表、「下一首播放」插队记忆与切歌重置（`42` Rust 单测 + `50/50` Flutter 测试通过）。
- [x] **W34（`07e69ce`）**：SQLite Schema v2、内/外部播放列表双区（创建/导入/导出 `.m3u8`/重命名/删除）、歌曲详情 2-2-1 五胶囊（含分享/删除连同 `.lrc`）（`44` Rust 单测 + `52/52` Flutter 测试通过）。
- [x] **W35（`65ac279`）**：文件浏览 0 号负一屏搜索页 + 音量条式变形搜索栏 + 分类归属角标与播放界限（`45` Rust 单测 + `54/54` Flutter 测试通过）。
- [x] **W36（`e1b9045`）**：`windchime_visual` WCAG 2.1 明暗字体引擎 + 封面自动主题色（默认封面回退用户色）（`46` Rust 单测 + `55/55` Flutter 测试通过）。
- [x] **W37（`3571029`）**：音频高级控制（淡入淡出/Gapless/缓冲/SRC）+ 进度条中部简报与长按 PowerAmp 风格四级链路展开（含蓝牙协议/USB 状态）+ 绝对/相对/混合拖拽模式（`46` Rust 单测 + `57/57` Flutter 测试通过）。
- [x] **W38（`b68d625`）**：设置页 5 大板块大改造（UI 设置 / 音频设置 / 语言 / 大详情栏目录管理去手动输入+启动快扫 / 高级设置 `.nwce` 导入导出+重置副标题）+ 封面点按上飞下出。
- [x] **W39（`8249afc`）**：升版 `0.8.3+84`、修复 `MainActivity.configureFlutterEngine` 中 `audioManager` 延迟初始化竞态、全链路回归与 K20 Pro 真机验收通过。
- [x] **W40（`9d862c2`）**：14 项实机反馈精修 + 4 项二次渲染修复：
  - 队列打乱默认包含当前播放曲目，音频设置新增「打乱时将当前歌曲置顶」（默认关闭）；
  - 播放页手势统一（封面点按可选/上滑进歌词，封面与歌词左右滑均切歌，字号 `8–32`）；封面切歌改为不变 `Stack` 树 + 冻结出画圆形与转角 + 相邻封面 1:1 实时跟手预览 + 松手零回弹；歌词模式左右切歌固定左上/右上顶栏按钮；
  - 进度条与链路面板新增赛车前进指示箭头 `WindChimeRacingChevrons`，位深去掉 `s` 前缀，链路面板背景不变暗、硬件输出无高亮色、修复第 4 级底部裁切；
  - 搜索结果补齐 `album_artists` 及按曲名反查所属分组并严格按用户「列表选项」顺序展示；
  - 扁平化「UI 设置」（移出主题色子项、背景模糊上提）、「软件设置」更名「高级设置」；修复 `ring.rs` 淡入淡出时长重置 Bug 与 Gapless 关闭 180ms 曲间停顿；新增自定义缓冲滑块（`20–500ms`）与 5 档 SRC（`禁用/44.1k/48k/96k/192kHz`）；
  - 「创建播放列表」重绘为居中胶囊 + 左侧圆形 `+` 玻璃图标；移除「删除歌曲」按钮内多余红条；移除文字白色描边（`adaptiveTextShadows` 清空）并修复黑白封面自动主题色泛灰（回退 `userAccent`）；`windChimeGlassThemeProvider` 按字段 `.select` 避免调字号触发全局主题重建。
- [x] **W41（`1015478`）**：5 项高阶手感与动效收口：
  - **彻底消除歌词调字号抽帧**：常驻 `Transform.scale`（修复条件拆包导致整棵 `SingleChildScrollView` 卸载重建）、用全表共享的单个 `_activeRowCtrl` 替代百行 200 个隐式动画控制器、线性行距 + `padV` 精确像素预锚定；
  - **歌词顶部下拉回封面（含防误触回弹）**：`ScrollStartNotification` 判定起点 `pixels <= 2`，中段拉到顶由弹簧自然回弹防误触，仅顶部再次下拉 `>= 62px` 松手切回封面（无歌词占位页亦支持）；
  - **歌词切歌动效可调**：升级 Expo-Out 丝滑曲线，并在 **设置 → UI 设置** 新增「歌词切歌动效」双液态滑块卡片（切换动画速度 `0.5x–2.0x` + 逐行错落间隔 `0ms–80ms`，持久化进 SQLite 随 `.nwce` 备份）；
  - **倒计时「按钮直接变底板」与进度条「同轨双层形变」**：通过 `ShellNavigationState.renderedModal` 在展开/收回全周期隐藏原圆钮与原进度条；展开 `420ms` 采用轻盈 3% 呼吸流式曲线、收回 `380ms` 对关闭进度 `1 - rawT` 应用柔和减速缓落曲线（杜绝倒放 ease-out 末尾撞墙）；进度条本体按实时 `plateRect` 同轨联动锁定落入底板预留槽位（零速度与轨迹脱节）。
- [x] **W42（`937b290`）**：搜索结果重构、防误触隔离与播放列表悬浮交互收口：
  - **搜索按归属直接展示匹配歌曲**：Rust `SearchGroupMatchRow/Dto` 新增 `matched_tracks`（O(1) 分桶 + 索引回退，5k 曲 `<100ms`）并重跑 FRB 零漂移；搜索页严格按「列表选项」顺序为每个命中归属渲染「左上角模式名 + 右上角 `来自 xxx` + 下方实际匹配歌曲行」（点击即按该归属划定播放队列边界）；
  - **修复点详情穿透触发播放**：将搜索曲目行与内部播放列表行的右侧 `30×30` 三点详情按钮彻底抽离出父级点击区域；
  - **播放列表悬浮创建胶囊 + 按钮变卡片形变**：播放列表页改为 `Stack`，`+ 创建播放列表` 启用 `forceBackdropBlur(sigma: 10)` 居中悬浮在滚动列表上方（列表行自然从毛玻璃胶囊背后滑过）；点击时原胶囊隐藏并直接平滑形变为居中创建/导入面板（含 `0↔10px` 渐进模糊与缓落收回），同步补齐内部播放列表详情弹窗进出场动效。

*(注：旧 R1/R2/R3 规划项中的 LRC 歌词已于 W30 落地，Android 7 API 24 + OpenSL ES 已于 W29 落地，正式签名发布已于 `0.8.2` 落地；10 段 EQ 界面仍作为后续独立发烧里程碑保留。)*

### 5.4 v0.8.4 Phase 1 完成记录与 Phase 2（W48–W53）大工程蓝图（2026-12-28）

#### 已完成基线（本地 `main`，待验收后推送）
- `83ef8a3`：`Version 0.8.3` 正式版已发布 GitHub Latest（tag `0.8.3`）。
- `4f05671` / `bd361e9` / `ab29a71`（`0.8.4+85`）：
  - `simple_ui` 已更名为 `native_ui`（兼容迁移旧存储键 `simple_ui`），采用 Android Material 3 官方组件；
  - `agile_ui` 完成首版与二版（分体底栏、左右换边/展开详情、一镜到底播放页、Fluid 式队列与 5 板块设置页）；
  - Rust 新增 `PlaylistSummaryDto.cover_paths` 批量查询与相对/绝对路径 `.m3u` 导出；Android `MainActivity.kt` 新增 SAF 保存目标路径解析；
  - 全局主题切换增加确认键与纯白屏渐变遮罩（`assets/images/icon_white_bg.png`）；当前 **Rust 全单测通过、Flutter 65/65 通过、`flutter analyze` 零警告**。

#### Phase 2（W48–W53）已确诊根因档案（严禁遗漏）
1. **歌词卡死在「棱镜」不随切歌切换（`native_ui` / `agile_ui` / 主题切换错位）**：
   - 根因：`trackLyricsProvider.notifier.loadForTrack(...)` 仅写在 `fluid_ui/features/player/player_page.dart:92,105,119`；切到 `native_ui` 或 `agile_ui` 后流体播放页未挂载，切歌永不重载歌词。
   - 根治：将歌词加载监听上提至全局 `WindChimeEngineController`（监听 `NowPlayingEvent` 与 `uiPrefsProvider.lyricsPriority`）。
2. **系统换主题/字体重载导致误扫描 & 显示暂停但音频/进度条仍在走（流体 #6）**：
   - 根因：系统字体/主题变更触发 Android 重建 `MainActivity` + 新 Dart Isolate，而静态 Rust `RUNTIME` + 活体 `AudioEngine` 仍在进程内放歌；重启的 `EngineController.start()` 调用 `rust_app.initEngine()`，而 `rust/src/runtime.rs:351` 无条件调用 `restore_playback_snapshot()` 把内存 `status` 覆写为 `Paused`（不停止 `AudioEngine`），同时 Flutter 误判冷启重跑 `scanOnLaunch`。
   - 根治：`AndroidManifest.xml` 补 `fontWeightAdjustment|colorMode`；Rust `init_engine` 检测 `self.db.is_some()` 热重连时禁止调用 `restore_playback_snapshot()` 并返回 `was_warm_reattach: bool`；Flutter 热重连跳过 `scanOnLaunch` 并直接同步活体流与歌词。
3. **灵动音乐圈播放时进度圈不变长（灵动 #2.6）**：
   - 根因：`agile_ui_shell.dart` `_DiscProgressRingPainter.shouldRepaint` 写了 `(oldDelegate.progress - progress).abs() > 0.002`；任何 >100s 歌曲每次 200ms 增量（~0.0008）均 `< 0.002`，且 Flutter 每次重建会用新 painter 替换 `oldDelegate`，导致整首歌永不重绘。
   - 根治：改为精确 `oldDelegate.progress != progress`（并叠加白光扫动流光动画）。
4. **灵动左滑删除垃圾桶盖子角度反了（灵动 #2.10）**：
   - 根因：Y 轴向下画布绕右铰链 `(0.82w, 0.28h)` 逆时针旋转 `-angle` 使左端向下扎入桶身。
   - 根治：绕右铰链顺时针 `+angle`（或绕左铰链 `-angle`）向上掀开盖子。
5. **流体播放列表导入允许 `.jpg`（流体 #4）**：
   - 根因：`rust/src/api/commands/library.rs:441` 未校验 `is_m3u_path` 及二进制魔数；Flutter SAF 未限制 MIME 类型。
   - 根治：Rust + Flutter 双端强校验 `.m3u/.m3u8` 扩展名与纯文本检测。
6. **流体歌单重命名/导出弹窗变形（流体 #2）**：
   - 根因：`ConstrainedBox(minWidth: 244, maxWidth: 286)` 宽度随子内容波动 + `AnimatedSwitcher` 叠层高度跳变。
   - 根治：固定卡片宽度（`width: 280`）、按钮文本去主题色、删除歌单改为卡内同级确认（不再弹全屏弹窗）。
7. **简约文件浏览切换分类闪空态（简约 #6）**：
   - 根因：同早期 `agile_ui`，切 tab 后同步渲染旧数据/空列表 1 帧。
   - 根治：引入 `_NativeLibViewSnapshot` + 内存缓存原子切换。

#### Phase 2 分阶段执行路线（W48–W53）
- [x] **W48（底层根治 + Rust/Android 契约）**：热重连 `was_warm_reattach` 护卫 + `AndroidManifest` configChanges；全局 `EngineController` 统一驱动歌词重载；Rust `.m3u` 导入格式/二进制强校验；导出 `.m3u` 去 `#EXTM3U`/`#EXTINF` 注释行；FRB codegen 零漂移 + Rust 全量 50/50 单测通过。
- [x] **W49（主题切换子菜单 2×2 预览 + 纯白底圆角矩形图标）**：按用户参考图 + `icon_round.png` 圆角矩形遮罩重制 `assets/images/icon_white_bg.png`；打包三套主题实机主页预览图（`assets/images/themes/preview_*.jpg`）；在三套主题设置中实现独立「切换主题」子菜单（2×2 卡片预览 + 选定确认后弹「确认切换」二次确认弹窗 → 白屏渐变过场 + 切后重载歌词并清理瞬态弹窗）。
- [x] **W50（流体 `fluid_ui` 7 项精修）**：播放列表圆形 3 格封面（左/右上/右下）；重命名/导出固定宽度 `280px` 无变形+去按钮文字主题色；删除歌单卡内确认；导入限制 `.m3u/.m3u8` 校验；歌曲详情框与父框四边等距 `14px` + 内部滑动；全量接入热重连与无注释 `.m3u`。
- [x] **W51（简约 `native_ui` 6 项升级）**：音乐栏顶部进度条相对拖动调进度；去「下一首」键改为「封面+标题+播放键」整体左右滑切歌；设置页 Android M3 规范分类卡片重构 + 子页纯页内切换不隐藏音乐栏/底栏；文件浏览 `_NativeLibViewSnapshot` 零闪烁原子快照缓存。
- [x] **W52（灵动 `agile_ui` 12 项升级）**：默认根页改为播放列表；进度圈精确重绘（修复 >100s 歌曲停滞）+ 播放白光影前进流光；打开/收回一镜到底果冻回弹；详情模式标题宽度减半+超长跑马灯滚动+右模式圈右标左（左模式镜像）；上下切歌同步触发专辑+标题上下位移动画；详情模式长按标题渐变时间+左右箭头相对拖进度；播放页链路去胶囊外框；修复垃圾桶掀盖角度（`+42°` 向上掀开）；播放页基于封面三分主色实现暗调流动发光背景（零 `BackdropFilter`）。
- [x] **W53（Phase 3 · 18 项全主题精修 + 全量回归通关）**：全局语言独立子菜单（`SettingsSubPage.language`）；切换主题自动落入目标主题主页（流体/简约 → 播放页，灵动 → 播放列表）；简约补齐三横杠排序/左滑删除、修复长按打乱锁定、播放页内联向左展开音量条+数字气泡、设置去图标左上角大标题+UI/音频上下同框、修复 `Switch` 主题色与比例字体左对齐猫颜文字、自定义 HSV 主题色弹窗、去点按封面开关且歌词页点空白回封面/返回不回封面；灵动修复短拉居中闪跳、展开详情底栏自动切图标、一镜到底仿计时器绽放并联动底层微缩+高斯模糊、拖过中线跟手实时换边、重构 `RawGestureDetector` 队列排序/删除、实现华为 EMUI 11 式触控锚点链式弹簧滚动、三色背景切歌渐变与暂停定格开关（`ui.agile_pause_ambient_on_stop`）。通过架构守卫、`flutter analyze` 0 issues 与 Flutter 66/66 全绿。
- [x] **W54（2026-12-31 · 灵动物理弹簧列表、全主题触感开关隔离、歌词起落联动与 60 FPS 渲染优化专项）**：
  - **独立弹性物理列表引擎（`lib/ui/agile_ui/widgets/agile_spring_physics_list.dart`）**：按定稿 HTML 规格实现逐项滞后阻力（`lagPerItem=0.08`、`maxResistance=0.45`、`maxOffset=24dp`）、弹簧耦合（`k=210, c=21, m=0.6`, 2 子步, 惯性 `exp(-4.4*dt)`）与零重排全视口 `Transform.translate` 命中渲染；覆盖灵动播放列表（去默认底板、仅当前播放曲显示主题色微光边框、流体风格右侧竖排双点 `:` 手柄实现上下拖排 + 左滑渐红掀盖垃圾桶删除）与文件管理全视图（通过 `AgileSpringRowActionTarget` 保障 `ⓘ` 详情与 `⋯` 菜单精准响应且不阻断列表拖动）。
  - **全主题设置严格隔离与灵动精修**：触感统一默认满载强度并去除全主题强度滑条，`hapticEnabled` 迁入 `ThemeUiPrefs`（`ui.theme.<mode>.haptic_enabled` + `ui.theme_haptic_v2_migrated` 一次性迁移）；灵动 UI 设置移除无效点按封面切歌词开关、接入 `歌词动效速度` 并新增主题专属开关 `点击歌曲自动展开播放页`（`ui.theme.agile.auto_open_player_on_tap`）；用原始 `Listener` 重写播放页进度条完整支持相对/绝对/混合三种拖动模式；音乐圈展开/缩小按左右侧方向带动内部文字/图标错峰弹动，并通过稳定槽位 Key + 跑马灯 `340ms` 起步延时彻底根治上下切歌标题抽搐。
  - **歌词模式展开封面联动 + 60 FPS 全链路渲染优化**：歌词模式展开/收起将底栏胶囊、封面、播放图标与外圈进度环统一为一体弹性起落单元（展开 `-22dp` 轻跃 + `1.18×/1.10×` 呼吸 + `+8.5dp` 缓落缓冲、简洁态胶囊平滑从封面后方展开、修复飞行封面暗色遮罩 `Positioned.fill` 跳变）；资源控制台底层改用一次性 `0.25×` 截图预烘焙 `sigma=3.2` 高斯虚化 `ui.Image` + `RawImage.opacity` 单四边形淡入淡出（彻底消灭每帧全屏高斯模糊与 `49.8ms` 掉帧）、播放页提升背景/歌词舞台/控制条/飞行封面至独立 `RepaintBoundary` 消除全屏 `Opacity` 大 `saveLayer` 与每帧 60px 阴影重建、新增歌词行高跨挂载静态 LRU 缓存并预缓存 `720px` 封面。架构守卫、`flutter analyze` 0 issues、Flutter **83/83** 全绿、Redmi K20 Pro SurfaceFlinger 实测简洁态 7/8 场景锁定 `60.3 fps / 0 丢帧（max 16.6ms）`。

### 5.5 新机器首次拉取验活清单
- **工具链要求**：Flutter `stable`（≥3.47，本项目实测 `3.50.2`）、Rust `stable`（含 `aarch64-linux-android` + `clippy` + `rustfmt`，**不装 `armv7`**）、Android NDK（`android/app/build.gradle.kts` 当前固定 `ndkVersion = "30.0.16248370"`，若新机 NDK 版本不同可按需同步）、Android SDK `android-36`（`minSdk = 24`、`targetSdk = 34`）、`flutter_rust_bridge_codegen@2.13.0`。
- **首跑验活命令**：
  1. `flutter pub get`
  2. `powershell -ExecutionPolicy Bypass -File scripts/check-architecture.ps1`（Linux/macOS 用 `bash scripts/check-architecture.sh`）
  3. `cargo test --manifest-path rust/Cargo.toml --workspace`（预期 50/50 passed）
  4. `flutter test --no-pub`（预期 83/83 passed）
  5. `flutter analyze --no-pub`（预期 0 issues）
- **关键坑点备忘**：
  - `rust/Cargo.toml` 同时承担 Cargo Workspace 根与 `rust_lib_windchime` 包角色（`cargokit` 硬要求），切勿拆分。
  - Rust 1.100+ 新增 lint：`clippy::chunks_exact_to_as_chunks`（用 `.as_chunks::<N>().0`）、`cargo::unused_dependencies`。
  - Flutter 3.50+ 统一 `import 'package:material_ui/material_ui.dart'`（禁止 `package:flutter/material.dart`）；`ReorderableListView` 使用 `onReorderItem`（替代已弃用的 `onReorder`）。
  - 本仓库采用 **Git SHA-256 对象格式**（64 位 commit hash），CI 中不能直接使用默认 SHA-1 初始化的 `actions/checkout@v4`，必须使用 `git init --object-format=sha256` 检出；Windows 上若 `build_script_build.exe` 报 `0xC0000142`，检查仓库目录 NTFS 完整性级别是否为 `Medium`；ADB 截屏禁止用 PowerShell `>` 重定向（会破坏 PNG），必须 `adb shell screencap -p /data/local/tmp/x.png && adb pull`。
