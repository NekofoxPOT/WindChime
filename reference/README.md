# 参考实现登记（Reference Implementations）

本仓库不嵌入「铃音 LinMusic」的 HarmonyOS 原版与 Android 移植版的完整快照，原因见下。需要对照实现时，用一条命令拉到 `reference/LinMusic/`（该路径已被 `.gitignore` 忽略）。

## 上游仓库

| 项 | 值 |
| :--- | :--- |
| 仓库 | <https://github.com/Nekofox-POT/LinMusic> |
| 用途 | 铃音 v0.8 原版：HarmonyOS NEXT（ArkTS + C++14 FFmpeg NAPI）+ 同一套 `glass_ui` WebView 前端 |
| 当前记录提交 | `7f3511ac1436e521364dd439905e9f62b8e587d3`（`新增透明度调节`） |
| 对象格式 | sha1 |

## 为什么不做成 git submodule

本仓库（`WindChime`）的对象格式是 **sha256**，而 `LinMusic` 是 **sha1**。git 不支持跨哈希算法引用子模块，`git submodule add` 会直接报：

```
error: cannot add a submodule of a different hash algorithm
```

这不是配置问题，是 git 的硬限制；把父仓库改成 sha1 需要删除 GitHub 上的 `WindChime` 仓库重建。

## 为什么也不直接拷贝进来

`LinMusic` 工作区约 **238MB**，其中约 **200MB** 是预编译的 FFmpeg 静态库与 `.so`（`entry/src/main/cpp/package/ffmpeg_*`、`entry/src/main/libs/*/libavcodec.so`）。这些是构建产物，进版本库只会让每次 clone 变成一次大文件搬运。再加上它自己的 240MB `.git`，整体接近 480MB。

## 怎么取

```powershell
# 一次性拉到 reference/LinMusic（已被忽略，不会污染 git status）
.\scripts\fetch-reference.ps1

# 或手动
git clone https://github.com/Nekofox-POT/LinMusic.git reference/LinMusic
git -C reference/LinMusic checkout 7f3511ac1436e521364dd439905e9f62b8e587d3
```

## 本仓库里已有的参考代码

| 路径 | 内容 |
| :--- | :--- |
| `[Archive] LinMusic/` | 已归档的 **HarmonyOS NEXT 原版**（`AppScope/`、`entry/`、`hvigor/`）与 **Android 移植版**（`Build_with_Android/`，Kotlin / Jetpack Compose + MediaCodec + 纯 Kotlin DSD + 同一套 `glass_ui`）完整源码快照。构建产物与预编译 FFmpeg 动态库（`*.so`、`*.so.*`）均按 `.gitignore` 排除 |
| `doc/01–08` | 基于上述两份实现写成的设计规格与实施规划 |

归档源码保留在仓库内，用于作为跨端行为、手势常量与桥接契约的对照基线（如 `ArkWebBridge.kt` 的 44 个 `@JavascriptInterface`、`glass_ui` 前端资产、C++ FFmpeg / Kotlin DSD 参考实现），同时排除大体积构建产物与预编译库以保持仓库轻量。如需查看上游独立 Git 历史，仍可执行 `.\scripts\fetch-reference.ps1` 拉取到被忽略的 `reference/LinMusic/`。
