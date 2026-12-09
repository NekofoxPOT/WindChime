import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/app/shell/navigation_state.dart';
import 'package:windchime/app/state/windchime_state.dart';
import 'package:windchime/app/theme/windchime_copywriting.dart';
import 'package:windchime/app/theme/windchime_glass_theme.dart';
import 'package:windchime/app/theme/windchime_motion.dart';
import 'package:windchime/app/widgets/ambient_cover_backdrop.dart';
import 'package:windchime/app/widgets/glass_container.dart';
import 'package:windchime/app/widgets/tactile_glass_button.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';

/// Centered Liquid Glass Track Detail Sheet (`doc/01 §2.1` & `doc/03 §3.2`).
class WindChimeTrackDetailModal extends ConsumerStatefulWidget {
  const WindChimeTrackDetailModal({super.key, required this.trackId});

  final int trackId;

  @override
  ConsumerState<WindChimeTrackDetailModal> createState() =>
      _WindChimeTrackDetailModalState();
}

class _WindChimeTrackDetailModalState
    extends ConsumerState<WindChimeTrackDetailModal> {
  TrackDetailDto? _detail;
  String? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final res = await rust_lib.getTrackDetail(trackId: widget.trackId);
      if (!mounted) return;
      setState(() {
        _detail = res;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _toggleFav() async {
    final detail = _detail;
    if (detail == null) return;
    final nextFav = await rust_lib.toggleFavorite(trackId: detail.id);
    if (nextFav) {
      ref.read(toastProvider.notifier).show(WindChimeCopy.toastLikeAdded);
    }
    if (!mounted) return;
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final glass = WindChimeGlassTheme.of(context);
    final detail = _detail;

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => ref.read(shellNavigationProvider.notifier).closeModal(),
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
          child: Container(
            color: Colors.black.withValues(alpha: 0.30),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 22),
            child: GestureDetector(
              onTap: () {},
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(begin: 0.90, end: 1.0),
                duration: WindChimeMotion.medium,
                curve: WindChimeMotion.jelly,
                builder: (_, scale, child) =>
                    Transform.scale(scale: scale, child: child),
                child: WindChimeGlassContainer(
                  width: 340,
                  borderRadius: BorderRadius.circular(24),
                  padding: const EdgeInsets.all(20),
                  surfaceTint: glass.isLightCover
                      ? Colors.white.withValues(alpha: 0.34)
                      : Colors.black.withValues(alpha: 0.32),
                  child: _loading
                      ? const SizedBox(
                          height: 160,
                          child: Center(child: CircularProgressIndicator()),
                        )
                      : (_error != null || detail == null)
                      ? Text(
                          '读取曲目信息失败：${_error ?? "未知错误"}',
                          style: TextStyle(color: glass.foregroundStrongColor),
                        )
                      : _buildBody(detail, glass),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(TrackDetailDto detail, WindChimeGlassTheme glass) {
    final specs = formatAudioSpecLines(
      sampleRateHz: detail.sampleRateHz,
      bitDepth: detail.bitDepth,
      bitrateBps: detail.bitrateBps,
      badge: detail.qualityBadge,
    );
    final sizeMb = (detail.fileSize.toDouble() / (1024 * 1024))
        .toStringAsFixed(2);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            WindChimeCoverImage(
              coverPath: detail.thumbCoverPath ?? detail.mediumCoverPath,
              size: 56,
              borderRadius: BorderRadius.circular(14),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    detail.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w700,
                      color: glass.foregroundStrongColor,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    detail.artistDisplay,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: glass.foregroundColor,
                    ),
                  ),
                ],
              ),
            ),
            WindChimeTactileButton(
              isActive: detail.isFavorite,
              pressedScale: WindChimeMotion.scaleIconPress,
              onTap: () => unawaited(_toggleFav()),
              builder: (_, fg, _) => Icon(
                detail.isFavorite
                    ? Icons.favorite_rounded
                    : Icons.favorite_border_rounded,
                color: detail.isFavorite ? glass.accentColor : fg,
                size: 24,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Divider(color: glass.dividerColor, height: 1),
        const SizedBox(height: 12),
        _specRow('专辑', detail.albumName.isEmpty ? '未知专辑' : detail.albumName, glass),
        _specRow(
          '规格',
          '${detail.codec.toUpperCase()} · ${specs.line1} / ${specs.line2} / ${specs.line3}',
          glass,
        ),
        _specRow(
          '声道 / 时长',
          '${detail.channels} ch · ${formatDurationMs(detail.durationMs.toInt())} · $sizeMb MB',
          glass,
        ),
        if (detail.genre.isNotEmpty) _specRow('流派', detail.genre, glass),
        _specRow('路径', detail.path, glass, maxLines: 2),
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          child: WindChimeTactileButton(
            useGlassContainer: true,
            height: 42,
            borderRadius: BorderRadius.circular(21),
            onTap: () =>
                ref.read(shellNavigationProvider.notifier).closeModal(),
            builder: (_, fg, _) => Text(
              '关闭',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _specRow(
    String label,
    String value,
    WindChimeGlassTheme glass, {
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 68,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: glass.foregroundMutedColor,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              maxLines: maxLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: glass.foregroundStrongColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
