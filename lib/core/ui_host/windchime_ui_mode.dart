/// Multi-theme UI形態枚举 (D14 · 对照 `[Archive] LinMusic/entry/src/main/ets/pages/ui/ui.ets`).
///
/// - [fluid] (`fluid_ui`): 液态 / 流态（当前 100% 纯原生 Flutter 主力界面）。
/// - [simple] (`simple_ui`): 简约（预留纯原生槽位）。
/// - [agile] (`agile_ui`): 灵动（预留纯原生槽位）。
/// - [web] (`web_ui`): 个性化 HTML 主题容器（预留契约与目录边界，本期**零 WebView 依赖**）。
enum WindChimeUiMode {
  fluid('fluid_ui', isImplemented: true, isWebThemeContainer: false),
  simple('simple_ui', isImplemented: false, isWebThemeContainer: false),
  agile('agile_ui', isImplemented: false, isWebThemeContainer: false),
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
    for (final mode in values) {
      if (mode.key == normalized || mode.name == normalized) {
        return mode;
      }
    }
    return WindChimeUiMode.fluid;
  }
}
