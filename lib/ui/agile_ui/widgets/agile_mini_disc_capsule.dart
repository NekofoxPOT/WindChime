import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/agile_ui/agile_ui_theme.dart';
import 'package:windchime/core/utils/windchime_formatters.dart';
import 'package:windchime/ui/shared/feather_mask.dart';
import 'package:windchime/ui/shared/marquee_text.dart';

/// Shared interactive Play Disc / Title-Expanded Detail Pill used by both the
/// `agile_ui` bottom dock and the fullscreen Apple Music Lyrics Mode (`灵动 #5`).
///
/// - Zero gap between circular progress ring (`3px` stroke) and circular `50×50` album cover.
/// - Progress ring smoothly advances a luminous white light-sweep highlight while playing.
/// - Track switch animates BOTH cover & title vertically (`up` next / `down` prev).
/// - Long-pressing the title area crossfades into `◀ 01:51 ▶` for relative horizontal scrub.
class AgileMiniDiscCapsule extends ConsumerStatefulWidget {
  const AgileMiniDiscCapsule({
    super.key,
    this.coverKey,
    this.capsuleKey,
    this.vinylAngle,
    this.keyPrefix = 'agile_mini_disc',
    required this.expanded,
    this.expandProgress,
    this.showPlayPauseIcon,
    required this.discOnRight,
    required this.hideHeroCoverAndIcon,
    this.ringRevealAnimation,
    this.ringRevealOverride,
    required this.slideDirectionHint,
    required this.onTitleScrubActiveChanged,
    required this.onTapCircle,
    this.onLongPressCircle,
    required this.onTapInfoArea,
  });

  final GlobalKey? coverKey;
  final GlobalKey? capsuleKey;
  final ValueListenable<double>? vinylAngle;
  final String keyPrefix;
  final bool expanded;
  final double? expandProgress;
  final bool? showPlayPauseIcon;
  final bool discOnRight;
  final bool hideHeroCoverAndIcon;
  final Animation<double>? ringRevealAnimation;
  final double? ringRevealOverride;
  final int slideDirectionHint;
  final ValueChanged<bool> onTitleScrubActiveChanged;
  final VoidCallback onTapCircle;
  final VoidCallback? onLongPressCircle;
  final VoidCallback onTapInfoArea;

  @override
  ConsumerState<AgileMiniDiscCapsule> createState() =>
      _AgileMiniDiscCapsuleState();
}

class _AgileMiniDiscCapsuleState extends ConsumerState<AgileMiniDiscCapsule> {
  bool _scrubbingTitle = false;
  int _scrubBaseMs = 0;
  int _scrubPreviewMs = 0;
  int _scrubDurationMs = 0;

  void _startTitleScrub(LongPressStartDetails _) {
    final pos = ref.read(playbackPositionProvider);
    final fallbackDur = ref.read(playbackProvider).durationMs;
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    if (dur <= 0) return;

    WindChimeHaptics.heavy();
    setState(() {
      _scrubbingTitle = true;
      _scrubBaseMs = pos.positionMs.clamp(0, dur);
      _scrubPreviewMs = _scrubBaseMs;
      _scrubDurationMs = dur;
    });
    widget.onTitleScrubActiveChanged(true);
    ref
        .read(playbackPositionProvider.notifier)
        .setScrubbing(true, previewPositionMs: _scrubPreviewMs);
  }

  void _updateTitleScrub(LongPressMoveUpdateDetails details) {
    if (!_scrubbingTitle || _scrubDurationMs <= 0) return;
    // Relative horizontal scrub: 160px drag spans ~45% of track duration (min 20s span)
    final spanMs = math.max(20000.0, _scrubDurationMs * 0.45);
    final deltaMs = (details.offsetFromOrigin.dx / 160.0 * spanMs).round();
    final nextMs = (_scrubBaseMs + deltaMs).clamp(0, _scrubDurationMs);
    if (nextMs == _scrubPreviewMs) return;
    setState(() => _scrubPreviewMs = nextMs);
    ref
        .read(playbackPositionProvider.notifier)
        .setScrubbing(true, previewPositionMs: nextMs);
  }

  void _finishTitleScrub({required bool commit}) {
    if (!_scrubbingTitle) return;
    final targetMs = _scrubPreviewMs;
    setState(() => _scrubbingTitle = false);
    widget.onTitleScrubActiveChanged(false);
    ref.read(playbackPositionProvider.notifier).setScrubbing(false);
    if (commit && _scrubDurationMs > 0) {
      WindChimeHaptics.tap();
      unawaited(ref.read(engineControllerProvider).seekAndSync(targetMs));
    }
  }

  @override
  Widget build(BuildContext context) {
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final thumbPath = ref.watch(
      playbackProvider.select((s) => s.activeThumbCoverPath),
    );
    final l10n = ref.watch(windChimeL10nProvider);
    final accent = Theme.of(context).colorScheme.primary;

    final trackId = track?.id ?? 0;
    final title = track?.title ?? l10n.unknownTrack;
    final artist = track != null
        ? l10n.localizeArtist(track.artistDisplay)
        : l10n.unknownArtist;
    final bool showIcon = widget.showPlayPauseIcon ?? widget.expanded;

    Widget discArt = AgileCoverBox(
      key: ValueKey<String>('${widget.keyPrefix}_cover_$trackId'),
      coverPath: thumbPath,
      size: 50,
      borderRadius: 25,
      cacheWidth: 128,
      placeholderIconSize: 20,
      darkenOverlay: 0.0,
    );
    if (widget.vinylAngle != null && !widget.hideHeroCoverAndIcon) {
      discArt = RepaintBoundary(
        child: ValueListenableBuilder<double>(
          valueListenable: widget.vinylAngle!,
          builder: (context, angle, child) =>
              Transform.rotate(angle: angle, child: child),
          child: discArt,
        ),
      );
    }

    Widget coverWidget = ClipOval(
      child: Stack(
        fit: StackFit.expand,
        children: [
          _AgileVerticalTrackReel(
            trackId: trackId,
            direction: widget.slideDirectionHint,
            child: discArt,
          ),
          IgnorePointer(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              color: Colors.black.withValues(alpha: showIcon ? 0.28 : 0.0),
            ),
          ),
        ],
      ),
    );
    if (widget.coverKey != null) {
      coverWidget = KeyedSubtree(key: widget.coverKey, child: coverWidget);
    }

    Widget buildCapsule(double rawReveal) {
      final double ringReveal = rawReveal.clamp(0.0, 1.0);
      final double curvedReveal = AgileUiMotion.ringRevealCurve.transform(
        ringReveal,
      );
      final double ringScale = (lerpDouble(0.84, 1.0, curvedReveal) ?? 1.0)
          .clamp(0.80, 1.06);
      final double ringOpacity = (ringReveal / 0.30).clamp(0.0, 1.0);
      final double rimFade = (!widget.expanded && ringReveal < 0.999)
          ? Curves.easeOut.transform(ringReveal)
          : 1.0;

      // Directional internal slide-bounce driven continuously by the physical expand/shrink spring:
      // - Right-docked (`discOnRight == true`): expands LEFT (`-1`), shrinks RIGHT (`+1`).
      // - Left-docked (`discOnRight == false`): expands RIGHT (`+1`), shrinks LEFT (`-1`).
      final double expandDir = widget.discOnRight ? -1.0 : 1.0;
      final double rawP = widget.expandProgress ?? (widget.expanded ? 1.0 : 0.0);
      final double clampedP = rawP.clamp(0.0, 1.0);
      final double overExpand = math.max(0.0, rawP - 1.0);
      final double overShrink = math.max(0.0, -rawP);

      // Title/Artist glides outward along `expandDir` with slight spring overshoot on expand,
      // and retreats smoothly along `-expandDir` into the circle on shrink.
      final double infoSlideDx =
          -expandDir * (1.0 - clampedP) * 16.0 +
          expandDir * (overExpand * 26.0).clamp(0.0, 9.0);
      // Inner cover & Play/Pause icon subtly inherit directional momentum & rebound.
      final double discInnerDx =
          expandDir * (overExpand * 8.5).clamp(0.0, 3.2) -
          expandDir * (overShrink * 16.0).clamp(0.0, 4.5);
      final double iconSlideDx =
          -expandDir * (1.0 - clampedP) * 5.0 +
          expandDir * (overExpand * 14.0).clamp(0.0, 5.0) -
          expandDir * (overShrink * 12.0).clamp(0.0, 4.0);
      final double iconBounceScale =
          (0.86 + 0.14 * clampedP + overExpand * 0.18 - overShrink * 0.12)
              .clamp(0.82, 1.12);

      // Inner diameter is 56×56 (inside the 1px outer border of the 58×58 capsule):
      // 3.0px progress ring directly hugs the 50×50 circular cover with strictly 0px air gap!
      final Widget discCircle = GestureDetector(
        key: ValueKey<String>(widget.keyPrefix),
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTapCircle,
        onLongPress: widget.onLongPressCircle,
        child: SizedBox(
          width: 56,
          height: 56,
          child: Transform.translate(
            offset: Offset(discInnerDx, 0.0),
            child: Stack(
              fit: StackFit.expand,
              children: [
                Opacity(
                  opacity: ringOpacity,
                  child: Transform.scale(
                    scale: ringScale,
                    child: RepaintBoundary(
                      child: TickerMode(
                        enabled:
                            ringOpacity > 0.005 && !widget.hideHeroCoverAndIcon,
                        child: AgileMiniDiscRing(
                          accentColor: accent,
                          isPlaying: isPlaying,
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(3.0),
                  child: Opacity(
                    opacity: widget.hideHeroCoverAndIcon ? 0.0 : 1.0,
                    child: coverWidget,
                  ),
                ),
                if (!widget.hideHeroCoverAndIcon)
                  Center(
                    child: IgnorePointer(
                      child: Transform.translate(
                        offset: Offset(iconSlideDx, 0.0),
                        child: Transform.scale(
                          scale: iconBounceScale,
                          child: AnimatedOpacity(
                            opacity: showIcon ? 1.0 : 0.0,
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOut,
                            child: Icon(
                              isPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                              size: 22,
                              color: Colors.white,
                              shadows: const [
                                Shadow(
                                  color: Color.fromRGBO(0, 0, 0, 0.55),
                                  offset: Offset(0, 1),
                                  blurRadius: 3,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );

      final Widget infoSection = Expanded(
        child: GestureDetector(
          key: ValueKey<String>('${widget.keyPrefix}_info'),
          behavior: HitTestBehavior.opaque,
          onTap: _scrubbingTitle ? null : widget.onTapInfoArea,
          onLongPressStart: _startTitleScrub,
          onLongPressMoveUpdate: _updateTitleScrub,
          onLongPressEnd: (_) => _finishTitleScrub(commit: true),
          onLongPressCancel: () => _finishTitleScrub(commit: false),
          child: Padding(
            // Right mode: [ Title | ●Album ] -> outer left pad 12, inner right pad 4.
            // Left mode:  [ ●Album | Title ] -> inner left pad 4, outer right pad 12.
            padding: EdgeInsets.only(
              left: widget.discOnRight ? 12 : 4,
              right: widget.discOnRight ? 4 : 12,
            ),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: _scrubbingTitle
                  ? Center(
                      key: ValueKey<String>('${widget.keyPrefix}_scrub_hud'),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.chevron_left_rounded,
                            size: 14,
                            color: accent,
                          ),
                          Flexible(
                            child: Text(
                              formatDurationMs(_scrubPreviewMs),
                              maxLines: 1,
                              overflow: TextOverflow.fade,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: AgileUiColors.text,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                          Icon(
                            Icons.chevron_right_rounded,
                            size: 14,
                            color: accent,
                          ),
                        ],
                      ),
                    )
                  : ClipRect(
                      key: ValueKey<String>('${widget.keyPrefix}_meta_slot'),
                      child: _AgileVerticalTrackReel(
                        trackId: trackId,
                        direction: widget.slideDirectionHint,
                        child: Column(
                          key: ValueKey<String>(
                            '${widget.keyPrefix}_meta_$trackId',
                          ),
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            WindChimeMarqueeText(
                              text: title,
                              alwaysScroll: true,
                              startDelay: const Duration(milliseconds: 340),
                              featherPreset: WindChimeFeatherPreset.horizontal8,
                              pixelsPerSecond: 26.0,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: AgileUiColors.text,
                              ),
                            ),
                            const SizedBox(height: 1.5),
                            WindChimeMarqueeText(
                              text: artist,
                              alwaysScroll: true,
                              startDelay: const Duration(milliseconds: 340),
                              featherPreset: WindChimeFeatherPreset.horizontal8,
                              pixelsPerSecond: 22.0,
                              style: const TextStyle(
                                fontSize: 10,
                                color: AgileUiColors.textSub,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      );

      // Direct Container (NOT AnimatedContainer) so rimFade tracks ringReveal
      // 1:1 on every frame with zero 220ms trailing lag!
      return Container(
        key: widget.capsuleKey,
        decoration: BoxDecoration(
          color: AgileUiColors.dockBg.withValues(alpha: rimFade),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: (_scrubbingTitle
                    ? accent.withValues(alpha: 0.65)
                    : AgileUiColors.line)
                .withValues(
                  alpha:
                      (_scrubbingTitle ? 0.65 : AgileUiColors.line.a) * rimFade,
                ),
            width: 1.0,
          ),
          boxShadow: [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, 0.42 * rimFade),
              offset: const Offset(0, 6),
              blurRadius: 14,
            ),
            if (isPlaying)
              BoxShadow(
                color: accent.withValues(alpha: 0.24 * rimFade),
                blurRadius: 12,
                spreadRadius: 0,
              ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: LayoutBuilder(
            builder: (context, box) {
              // Right Mode (`discOnRight == true`):  [ Title | ● ] (circle pinned RIGHT)
              // Left Mode  (`discOnRight == false`): [ ● | Title ] (circle pinned LEFT)
              final double infoOpacity = ((box.maxWidth - 68.0) / 24.0).clamp(
                0.0,
                1.0,
              );
              final bool showInfoKey = widget.expanded && box.maxWidth >= 90.0;
              final double innerInfoW = math.max(0.0, box.maxWidth - 56.0);
              const Curve flipCurve = Cubic(0.22, 1.0, 0.36, 1.0);
              const Duration flipDur = Duration(milliseconds: 220);

              return Stack(
                fit: StackFit.expand,
                children: [
                  if (innerInfoW > 1.0 && infoOpacity > 0.01)
                    Positioned.fill(
                      child: AnimatedPadding(
                        duration: flipDur,
                        curve: flipCurve,
                        padding: EdgeInsets.only(
                          left: widget.discOnRight ? 0.0 : 56.0,
                          right: widget.discOnRight ? 56.0 : 0.0,
                        ),
                        child: IgnorePointer(
                          ignoring: !showInfoKey,
                          child: Opacity(
                            opacity: infoOpacity,
                            child: ClipRect(
                              child: Transform.translate(
                                offset: Offset(infoSlideDx, 0.0),
                                child: OverflowBox(
                                  alignment: widget.discOnRight
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  minWidth: math.max(60.0, innerInfoW),
                                  maxWidth: math.max(60.0, innerInfoW),
                                  child: Row(
                                    key: showInfoKey
                                        ? ValueKey<String>(
                                            '${widget.keyPrefix}_info_slot',
                                          )
                                        : null,
                                    children: [infoSection],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  AnimatedAlign(
                    duration: flipDur,
                    curve: flipCurve,
                    alignment: widget.discOnRight
                        ? Alignment.centerRight
                        : Alignment.centerLeft,
                    child: SizedBox(
                      width: 56.0,
                      height: 56.0,
                      child: Center(child: discCircle),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      );
    }

    if (widget.ringRevealAnimation == null) {
      return buildCapsule(widget.ringRevealOverride ?? 1.0);
    }
    return AnimatedBuilder(
      animation: widget.ringRevealAnimation!,
      builder: (context, _) =>
          buildCapsule(widget.ringRevealOverride ?? widget.ringRevealAnimation!.value),
    );
  }
}

/// True directional vertical reel transition for cover & title on swipe up/down.
class _AgileVerticalTrackReel extends StatefulWidget {
  const _AgileVerticalTrackReel({
    required this.trackId,
    required this.direction,
    required this.child,
  });

  final int trackId;
  final int direction;
  final Widget child;

  @override
  State<_AgileVerticalTrackReel> createState() =>
      _AgileVerticalTrackReelState();
}

class _AgileVerticalTrackReelState extends State<_AgileVerticalTrackReel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Widget? _outgoing;
  int _activeDir = 1;
  int _curSlotId = 1;
  int _outSlotId = 0;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 260),
      value: 1.0,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          setState(() => _outgoing = null);
        }
      });
  }

  @override
  void didUpdateWidget(covariant _AgileVerticalTrackReel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.trackId != widget.trackId) {
      _outgoing = oldWidget.child;
      _outSlotId = _curSlotId;
      _curSlotId++;
      _activeDir = widget.direction >= 0 ? 1 : -1;
      _ctrl.forward(from: 0.0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Stable per-track slot keys (`reel_item_$_outSlotId` & `reel_item_$_curSlotId`):
    // 1. Outgoing track keeps its EXACT Element/State (including live marquee `dx`)
    //    while sliding out — zero 1-frame snap-back to `dx = 0`!
    // 2. Incoming track keeps its EXACT Element/State across `t = 260ms` completion
    //    — zero unmount/remount twitch before marquee starts!
    return AnimatedBuilder(
      animation: _ctrl,
      child: widget.child,
      builder: (context, activeChild) {
        final bool animating = _outgoing != null && !_ctrl.isCompleted;
        final double t = animating
            ? Curves.easeOutCubic.transform(_ctrl.value.clamp(0.0, 1.0))
            : 1.0;
        final double dir = _activeDir.toDouble();
        return Stack(
          fit: StackFit.passthrough,
          alignment: Alignment.centerLeft,
          children: [
            if (animating)
              KeyedSubtree(
                key: ValueKey<String>('reel_item_$_outSlotId'),
                child: FractionalTranslation(
                  translation: Offset(0, -dir * t),
                  child: Opacity(
                    opacity: (1.0 - t).clamp(0.0, 1.0),
                    child: IgnorePointer(child: _outgoing!),
                  ),
                ),
              ),
            KeyedSubtree(
              key: ValueKey<String>('reel_item_$_curSlotId'),
              child: FractionalTranslation(
                translation: animating
                    ? Offset(0, dir * (1.0 - t))
                    : Offset.zero,
                child: Opacity(
                  opacity: animating ? t.clamp(0.0, 1.0) : 1.0,
                  child: IgnorePointer(ignoring: false, child: activeChild!),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class AgileMiniDiscRing extends ConsumerStatefulWidget {
  const AgileMiniDiscRing({
    super.key,
    required this.accentColor,
    required this.isPlaying,
  });

  final Color accentColor;
  final bool isPlaying;

  @override
  ConsumerState<AgileMiniDiscRing> createState() => _AgileMiniDiscRingState();
}

class _AgileMiniDiscRingState extends ConsumerState<AgileMiniDiscRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmerCtrl;

  @override
  void initState() {
    super.initState();
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    );
    if (widget.isPlaying) {
      _shimmerCtrl.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant AgileMiniDiscRing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying && !_shimmerCtrl.isAnimating) {
      _shimmerCtrl.repeat();
    } else if (!widget.isPlaying && _shimmerCtrl.isAnimating) {
      _shimmerCtrl.stop();
    }
  }

  @override
  void dispose() {
    _shimmerCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(playbackPositionProvider);
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;
    final ratio = dur > 0 ? (pos.positionMs / dur).clamp(0.0, 1.0) : 0.0;
    final disableAnim = MediaQuery.disableAnimationsOf(context);

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _shimmerCtrl,
        builder: (context, _) {
          return CustomPaint(
            painter: _DiscProgressRingPainter(
              progress: ratio,
              shimmerPhase: disableAnim ? 0.0 : _shimmerCtrl.value,
              accentColor: widget.accentColor,
              isPlaying: widget.isPlaying && !disableAnim,
            ),
          );
        },
      ),
    );
  }
}

class _DiscProgressRingPainter extends CustomPainter {
  const _DiscProgressRingPainter({
    required this.progress,
    required this.shimmerPhase,
    required this.accentColor,
    required this.isPlaying,
  });

  final double progress;
  final double shimmerPhase;
  final Color accentColor;
  final bool isPlaying;

  @override
  void paint(Canvas canvas, Size size) {
    // 3.0px stroke hugging the 50×50 cover inside 56×56 with strictly 0px air gap!
    const strokeWidth = 3.0;
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = (size.shortestSide - strokeWidth) * 0.5;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = Colors.white.withValues(alpha: isPlaying ? 0.16 : 0.12)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress > 0.0005) {
      final double sweep = math.pi * 2.0 * progress;
      final arcPaint = Paint()
        ..color = accentColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(rect, -math.pi * 0.5, sweep, false, arcPaint);

      // Luminous advancing white light-sweep highlight traveling along the filled progress arc
      if (isPlaying && sweep > 0.05) {
        final double bandWidth = math.min(0.42, sweep * 0.45);
        final double travelSpan = sweep + bandWidth;
        final double headOffset = shimmerPhase * travelSpan - bandWidth * 0.5;
        final double segStart = (headOffset - bandWidth * 0.5).clamp(
          0.0,
          sweep,
        );
        final double segEnd = (headOffset + bandWidth * 0.5).clamp(0.0, sweep);
        final double segSweep = segEnd - segStart;

        if (segSweep > 0.015) {
          final double edgeFade = math.sin(shimmerPhase * math.pi).clamp(
            0.0,
            1.0,
          );
          final double peakAlpha = (0.86 * edgeFade).clamp(0.0, 0.86);

          final double startAngle = -math.pi * 0.5 + segStart;
          final double sNorm = (segStart / (math.pi * 2.0)).clamp(0.0, 1.0);
          final double eNorm = (segEnd / (math.pi * 2.0)).clamp(
            sNorm + 0.001,
            1.0,
          );
          final double mNorm = (sNorm + eNorm) * 0.5;

          final shimmerPaint = Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..strokeCap = StrokeCap.round
            ..shader = SweepGradient(
              startAngle: 0.0,
              endAngle: math.pi * 2.0,
              transform: const GradientRotation(-math.pi * 0.5),
              stops: [sNorm, mNorm, eNorm],
              colors: [
                Colors.white.withValues(alpha: 0.0),
                Colors.white.withValues(alpha: peakAlpha),
                Colors.white.withValues(alpha: 0.0),
              ],
            ).createShader(rect);
          canvas.drawArc(rect, startAngle, segSweep, false, shimmerPaint);
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DiscProgressRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.shimmerPhase != shimmerPhase ||
        oldDelegate.accentColor != accentColor ||
        oldDelegate.isPlaying != isPlaying;
  }
}
