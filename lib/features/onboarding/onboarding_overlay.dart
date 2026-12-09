import 'dart:async';
import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/platform/platform_bridge.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// 3-Step Minimalist Interactive Gesture Onboarding (doc/01 §5 & doc/08 D3):
///
/// - ZERO technical dual-kernel选择题 (new concept count = 0).
/// - Step 1: Pure Sakura welcome ritual.
/// - Step 2: Audio permission & local music folder setup (D9 multi-folder).
/// - Step 3: 3 live hands-on interactive gesture try-it cards (replacing legacy heavy GIFs!).
/// - Always skippable & re-openable anytime from Page 3 Settings ("手势交互小课堂").
class WindChimeOnboardingOverlay extends ConsumerStatefulWidget {
  const WindChimeOnboardingOverlay({super.key, required this.onFinished});

  final VoidCallback onFinished;

  @override
  ConsumerState<WindChimeOnboardingOverlay> createState() =>
      _WindChimeOnboardingOverlayState();
}

class _WindChimeOnboardingOverlayState
    extends ConsumerState<WindChimeOnboardingOverlay> {
  int _step = 0;
  bool _addedAnyFolder = false;

  // Step 3 live gesture try-it states
  bool _triedMiniSwipe = false;
  double _trySwipeDx = 0.0;

  bool _triedMiniLongPress = false;
  Timer? _tryHoldTimer;
  bool _tryHolding = false;

  bool _triedQueueHandle = false;
  double _tryHandleDx = 0.0;

  @override
  void dispose() {
    _tryHoldTimer?.cancel();
    super.dispose();
  }

  Future<void> _finishAndMaybeScan() async {
    await ref.read(uiPrefsProvider.notifier).markOnboardingDone();
    if (_addedAnyFolder) {
      try {
        await rust_lib.startScan(fullRescan: false);
      } catch (_) {
        // Ignore in headless tests
      }
    }
    widget.onFinished();
  }

  Future<void> _pickFolder() async {
    await WindChimePlatformBridge.instance.requestAudioPermissions();
    final picked = await WindChimePlatformBridge.instance.pickDirectory();
    if (picked == null || picked.isEmpty) return;
    final name = picked
            .split(RegExp(r'[/\\]'))
            .where((s) => s.isNotEmpty)
            .lastOrNull ??
        picked;
    await rust_lib.addLibraryRoot(
      path: picked,
      displayName: name,
      kind: LibraryRootKindDto.userFolder,
    );
    if (!mounted) return;
    setState(() => _addedAnyFolder = true);
    ref.read(toastProvider.notifier).show('已添加音乐目录：$name');
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final media = MediaQuery.of(context);

    return Positioned.fill(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          color: const Color(0xFF14131C).withValues(alpha: 0.78),
          padding: EdgeInsets.fromLTRB(
            24,
            media.padding.top + 16,
            24,
            media.padding.bottom + 24,
          ),
          child: Column(
            children: [
              // Top bar: step indicator + always-visible Skip button
              Row(
                children: [
                  Row(
                    children: List.generate(3, (i) {
                      final active = i == _step;
                      return AnimatedContainer(
                        duration: WindChimeMotion.medium,
                        curve: WindChimeMotion.jelly,
                        margin: const EdgeInsets.only(right: 6),
                        width: active ? 24 : 8,
                        height: 8,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          color: active
                              ? kWindChimeSakuraPink
                              : Colors.white.withValues(alpha: 0.28),
                        ),
                      );
                    }),
                  ),
                  const Spacer(),
                  WindChimeTactileButton(
                    minTouchSize: 44,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    onTap: () => unawaited(_finishAndMaybeScan()),
                    builder: (_, _, _) => Text(
                      '跳过',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // Main step stage
              Expanded(
                child: AnimatedSwitcher(
                  duration: WindChimeMotion.standard,
                  switchInCurve: WindChimeMotion.jelly,
                  child: switch (_step) {
                    0 => _buildStepWelcome(glass),
                    1 => _buildStepFolders(glass),
                    _ => _buildStepGestures(glass),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepWelcome(WindChimeGlassTheme glass) {
    return TweenAnimationBuilder<double>(
      key: const ValueKey<int>(0),
      tween: Tween<double>(begin: 1.0, end: 0.0),
      duration: const Duration(milliseconds: 520),
      curve: WindChimeMotion.jelly,
      builder: (context, t, child) => Transform.translate(
        offset: Offset(0, 48 * t),
        child: Opacity(opacity: (1.0 - t).clamp(0.0, 1.0), child: child),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          WindChimeGlassContainer(
            width: 148,
            height: 148,
            borderRadius: BorderRadius.circular(74),
            alignment: Alignment.center,
            surfaceTint: kWindChimeSakuraPink.withValues(alpha: 0.16),
            child: Text(
              WindChimeCopy.asciiCat,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 18,
                height: 1.32,
                fontWeight: FontWeight.w700,
                color: kWindChimeSakuraPink,
              ),
            ),
          ),
          const SizedBox(height: 28),
          const Text(
            WindChimeCopy.appDisplayTitle,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '纯净本地无损 / DSD 液态玻璃随身音乐机\n零云端 · 零广告 · 零推荐流',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13.5,
              height: 1.55,
              color: Colors.white.withValues(alpha: 0.72),
            ),
          ),
          const SizedBox(height: 44),
          WindChimeTactileButton(
            useGlassContainer: true,
            width: 210,
            height: 52,
            borderRadius: BorderRadius.circular(26),
            isActive: true,
            onTap: () {
              HapticFeedback.selectionClick();
              setState(() => _step = 1);
            },
            builder: (_, _, _) => const Text(
              '欢迎',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: kWindChimeSakuraPink,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStepFolders(WindChimeGlassTheme glass) {
    return Column(
      key: const ValueKey<int>(1),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(
          Icons.folder_special_rounded,
          size: 56,
          color: kWindChimeSakuraPink,
        ),
        const SizedBox(height: 20),
        const Text(
          '选择你的本地音乐目录',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          '支持自由添加多个文件夹，原生直解 FLAC / WAV / ALAC / DSD (.dsf / .dff)',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13,
            height: 1.5,
            color: Colors.white.withValues(alpha: 0.72),
          ),
        ),
        const SizedBox(height: 28),
        WindChimeTactileButton(
          useGlassContainer: true,
          width: 240,
          height: 48,
          borderRadius: BorderRadius.circular(24),
          isActive: true,
          onTap: () => unawaited(_pickFolder()),
          builder: (_, _, _) => const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                Icons.create_new_folder_rounded,
                size: 19,
                color: kWindChimeSakuraPink,
              ),
              SizedBox(width: 8),
              Text(
                '授权并添加音乐文件夹',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: kWindChimeSakuraPink,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        WindChimeTactileButton(
          useGlassContainer: true,
          width: 240,
          height: 46,
          borderRadius: BorderRadius.circular(23),
          onTap: () {
            HapticFeedback.selectionClick();
            setState(() => _step = 2);
          },
          builder: (_, _, _) => Text(
            _addedAnyFolder ? '下一步：体验手势' : '稍后在设置里添加',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
              color: Colors.white.withValues(alpha: 0.88),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStepGestures(WindChimeGlassTheme glass) {
    return ListView(
      key: const ValueKey<int>(2),
      physics: const BouncingScrollPhysics(),
      children: [
        const Text(
          '手势交互小课堂',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            color: Colors.white,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '上手滑一滑，马上掌握铃音的三连肌肉记忆',
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 12.5,
            color: Colors.white.withValues(alpha: 0.70),
          ),
        ),
        const SizedBox(height: 20),

        // Interactive Card 1: Mini-bar ±50px Swipe to Switch Track
        _gestureCard(
          title: '1. 左右滑动迷你栏切歌 (±50px)',
          done: _triedMiniSwipe,
          child: GestureDetector(
            onHorizontalDragUpdate: (d) {
              setState(() => _trySwipeDx = (_trySwipeDx + d.delta.dx).clamp(-100, 100));
            },
            onHorizontalDragEnd: (_) {
              if (_trySwipeDx.abs() >= 50) {
                HapticFeedback.lightImpact();
                setState(() => _triedMiniSwipe = true);
              }
              setState(() => _trySwipeDx = 0);
            },
            child: WindChimeGlassContainer(
              height: 48,
              borderRadius: BorderRadius.circular(24),
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                child: Transform.translate(
                  offset: Offset(_trySwipeDx, 0),
                  child: Text(
                    _triedMiniSwipe ? '切歌成功！✓' : '← 按住我左右滑过 50px →',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: _triedMiniSwipe
                          ? kWindChimeSakuraPink
                          : Colors.white.withValues(alpha: 0.90),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Interactive Card 2: Mini-bar 500ms Long-Press Fullscreen Scrub
        _gestureCard(
          title: '2. 长按迷你栏 0.5 秒原地精调进度',
          done: _triedMiniLongPress,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) {
              setState(() => _tryHolding = true);
              _tryHoldTimer?.cancel();
              _tryHoldTimer = Timer(const Duration(milliseconds: 500), () {
                if (!mounted || !_tryHolding) return;
                HapticFeedback.mediumImpact();
                setState(() => _triedMiniLongPress = true);
              });
            },
            onPointerUp: (_) {
              _tryHoldTimer?.cancel();
              setState(() => _tryHolding = false);
            },
            onPointerCancel: (_) {
              _tryHoldTimer?.cancel();
              setState(() => _tryHolding = false);
            },
            child: AnimatedScale(
              scale: _tryHolding ? 0.95 : 1.0,
              duration: WindChimeMotion.fast,
              child: WindChimeGlassContainer(
                height: 48,
                borderRadius: BorderRadius.circular(24),
                accentBorderColor: _triedMiniLongPress
                    ? kWindChimeSakuraPink
                    : null,
                alignment: Alignment.center,
                child: Text(
                  _triedMiniLongPress
                      ? '已唤醒全屏进度精调！✓'
                      : (_tryHolding ? '继续按住...' : '长按我满 0.5 秒试试'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _triedMiniLongPress
                        ? kWindChimeSakuraPink
                        : Colors.white.withValues(alpha: 0.90),
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),

        // Interactive Card 3: Queue Single-Handle Left Swipe 65px Delete
        _gestureCard(
          title: '3. 队列右侧双点手柄：左滑 65px 删 / 上下拖排',
          done: _triedQueueHandle,
          child: Stack(
            alignment: Alignment.centerRight,
            children: [
              if (_tryHandleDx < -8)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(
                    Icons.delete_outline_rounded,
                    color: _tryHandleDx.abs() >= 65
                        ? kWindChimeSakuraPink
                        : Colors.white54,
                  ),
                ),
              Transform.translate(
                offset: Offset(_tryHandleDx, 0),
                child: WindChimeGlassContainer(
                  height: 48,
                  borderRadius: BorderRadius.circular(22),
                  padding: const EdgeInsets.only(left: 16, right: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _triedQueueHandle ? '触觉滑删到位！✓' : '按住右侧双点向左滑 65px',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _triedQueueHandle
                                ? kWindChimeSakuraPink
                                : Colors.white.withValues(alpha: 0.90),
                          ),
                        ),
                      ),
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (d) {
                          final next = (_tryHandleDx + d.delta.dx).clamp(
                            -90.0,
                            0.0,
                          );
                          if (next.abs() >= 65 && !_triedQueueHandle) {
                            HapticFeedback.mediumImpact();
                            setState(() => _triedQueueHandle = true);
                          }
                          setState(() => _tryHandleDx = next);
                        },
                        onHorizontalDragEnd: (_) =>
                            setState(() => _tryHandleDx = 0),
                        child: const SizedBox(
                          width: 44,
                          height: 44,
                          child: Icon(
                            Icons.drag_indicator_rounded,
                            color: Colors.white70,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 24),

        Center(
          child: WindChimeTactileButton(
            useGlassContainer: true,
            width: 220,
            height: 50,
            borderRadius: BorderRadius.circular(25),
            isActive: true,
            onTap: () => unawaited(_finishAndMaybeScan()),
            builder: (_, _, _) => const Text(
              '开始使用',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: kWindChimeSakuraPink,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _gestureCard({
    required String title,
    required bool done,
    required Widget child,
  }) {
    return WindChimeGlassContainer(
      borderRadius: BorderRadius.circular(22),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
              if (done)
                const Icon(
                  Icons.check_circle_rounded,
                  size: 18,
                  color: kWindChimeSakuraPink,
                ),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}
