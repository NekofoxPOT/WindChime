import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/capsule_progress_bar.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/racing_chevrons.dart';

/// PowerAmp-style 4-Stage Audio Signal Path Overlay triggered by long-pressing
/// the Player progress bar (W37 #9 / W40 #5 & #6, D18):
///
/// - **Zero background darkening** (`Colors.transparent` behind blurred glass veil).
/// - **No accent highlight** on Stage 4 Hardware Output (clean neutral glass).
/// - **Continuous one-shot morph ("一镜到底")** smoothly expanding straight out of the
///   exact progress bar `originRect` into the centered glass card and reversing back.
/// - **Racing chevron directional flow** between all 4 pipeline stages.
class WindChimeAudioPipelineModal extends ConsumerWidget {
  const WindChimeAudioPipelineModal({
    super.key,
    this.animation,
    this.originRect,
    @visibleForTesting this.overrideDiagnosticsForTest,
    @visibleForTesting this.overrideRouteForTest,
  });

  final Animation<double>? animation;
  final Rect? originRect;
  final AudioDiagnosticsDto? overrideDiagnosticsForTest;
  final AudioOutputRouteInfo? overrideRouteForTest;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);
    final track = ref.watch(playbackProvider.select((s) => s.track));
    final isPlaying = ref.watch(playbackProvider.select((s) => s.isPlaying));
    final fallbackDur = ref.watch(playbackProvider.select((s) => s.durationMs));
    final pos = ref.watch(playbackPositionProvider);
    final dragMode = ref.watch(
      uiPrefsProvider.select((s) => s.progressDragMode),
    );
    final diag =
        overrideDiagnosticsForTest ??
        ref.watch(engineBootstrapProvider.select((s) => s.diagnostics));
    final route = overrideRouteForTest ??
        ref.watch<AudioOutputRouteInfo>(audioOutputRouteProvider);
    final dur = pos.durationMs > 0 ? pos.durationMs : fallbackDur;

    final specs = track != null
        ? formatAudioSpecLines(
            sampleRateHz: track.sampleRateHz,
            bitDepth: track.bitDepth,
            bitrateBps: track.bitrateBps,
            badge: track.qualityBadge,
          )
        : null;
    final audioSummary = track != null
        ? '${track.codec.isNotEmpty ? track.codec.toUpperCase() : track.format.name.toUpperCase()} · '
              '${specs!.line1} · ${specs.line2} · ${track.channels}ch'
        : l10n.unknownTrack;

    final resampling = diag?.resamplingActive ?? false;
    final gaplessText = (diag?.gaplessEnabled ?? true)
        ? l10n.pipelineGaplessOn
        : l10n.pipelineGaplessOff;
    final fadeText = (diag?.fadeEnabled ?? false)
        ? l10n.pipelineFadeOn(diag?.fadeDurationMs ?? 250)
        : l10n.pipelineFadeOff;
    final trackSummary =
        '32bit DSP · ${resampling ? l10n.pipelineResampleActive : l10n.pipelineResampleBypass}\n'
        '$gaplessText · $fadeText';

    final backendLabel = switch (diag?.activeBackend) {
      AudioBackendKindDto.openSlEs => 'OpenSL ES',
      AudioBackendKindDto.audioTrack => 'AudioTrack',
      AudioBackendKindDto.cpalDesktop => 'Desktop (cpal)',
      AudioBackendKindDto.null_ => 'Null',
      _ => 'AAudio',
    };
    final outSrHz = diag?.actualOutputSampleRateHz ?? 0;
    final outSrLabel = outSrHz > 0
        ? '${(outSrHz / 1000.0).toStringAsFixed(outSrHz % 1000 == 0 ? 0 : 1)} kHz'
        : '--';
    final bufLabel = switch (diag?.bufferPreset) {
      AudioBufferPresetDto.lowLatency => l10n.audioBufferLabel(AudioBufferPresetDto.lowLatency),
      AudioBufferPresetDto.stable => l10n.audioBufferLabel(AudioBufferPresetDto.stable),
      AudioBufferPresetDto.custom => '${diag?.customBufferMs ?? 80}ms',
      _ => l10n.audioBufferLabel(AudioBufferPresetDto.balanced),
    };
    final outputSummary =
        '$backendLabel · $outSrLabel · $bufLabel\n'
        'XRuns: ${diag?.xrunCount ?? BigInt.zero}';

    final routeBase = switch (route.kind) {
      AudioOutputRouteKind.wired => l10n.routeWired,
      AudioOutputRouteKind.bluetooth =>
        route.bluetoothCodec.isNotEmpty
            ? '${l10n.routeBluetooth} (${route.bluetoothCodec})'
            : l10n.routeBluetooth,
      AudioOutputRouteKind.usbSystem => l10n.routeUsbSystem,
      AudioOutputRouteKind.usbExclusiveReserved =>
        '${l10n.routeUsbSystem} · ${l10n.routeUsbExclusiveReservedHint}',
      AudioOutputRouteKind.speaker => l10n.routeSpeaker,
    };
    final hardwareSummary = route.kind == AudioOutputRouteKind.usbSystem
        ? '$routeBase · ${route.deviceName}\n${l10n.routeUsbExclusiveReservedHint}'
        : '$routeBase · ${route.deviceName}';

    final brief = formatProgressAudioBrief(
      track: track,
      diagnostics: diag,
      route: route,
      l10n: l10n,
    );

    final progressBar = WindChimeCapsuleProgressBar(
      positionMs: pos.positionMs,
      durationMs: dur,
      height: 28,
      dragMode: dragMode,
      centerLabel: brief,
      onScrubStart: () => ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(true),
      onScrubUpdate: (ms) => ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(true, previewPositionMs: ms),
      onScrubCancel: () => ref
          .read(playbackPositionProvider.notifier)
          .setScrubbing(false),
      onSeekCommit: (ms) =>
          unawaited(ref.read(engineControllerProvider).seekAndSync(ms)),
    );

    final stagesBody = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _pipelineStage(
          index: '1',
          title: l10n.pipelineStageAudio,
          body: audioSummary,
          glass: glass,
        ),
        _pipelineArrow(glass, 0.0),
        _pipelineStage(
          index: '2',
          title: l10n.pipelineStageTrack,
          body: trackSummary,
          glass: glass,
        ),
        _pipelineArrow(glass, 0.25),
        _pipelineStage(
          index: '3',
          title: l10n.pipelineStageOutput,
          body: outputSummary,
          glass: glass,
        ),
        _pipelineArrow(glass, 0.50),
        _pipelineStage(
          index: '4',
          title: l10n.pipelineStageHardware,
          body: hardwareSummary,
          glass: glass,
        ),
      ],
    );

    final fullCard = WindChimeGlassContainer(
      borderRadius: BorderRadius.circular(24),
      padding: const EdgeInsets.fromLTRB(18, 20, 18, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.pipelineTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 12),
          progressBar,
          const SizedBox(height: 14),
          stagesBody,
        ],
      ),
    );

    final anim = animation;
    final origin = originRect;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (anim == null || origin == null || origin.isEmpty) {
            return BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
              child: Container(
                color: Colors.transparent,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: GestureDetector(
                  onTap: () {},
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: fullCard,
                  ),
                ),
              ),
            );
          }

          final screenW = constraints.maxWidth;
          final screenH = constraints.maxHeight;
          final targetW = math.min(screenW - 40.0, 420.0);
          final targetH = math.min(504.0, screenH - 48.0);
          final cardRect = Rect.fromCenter(
            center: Offset(screenW * 0.5, screenH * 0.5),
            width: targetW,
            height: targetH,
          );

          // Exact target slot geometry inside the expanded backing plate:
          // top padding (18) + title height (22) + gap (12) = 52px; horizontal padding = 18px.
          const double cardPadH = 18.0;
          const double cardPadTop = 18.0;
          const double titleBoxH = 22.0;
          const double titleGap = 12.0;
          const double targetBarH = 28.0;
          const double barTopInsetTarget = cardPadTop + titleBoxH + titleGap;

          return AnimatedBuilder(
            animation: anim,
            builder: (context, _) {
              final rawT = anim.value.clamp(0.0, 1.0);
              final isReversing = anim.status == AnimationStatus.reverse;

              // UNIFIED jelly elastic motion curve shared by BOTH the backing plate and the
              // progress bar so their speed, arc, and bounce match 100% on every frame!
              final double posT;
              final double sigma;
              final double plateActivationAlpha;
              final double titleAlpha;
              final double bodyAlpha;

              if (isReversing) {
                final rev = 1.0 - rawT;
                posT = 1.0 - WindChimeMotion.jelly.transform(rev);
                sigma = 12.0 * (1.0 - Curves.easeOut.transform(rev));
                bodyAlpha = (1.0 -
                        Curves.easeOut.transform((rev / 0.36).clamp(0.0, 1.0)))
                    .clamp(0.0, 1.0);
                titleAlpha = (1.0 -
                        Curves.easeOut.transform((rev / 0.32).clamp(0.0, 1.0)))
                    .clamp(0.0, 1.0);
                plateActivationAlpha = (1.0 -
                        Curves.easeIn.transform(
                          ((rev - 0.80) / 0.20).clamp(0.0, 1.0),
                        ))
                    .clamp(0.0, 1.0);
              } else {
                posT = WindChimeMotion.jelly.transform(rawT);
                sigma = 12.0 * Curves.easeOut.transform(rawT);
                plateActivationAlpha = Curves.easeOut.transform(
                  (rawT / 0.14).clamp(0.0, 1.0),
                );
                titleAlpha = Curves.easeOut.transform(
                  ((rawT - 0.22) / 0.42).clamp(0.0, 1.0),
                );
                bodyAlpha = Curves.easeOut.transform(
                  ((rawT - 0.26) / 0.46).clamp(0.0, 1.0),
                );
              }

              // Layer A: Backing plate starts identically sized behind the progress bar at `origin`,
              // activates and expands with elastic jelly bounce into `cardRect`.
              // Dampen negative rebound slightly so the progress bar cushions cleanly (~9dp)
              // into its slot without colliding with the bottom Taskbar, and keep `plateH >= origin.height`
              // + `plateRadius <= plateH * 0.5` so `.clamp()` can NEVER throw `ArgumentError`!
              final centerT = posT < 0.0 ? posT * 0.28 : posT;
              final plateCenter =
                  Offset.lerp(origin.center, cardRect.center, centerT) ??
                  cardRect.center;
              final plateW =
                  (lerpDouble(origin.width, cardRect.width, posT) ??
                          cardRect.width)
                      .clamp(origin.width * 0.96, screenW * 1.05);
              final plateH =
                  (lerpDouble(origin.height, cardRect.height, posT) ??
                          cardRect.height)
                      .clamp(origin.height, screenH * 1.05);
              final plateRect = Rect.fromCenter(
                center: plateCenter,
                width: plateW,
                height: plateH,
              );
              final k = posT.clamp(0.0, 1.0);
              final maxPlateRadius = math.max(0.0, plateH * 0.5);
              final plateRadius =
                  (lerpDouble(origin.height * 0.5, 24.0, k) ?? 24.0)
                      .clamp(0.0, maxPlateRadius);

              // Layer B: Progress Bar rides strictly LOCKED inside the live `plateRect` trajectory:
              // - At k = 0: exact `origin` rect (inset 0, height 25).
              // - Throughout 0..1: exact same velocity & arc as `plateRect`, smoothly insetting
              //   into the top slot (`left + 18k`, `top + 52k`, `width - 36k`, `height 25 -> 28`).
              // - At k = 1: pixel-exact slot inside `cardRect`!
              final barLeft = plateRect.left + cardPadH * k;
              final barTop = plateRect.top + barTopInsetTarget * k;
              final barWidth =
                  (plateRect.width - cardPadH * 2.0 * k).clamp(80.0, screenW);
              final barHeight =
                  lerpDouble(origin.height, targetBarH, k) ?? targetBarH;
              final barRect = Rect.fromLTWH(
                barLeft,
                barTop,
                barWidth,
                barHeight,
              );
              final barTouchRect = Rect.fromCenter(
                center: barRect.center,
                width: barRect.width,
                height: math.max(barRect.height, 48.0),
              );

              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. Progressive transparent blur strictly BEHIND backing plate & bar
                  if (sigma > 0.05)
                    Positioned.fill(
                      child: BackdropFilter(
                        filter: ImageFilter.blur(
                          sigmaX: sigma,
                          sigmaY: sigma,
                        ),
                        child: const ColoredBox(color: Colors.transparent),
                      ),
                    ),

                  // 2. Backing Plate (底板): awakens behind progress bar and expands into 4-stage card
                  Positioned.fromRect(
                    rect: plateRect,
                    child: Opacity(
                      opacity: plateActivationAlpha,
                      child: GestureDetector(
                        onTap: () {},
                        child: WindChimeGlassContainer(
                          borderRadius: BorderRadius.circular(plateRadius),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(plateRadius),
                            child: OverflowBox(
                              alignment: Alignment.topCenter,
                              minWidth: targetW,
                              maxWidth: targetW,
                              minHeight: targetH,
                              maxHeight: targetH,
                              child: SizedBox(
                                width: targetW,
                                height: targetH,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    cardPadH,
                                    cardPadTop,
                                    cardPadH,
                                    18,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      SizedBox(
                                        height: titleBoxH,
                                        child: Opacity(
                                          opacity: titleAlpha,
                                          child: Center(
                                            child: Text(
                                              l10n.pipelineTitle,
                                              textAlign: TextAlign.center,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 15.5,
                                                fontWeight: FontWeight.w700,
                                                color:
                                                    glass.foregroundStrongColor,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      // Exact reserved landing slot for Layer 3 (morphing progress bar)
                                      const SizedBox(
                                        height: titleGap + targetBarH + 14.0,
                                      ),
                                      Expanded(
                                        child: Opacity(
                                          opacity: bodyAlpha,
                                          child: SingleChildScrollView(
                                            physics:
                                                const BouncingScrollPhysics(),
                                            child: stagesBody,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 3. Progress Bar itself morphing & translating seamlessly into the backing plate slot
                  Positioned.fromRect(
                    rect: barTouchRect,
                    child: GestureDetector(
                      onTap: () {},
                      child: WindChimeCapsuleProgressBar(
                        positionMs: pos.positionMs,
                        durationMs: dur,
                        height: barRect.height,
                        dragMode: dragMode,
                        centerLabel: brief,
                        animateChevrons: isPlaying,
                        onScrubStart: () => ref
                            .read(playbackPositionProvider.notifier)
                            .setScrubbing(true),
                        onScrubUpdate: (ms) => ref
                            .read(playbackPositionProvider.notifier)
                            .setScrubbing(true, previewPositionMs: ms),
                        onScrubCancel: () => ref
                            .read(playbackPositionProvider.notifier)
                            .setScrubbing(false),
                        onSeekCommit: (ms) => unawaited(
                          ref.read(engineControllerProvider).seekAndSync(ms),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _pipelineStage({
    required String index,
    required String title,
    required String body,
    required WindChimeGlassTheme glass,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: glass.activeChipSurfaceColor,
        border: Border.all(color: glass.glassBorderColor, width: 0.8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: glass.foregroundMutedColor.withValues(alpha: 0.25),
            ),
            alignment: Alignment.center,
            child: Text(
              index,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: glass.foregroundStrongColor,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: glass.foregroundStrongColor,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: TextStyle(
                    fontSize: 11.2,
                    height: 1.38,
                    color: glass.foregroundColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _pipelineArrow(WindChimeGlassTheme glass, double phaseOffset) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Center(
        child: WindChimeRacingChevrons(
          direction: AxisDirection.down,
          color: glass.foregroundMutedColor,
          size: 10.0,
          phaseOffset: phaseOffset,
        ),
      ),
    );
  }
}
