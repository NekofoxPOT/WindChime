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
          const targetH = 500.0;
          final targetRect = Rect.fromCenter(
            center: Offset(screenW * 0.5, screenH * 0.5),
            width: targetW,
            height: math.min(targetH, screenH - 48.0),
          );

          return AnimatedBuilder(
            animation: anim,
            builder: (context, _) {
              final rawT = anim.value.clamp(0.0, 1.0);
              final posT = const Cubic(0.22, 1.0, 0.36, 1.0).transform(rawT);
              final sigma = 12.0 * Curves.easeOut.transform(rawT);
              final curRect = Rect.lerp(origin, targetRect, posT) ?? targetRect;
              final curRadius = lerpDouble(12.5, 24.0, posT) ?? 24.0;
              final bodyAlpha = ((rawT - 0.22) / 0.55).clamp(0.0, 1.0);
              final titleAlpha = ((rawT - 0.18) / 0.45).clamp(0.0, 1.0);

              Widget morphLayer = Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fromRect(
                    rect: curRect,
                    child: GestureDetector(
                      onTap: () {},
                      child: WindChimeGlassContainer(
                        borderRadius: BorderRadius.circular(curRadius),
                        padding: EdgeInsets.symmetric(
                          horizontal: lerpDouble(0, 18, posT) ?? 18,
                          vertical: lerpDouble(0, 18, posT) ?? 18,
                        ),
                        child: ClipRect(
                          child: Column(
                            mainAxisSize: MainAxisSize.max,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (posT > 0.15)
                                Opacity(
                                  opacity: titleAlpha,
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: Text(
                                      l10n.pipelineTitle,
                                      textAlign: TextAlign.center,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                        color: glass.foregroundStrongColor,
                                      ),
                                    ),
                                  ),
                                ),
                              progressBar,
                              if (posT > 0.22)
                                Expanded(
                                  child: Opacity(
                                    opacity: bodyAlpha,
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: SingleChildScrollView(
                                        physics: const BouncingScrollPhysics(),
                                        child: stagesBody,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );

              if (sigma > 0.05) {
                morphLayer = BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                  child: Container(color: Colors.transparent, child: morphLayer),
                );
              }
              return morphLayer;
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
