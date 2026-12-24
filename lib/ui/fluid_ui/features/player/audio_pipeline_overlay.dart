import 'dart:async';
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

/// PowerAmp-style 4-Stage Audio Signal Path Overlay triggered by long-pressing
/// the Player progress bar (W37 #9, D18).
///
/// Displays a live cloned progress bar on top with the honest 4-stage pipeline below:
/// `音频 (Audio Source) → 音轨 (Track / DSP) → 输出接口 (Output Interface) → 硬件输出 (Hardware)`.
class WindChimeAudioPipelineModal extends ConsumerWidget {
  const WindChimeAudioPipelineModal({
    super.key,
    @visibleForTesting this.overrideDiagnosticsForTest,
    @visibleForTesting this.overrideRouteForTest,
  });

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
        'float32 DSP · ${resampling ? l10n.pipelineResampleActive : l10n.pipelineResampleBypass}\n'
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
      AudioBufferPresetDto.lowLatency => 'Low Latency',
      AudioBufferPresetDto.stable => 'Stable',
      _ => 'Balanced',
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

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: Container(
          color: Colors.black.withValues(alpha: 0.14),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: GestureDetector(
            onTap: () {},
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: WindChimeGlassContainer(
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
                    WindChimeCapsuleProgressBar(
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
                      onSeekCommit: (ms) => unawaited(
                        ref.read(engineControllerProvider).seekAndSync(ms),
                      ),
                    ),
                    const SizedBox(height: 14),
                    _pipelineStage(
                      index: '1',
                      title: l10n.pipelineStageAudio,
                      body: audioSummary,
                      glass: glass,
                    ),
                    _pipelineArrow(glass),
                    _pipelineStage(
                      index: '2',
                      title: l10n.pipelineStageTrack,
                      body: trackSummary,
                      glass: glass,
                    ),
                    _pipelineArrow(glass),
                    _pipelineStage(
                      index: '3',
                      title: l10n.pipelineStageOutput,
                      body: outputSummary,
                      glass: glass,
                    ),
                    _pipelineArrow(glass),
                    _pipelineStage(
                      index: '4',
                      title: l10n.pipelineStageHardware,
                      body: hardwareSummary,
                      glass: glass,
                      highlight: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _pipelineStage({
    required String index,
    required String title,
    required String body,
    required WindChimeGlassTheme glass,
    bool highlight = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: highlight
            ? glass.accentColor.withValues(alpha: 0.14)
            : glass.activeChipSurfaceColor,
        border: Border.all(
          color: highlight
              ? glass.accentColor.withValues(alpha: 0.45)
              : glass.glassBorderColor,
          width: 0.8,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: highlight
                  ? glass.accentColor
                  : glass.foregroundMutedColor.withValues(alpha: 0.25),
            ),
            alignment: Alignment.center,
            child: Text(
              index,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: highlight
                    ? Colors.black.withValues(alpha: 0.72)
                    : glass.foregroundStrongColor,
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

  Widget _pipelineArrow(WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Icon(
        Icons.arrow_downward_rounded,
        size: 14,
        color: glass.foregroundMutedColor,
      ),
    );
  }
}
