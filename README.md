<p align="center">
  <img src="assets/images/icon_round.png" width="96" height="96" alt="WindChime 铃音图标" />
</p>

<h1 align="center">铃音 · WindChime</h1>

<p align="center">
  <strong>一个普普通通的播放器</strong><br />
  基于 <strong>Rust 无锁音频内核 + 100% 纯原生 Flutter 液态玻璃 UI</strong> 打造的本地无损 / DSD 随身音乐机
</p>

<p align="center">
  <a href="https://github.com/NekofoxPOT/WindChime/actions"><img src="https://github.com/NekofoxPOT/WindChime/actions/workflows/ci.yml/badge.svg" alt="CI Status" /></a>
  <img src="https://img.shields.io/badge/Version-0.8.1-F4C6CE?style=flat" alt="Version 0.8.1" />
  <img src="https://img.shields.io/badge/Android-12%2B%20(arm64--v8a)-3DDC84?logo=android&logoColor=white" alt="Android 12+" />
  <img src="https://img.shields.io/badge/Flutter-3.50%2B%20Native-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Rust-Lock--Free%20DSP-DEA584?logo=rust&logoColor=black" alt="Rust" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="MIT License" /></a>
</p>

---

## ✨ 产品定位

**铃音（英文界面显示为 `WindChime`）** 是一台献给本地无损 / DSD 发烧友与手感控的**液态玻璃随身音乐机**：

- **纯粹本地**：零云端、零广告、零推荐流，只安静播好你硬盘里的每一首歌。
- **留魂换骨**：彻底告别旧版 WebView + 多 iframe 套壳与割裂音频管线，以 **Rust 7-Crate 音频与媒体库内核** + **100% 纯原生 Flutter 渲染管线** 从零重构，完整保真液态玻璃光学美学、果冻弹性物理手感与猫狐人文温度。

---

## 🎯 核心特性

### 1. 纯原生液态玻璃 UI 与 120fps 光学渲染
- **全屏专辑封面氛围画布**：`0–50px` 实时平滑调节模糊度（`TileMode.clamp` 恒定 `1.0x` 无边缘缩放跳变），基于封面 BT.601 亮度自动切换深/浅色前景与状态栏反色。
- **自适应二级毛玻璃**：当背景模糊度 `≤ 10px` 时自动为玻璃控件开启局部毛玻璃，并通过视口对齐预模糊层与滚动列表 `25px` 边缘羽化无缝共存；`> 10px` 时自动释放零额外模糊开销。
- **果冻弹性物理动效**：全局贯彻 `cubic-bezier(0.175, 0.885, 0.32, 1.275)` 果冻过冲曲线；暂停/切歌时黑胶封面自动沿最近路径 `360°` 回正后再舒展为圆角方形。
- **个性主题与双语支持**：标志性樱花粉 `#F4C6CE` 默认高亮色，内置 HSV 拾色器与当前封面三分主色推荐色板；支持**中文（铃音） / English（WindChime）**实时切换。

### 2. 四屏横向空间与高密度手势体系
- **四屏拓扑**：`播放列表` · `播放主界面` · `文件浏览` · `设置中心`，配合三态悬浮底座（单行 / 迷你控制栏 / 设置二级页自动下沉隐藏）与透明水滴透镜触底扫掠切页。
- **迷你栏复合手势**：左右滑动采用景深堆叠动效切歌；长按 `0.5s` 原地不抬手呼出全屏时间轴精调进度。
- **播放队列单手柄交互**：`8px` 位移先分轴再锁定——上下拖动触发 `250ms` 双向 FLIP 弹簧排序，向左滑动 `65px` 跟随独立圆形垃圾桶胶囊删除；点击顶栏快速平滑定位当前曲目。
- **3D 透视循环睡眠定时**：双滚轮支持 `10 / 30 / 60 / 120 / 180 / 360min` 快捷调节；持久化「播放完最后一首歌后再停止」开关，支持倒计时期间实时改写、尾音完整排空后停播、以及超时等待尾曲期间手动切歌自动取消计时。

### 3. Rust 无锁三段式硬实时音频内核
- **零锁音频回调**：`[控制命令] --mpsc--> [独立解码 / 重采样 / 10段EQ线程] --rtrb SPSC--> [实时音频输出回调]`，音频回调线程严禁锁、堆分配、I/O 与跨 FFI 调用。
- **广泛无损 & 原生流式直解 DSD**：通过 Symphonia + 自研多级 FIR 解调器原生支持 `FLAC / WAV / ALAC / AAC / MP3 / OGG / AIFF / PCM` 及 `.dsf / .dff`（DSD64 / DSD128 / DSD256 实时流式直解，**零临时 WAV 缓存**）。
- **Android 双原生后端实时热切**：默认 **AAudio** 低延迟输出，支持在设置页一键无中断切换至 **OpenSL ES**；内置通话/音频路由断开自愈看门狗与 `5ms` 防爆音微淡入淡出。
- **发烧与系统集成**：`< 3s` Gapless 无缝预加载、连续 3 次解码失败熔断保护、完整 Android 锁屏与控制中心 `MediaSession` 5 键控制（`播放模式 - 上一首 - 播放/暂停 - 下一首 - 喜欢`）、蓝牙/有线耳机拔出自动暂停与线控单/双/三击。

### 4. 高性能 SQLite (WAL) 媒体库引擎
- **自由多目录管理**：支持同时添加多个本地音乐文件夹，Rayon 多线程增量/完整扫描，原生解析 UTF-8 / GB18030 编码的 `.m3u` / `.m3u8` 播放列表。
- **BLAKE3 复合内容指纹**：歌曲文件重命名或移动目录后，「我的喜欢」依然稳固关联不丢失。
- **10 维自由定制分类**：所有歌曲、文件夹、播放列表、我的喜欢、歌手、专辑、专辑歌手、流派、Hi-Res、DSD，支持自由开关与拖拽排序；内置真自然数 + 汉语拼音排序键与两档 WebP 磁盘封面缓存（`128×128` + `720×720`，零 Base64 跨桥）。
- **崩溃安全状态恢复**：离散操作即时落盘 + 每 10 秒自动持久化队列与播放进度快照，冷启动无缝续接上次听歌现场。

---

## 🏗️ 工程架构

```text
Flutter UI (100% Native Widgets + Riverpod 3 + ThemeExtension)
  │
  ├── MethodChannel / EventChannel ──► Android Kotlin Host (WindChimePlaybackService / AudioFocus / OEM Volume)
  │
  └── flutter_rust_bridge v2 (强类型 Commands + 7 条响应式 StreamSink 事件流)
        │
        └── rust_lib_windchime (FFI 入口 & EngineRuntime 状态机)
              └── windchime_bridge (薄适配层)
                    ├── windchime_dsp       # f64 双二阶 10 段 EQ、多级 FIR DSD 解调、重采样、5ms 微淡入淡出
                    ├── windchime_audio     # 无锁三段式引擎、rtrb SPSC 环、AAudio / OpenSL ES / cpal 输出
                    ├── windchime_metadata  # Symphonia / Lofty / DSF / DFF 元数据与 BLAKE3 复合指纹
                    ├── windchime_visual    # BT.601 封面亮度、三分主色提取、两档 WebP 磁盘缓存
                    ├── windchime_library   # SQLite WAL Schema、DAO、Rayon 扫库、M3U 解析、自然+拼音排序
                    └── windchime_core      # Fisher-Yates 洗牌与队列导航、3 次失败熔断器、迁移器
```

> **架构边界守卫**：6 个领域 Crate 严禁依赖 `flutter_rust_bridge` 或 Android 专属类型，`pubspec.yaml` 严禁引入任何 WebView 依赖，由 `scripts/check-architecture.{ps1,sh}` 与 CI 强制门禁校验。

---

## 📁 目录结构

```text
WindChime/
├── lib/                        # 100% 纯原生 Flutter 前端代码
│   ├── main.dart               # 应用入口与 RustLib 初始化
│   ├── app/
│   │   ├── platform/           # Android 宿主通道（MediaSession、系统音量、目录选择）
│   │   ├── shell/              # 四屏主壳、三态浮动底座、12 态返回导航栈、确认弹窗
│   │   ├── state/              # Riverpod 3 状态切片（含独立 5Hz 进度隔离）
│   │   ├── theme/              # 液态玻璃光学 Token、果冻曲线、猫狐语料、中英双语表
│   │   └── widgets/            # 玻璃容器、视口预模糊层、触控按钮、胶囊进度条、跑马灯等
│   ├── features/
│   │   ├── player/             # 播放页、黑胶旋转回正、音量胶囊、睡眠定时弹窗
│   │   ├── queue/              # 虚拟化播放列表（FLIP 排序 & 左滑弹簧删除）
│   │   ├── library/            # 10 维曲库横滑卡片、目录面包屑、标签编辑器、曲目详情
│   │   ├── settings/           # 三列水平滑轨设置中心、HSV 拾色器、目录与扫描管理
│   │   └── onboarding/         # 4 步液态玻璃首次欢迎引导流
│   └── src/rust/               # flutter_rust_bridge 自动生成的强类型 Dart 绑定
├── rust/                       # Rust Cargo Workspace（音频与曲库核心）
│   ├── src/                    # FFI 入口 Crate（api/dto, streams, commands, runtime）
│   └── crates/                 # 7 个分层 Crate（dsp / audio / metadata / visual / library / core / bridge）
├── rust_builder/               # Cargokit Flutter FFI 原生构建插件
├── android/                    # Android 12+ (API 31) Kotlin 宿主与资源
├── windows/                    # Windows 桌面开发靶场壳层
├── assets/images/              # 封面占位图与品牌图标资源
├── test/                       # Flutter 单元测试与交互/光学 Widget 测试
├── scripts/                    # 架构边界守卫脚本与上游参考拉取脚本
├── doc/                        # 完整设计策划书与重构架构规格（01–09）
└── [Archive] LinMusic/         # 历史 HarmonyOS / Android 原版参考归档快照
```

---

## 🛠️ 开发与构建指南

### 环境要求

| 工具 | 推荐版本 / 说明 |
| :--- | :--- |
| **Flutter** | `3.50.2+`（`stable` 通道，Dart `3.14.2+`） |
| **Rust** | `stable`（含 `rustfmt`、`clippy` 与目标 `aarch64-linux-android`） |
| **Android SDK / NDK** | `compileSdk 36`、`minSdk / targetSdk 31`、NDK `r27+`（默认 `30.0.16248370`，可通过环境变量 `ANDROID_NDK_VERSION` 覆盖） |
| **JDK** | Java `17` / `21` |
| **FRB Codegen**（修改 FFI 时） | `flutter_rust_bridge_codegen 2.13.0` + `cargo-expand` |

### 常用开发命令

```powershell
# 1. 安装 Dart 依赖
flutter pub get

# 2. 架构边界守卫（检查零 FRB 泄漏 / 零 WebView）
powershell -ExecutionPolicy Bypass -File scripts/check-architecture.ps1
# Linux / macOS: bash scripts/check-architecture.sh

# 3. Rust 格式、静态检查与全工作区单元测试
cd rust
cargo fmt --all -- --check
cargo clippy --workspace --all-targets -- -D warnings
cargo test --workspace
cd ..

# 4. Flutter 静态分析与单元测试
flutter analyze --no-pub
flutter test --no-pub

# 5. 修改 Rust FFI 接口后重新生成 Dart 绑定
flutter_rust_bridge_codegen generate
```

### 构建 Android ARM64 安装包

```powershell
# Debug 包
flutter build apk --debug --target-platform android-arm64

# Release 包（约 27 MB，arm64-v8a）
flutter build apk --release --target-platform android-arm64
```

#### 正式发布签名配置（本地不进 Git）

在 `android/` 目录下新建被 `.gitignore` 忽略的 `android/key.properties`（无该文件时会自动回退 `debug` 签名以兼容本地开发与 CI）：

```properties
storeFile=WindChime_lin.jks
storePassword=你的密钥库密码
keyAlias=你的密钥别名
keyPassword=你的密钥密码
```

> `storeFile` 同时支持绝对路径、相对 `android/` 路径以及相对 `android/app/` 路径。`*.jks`、`*.keystore` 与 `key.properties` 均已加入忽略规则，请务必离线妥善备份密钥文件。

### Windows 开发靶场构建

```powershell
flutter build windows --debug
```

---

## 📚 设计与架构文档

完整的产品策划、视觉光学公式、手势物理学、音频内核与架构实施规范位于 [`doc/`](doc/README.md)：

- [设计策划书总目录](doc/README.md)
- [01 · 产品定位与人文灵魂策划书](doc/01_产品定位与人文灵魂策划书.md)
- [02 · 液态玻璃 UI 美学与动效设计规范](doc/02_液态玻璃UI美学与动效设计规范.md)
- [03 · 空间交互与核心手势体验策划书](doc/03_空间交互与核心手势体验策划书.md)
- [04 · 音频内核、DSD 与 DSP 引擎设计策划书](doc/04_音频内核、DSD与DSP引擎设计策划书.md)
- [05 · 媒体库索引、元数据与原生算法策划书](doc/05_媒体库索引、元数据与原生算法策划书.md)
- [06 · 历史代码审阅与架构债务清单](doc/06_历史代码审阅与架构债务清单.md)
- [07 · Rust 与 Flutter 重构总体架构与实施路线图](doc/07_Rust与Flutter重构总体架构与实施路线图.md)
- [08 · Rust 与 Flutter 重构实施规划书](doc/08_Rust与Flutter重构实施规划书.md)
- [09 · FFI 契约与事件流规范](doc/09_FFI契约与事件流规范.md)

---

## 🐾 制作与交流

- **共同制作**：笙尘 × 洛铃（Build with "Nekofox POT" and "Nekofox LIN"）
- **加入唠嗑组织**：QQ 群 `1080024537`
- **开源协议**：本项目基于 [MIT License](LICENSE) 开源

```text
╱|、
(˚ˎ 。7
  |、˜〵
  じしˍ,)ノ
```
