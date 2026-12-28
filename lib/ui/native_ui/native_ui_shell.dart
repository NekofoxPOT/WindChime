import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/ui/native_ui/pages/native_library_page.dart';
import 'package:windchime/ui/native_ui/pages/native_player_page.dart';
import 'package:windchime/ui/native_ui/pages/native_queue_page.dart';
import 'package:windchime/ui/native_ui/pages/native_settings_page.dart';
import 'package:windchime/ui/native_ui/native_ui_theme.dart';

/// Root 4-section Android-native Material 3 Shell for `native_ui` (简约):
///
/// - Zero Gaussian blur, zero `BackdropFilter`, zero `ShaderMask`.
/// - Pure `#000000` black canvas with crisp `#FFFFFF` text & user accent tint.
/// - 4 bottom sections via native Android `NavigationBar`:
///   `0: 列表 (Queue)` | `1: 播放 (Player)` | `2: 文件浏览 (Library)` | `3: 设置 (Settings)`.
/// - Lightweight horizontal slide (`200ms easeOutCubic`) between tabs and docked compact
///   Mini Now-Playing bar on non-player tabs.
class WindChimeNativeShellPage extends ConsumerStatefulWidget {
  const WindChimeNativeShellPage({super.key, this.autoStartEngine = true});

  final bool autoStartEngine;

  @override
  ConsumerState<WindChimeNativeShellPage> createState() =>
      _WindChimeNativeShellPageState();
}

class _WindChimeNativeShellPageState
    extends ConsumerState<WindChimeNativeShellPage> {
  late final PageController _pageController;
  int _lastAnimatedPage = ShellPageIndex.player;

  @override
  void initState() {
    super.initState();
    final initial = ref.read(shellNavigationProvider).activePage;
    _lastAnimatedPage = initial;
    _pageController = PageController(initialPage: initial);
    if (widget.autoStartEngine) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(ref.read(engineControllerProvider).start());
        }
      });
    }
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  void _animateToPage(int page) {
    if (_lastAnimatedPage == page) return;
    _lastAnimatedPage = page;
    if (_pageController.hasClients) {
      unawaited(
        _pageController.animateToPage(
          page,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.autoStartEngine) {
      final readyOrErrored = ref.watch(
        engineBootstrapProvider.select((s) => s.ready || s.error != null),
      );
      if (!readyOrErrored) {
        return const Scaffold(
          backgroundColor: NativeUiColors.background,
          body: SizedBox.expand(),
        );
      }
    }

    ref.listen<int>(
      shellNavigationProvider.select((s) => s.activePage),
      (_, nextPage) => _animateToPage(nextPage),
    );

    final activePage = ref.watch(
      shellNavigationProvider.select((s) => s.activePage),
    );
    final settingsSubPage = ref.watch(
      shellNavigationProvider.select((s) => s.settingsSubPage),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    final bool showMiniBar =
        activePage != ShellPageIndex.player &&
        !(activePage == ShellPageIndex.settings &&
            settingsSubPage != SettingsSubPage.root);

    final overlayStyle = SystemUiOverlayStyle.light.copyWith(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: NativeUiColors.surface,
      systemNavigationBarIconBrightness: Brightness.light,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          final consumed = ref
              .read(shellNavigationProvider.notifier)
              .consumeBack();
          if (!consumed) {
            unawaited(WindChimePlatformBridge.instance.moveToBackground());
          }
        },
        child: Scaffold(
          backgroundColor: NativeUiColors.background,
          body: Stack(
            fit: StackFit.expand,
            children: [
              PageView(
                controller: _pageController,
                physics: const NeverScrollableScrollPhysics(),
                children: const [
                  NativeQueuePage(),
                  NativePlayerPage(),
                  NativeLibraryPage(),
                  NativeSettingsPage(),
                ],
              ),
              // Lightweight zero-blur floating toast banner
              const _NativeToastBanner(),
            ],
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, anim) => SizeTransition(
                  sizeFactor: anim,
                  alignment: Alignment.topCenter,
                  child: FadeTransition(opacity: anim, child: child),
                ),
                child: showMiniBar
                    ? const _NativeMiniNowPlayingBar(
                        key: ValueKey<String>('native_mini_bar'),
                      )
                    : const SizedBox.shrink(
                        key: ValueKey<String>('native_mini_bar_hidden'),
                      ),
              ),
              const Divider(height: 1, thickness: 0.8, color: NativeUiColors.divider),
              NavigationBar(
                key: const ValueKey<String>('native_bottom_nav'),
                selectedIndex: activePage,
                onDestinationSelected: (idx) {
                  WindChimeHaptics.tap();
                  ref.read(shellNavigationProvider.notifier).setPage(idx);
                },
                destinations: [
                  NavigationDestination(
                    icon: const Icon(Icons.queue_music_outlined),
                    selectedIcon: const Icon(Icons.queue_music_rounded),
                    label: l10n.isEn ? 'Queue' : '列表',
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.play_circle_outline_rounded),
                    selectedIcon: const Icon(Icons.play_circle_rounded),
                    label: l10n.navPlayer,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.folder_outlined),
                    selectedIcon: const Icon(Icons.folder_rounded),
                    label: l10n.libraryHeaderTitle,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.settings_outlined),
                    selectedIcon: const Icon(Icons.settings_rounded),
                    label: l10n.navSettings,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact native Material 3 Mini Now-Playing bar docked above the bottom bar on
/// Queue / Library / Settings pages. Strictly isolates 5Hz progress ticks!
class _NativeMiniNowPlayingBar extends ConsumerWidget {
  const _NativeMiniNowPlayingBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final thumbPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final l10n = ref.watch(windChimeL10nProvider);

    final title = track?.title ?? l10n.unknownTrack;
    final artist = track != null
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;

    return Material(
      color: NativeUiColors.surfaceElevated,
      child: InkWell(
        onTap: () {
          WindChimeHaptics.tap();
          ref
              .read(shellNavigationProvider.notifier)
              .setPage(ShellPageIndex.player);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _NativeMiniProgressLine(),
            SizedBox(
              height: 56,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    NativeCoverArt(
                      coverPath: thumbPath,
                      size: 40,
                      borderRadius: 6,
                      cacheWidth: 96,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: NativeUiColors.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: NativeUiColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: isPlaying ? l10n.pause : l10n.play,
                      onPressed: track == null
                          ? null
                          : () {
                              WindChimeHaptics.impact();
                              unawaited(rust_pb.togglePlayPause());
                            },
                      icon: Icon(
                        isPlaying
                            ? Icons.pause_rounded
                            : Icons.play_arrow_rounded,
                        color: NativeUiColors.textPrimary,
                        size: 26,
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: l10n.nextTrack,
                      onPressed: track == null
                          ? null
                          : () {
                              WindChimeHaptics.impact();
                              ref
                                  .read(playbackProvider.notifier)
                                  .hintTrackSwitchDirection(1);
                              unawaited(rust_pb.nextTrack());
                            },
                      icon: const Icon(
                        Icons.skip_next_rounded,
                        color: NativeUiColors.textSecondary,
                        size: 24,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _NativeMiniProgressLine extends ConsumerWidget {
  const _NativeMiniProgressLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final ratio = dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0;
    final accent = Theme.of(context).colorScheme.primary;

    return SizedBox(
      height: 2,
      width: double.infinity,
      child: LinearProgressIndicator(
        value: ratio,
        minHeight: 2,
        backgroundColor: NativeUiColors.divider,
        valueColor: AlwaysStoppedAnimation<Color>(accent),
      ),
    );
  }
}

/// Zero-blur fade/slide toast banner for `native_ui`.
class _NativeToastBanner extends ConsumerWidget {
  const _NativeToastBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final toast = ref.watch(toastProvider);
    final topPad = MediaQuery.paddingOf(context).top;

    return Positioned(
      top: topPad + 12,
      left: 24,
      right: 24,
      child: IgnorePointer(
        child: AnimatedSlide(
          offset: toast.visible ? Offset.zero : const Offset(0, -0.35),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: AnimatedOpacity(
            opacity: toast.visible ? 1.0 : 0.0,
            duration: const Duration(milliseconds: 160),
            child: Center(
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5F5F5),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  toast.message ?? '',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF141414),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
