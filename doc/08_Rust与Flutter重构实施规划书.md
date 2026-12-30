# 08 · 铃音 LinMusic Rust + Flutter 重构实施规划书

> **状态**：v0.1 评审稿 ｜ **日期**：2026-12-08 ｜ **作者**：项目负责人 + 产品方案评审团
> **输入**：`doc/01–07`（既定规格，不推翻）＋ `LinMusic_with_Android/`（已上线 HarmonyOS+WebView 版的 Android 移植，作为参考实现）＋ 仓库实测
> **读者**：作者本人、后续协作者、未来的自己

---

## 0. 一页摘要

**要做什么**：把已经上线的「铃音 LinMusic」（HarmonyOS + WebView + C++ FFmpeg 内核）重写为 **Rust 音频/数据内核 + Flutter 原生壳**。目标不是做一个新播放器，而是**让同一颗灵魂换一副更好的骨**。

**交付面（本规划的决定）**：

| 平台 | 定位 |
|---|---|
| Android | **v1 唯一交付平台** |
| Windows | **仅开发靶场**（`flutter run -d windows` 跑内核逻辑与布局，不发布） |
| iOS / macOS / Linux | 不做 |
| HarmonyOS | 本期不考虑（用户已明确） |

**四条不可动摇的成功定义**（其余都是加分项）：

1. **能替代**：连续 14 天只用新版听歌，0 次因功能缺失回退旧版。
2. **能迁移**：旧版收藏 / 队列 / 播放进度 / 主题色 100% 带过来，零丢失。
3. **能保真**：四屏 + 三态底座 + 果冻曲线 + 黑胶回正 + 全屏模糊封面，视觉与手感经并排录屏比对通过。
4. **不倒退**：旧版能播的格式（含 DSD）新版都能播；旧版能后台播放，新版也能。

**组织方式**：**不排周数、不估工期**，改为 **7 道能力门禁（G0–G6）**。每道门禁的出口是一组可在真机上观测、可勾选的验收项；上一道不过，不进入下一道。

**当前起点（实测）**：flutter_rust_bridge 脚手架健康——`cargo check` 通过、`flutter analyze` 无问题、codegen 2.13.0 与依赖版本一致；但业务代码为零，`rust/src/api/simple.rs` 里只有一个 `greet` 示例。**真正的成本在新写的内核与 60–80 个 Flutter widget，不在脚手架。**

**三件最可能让项目翻车的事**：

1. cargokit + NDK + bundled SQLite 的首次交叉编译（G0 就会撞上）。
2. 玻璃质感在 Flutter 上降级成「半透明纯色」，灵魂没了（G3/G4）。
3. 迁移丢数据，老用户打开新 App 看到空收藏，直接卸载（G2）。

---

## 1. 目标与非目标

### 1.1 真实目的一共三层，只有第一层是刚需

| 层 | 内容 | 性质 |
|---|---|---|
| 修硬伤 | 双端音视频割裂；DSD→WAV 每首 677MB 缓存；WebView 3000 首卡死；9 个 JSON + `meta[0][5]` 魔法下标；实时回调里做 I/O 与锁 | **必须** |
| 提质 | 把「手感 + 光学」从 WebView 妥协版升级为旗舰版——这是产品唯一不可复制的护城河 | **高价值** |
| 平台化 | 4 种 UI 形态、5 端覆盖、歌词/EQ 生态 | **期权，本期不兑现** |

### 1.2 非目标（写下来是为了以后不被自己推翻）

- 不做新形态播放器、不做推荐流、不做云同步、不做社区。
- 不做 `ui_mode` 1/2/3（见 §2.4）。
- 不做 HarmonyOS / iOS / macOS / Linux 发布。
- 不做 AutoEQ 导入、逐字歌词、横屏双栏、桌面版发布。
- 不为「支持格式数量」「平台数量」「UI 形态数量」设任何 KPI——这三项在本案里是虚荣指标。

### 1.3 三条裁决规则（以后任何新需求都套用）

1. **旧版日常用得到的 → 必达**；旧版从未上线的 → 不进 v1，无论多诱人。
2. **保真的是交互与视觉，不是行为缺陷**。排序乱序、`1:60`、通知刷屏必须在 v1 顺手修掉，不能「为了 1:1」移植过来。
3. **v1 不允许出现任何「用户需要学习的新概念」**。内核选择、DSD 转码说明、`ui_mode` 这类技术选择题全部消失，而不是换个名字保留。新概念计数 = 0 是硬指标。

---

## 2. 范围：必要 / 推荐 / 延后

### 2.1 必要（缺一项就不能替代旧版）

| # | 能力 | 为什么必要 | 证据 |
|---|---|---|---|
| A1 | 曲库扫描（快速增量 + 完整重建）+ 9 维分类 | 日常入口，旧版已交付 | `glass_ui/files/index.html` 九个 `data-type`；`songs_get_functions/` 9 个文件共 2769 行 |
| A2 | 播放闭环（播放/暂停/上/下/seek/音量）+ 4 种播放模式 | 核心用途 | doc/03、doc/04 |
| A3 | Gapless + 44.1/48 同族倍率重采样 | 旧版已有，丢失即音质回退 | doc/04 |
| A4 | DSD 直解（DFF/DSF，含尾部 ID3） | **旧版能播新版不能播 = 直接不可替代** | `DsdDecoder.kt`（14.2KB）、doc/04 |
| A5 | 队列（增/删/排序/当前项高亮） | 长按与滑动全依赖它 | doc/03 8px 分流 / 65px 删除 |
| A6 | 我的喜欢（跨重启持久） | 用户唯一自己积累出来的数据 | `AudioPlayer.kt` `like.json` 读写 |
| A7 | 睡眠定时 + 连续 3 次失败熔断 | 交互契约，也是「不静默失败」的承诺 | doc/04；文案 `ΩДΩ 罢工了！` |
| A8 | 媒体会话 / 通知栏 / 锁屏控制（节流，非 250ms 刷屏） | 后台听歌的必要条件 | doc/06 P1 首条 |
| A9 | 液态玻璃三件套：全屏模糊封面 + `#F4C6CE` 映射 + 1px 冰白三层内发光 + `L>128` 反色 | **「魂」的本体** | doc/02；`play_taskbar_index.html` `bg_blur_overlay` |
| A10 | 三态 Taskbar（50 / 105 / hidden）+ 四屏拓扑 + 返回分层消费 | 空间模型即产品性格 | doc/03；`taskbar/js/function.js` 位移逻辑 |
| A11 | 旧数据迁移（4 份小文件） | 收藏丢失 = 用户立刻回退旧版 | §6.2 |
| **A12** | **搜索（最小实现：标题/歌手/专辑单字段 LIKE）** | 旧版**完全没有搜索**（全库 grep 0 命中）；散装曲库在第 5–7 步无路可走，属「任务不可完成」而非「体验不佳」。成本约 1 条 SQL + 1 个输入框，是唯一值得新增的能力 | UX 报告 H1；`glass_ui/` grep `search` 无结果 |

### 2.2 推荐（低成本 × 高感知，能进就进）

| # | 能力 | 依据 |
|---|---|---|
| B1 | Hi-Res / DSD 徽章与筛选 | 后端早已实现、前端零消费：`ark_bridge.js` 已暴露 `getHrSongs/getDsdSongs` |
| B2 | 封面三分主色推荐色板 | 同上，`get_pixel_dominant` 已存在 |
| B3 | 自然排序（数字块比较） | 旧版 `NativeUtils.kt` 按码点比较，`10.mp3` 排在 `2.mp3` 前 |
| B4 | 时间进位修正 | 旧版 `(time % 60000)/1000` 四舍五入 → `1:60` |
| B5 | 首启「选择音乐文件夹」（SAF） | 旧版目录写死 `Download/铃音`，无引导，新用户首启断点 |
| B6 | 触感反馈 3 处（切歌 / 删除到位 / 长按到位） | 旧版 0 处 `vibrate`，属净增体验，只做 3 处控制不确定性 |

### 2.3 延后（明确不进 v1，给出触发条件）

| # | 能力 | 版本位 | 触发条件 |
|---|---|---|---|
| C1 | 10 段 EQ **界面** + Preamp | R3 首项 | biquad 引擎随 DSP 链先内建（flat 即可），UI 单独排 |
| C2 | AutoEQ `.txt` 导入 | C1 之后 | 必须先有 C1 |
| C3 | 基础 LRC 歌词（内嵌 SYLT/USLT → 同名 .lrc/.ttml） | R3 | 旧版完全没有歌词，属新增 |
| C4 | 逐字歌词 / 双语合并 | R4 | 依赖 C3 |
| C5 | `ui_mode` 1/2/3 | 不排期 | 见 §2.4 |
| C6 | 桌面端**发布** | 不排期 | 桌面只做靶场 |
| C7 | 多根目录 / 外部歌曲深度整合 | R2 | 受 Android 分区存储约束（§8 R4） |
| C8 | 「播放最多」维度 | 永不 | 旧版只有注释代码，从未上线 |
| C9 | APE / WV / WMA 解码 | R1.1 | `ape-decoder` 可用但需独立兼容层；WMA 无成熟 Rust 实现 |
| C10 | DST（`.dst`） | R2+ | 现有 crate 0.1.0、27 次下载，不可作交付依赖；检测到则提示不支持 |

### 2.4 明确砍掉的 5 项（及证据）

1. **`ui_mode` 1/2/3**：原版 `ui.ets` 中 `==1/2/3` 三个分支是空 `{}`，Android 侧 `GlobalConfig.kt` 也只存不用。四套皮肤 = 4 倍 UI 与手势维护，而用户从未见过任何一套。**v1 只有液态玻璃一种形态；这个词不进入用户可见文案。**
2. **用户可见的「双内核」**：旧版把它做成首启第 2 步（`StartFlow.kt` 的「系统 / 风铃」）和设置独立页，并配 DSD 转码说明弹窗——这是把**技术风险控制手段误当成了用户功能**。Rust 之后内核唯一，回退降级为高级设置里的「输出后端」，且不出现在引导里。附带收益：首启 4 步 → 3 步。
3. **第二交付平台**：每多一个平台 = 媒体会话 + 后台保活 + 权限 + 音频后端 + 打包签名，全是「骨」不是「魂」。
4. **AutoEQ**：依赖链 AutoEQ → EQ UI → EQ 引擎，而旧版 EQ 连 UI 都没接通（全量 grep 只有 `requestAnimationFrame`）。对没人用过的功能做导入解析，是自我服务。
5. **逐字歌词（连基础歌词一起后置）**：旧版 grep `lrc|lyric|歌词|710|711` 零命中。它是零基础新功能，不是回归项。

---

## 3. 能力门禁 G0–G6（替代周数）

> 门禁的核心不是「做完」，而是「**被观测到**」。每项必须给出可执行命令、设备、数据集与通过条件；不接受「完成度 80%」。

| 门禁 | 内容 | 退出标准（可观测） |
|---|---|---|
| **G0 骨架与桥** | Cargo workspace 落地；`minSdk 26`；`rusqlite` bundled；FRB 生成 + CI drift 检查；包名/工程名改造 | ① 真机显示「由 Rust 从 SQLite 读出的 10 行」；② 一条 10Hz `StreamSink` 连续 30 分钟，Rust+Dart RSS 增长 <5MB；③ `flutter build apk --split-per-abi` 出 arm64 包并安装成功；④ CI 重跑 codegen 后 `git diff --exit-code` 为空 |
| **G1 声音** | 解码线程 + 环形缓冲 + AAudio sink（cpal 桌面 sink）+ seek 世代号 | ① 44.1k FLAC 连续 30 分钟 `xrun_count == 0`（计数来自 Rust 回调）；② 100 次随机 seek 无爆音、无缓冲泄漏；③ gapless 专辑整轨无间隙（<3s 预载生效）；④ 上报的「设备实际输出采样率」与系统一致；⑤ 同一份代码在 Windows `cpal` 可播 |
| **G2 曲库与迁移** | 双级扫描 + 指纹 + 分组 SQL + 封面/色彩 + **v0.8 迁移器** | ① 5k 文件首扫可取消、可续；② 二次扫描解码次数为 0（计数器）；③ 分组列表单次查询 <100ms 且不加载全表；④ 迁移在 3 个 fixture 上与旧版对账一致（红心数、队列顺序、歌单成员、`active_color`/`highlight`/`blur`）；⑤ 损坏 JSON 不导致启动失败 |
| **G3 壳层** | 四屏 + 三态 Taskbar + 播放页 + 队列页 + 曲库列表 + 设置只读 | ① 与旧版三态截图并排比对（人工签署）；② 5k 行滚动掉帧 <0.5%（DevTools）；③ 12 种嵌套状态按返回 100% 只关当前层不退出 App；④ 换肤只刷主题不重建列表（widget rebuild 计数验证） |
| **G4 手感** | 手势矩阵 + 黑胶 + 双倍胶囊进度条 + 触感 | ① doc/03 阈值逐条勾选（10px / 500ms / 50px / 8px / 65px / 150ms / 45px）；② 黑胶 22.5°/s、暂停先回正 360° 再变方，时序正确；③ 材质 A/B/C/D 在 `blur` 0/10/50 三档都有降级路径 |
| **G5 发烧** | DSD 多相 FIR + 10 段 EQ（引擎）+ 采样率协商 | ① DSD64 播放 2 分钟 CPU <15%、额外磁盘 0MB；② EQ 频响与旧 `BiquadEq.kt` 扫频对比 ±0.5dB；③ 系数切换无咔哒（10ms 平滑）；④ 关闭 DSD 支持时降级 PCM 且不崩 |
| **G6 产品壳** | 前台服务 + MediaSession + 通知 + 音频焦点/耳机 + 冷启 | ① 息屏 2 小时仍在播（xrun=0）；② 通知/锁屏控制延迟 <300ms；③ 来电 duck/pause 恢复正确；④ 拔耳机暂停；⑤ 冷启中位数 <350ms（3 次）；⑥ 睡眠定时后台不漂移 |

**依赖顺序**：`G0 → G1 ∥ G2 → G6a（前台服务骨架，必须先插） → G3 → G4 → G5`。
G6 的完整验收放在最后，但**前台服务骨架必须在 G3 之前做完**，否则 G3 的「息屏播放」根本无从测起。

---

## 4. 架构与 FRB 契约

### 4.1 分层

```
Flutter (Dart)
  ├─ Presentation: 4 屏 + Taskbar + 材质组件 + 6 微交互
  ├─ State: Riverpod（不引入第二套状态库）
  └─ bridge/（FRB 自动生成，不手改）
        ⇅  Future<T> 命令 + StreamSink<T> 事件 + 磁盘路径传封面
Rust
  └─ lin_bridge（唯一 FRB 可见层：DTO / 命令 / 流装配）
        ⇅
     lin_core / lin_audio / lin_dsp / lin_metadata / lin_library / lin_visual
        ⇅
     SQLite(WAL) · 文件系统 · Oboe/AAudio · cpal(桌面) · lofty · symphonia
```

### 4.2 Rust 目录（先垂直切片，再横切拆 crate）

```
rust/
  Cargo.toml                  # workspace 根 + 桥 crate（cargokit 构建入口）
  src/lib.rs                  # pub mod api; mod frb_generated;
  src/api/                    # 唯一 FRB 可见层
    dto.rs
    commands/{library,playback,settings,migrate}.rs
    streams.rs
  crates/
    lin_dsp/                  # 纯函数：biquad、多相 FIR、限幅、微淡入淡出 → cargo test 全覆盖
    lin_audio/                # engine 状态机 / decode(symphonia 注册表) / ring(rtrb) / sink{aaudio,cpal,null}
    lin_metadata/             # lofty、DSF 尾 ID3、外挂 cover、色彩、指纹、排序键
    lin_visual/               # 封面两档 webp、三色、模糊纹理生成
    lin_library/              # scan(rayon)、sqlite(dao/migrations)、grouping、playlist(m3u)
    lin_core/                 # 配置、错误码、迁移器(v0.8 → sqlite)、事件模型
    lin_bridge/               # DTO + 映射 + StreamSink 装配（唯一依赖 frb）
```

**三条铁律**（写成 CI 守卫，不靠自觉）：

1. `lin_bridge` 之外的 crate **不得** `use flutter_rust_bridge`。
2. 领域 crate 的公开 API 不出现 Android 专属类型，保证 `cargo test` 在 Windows 可跑（桌面靶场策略的前提）。
3. 命令按域拆文件，`api/mod.rs` 只做 `pub use`——旧版 44 个方法堆在 `ArkWebBridge.kt` 一个文件里，是反面教材。

### 4.3 事件流（7 条，替代旧的 `712~719 / 812` 频道号）

`playbackStateStream` / `nowPlayingStream`（带 `generationId`，杜绝亮暗配色乱序）/ `positionStream`（仅播放态 200ms）/ `queueStream`（`QueueDelta(Reordered|Removed)`）/ `sleepTimerStream`（1Hz）/ `libraryEventStream` / `toastStream`（结构化事件码 → 文案表映射，不传中文串）。

### 4.4 命令面收缩（旧 44 条 → 新约 30 条）

| 旧版 | 新版 | 处理 |
|---|---|---|
| `getPlayingMetaAsync` + `getImageAsync`（双回调） | `stream_now_playing()` | 合流，删 Base64 |
| `getPlayingTime`（JS 轮询） | `stream_position()` | 改推 |
| `getPlayingPlayList/Index/Status/PlayMode` | `stream_playback()` + `stream_queue()` | 合流 |
| `getAllSongs/LikeSongs/HrSongs/DsdSongs/DirSongs/ArtistSongs/AlbumSongs/AlbumArtistSongs/GenreSongs/PlayListSongs`（10 条） | `query_tracks(filter, page)` + `query_groups(kind, page)` | **10 → 2**，SQL 下推 |
| `scanData` | `start_scan(roots) -> job_id` + `stream_library_events()` + `cancel_scan()` | 可取消、可观测 |
| `saveData/loadData`（整块 JSON） | `get_setting(k)` / `set_setting(k,v)` + `stream_settings()` | 强类型 |
| `setPixelLightAsync/getPixelColorAsync/...`（3 条） | `get_cover_palette(track_id)` | 一次返回结构化三色 |
| — | 新增 `migrate_legacy(dir) -> MigrationReport`、`search_tracks(q, page)`、`import_m3u(path)` | 迁移可对账、搜索可测 |

### 4.5 关键依赖（已核验版本，2026-12）

| 用途 | 选择 | 备注 |
|---|---|---|
| 桥 | `flutter_rust_bridge = 2.13.0` | 与 codegen 2.13.0 一致 |
| 解码 | `symphonia 0.6.1` | FLAC/ALAC/MP3/AAC/M4A/WAV/AIFF/OGG-Vorbis，覆盖 99% 用户文件 |
| 标签/封面 | `lofty` | 含 DSF 尾 ID3 APIC |
| 数据库 | `rusqlite 0.43`（bundled）+ WAL | 单写线程 + 只读连接池 |
| 无锁环 | `rtrb` | SPSC，f32 交织，约 200ms |
| Android 输出 | **手写 AAudio `extern "C"`**（`oboe` 仅备选） | 避开 oboe-sys 的 cmake 交叉编译未知；`minSdk 26` |
| 桌面输出 | `cpal 0.18.2` | 仅靶场 |
| 重采样 | `rubato` | 同族倍率优先 |
| 并行扫描 | `rayon` | `min(cpus, 8)` |
| 指纹 | `blake3` | size + 前/中/末 16KB |
| 拼音 | `pinyin 0.11` | 排序键带 `sort_key_version` |
| 异步 | `tokio`（1Hz 定时、任务控制） | 不进音频回调 |

### 4.6 工程名改造（建议在第一次提交前一次性完成）

| 现在 | 改为 |
|---|---|
| `windchime_tmp` / `rust_lib_windchime_tmp` | `lin_music` / `rust_lib_lin_music` |
| `applicationId com.example.windchime_tmp` | `com.nekofox.linmusic`（与旧版包名一致，便于迁移与用户认知） |
| release 用 debug 签名 | 建正式 keystore（可延后，但要在首次分发前） |

改 `pubspec.yaml`、`main.dart` import、`flutter_rust_bridge.yaml`、cargokit 产物名、`frb_generated` 之后重跑 codegen。**这件事拖得越久越贵**，建议一个原子提交做完。

---

## 5. 视觉与交互保真清单

### 5.1 必须 1:1 的 4 个体验闭环（去掉即「不是铃音」）

| # | 闭环 | 旧版客观量（新实现验收线） |
|---|---|---|
| E1 | 封面即光源 + 黑胶 | 全屏封面 `blur(50px)`；黑胶 22.5°/s、16s 一圈；暂停先回正到 360° 倍数（`duration = |Δ|/90*0.5s`，≤1.0s）再变方 |
| E2 | 三态底座 + 图标区绝对吸附切页 | 50 / 105（50+5+50）/ hidden；**touchstart 即切页**，焦点延迟 100ms、`scale 1.25`；touchend 300ms 水珠归位。**禁止改成惯性横滑** |
| E3 | Mini 条三合一 | 500ms 长按 / 10px 点击死区 / ±50px 切歌 / 跟手限幅 ±150px；精调 `400px = 100%`，抬手一次性 seek；飞出-传送-滑入各 300ms |
| E4 | 队列单手柄 8px 分流 | 8px 先分轴再判；左滑 65px 删除 + `mediumImpact`；-120%/300ms → 150ms 后折叠 300ms；垂直 FLIP 排序 150ms 冷却 |

另外三处「看起来一样」才算过：**双倍胶囊进度条**（`width: r*200%; left: -r*100%`，消灭 <8% 圆角畸变）、**播放模式图标屏外飞入**（`left:-25vw`）、**右上角三态原位形变**（50×50 → 60%/20px → 90vw×84vh）。

### 5.2 必须修掉的 6 个可用性硬伤（借重构顺手治）

| ID | 问题 | 证据 | 新验收 |
|---|---|---|---|
| H1 | 无搜索 | 全库 grep 0 命中 | 30 首随机定位 ≤ 人工基线 1/3，成功率 10/10 |
| H2 | 手势零可发现 + 零触觉 | `StartFlow.kt` 只有 3 步，无手势教学；`vibrate/haptic` 0 命中 | 5 人无提示首用：90s 内完成「不离开播放页切下一首」≥4/5 |
| H3 | 返回栈只覆盖 5 态 | `back_gesture_signal()` 漏掉音量胶囊、拾色器、确认弹窗、详情卡、三点菜单、分类编辑器等 | 12 种状态逐一按返回：100% 只关当前层 |
| H4 | 8sp 文字 / 2.7:1 对比度 / 28dp 触控 | 规格行 `0.5rem`；`rgba(0,0,0,0.4)` 在亮封面合成后 ≈2.7:1；队列手柄 28×28 | 正文 ≥12sp、对比 ≥4.5:1、触控 ≥48dp；系统字体 200% 不截断 |
| H5 | 无加载/空/失败出口 | 队列无空态；无扫描进度 | 扫描有进度；空库给出下一步按钮；失败给「重试 / 跳过 / 原因」 |
| H6 | 路径即主键 | `like.json`/`play_list.json` 存绝对路径，改名即掉收藏 | 迁移后收藏/队列/进度/主题 100% 一致；文件改名不丢（新能力） |

> **视觉取舍先定死**：正文文字色默认用 `rgba(0,0,0,0.55)`（doc/02 自己也承认可调），并建立对比度校验用例；「艺术优先 vs 可读优先」的争议到此为止，可读优先。

### 5.3 手势仲裁表（Flutter gesture arena 必须显式定序）

| 区域 | 手势 | 优先级 / 规则 |
|---|---|---|
| 内容区 | **不做横滑切页** | 旧版内容区横滑无效（`touch-action:none`），只有图标区切页。照搬，避免与三处横滑打架 |
| 图标区 | 点/拖 → 最近图标绝对吸附 | 高于页面滚动；`touchstart` 生效 |
| 队列行 | 左滑删除 vs 垂直排序 | 8px 先分轴，分轴后锁定 |
| Mini 条 | 横滑切歌 vs 500ms 长按精调 | 长按计时器先于位移判定；位移 >10px 取消点击态 |
| 系统边缘 | 返回手势 | 只消费最内层；P1 上再返回退后台，不杀进程 |

### 5.4 文案与品牌

- 13 条颜文字语料、四行 ASCII 猫、「关于」彩蛋逐条迁移，缺一条即不通过。
- 文案全部抽成 key（即使 v1 只做中文），为将来 i18n 留口子。

---

## 6. 数据与迁移

### 6.1 Schema 增补（doc/05 基础上补 4 个工程字段）

| 字段 | 位置 | 为什么 |
|---|---|---|
| `sort_key_version` | `app_kv` | 排序算法/拼音库升级后，`sort_key` 需全表重建；没有版本号无法判断 |
| `scan_generation` | `app_kv` | 判断「本次没扫到」是删除还是漏扫，避免误删库 |
| `tracks.last_seen_gen` | `tracks` | 同上，增量扫描的删除判定 |
| `PRAGMA user_version` + 迁移表 | 数据库 | 迁移必须幂等、可回滚、可在 fixture 上重放 |

另两处修订：`favorites` 主键用 `content_fingerprint`（防移动丢红心），并保留 `path` 兜底列；`tracks.sort_key` 建索引（5k 行可无，5 万行会掉出红线）。

### 6.2 迁移范围：只迁 4 份，不迁 8 个缓存

旧版一共写 12 个 JSON。**8 个是扫描缓存**（`all_songs / artist / album / album_artist / genre / hr / dsd / meta_cache`），新版 rescan 可完整重建，**不迁**。

真正不可再生的只有：

| 文件 | 内容 | 迁移方式 |
|---|---|---|
| `like.json` | 绝对路径数组 | 路径 → `track_id` / `content_fingerprint` 映射 |
| `play_list.json` | 队列（绝对路径数组） | 同上，保留顺序 |
| `audio_player.json` | `[index, ms, playMode, timedMode, "complete"]`（size≥5） | 映射 index，恢复进度（`complete` 记 0） |
| `config.json` | `[version, playerMode, dsdSupport, uiMode]` | 只取 `dsdSupport`；`playerMode/uiMode` 作废（≠0 降级为 0） |
| `web_ui` 偏好 | `[active_color, highlight, blur]` | 直接进 `app_kv`（键名映射表见 §6.4） |

### 6.3 两阶段迁移流程（幂等、只读、可回滚）

```
1. 只读复制旧数据到临时区（原文件绝不改写）
2. 干跑：解析 + 统计 + 生成 MigrationReport（成功/失败/未知字段各多少）
3. 播种根目录（Download/铃音 + 外部沙盒）→ 触发一次完整扫描
4. 路径映射：path → (track_id, fingerprint)；映射失败的进 orphan 清单（不丢、不静默）
5. 导入 favorites / queue / playlist / 偏好（单事务）
6. 写 app_kv: migration_v08_done = 1, source_hash = <hash>
7. 二次启动检测到标记即跳过；失败则保持旧库可用并提示
```

**硬要求**：解析失败跳过并计数、不中断；损坏 JSON 不得导致启动失败；迁移报告写进应用数据目录，用户可导出。

### 6.4 迁移验收（对账表）

| 项 | 通过条件 |
|---|---|
| 收藏数 | 新旧完全相等（含 orphan 明细） |
| 队列顺序 | 逐项一致 |
| 当前曲目与进度 | 曲目一致，进度误差 <5s |
| 主题三件套 | `active_color` / `highlight` / `blur` 数值一致 |
| 幂等 | 连续跑两次，第二次 0 变更 |
| 失败注入 | 截断 JSON / 非法 UTF-8 / 不存在的路径 → 不崩溃、有报告 |

---

## 7. 测试与 CI

### 7.1 Rust

- `lin_dsp`：纯函数 100% 覆盖（EQ 频响、FIR 系数、限幅曲线、淡入淡出）。
- 解码：5–20KB 真样本（FLAC/MP3/M4A/DSF 各一）+ 程序化生成的正弦/方波，**不往仓库塞大二进制**。
- 迁移：3 个 fixture（正常 / 损坏 / 空库）跑对账。
- `cargo test` 必须在 Windows 与 Linux 都能跑（桌面靶场策略的验证）。

### 7.2 Dart

- widget 测试：4 材质 × 3 状态。
- golden：**只在单一 OS 跑**（跨平台字体/抗锯齿会假失败），首批 12–20 个关键态（亮/暗封面、blur 0/10/50、横竖屏）。

### 7.3 CI

| Job | 内容 |
|---|---|
| A | `cargo fmt --check` + `clippy -D warnings` + `cargo test`（全 workspace）+ `flutter analyze` + `flutter test` + **codegen drift**（重跑后 `git diff --exit-code`） |
| B | `flutter build apk --debug`（带 NDK / cargo / gradle 缓存） |
| C | `flutter build windows`（验证 cpal 路径与领域 crate 不破） |

音频正确性**不进 CI**：靠 G1 的人工清单 + Rust 侧 `xrun_count` 计数器。这是本项目的现实选择，不是偷懒。

### 7.4 真机手动清单（每项一条可勾选观测）

- 44.1k / 48k / 96k / 192k / DSD64 / DSD128 各播 2 分钟，记 `xrun_count`、CPU、RSS。
- 100 次随机 seek，记爆音次数。
- 息屏 2 小时，记是否断播。
- 5k 曲库滚动 60s，记掉帧率。
- 冷启 3 次取中位数。
- 12 种嵌套状态逐一按返回。

---

## 8. 风险登记

| # | 风险 | 触发 | 影响 | 对策 |
|---|---|---|---|---|
| R1 | cargokit + NDK 28 + bundled SQLite 首次交叉编译失败 | G0 首次 `build apk` | 全案卡住 | 先做最小 spike（只加 rusqlite 一个依赖 + 一次构建），通过再拆 crate |
| R2 | 玻璃质感降级为半透明纯色 | Flutter 无 Shader / 性能不足 | 「灵魂没了」，比旧版更差 | 第一版用**离屏预模糊纹理 + 静态高光**保底；GLSL 真折射仅作增强，失败可回退 |
| R3 | Android 无法保证 bit-perfect | AAudio 默认走 AudioFlinger 混音 | doc/04「Hi-Res 直出」卖点不可承诺 | v1 承诺「原生解码 + 上报设备实际输出采样率」，设置页显示真实值；文案同步改 |
| R4 | 分区存储 vs 任意多目录 | Android 11+ 非媒体目录受限 | doc/05「多根目录自由管理」降级 | v1 = 媒体目录（`Download/铃音`）+ 导入沙盒；自由目录延后 |
| R5 | 后台 isolate 与 FRB 共存 | 用 `audio_service` 后台 isolate | 通知栏控制失灵、状态流断 | 音频完全跑 Rust 原生线程，Dart 只做展示与命令转发；`position` 断线时 UI 本地插值 |
| R6 | Impeller/Skia 桌面 ≠ Android | 桌面先行验证布局 | 视觉返工 | 桌面只验证布局/逻辑/手势状态机；**视觉签署必须在 Android 真机** |
| R7 | 迁移丢数据 | 旧 JSON 半写坏（doc/06 P0-1 正是这个） | 口碑事故 | 只读原文件、失败跳过计数、干跑报告、可回滚 |
| R8 | APK 体积 40MB+ | 4 ABI × (Rust + SQLite) | 分发体验 | AAB 或 `--split-per-abi`；release 只出 `arm64-v8a`（+可选 `armeabi-v7a`） |
| R9 | 工程改名连锁 | 改 `applicationId` / crate 名 | 打乱所有分支 | 一次原子提交，放在功能开发之前 |
| R10 | 9 维分类若每维都定制 | 组件抽象失败 | 成本 ×5–9 | 1 个通用分组视图 + SQL 视图下推；先做 2 维验证抽象是否成立 |
| R11 | 无遥测 | 单人产品 | 所有「用户常用 X」都是假设 | 只做本地日志与迁移报告，不做上报；靠 5 人试用补证据 |
| R12 | 旧版「成品」含文档未记录行为 | 用户指出漏项 | 范围表漏项 | 范围表按「旧版每日必用路径」走查一遍再冻结 |

---

## 9. 决策日志

| ID | 决策 | 理由 | 可推翻条件 |
|---|---|---|---|
| D1 | v1 只交付 Android；Windows 仅靶场 | 单人多平台成本 3–5 倍，且「全平台一致」是期权 | 用户日常主力是桌面端 |
| D2 | `ui_mode` 只保留 0 | 1/2/3 原版为空实现，从未交付 | 证明原版有实现且作者日常在用 |
| D3 | 删除用户可见「双内核」概念，保留输出后端回退 | 技术风险控制不应变成用户选择题 | — |
| D4 | EQ 引擎先内建（flat），UI 后置到 R3 | 避免 DSP 链返工；旧版 EQ 无 UI | 若 UI 后置会逼引擎重构，则合并到 R3 |
| D5 | 歌词整体后置（基础歌词 R3） | 旧版零歌词，属新增 | — |
| D6 | 不迁移 8 个 meta JSON，靠 rescan 重建 | 它们是扫描缓存，可完整重建；迁移面因此从「大工程」降为「几十行」 | 发现 meta 含人工修改字段（改过的标题/封面绑定） |
| D7 | 搜索进 v1（最小实现） | 解决「任务不可完成」，成本 1 条 SQL + 1 个输入框 | 若搜索需要分词/拼音联想，则降为 R1 |
| D8 | 不承诺 bit-perfect，改为上报实际输出采样率 | Android 默认混音路径不可控 | 目标机型验证 AAudio EXCLUSIVE 可用 |
| D9 | 多根目录降级为「媒体目录 + 导入沙盒」 | 分区存储的硬约束 | 仅做 Android 10 以下（已由 2026-12-08 D9 修订解除，支持多本地文件夹） |
| D10 | 桌面不进交付，但领域 crate 必须跨平台可编译/可测 | 桌面是唯一高效的迭代靶场 | — |
| D20 | UI 设置（含主题色）按主题物理隔离（`ui.theme.<id>.*`）；头像归 `fluid_ui` 独有；震动封装为全局可复用调参组件/接口 | 主题色及外观/交互配置属于各主题独立审美与交互范式，严禁全局串味；头像属流体主题独有元素；震动属硬件调参，统一接口供各主题复用 | — |
| D21 | 播放内核与 UI 交互严格脱节，禁 `core→ui` 反向依赖与主题间横向依赖 | 保证未来接入新主题/插件化主题时零侵入核心音频与曲库引擎，实现即插即用 | — |

---

## 10. 第一批可执行任务（按顺序，不带日期）

1. **修 `.gitignore`**：加 `LinMusic_with_Android/build/`、`**/build/`、`**/local.properties`；确认 `rust/target/` 已忽略（`rust/.gitignore` 已有 `/target`）。
2. **决定参考实现的摆放**：源码保留（约 20MB），`build/` 一律不入库；或整体移到仓库外的 `reference/` 并记录上游 URL。
3. **首次提交脚手架**：`chore: flutter_rust_bridge scaffold`；顺手处理 README 的未提交修改。
4. **工程改名**（`lin_music` / `com.nekofox.linmusic`）+ 重跑 codegen + 全量编译。
5. **G0 spike**：加 `rusqlite`（bundled）→ `flutter build apk --split-per-abi` → 真机读 10 行。
6. **G0 spike 2**：加一条 10Hz `StreamSink`，跑 30 分钟看 RSS。
7. **建 workspace**：`crates/lin_*` 空壳 + CI Job A。
8. **写 FFI 契约文档**：DTO、7 条流、错误码、`generationId` 语义。
9. **写 Schema v1 + migration 框架**（`user_version`），用 3 个 fixture 跑通空库建表。
10. **写 `migrate_legacy` 迁移器**（先干跑 + 报告，不写入）。
11. **做旧版基线测量**（半天）：6 个任务脚本各 10 次 + 录屏，作为所有手感门槛的分母。
12. **Android 前台服务骨架**（G6a），先于任何 UI 精雕。

---

## 附录 A · 仓库现状核查（2026-12-08）

### A.1 Git

| 项 | 实测 |
|---|---|
| 分支 | `main...origin/main`，无领先/落后 |
| 提交数 | 1，`1ebbfbe Initial commit` |
| 已跟踪文件 | **2 个**：`LICENSE`、`README.md` |
| 工作区 | `README.md` 有未提交修改（`M`）；其余全部为未跟踪（`??`） |
| remote | `https://github.com/NekofoxPOT/WindChime` |

**问题（按严重度）**：

1. 🔴 `LinMusic_with_Android/` 目录 **368.6 MB**，其中绝大部分是 `build/` 产物；根 `.gitignore` 只忽略 `/build/`（根级），**不覆盖它**。直接 `git add .` 会把约 370MB 构建产物提交上去。
2. 🟠 `rust/` 目录 104.3 MB 是 `target/`，已被 `rust/.gitignore` 的 `/target` 正确忽略——无需处理，但不要在根 `.gitignore` 里再写错。
3. 🟠 `android/local.properties`、`LinMusic_with_Android/local.properties` 含本机 SDK 路径，未忽略。
4. 🟡 `windchime_tmp.iml` 已被 `*.iml` 忽略，正确。
5. 🟡 参考实现若长期留在仓库内，会持续干扰 `git status`、搜索与 IDE 索引；建议要么只留源码，要么移出仓库。

**建议**（未执行，等你确认）：先补 `.gitignore`，再分批提交——`chore: ignore build artifacts` → `chore: scaffold` → `docs: doc/01-08`。

### A.2 Flutter + Rust（flutter_rust_bridge）

| 项 | 实测 |
|---|---|
| `cargo check` | ✅ 通过，`Finished dev profile in 28.26s`（exit 0） |
| `flutter analyze --no-pub` | ✅ `No issues found!`（16.0s） |
| `flutter_rust_bridge_codegen --version` | ✅ `2.13.0`，与 `pubspec.yaml` 的 `flutter_rust_bridge: 2.13.0`、`rust/Cargo.toml` 的 `=2.13.0` 三方一致 |
| 工具链 | Flutter 3.50.2 stable（2026-12-04 构建）；cargo/rustc 1.99.1 |
| Rust 业务代码 | `rust/src/api/simple.rs` 仅 `greet` + `init_app`；`frb_generated.rs` 9.5KB |
| Dart 业务代码 | `lib/main.dart` 是 quickstart 演示页；`lib/src/rust/` 全为生成代码 |
| 构建链 | `rust_builder/cargokit` 完整（android/ios/linux/macos/windows 五套入口），`rust_builder/windows/CMakeLists.txt` 与 `linux/CMakeLists.txt` 存在 |
| Android 配置 | `applicationId com.example.windchime_tmp`；`minSdk = flutter.minSdkVersion`（需显式抬到 26）；release 仍用 debug 签名 |
| 桥接面 | `rust_input: crate::api` / `rust_root: rust/` / `dart_output: lib/src/rust` |

**结论**：脚手架**健康可用**，三方版本一致，生成的绑定能编译，cargokit 全平台壳齐备。距离「能跑业务」只差依赖与代码，不存在需要先修的脚手架债务——除了改名、`minSdk`、签名三件小事。

**尚未验证**（G0 要补）：真机 `build apk`、NDK 交叉编译 bundled SQLite、`StreamSink` 长跑、桌面 `flutter build windows`。

### A.3 旧版功能面（已读参考实现，作为范围基线）

| 项 | 数量/内容 |
|---|---|
| 桥接命令 | 44 个 `@JavascriptInterface`（`ui/ArkWebBridge.kt`） |
| 曲库维度 | 9 个 `get_*_songs`（`all / like / hr / dsd / dir / artist / album / album_artist / genre / playlist`）+ 文件夹 |
| 前端资产 | `.js` 44 个 / 292.6KB；`.css` 22 个 / 47KB；`.html` 5 个 / 62.8KB |
| 持久化 | 12 个 JSON（8 缓存 + 4 用户数据）+ `web_ui` 偏好 |
| 已实现但未接通 | HR/DSD 筛选、封面取色、EQ（双端无 UI）、`710/711` 歌词位 |
| 已声明但未实现 | `ui_mode` 1/2/3、逐字歌词、多根目录管理、横屏 |

---

## 附录 B · 术语表

| 术语 | 含义 |
|---|---|
| 留魂换骨 | 保留交互与视觉的本质，换掉 WebView/双端割裂/JSON 的数据骨架 |
| 三态底座 | Taskbar 的 single 50px / double 105px / hidden 三种形态 |
| 水珠 | 底座上的选中指示器，九层液态材质 |
| 双倍胶囊 | 进度条用 `width:200%` + 负偏移画圆角，避免小百分比畸形 |
| 二级毛玻璃 | `blur>10` 关闭全站 BackdropFilter；`blur<=10` 局部启用 |
| 世代号 | `generationId`，用于让 seek 与新状态流作废旧回调 |
| 门禁（G0–G6） | 以可观测能力为出口的阶段性验收，替代工期里程碑 |

---

*本规划书由 `doc/01–07` 的规格、`LinMusic_with_Android/` 的参考实现与 2026-12-08 的仓库实测合成。规格冲突时以本文 §9 决策日志为准；决策日志未覆盖的，回到 `doc/README.md` 的「留魂换骨」矩阵。*
