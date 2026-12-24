import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// 1:1 original `files/js/function.js:11-122` Card-Scoped Track Detail Popup (`ref2_track_detail_real.png`):
///
/// - Mounts **inside `.files_main_bar`** so `BackdropFilter(sigma: 10)` blurs ONLY the
///   song list card (leaving header, category bar, and Taskbar crisp and unblurred!).
/// - Pure `opacity 0 <-> 1` (`300ms ease`, zero scale/bounce).
/// - Minimalist `260px` wide glass sheet with NO cover art and NO action buttons:
///   centered title + 4 tag rows (`歌手 / 专辑 / 专辑作者 / 流派`) + 1px divider +
///   7 technical rows (`文件名 / 类型 / 声道 / 采样率 / 位深 / 码率 / 时长`).
class WindChimeTrackDetailCardOverlay extends ConsumerStatefulWidget {
  const WindChimeTrackDetailCardOverlay({
    super.key,
    required this.trackId,
    required this.onClose,
  });

  final int? trackId;
  final VoidCallback onClose;

  @override
  ConsumerState<WindChimeTrackDetailCardOverlay> createState() =>
      _WindChimeTrackDetailCardOverlayState();
}

class _WindChimeTrackDetailCardOverlayState
    extends ConsumerState<WindChimeTrackDetailCardOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  int? _renderedTrackId;
  TrackDetailDto? _detail;
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: WindChimeMotion.standard,
      reverseDuration: WindChimeMotion.standard,
    )..addStatusListener((status) {
        if (status == AnimationStatus.dismissed &&
            widget.trackId == null &&
            mounted) {
          setState(() {
            _renderedTrackId = null;
            _detail = null;
            _error = null;
          });
        }
      });

    if (widget.trackId != null) {
      _openTrack(widget.trackId!);
    }
  }

  @override
  void didUpdateWidget(covariant WindChimeTrackDetailCardOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.trackId != oldWidget.trackId) {
      if (widget.trackId != null) {
        _openTrack(widget.trackId!);
      } else {
        _controller.reverse();
      }
    }
  }

  void _openTrack(int trackId) {
    _renderedTrackId = trackId;
    _detail = null;
    _error = null;
    _loading = true;
    _controller.forward();
    unawaited(_load(trackId));
  }

  Future<void> _load(int trackId) async {
    try {
      final res = await rust_lib.getTrackDetail(trackId: trackId);
      if (!mounted || _renderedTrackId != trackId) return;
      setState(() {
        _detail = res;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || _renderedTrackId != trackId) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        if (_controller.isDismissed && widget.trackId == null) {
          return const SizedBox.shrink();
        }
        final glass = WindChimeGlassTheme.of(context);
        final l10n = ref.watch(windChimeL10nProvider);
        final progress = Curves.ease.transform(_controller.value).clamp(0.0, 1.0);
        final sigma = (progress * 10.0).clamp(0.0, 10.0);
        final isInteractive = widget.trackId != null;

        final Widget cardLayer = Container(
          color: Colors.black.withValues(alpha: 0.02 * progress),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Opacity(
            opacity: progress,
            child: GestureDetector(
              onTap: () {},
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 270, minWidth: 248),
                child: WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 22,
                  ),
                  child: _buildInner(glass, l10n),
                ),
              ),
            ),
          ),
        );

        return Positioned.fill(
          child: IgnorePointer(
            ignoring: !isInteractive,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(25),
                child: sigma > 0.05
                    ? BackdropFilter(
                        filter: ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
                        child: cardLayer,
                      )
                    : cardLayer,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildInner(WindChimeGlassTheme glass, WindChimeL10n l10n) {
    if (_loading) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 24),
        child: Text(
          l10n.loadingMetadata,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 13.5,
            color: glass.foregroundColor,
          ),
        ),
      );
    }
    final detail = _detail;
    if (_error != null) {
      return Text(
        l10n.loadMetadataFailed(_error!),
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: glass.foregroundColor),
      );
    }
    if (detail == null) {
      return Text(
        l10n.trackNotFound,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: glass.foregroundColor),
      );
    }

    final specs = formatAudioSpecLines(
      sampleRateHz: detail.sampleRateHz,
      bitDepth: detail.bitDepth,
      bitrateBps: detail.bitrateBps,
      badge: detail.qualityBadge,
    );
    final fileStem = stripAudioExtension(detail.fileName);
    final typeText = detail.codec.trim().isNotEmpty
        ? detail.codec.trim().toUpperCase()
        : detail.format.name.toUpperCase();

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            detail.title.isNotEmpty ? detail.title : fileStem,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(height: 14),
          // Group 1: 4 music tag rows (`歌手 / 专辑 / 专辑作者 / 流派`)
          _metaRow(
            l10n.metaArtist,
            l10n.localizeArtist(detail.artistDisplay),
            glass,
          ),
          _metaRow(
            l10n.metaAlbum,
            l10n.localizeAlbum(detail.albumName),
            glass,
          ),
          _metaRow(
            l10n.metaAlbumArtist,
            l10n.localizeAlbumArtist(detail.albumArtist),
            glass,
          ),
          _metaRow(
            l10n.metaGenre,
            l10n.localizeGenre(detail.genre),
            glass,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Container(
              height: 1,
              color: const Color.fromRGBO(255, 255, 255, 0.22),
            ),
          ),
          // Group 2: 7 technical rows (`文件名 / 类型 / 声道 / 采样率 / 位深 / 码率 / 时长`)
          _metaRow(l10n.metaFileName, fileStem.isNotEmpty ? fileStem : '-', glass),
          _metaRow(l10n.metaFormat, typeText, glass),
          _metaRow(
            l10n.metaChannels,
            detail.channels > 0 ? '${detail.channels}' : '-',
            glass,
          ),
          _metaRow(l10n.metaSampleRate, specs.line1, glass),
          _metaRow(l10n.metaBitDepth, specs.line2, glass),
          _metaRow(l10n.metaBitrate, specs.line3, glass),
          _metaRow(
            l10n.metaDuration,
            formatDurationMs(detail.durationMs.toInt()),
            glass,
          ),
        ],
      ),
    );
  }

  Widget _metaRow(String label, String value, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.8,
              fontWeight: FontWeight.w600,
              color: glass.foregroundStrongColor,
            ),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12,
                color: glass.foregroundColor,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
