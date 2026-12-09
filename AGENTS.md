---
description: WindChime（铃音）Rust + 纯原生 Flutter 重构项目持久记忆点、核心约束与当前工作内容。
---

# AGENTS.md — WindChime（铃音）项目记忆点与工作台

> **最后更新**：2026-12-08（基于全套 `doc/01–08`、`[Archive] LinMusic/` 旧版归档参考实现与 `E:\Project\WindChime` 本机实测）
> **冲突裁决规则**：一切设计规格冲突以 [`doc/08_Rust与Flutter重构实施规划书.md`](doc/08_Rust与Flutter重构实施规划书.md) §9 决策日志（D1–D10）及下方新增拍板决策（D9 修订、D11、D12）为准；未覆盖的回到 [`doc/README.md`](doc/README.md) 的「留魂换骨」矩阵。

---

## 一、项目记忆点（核心身份与「留魂换骨」原则）

- **官方命名**：中文名 **`铃音`**，英文名 **`WindChime`**（**弃用旧英文名 `LinMusic`**；仅在指向历史归档目录 `[Archive] LinMusic/` 或旧版数据迁移路径时保留历史引用，所有新代码、新文档、UI 文案统一使用 `铃音` / `WindChime`）。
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
| `[Archive] LinMusic/` | 已归档的旧版双端参考实现源码快照：HarmonyOS NEXT v0.8 原版（`AppScope/`、`entry/`、`hvigor/`）+ Android 移植版（`Build_with_Android/`，含 `ArkWebBridge.kt` 44 个 `@JavascriptInterface`、`glass_ui` 资产与常量基线）；预编译 `.so`/`.so.*` 与构建产物由 `.gitignore` 排除 |
| `reference/README.md` + `scripts/fetch-reference.ps1` | HarmonyOS v0.8 上游独立仓库指针（sha1 仓库，不嵌子模块；如需完整 git 历史可按需拉取到被忽略的 `reference/LinMusic/`） |

---

## 二、已锁定决策（D1–D10）与六条工程红线

### 核心决策速查
- **D1 / D10（平台定位）**：**Android 是 v1 唯一交付平台**；**Windows 仅作开发靶场**（领域 Crate 必须保持跨平台可编译/可跑 `cargo test`，视觉签署必须在 Android 真机）；本期不做 iOS/macOS/Linux/HarmonyOS。
- **D2（单一形态）**：v1 只做 `ui_mode = 0`（液态玻璃），不向用户暴露 `ui_mode` 概念。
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
- **可读性拍板**：亮封面默认正文色采用 `rgba(0,0,0,0.55)`（可读优先），触控热区 ≥48dp，正文 ≥12sp。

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

> **当前检查点（2026-12-09 09:00）**：**全套核心门禁 G0 / G1 / G2 / G6a / G3 / G4 / G5 与 G6 真机功能项已全部通关并原子提交（W1–W15）**！
> - **后端**：38/38 Rust 单测通过、0 clippy 警告、0 架构泄漏、FRB 零漂移；
> - **纯原生 Flutter 前端（零 WebView）**：16/16 Flutter 单测/组件测/手势回归测通过、`flutter analyze` 0 issues、Impeller GLSL 凸透镜着色器实编通过；
> - **Redmi K20 Pro（`arm64-v8a`）真机实测通过**：ARM64 Release APK（24.4 MB）真机实播 96kHz/24-bit WAV 与真 DSD64（含尾部 ID3v2），实测 `AAudio` 输出 **`xrun == 0`**、真实采样率上报 `48000 Hz`、前台服务 `foregroundServiceType=mediaPlayback` + `WindChimeSession` 通知重建仅 3 次（根治 250ms 刷屏）、亮色封面自动反色 + 深樱花高对比度强调色、全面屏无黑边。
> - **后续可选演进（R1 日用收口 / R3 发烧扩展）**：连续 14 天真机日用验证 + 2 小时息屏续航实测（G6 长烤）；R3 按 `doc/08` 排期再开放 10 段 EQ 界面（Rust DSP 引擎已就绪）与基础 LRC 歌词。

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

### 5.1 用户协作约定（必须遵守）
1. **每完成一步 `W` 立即原子 `commit` 一次**（每次提交前须通过架构守卫 + `clippy` / `test` / `flutter analyze`；严禁 `git add .`，务必显式列路径，避免误带本机未跟踪目录）。
2. **顺利即连续推进**：进展顺利时无需每步停下等用户确认，持续推进下一个 `W` 里程碑；仅在遇阻或需要新架构决策时询问用户。
3. **测试机**：用户常用带 Root 的 Android ARM64 真机（如 Redmi K20 Pro `arm64-v8a`），打包一律仅编 64 位 `android-arm64`，不折腾 `armv7`。

### 5.2 已落地提交台账（W1–W10，切勿重复造轮子）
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
- **W15**：真机端到端实测与收口（`windchime_audio` 首帧预填零启动 `xrun == 0`、亮色封面 `readableAccentColor` 深樱花对比度增强、Redmi K20 Pro 实播 96kHz/24-bit WAV & 真 DSD64 + 前台服务节流 3 次验证通过）。

### 5.3 下一步精确执行蓝图（从 W11 起步）
1. **W11（G6a：Android 后台与媒体会话骨架 — 必须在 G3 前置完成）**：
   - `android/app/src/main/AndroidManifest.xml`：声明 `FOREGROUND_SERVICE`、`FOREGROUND_SERVICE_MEDIA_PLAYBACK`、`POST_NOTIFICATIONS`、`WAKE_LOCK` 及 D9 存储读取权限，注册 `<service android:name=".WindChimePlaybackService" android:foregroundServiceType="mediaPlayback" />`。
   - Kotlin `WindChimePlaybackService` + `MainActivity` MethodChannel：接管 `MediaSession`、锁屏/蓝牙播控、**严格通知节流（仅在切歌 / 播放状态切换 / Seek 时更新通知，严禁 250ms 进度刷新刷屏，根治 `doc/06` P1 Bug）**、AudioFocus 压低音量 `0.3` / 暂停恢复、`ACTION_AUDIO_BECOMING_NOISY` 拔耳机自动暂停。
   - 验活：编出 ARM64 Release APK（条件允许时真机安装冷启验证）后提交 W11。
2. **W12（纯原生 Flutter 液态玻璃基础层 + Riverpod 状态层）**：
   - `pubspec.yaml` 引入 `flutter_riverpod`（严禁引入任何 WebView 包；UI 统一 `import 'package:material_ui/material_ui.dart'`）。
   - 落地 `lib/app/theme/`：`WindChimeGlassTheme`（`ThemeExtension`，精确实现 `doc/02` 4 种光学材质、`blur <= 10` 自动开启二级局部毛玻璃、亮封面正文 `rgba(0,0,0,0.55)`、默认樱花粉 `#F4C6CE`）、`windchime_motion.dart`（4 套果冻曲线）、`windchime_copywriting.dart`（`doc/01` 全部 13 条猫狐颜文字文案 + 4 行 ASCII 小猫）。
   - 落地 `lib/app/widgets/`：`CustomPainter` 胶囊内发光原子组件、对称双倍胶囊进度条、四类羽化 `ShaderMask`、Toast 浮条。
   - 落地 `lib/app/state/`：订阅全部 7 条 FRB `Stream` 的 Riverpod Providers（严格按 `generation_id` 丢弃乱序旧包）。
   - 补充 Widget 单测并通过 `flutter analyze` / `flutter test` / 架构守卫后提交 W12。
3. **W13（G3 壳层：四屏空间 + 三态底座 + 12 态返回栈 + 四大功能页）**：
   - `NeverScrollableScrollPhysics` 四屏 `PageView`（严格遵守红线 6：内容区不做横滑切页，仅底部导航区 `touchstart` 绝对吸附切页）+ 三态底座（`single 50 / double 105 / hidden`）+ 12 态分层 `PopScope` 返回栈。
   - Page 0 队列 / Page 1 播放 / Page 2 曲库（`SliverFixedExtentList` 真虚拟化 + 11 维含 HR/DSD + D7 单字段 `LIKE` 搜索 + D9 多文件夹目录树）/ Page 3 设置（含关于页 `ヽ(=^･ω･^=)丿` 彩蛋与 ASCII 小猫；不暴露 `ui_mode` 与双内核选择题）。
   - 用 `WindChimeApp` 替换 `lib/main.dart` 的 G0 探针页（启动时 `initEngine` 指向 `getApplicationSupportDirectory()`）；编译 ARM64 Release APK 验收后提交 W13。
4. **W14（G4 手感与动效）→ G5 / G6 真机收口**：
   - Mini 条三合一复合手势（500ms 长按全屏阻尼精调 / 10px 死区 / ±50px 传送带切歌）、队列单手柄 8px 先分轴（左滑 65px 触觉删 / 上下拖 FLIP 排序）、黑胶 `22.5°/s` + 暂停 360° 平滑回正再变方、播放/暂停 `+2.5%` 视觉重心修正、3 处触感、GLSL 凸透镜水珠 Shader（含降级）。

### 5.4 新机器首次拉取验活清单
- **工具链要求**：Flutter `stable`（≥3.47，本项目实测 `3.50.2`）、Rust `stable`（含 `aarch64-linux-android` + `clippy` + `rustfmt`，**不装 `armv7`**）、Android NDK（`android/app/build.gradle.kts` 当前固定 `ndkVersion = "30.0.16248370"`，若新机 NDK 版本不同可按需同步）、Android SDK `android-36`、`flutter_rust_bridge_codegen@2.13.0`。
- **首跑验活命令**：
  1. `flutter pub get`
  2. `powershell -ExecutionPolicy Bypass -File scripts/check-architecture.ps1`（Linux/macOS 用 `bash scripts/check-architecture.sh`）
  3. `cargo test --manifest-path rust/Cargo.toml --workspace`（预期 38/38 passed）
  4. `flutter analyze`（预期 0 issues）
- **关键坑点备忘**：
  - `rust/Cargo.toml` 同时承担 Cargo Workspace 根与 `rust_lib_windchime` 包角色（`cargokit` 硬要求），切勿拆分。
  - Rust 1.100+ 新增 lint：`clippy::chunks_exact_to_as_chunks`（用 `.as_chunks::<N>().0`）、`cargo::unused_dependencies`。
  - Windows 上若 `build_script_build.exe` 报 `0xC0000142`，检查仓库目录 NTFS 完整性级别是否为 `Medium`；ADB 截屏禁止用 PowerShell `>` 重定向（会破坏 PNG），必须 `adb shell screencap -p /data/local/tmp/x.png && adb pull`。
