/// Multi-theme UI形態枚举 (D14 · 对照 `[Archive] LinMusic/entry/src/main/ets/pages/ui/ui.ets`).
///
/// - [fluid] (`fluid_ui`): 液态 / 流态（100% 纯原生 Flutter 液态玻璃主力界面）。
/// - [native] (`native_ui`): 简约（Android 官方 Material 3 组件纯黑轻量界面，兼容旧键 `simple_ui`）。
/// - [agile] (`agile_ui`): 灵动（分体胶囊底栏 + 圆形迷你唱片 + 一镜到底播放页）。
/// - [web] (`web_ui`): 个性化 HTML 主题容器（预留契约与目录边界，本期**零 WebView 依赖**）。
enum WindChimeUiMode {
  fluid('fluid_ui', isImplemented: true, isWebThemeContainer: false),
  native('native_ui', isImplemented: true, isWebThemeContainer: false),
  agile('agile_ui', isImplemented: true, isWebThemeContainer: false),
  web('web_ui', isImplemented: false, isWebThemeContainer: true);

  const WindChimeUiMode(
    this.key, {
    required this.isImplemented,
    required this.isWebThemeContainer,
  });

  final String key;
  final bool isImplemented;
  final bool isWebThemeContainer;

  static WindChimeUiMode fromKey(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    // Backward-compatible migration from v0.8.3/v0.8.4 early `simple_ui` key.
    if (normalized == 'simple_ui' || normalized == 'simple') {
      return WindChimeUiMode.native;
    }
    for (final mode in values) {
      if (mode.key == normalized || mode.name == normalized) {
        return mode;
      }
    }
    return WindChimeUiMode.fluid;
  }
}
