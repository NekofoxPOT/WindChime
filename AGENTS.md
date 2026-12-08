---
description: WindChime（铃音 LinMusic）Rust + Flutter 重构项目持久记忆点、核心约束与当前工作内容。
---

# AGENTS.md — WindChime（铃音 / LinMusic）项目记忆点与工作台

> **最后更新**：2026-12-08（基于全套 `doc/01–08`、`[Archive] LinMusic/` 双端归档参考实现与 `D:\Project\WindChime` 本机实测）
> **冲突裁决规则**：一切设计规格冲突以 [`doc/08_Rust与Flutter重构实施规划书.md`](doc/08_Rust与Flutter重构实施规划书.md) §9 决策日志（D1–D10）为准；决策日志未覆盖的，回到 [`doc/README.md`](doc/README.md) 的「留魂换骨」矩阵。

---

## 一、项目记忆点（核心身份与「留魂换骨」原则）

- **产品本质**：「铃音（LinMusic）」是一台为本地无损/DSD 发烧友与手感控打造的、具有猫狐人文温度的**液态玻璃随身音乐机**（零云端、零广告、零推荐流）。
- **重构目标**：用 **Rust 核心引擎 + Flutter 原生 UI** 替代旧版「HarmonyOS/Android 宿主 + WebView + 3 iframe + 9 个冗余 JSON + 双端割裂音频管线」，实现**留魂换骨**。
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
- **D8 / D9（Android 现实约束）**：不承诺 bit-perfect，改为上报设备真实输出采样率；目录模型为「媒体目录（默认 `Download/铃音`）+ 导入沙盒」。
- **可读性拍板**：亮封面默认正文色采用 `rgba(0,0,0,0.55)`（可读优先），触控热区 ≥48dp，正文 ≥12sp。

### 不可逾越的工程红线
1. **音频回调硬实时铁律**：音频输出回调线程内严禁锁（`Mutex`）、堆分配、文件 I/O、日志与跨 FFI 调用，仅通过 SPSC `rtrb` 与原子量交互。
2. **强类型与边界铁律**：
   - `lin_bridge`（及桥入口）之外的领域 Crate **严禁** `use flutter_rust_bridge`，且公开 API 不得出现 Android 专属类型。
   - 消灭 `meta[0][5]`、字符串格式匹配、数字频道号、`_skip_next_render` 等脆弱约定。
3. **零 Base64 跨桥大图**：封面按 BLAKE3 哈希去重落盘两档 WebP（`128×128` 列表缩略 + `720×720` 播放高清），Flutter 侧直接 `FileImage` 读取。
4. **真虚拟化 + O(1) 换肤**：长列表一律使用 `SliverFixedExtentList` / builder；亮暗主题切换用 `ThemeExtension` + `AnimatedTheme`，禁止重建列表。
5. **手势精确保真与仲裁**：内容区**不做**横滑切页（仅底部导航图标区 `touchstart` 绝对吸附切页）；队列单手柄 8px 先分轴再锁定；Mini 条 500ms 长按 / 10px 死区 / ±50px 切歌；返回键严格按 12 态分层消费。
6. **测试与漂移守卫**：`lin_dsp` 等核心纯函数全覆盖 `cargo test`；每次修改 FFI 后必须重跑 codegen 并保证 `git diff` 零漂移。

---

## 三、仓库现状与环境记忆点（2026-12-08 实测）

### 代码基线
- 当前分支：`main`，已完成 `.gitignore` 补全（含 `*.so.*` 排除）、`doc/01–08` 全套策划与实施规划、`flutter_rust_bridge 2.13.0` 脚手架、`[Archive] LinMusic/` 双端参考归档与 `AGENTS.md` 地基整合。
- 业务代码现状：**零业务代码**（`rust/src/api/simple.rs` 仅含 `greet`/`init_app`，`lib/main.dart` 为演示页）；`cargo check --manifest-path rust/Cargo.toml` 实测通过（1.32s）。
- **包名迁移注意**：`doc/08` §4.6 计划将 `applicationId` 改为 `com.nekofox.linmusic`（与 `[Archive] LinMusic/AppScope/app.json5` HarmonyOS 原版 `bundleName` 一致），但实测 `[Archive] LinMusic/Build_with_Android/app/build.gradle.kts` 中 Android 移植版的 `applicationId` 为 `com.example.linmusic`。如涉及 Android 覆盖安装或直接读取旧版私有目录，需先确认包名策略。

### 本机环境实测状态（2026-12-08，`D:\Project\WindChime`）
- ✅ **仓库已迁至 NTFS 分区**：位于 `D:\Project\WindChime`（`D:` 为 `NTFS`，已消除此前 `E:` `exFAT` 分区限制）。
- ✅ **Rust 与 FRB Codegen 就绪**：`rustc 1.100.1` / `cargo 1.100.1`，`flutter_rust_bridge_codegen 2.13.0` 已安装于 `~/.cargo/bin`，与 `pubspec.yaml`（`2.13.0`）、`rust/Cargo.toml`（`=2.13.0`）三方版本完全一致；`cargo check` 通过。
- ⚠️ **Windows 开发者模式与插件符号链接待验证**：`windows/flutter/ephemeral/.plugin_symlinks` 目录存在但为空，需确认系统已开启 Windows 开发者模式并执行 `flutter pub get` + `flutter build windows --debug` 验证 Windows 开发靶场。
- 🔴 **Rust Android 交叉编译目标缺失**：`rustup target list --installed` 当前仅有 `x86_64-pc-windows-msvc`，缺少 `aarch64-linux-android`（以及 debug 多架构按需的 `armv7-linux-androideabi` / `x86_64-linux-android`）。
- 🟠 **Android SDK / NDK 版本对齐待确认**：
  - `ANDROID_HOME`（`D:\software_development_kit\Android`）当前已装 NDK `30.0.16248370` 与 `platforms/android-31`、`android-37.0`；Flutter 默认 `flutter.ndkVersion`（`28.2.13676358`）与 `android-36` 未安装，需决定补装或显式对齐配置。
  - 项目使用 Gradle `9.5.0` + AGP `9.3.1` + Kotlin `2.4.20`，需在 G0 实测 `rust_builder/cargokit/gradle/plugin.gradle` 兼容性（内含 `project.buildDir`、`tasks.create`、`applicationVariants` 等旧 API）。
- 🟠 **Flutter 位于 `master` 通道（`3.51.0-1.0.pre-417` / Dart `3.15.0-dev`）**：与 `doc/08` 的 `3.50.2 stable` 不一致，需决定是否切回 `stable`。
- 🟡 **Git 本机配置**：`D:/Project/WindChime` 目录属主为 `BUILTIN/Administrators`，当前用户触发 `dubious ownership`（需 `git config --global --add safe.directory D:/Project/WindChime`）；全局配置含无效项 `safe.directory=undefined` 且未设全局 `user.name` / `user.email`，建议一并整理。

---

## 四、当前工作内容与阶段目标（按执行顺序）

> `doc/08` §10 的前 3 项（`.gitignore`、参考实现归档、脚手架与文档、项目记忆地基提交）已完成。后续工作按以下队列推进：

### Phase 0 · 环境就绪（当前最高优先级阻塞项）
- [x] **E1a**：仓库已迁至 NTFS 分区（`D:\Project\WindChime`）。
- [ ] **E1b**：确认 Windows 开发者模式开启，执行 `flutter pub get` 验证插件符号链接生成，跑通 `flutter build windows --debug`。
- [x] **E2a**：已安装 `flutter_rust_bridge_codegen@2.13.0`（三方版本一致）。
- [ ] **E2b**：执行一次 `flutter_rust_bridge_codegen generate` 验证零漂移（`git diff --exit-code` 为空）。
- [ ] **E3**：安装 Rust Android target（至少 `rustup target add aarch64-linux-android`），对齐 Android NDK（补装 `28.2.13676358` 或验证已装 `30.0.16248370`）与 `platforms/android-36`；本机执行 `git config --global --add safe.directory D:/Project/WindChime`、清理 `safe.directory=undefined` 并设置全局 `user.name`/`user.email`。
- [ ] **E4**：决定 Flutter 是否切回 `stable` 通道，并连接 Android 真机（或启动 AVD）实测首次 `flutter build apk --debug --target-platform android-arm64`（验证 AGP 9.3.1 / Gradle 9.5 + cargokit 兼容性）。

### Phase 1 · G0 骨架与桥（当前目标门禁）
- [ ] **W1（原子提交）**：确认 Android `applicationId`（`com.nekofox.linmusic` vs `com.example.linmusic`），一次性完成工程改名（`windchime_tmp` → `lin_music`、`rust_lib_windchime_tmp` → `rust_lib_lin_music`）、`minSdk` 显式抬至 `26`、重跑 codegen 并全量编译通过。
- [ ] **W2（G0 Spike 1）**：引入 `rusqlite`（`bundled`），跑通 `flutter build apk --split-per-abi`，真机显示由 Rust 从 SQLite 读出的 10 行数据。
- [ ] **W3（G0 Spike 2）**：建立 10Hz `StreamSink` 长跑 30 分钟观测 Rust+Dart RSS 增长 `<5MB`。
- [ ] **W4**：落地 Cargo Workspace（`crates/lin_{dsp,audio,metadata,visual,library,core,bridge}` 空壳）+ CI Job A（`fmt` / `clippy -D warnings` / `cargo test` / `flutter analyze` / codegen drift 守卫）。
- [ ] **W5**：定稿 FFI 契约（DTO、7 条流、错误码、`generationId` 语义）。

### Phase 2 · 后续门禁总览（严格按门禁出口推进）
| 门禁 | 核心目标 | 当前状态 |
| :--- | :--- | :--- |
| **G0 骨架与桥** | 改名、`minSdk 26`、`rusqlite` bundled 交叉编译、10Hz 流稳定性、Workspace + CI | 🟡 待环境就绪后启动 |
| **G1 声音** | 解码线程 + `rtrb` 环形缓冲 + AAudio / `cpal` 输出 + Seek 世代号 + Gapless | ⬜ 未开始 |
| **G2 曲库与迁移** | SQLite WAL Schema v1 + 双级并行扫描 + 指纹/色彩/排序 + v0.8 两阶段迁移器与对账 | ⬜ 未开始 |
| **G6a 后台骨架** | Android 前台服务 + MediaSession 骨架（必须在 G3 前置完成） | ⬜ 未开始 |
| **G3 壳层** | 四屏 + 三态底座 + 播放/队列/曲库/设置只读 + 12 态返回栈 + 最小搜索 | ⬜ 未开始 |
| **G4 手感** | 手势矩阵全阈值 + 黑胶 360° 回正 + 双倍胶囊进度条 + 玻璃材质降级 + 3 处触感 | ⬜ 未开始 |
| **G5 发烧** | DSD 多相 FIR 实时直解（0MB 缓存）+ 10 段 f64 平滑 EQ 引擎 + 采样率协商 | ⬜ 未开始 |
| **G6 产品壳** | 息屏 2h 0 xrun、通知节流、音频焦点/拔耳机暂停、冷启 <350ms、睡眠定时校验 | ⬜ 未开始 |
