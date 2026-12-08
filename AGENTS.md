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

> **当前检查点（2026-12-08 22:53）**：**Phase 0（E1–E4）与三大后端门禁 G0（W1–W5）、G2（W6–W8）、G1（W9–W10）已全部通关并原子提交**（38/38 Rust 单测通过、0 clippy 警告、0 架构泄漏、FRB 零漂移、Android ARM64 Release APK 22.7MB 实编含 NDK `libaaudio.so` 链接通过）。
> **下次继续的精确入口**：**W11（G6a：Android 前台服务 + MediaSession 通知节流 + 音频焦点/拔耳机自动暂停）** → **W12（纯原生 Flutter 液态玻璃 Theme/光学原子组件/13条猫狐文案/Riverpod 7流状态）** → **W13（G3 四屏壳层 + 三态底座 + 12 态返回栈 + D7 搜索 + D9 多目录）** → **W14（G4 全手势矩阵 + 黑胶 360° 回正 + 双倍胶囊进度条 + 3 处触感）**。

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
| **G6a 后台骨架** | Android 前台服务 + MediaSession 骨架（必须在 G3 前置完成） | 🟡 **下一站（W11）** |
| **G3 壳层** | 四屏 + 三态底座 + 播放/队列/曲库/设置只读 + 12 态返回栈 + 最小搜索 | ⬜ 待启动（W12 基础层 → W13 壳层） |
| **G4 手感** | 手势矩阵全阈值 + 黑胶 360° 回正 + 双倍胶囊进度条 + 玻璃材质降级 + 3 处触感 | ⬜ 待启动（W14） |
| **G5 发烧** | DSD 多相 FIR 实时直解（0MB 缓存）+ 10 段 f64 平滑 EQ 引擎 + 采样率协商 | 🟡 Rust 内核与单测已落地（W9–W10），待真机实播与 CPU/频响验收 |
| **G6 产品壳** | 息屏 2h 0 xrun、通知节流、音频焦点/拔耳机暂停、冷启 <350ms、睡眠定时校验 | ⬜ 待启动 |
