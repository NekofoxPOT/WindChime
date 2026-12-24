import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/commands/playback.dart' as rust_pb;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// Card-Scoped Track Detail Popup (`files/js/function.js:11-122` + W34 #6 2-2-1 Actions):
///
/// - Mounts **inside `.files_main_bar`** so `BackdropFilter(sigma: 10)` blurs ONLY the
///   song list card (leaving header, category bar, and Taskbar crisp and unblurred!).
/// - Displays centered title + 4 tag rows (`歌手 / 专辑 / 专辑作者 / 流派`) +
///   **2-2-1** five Liquid Glass capsule buttons (`添加到列表末尾 / 下一首播放 / 分享歌曲 /
///   添加歌曲 / 删除歌曲`) + 1px divider + 7 technical rows (`文件名 / 类型 / 声道 / 采样率 /
///   位深 / 码率 / 时长`).
/// - Tapping `添加歌曲` switches inline to an internal-playlist picker with quick create.
class WindChimeTrackDetailCardOverlay extends ConsumerStatefulWidget {
  const WindChimeTrackDetailCardOverlay({
    super.key,
    required this.trackId,
    required this.onClose,
    @visibleForTesting this.initialDetailForTest,
    @visibleForTesting this.initialPlaylistsForTest,
  });

  final int? trackId;
  final VoidCallback onClose;
  final TrackDetailDto? initialDetailForTest;
  final List<PlaylistSummaryDto>? initialPlaylistsForTest;

  @override
  ConsumerState<WindChimeTrackDetailCardOverlay> createState() =>
      _WindChimeTrackDetailCardOverlayState();
}

class _WindChimeTrackDetailCardOverlayState
    extends ConsumerState<WindChimeTrackDetailCardOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  final TextEditingController _quickPlaylistCtrl = TextEditingController();

  int? _renderedTrackId;
  TrackDetailDto? _detail;
  bool _loading = false;
  String? _error;

  bool _showingPlaylistPicker = false;
  bool _loadingPlaylists = false;
  List<PlaylistSummaryDto> _internalPlaylists = const [];

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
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
              _showingPlaylistPicker = false;
              _quickPlaylistCtrl.clear();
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
    _showingPlaylistPicker = false;
    _quickPlaylistCtrl.clear();
    _error = null;
    if (widget.initialDetailForTest != null &&
        widget.initialDetailForTest!.id == trackId) {
      _detail = widget.initialDetailForTest;
      _loading = false;
      _controller.value = 1.0;
      return;
    }
    _detail = null;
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

  Future<void> _openPlaylistPicker() async {
    WindChimeHaptics.tap();
    if (widget.initialPlaylistsForTest != null) {
      setState(() {
        _showingPlaylistPicker = true;
        _loadingPlaylists = false;
        _internalPlaylists = widget.initialPlaylistsForTest!
            .where((p) => p.kind == PlaylistKindDto.internal)
            .toList(growable: false);
      });
      return;
    }
    setState(() {
      _showingPlaylistPicker = true;
      _loadingPlaylists = true;
    });
    try {
      final all = await rust_lib.listPlaylists();
      if (!mounted || !_showingPlaylistPicker) return;
      setState(() {
        _internalPlaylists = all
            .where((p) => p.kind == PlaylistKindDto.internal)
            .toList(growable: false);
        _loadingPlaylists = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _internalPlaylists = const [];
        _loadingPlaylists = false;
      });
    }
  }

  Future<void> _handleAppendToQueue(TrackDetailDto detail, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    try {
      await rust_pb.appendToQueue(trackId: detail.id);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.appendedToQueueToast);
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _handlePlayNext(TrackDetailDto detail, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    try {
      await rust_pb.insertPlayNext(trackId: detail.id);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.insertedPlayNextToast);
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _handleShareTrack(TrackDetailDto detail, WindChimeL10n l10n) async {
    WindChimeHaptics.tap();
    try {
      final paths = await rust_lib.getTrackSharePaths(trackId: detail.id);
      if (paths.isEmpty) {
        if (mounted) {
          ref.read(toastProvider.notifier).show(l10n.shareUnavailableToast);
        }
        return;
      }
      final ok = await WindChimePlatformBridge.instance.shareFiles(paths);
      if (!ok && mounted) {
        ref.read(toastProvider.notifier).show(l10n.shareUnavailableToast);
      }
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  void _handleDeleteTrack(TrackDetailDto detail, WindChimeL10n l10n) {
    WindChimeHaptics.heavy();
    final displayTitle = detail.title.isNotEmpty
        ? detail.title
        : stripAudioExtension(detail.fileName);
    ref.read(shellNavigationProvider.notifier).openConfirmDialog(
      ConfirmDialogPayload(
        title: l10n.confirmDeleteTrackTitle,
        message: l10n.confirmDeleteTrackMessage(displayTitle),
        confirmLabel: l10n.confirmDeleteTrackAction,
        isDestructive: true,
        onConfirm: () {
          unawaited(_executeDeleteTrack(detail.id, l10n));
        },
      ),
    );
  }

  Future<void> _executeDeleteTrack(int trackId, WindChimeL10n l10n) async {
    try {
      final report = await rust_lib.deleteTrackFiles(trackId: trackId);
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.trackDeletedToast(report.deletedLrcPath != null));
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _addToExistingPlaylist(
    PlaylistSummaryDto pl,
    TrackDetailDto detail,
    WindChimeL10n l10n,
  ) async {
    WindChimeHaptics.tap();
    try {
      final added = await rust_lib.addTrackToPlaylist(
        playlistId: pl.id,
        trackId: detail.id,
      );
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(
            added
                ? l10n.addedToPlaylistToast(pl.name)
                : l10n.trackAlreadyInPlaylistToast(pl.name),
          );
      setState(() => _showingPlaylistPicker = false);
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _quickCreateAndAdd(
    TrackDetailDto detail,
    WindChimeL10n l10n,
  ) async {
    final name = _quickPlaylistCtrl.text.trim();
    if (name.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    WindChimeHaptics.tap();
    try {
      final created = await rust_lib.createPlaylist(name: name);
      await rust_lib.addTrackToPlaylist(
        playlistId: created.id,
        trackId: detail.id,
      );
      if (!mounted) return;
      _quickPlaylistCtrl.clear();
      ref.read(toastProvider.notifier).show(l10n.addedToPlaylistToast(created.name));
      setState(() => _showingPlaylistPicker = false);
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  @override
  void dispose() {
    _quickPlaylistCtrl.dispose();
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
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Opacity(
            opacity: progress,
            child: GestureDetector(
              onTap: () {},
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 296, minWidth: 256),
                child: WindChimeGlassContainer(
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 20,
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
          style: TextStyle(fontSize: 13.5, color: glass.foregroundColor),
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

    if (_showingPlaylistPicker) {
      return _buildPlaylistPickerView(detail, glass, l10n);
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
          const SizedBox(height: 12),
          // Group 1: 4 music tag rows (`歌手 / 专辑 / 专辑作者 / 流派`)
          _metaRow(
            l10n.metaArtist,
            l10n.localizeArtist(detail.artistDisplay),
            glass,
          ),
          _metaRow(l10n.metaAlbum, l10n.localizeAlbum(detail.albumName), glass),
          _metaRow(
            l10n.metaAlbumArtist,
            l10n.localizeAlbumArtist(detail.albumArtist),
            glass,
          ),
          _metaRow(l10n.metaGenre, l10n.localizeGenre(detail.genre), glass),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Container(
              height: 1,
              color: const Color.fromRGBO(255, 255, 255, 0.22),
            ),
          ),
          // W34 #6: 2-2-1 Liquid Glass capsule action grid strictly between Genre and Filename
          _buildActionCapsules(detail, glass, l10n),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Container(
              height: 1,
              color: const Color.fromRGBO(255, 255, 255, 0.22),
            ),
          ),
          // Group 2: 7 technical rows (`文件名 / 类型 / 声道 / 采样率 / 位深 / 码率 / 时长`)
          _metaRow(
            l10n.metaFileName,
            fileStem.isNotEmpty ? fileStem : '-',
            glass,
          ),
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

  Widget _buildActionCapsules(
    TrackDetailDto detail,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: _actionCapsule(
                key: const ValueKey<String>('track_action_append'),
                label: l10n.actionAppendToQueue,
                icon: Icons.playlist_add_rounded,
                glass: glass,
                onTap: () => unawaited(_handleAppendToQueue(detail, l10n)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _actionCapsule(
                key: const ValueKey<String>('track_action_play_next'),
                label: l10n.actionPlayNext,
                icon: Icons.queue_play_next_rounded,
                glass: glass,
                onTap: () => unawaited(_handlePlayNext(detail, l10n)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: _actionCapsule(
                key: const ValueKey<String>('track_action_share'),
                label: l10n.actionShareTrack,
                icon: Icons.share_rounded,
                glass: glass,
                onTap: () => unawaited(_handleShareTrack(detail, l10n)),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _actionCapsule(
                key: const ValueKey<String>('track_action_add_playlist'),
                label: l10n.actionAddToPlaylist,
                icon: Icons.library_add_rounded,
                glass: glass,
                onTap: () => unawaited(_openPlaylistPicker()),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _actionCapsule(
          key: const ValueKey<String>('track_action_delete'),
          label: l10n.actionDeleteTrack,
          icon: Icons.delete_outline_rounded,
          glass: glass,
          destructive: true,
          onTap: () => _handleDeleteTrack(detail, l10n),
        ),
      ],
    );
  }

  Widget _actionCapsule({
    required Key key,
    required String label,
    required IconData icon,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    final tint = destructive
        ? const Color(0xFFE05263)
        : glass.foregroundStrongColor;
    return WindChimeTactileButton(
      key: key,
      useGlassContainer: true,
      width: double.infinity,
      height: 36,
      minTouchSize: 36,
      borderRadius: BorderRadius.circular(18),
      pressedScale: 0.94,
      onTap: onTap,
      builder: (_, fg, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: destructive
              ? const Color(0xFFE05263).withValues(alpha: 0.12)
              : Colors.transparent,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 14.5, color: destructive ? tint : fg),
              const SizedBox(width: 4.5),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: destructive ? tint : fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlaylistPickerView(
    TrackDetailDto detail,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            WindChimeTactileButton(
              useGlassContainer: true,
              width: 30,
              height: 30,
              minTouchSize: 32,
              circularHitTest: true,
              borderRadius: BorderRadius.circular(15),
              pressedScale: 0.92,
              onTap: () => setState(() => _showingPlaylistPicker = false),
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.chevronBack,
                size: 16,
                color: fg,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.pickPlaylistTitle,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_loadingPlaylists)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: glass.accentColor,
                ),
              ),
            ),
          )
        else if (_internalPlaylists.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              l10n.noPlaylistsTitle,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: glass.foregroundMutedColor),
            ),
          )
        else
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 190),
            child: ListView.separated(
              shrinkWrap: true,
              physics: const BouncingScrollPhysics(),
              itemCount: _internalPlaylists.length,
              separatorBuilder: (_, _) => const SizedBox(height: 6),
              itemBuilder: (context, index) {
                final pl = _internalPlaylists[index];
                return WindChimeTactileButton(
                  useGlassContainer: true,
                  width: double.infinity,
                  height: 40,
                  minTouchSize: 40,
                  borderRadius: BorderRadius.circular(12),
                  pressedScale: 0.96,
                  onTap: () =>
                      unawaited(_addToExistingPlaylist(pl, detail, l10n)),
                  builder: (_, fg, _) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        WindChimeIcon(
                          WindChimeIconData.queue,
                          size: 14,
                          color: fg,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            pl.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                        ),
                        Text(
                          '${pl.trackCount}',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: glass.foregroundMutedColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Container(height: 1, color: glass.dividerColor),
        ),
        Row(
          children: [
            Expanded(
              child: Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: glass.activeChipSurfaceColor,
                ),
                alignment: Alignment.center,
                child: TextField(
                  controller: _quickPlaylistCtrl,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: glass.foregroundStrongColor,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    hintText: l10n.quickCreatePlaylistHint,
                    hintStyle: TextStyle(
                      fontSize: 12,
                      color: glass.foregroundMutedColor,
                    ),
                  ),
                  onSubmitted: (_) =>
                      unawaited(_quickCreateAndAdd(detail, l10n)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            WindChimeTactileButton(
              useGlassContainer: true,
              height: 36,
              minTouchSize: 36,
              borderRadius: BorderRadius.circular(18),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              isActive: true,
              onTap: () => unawaited(_quickCreateAndAdd(detail, l10n)),
              builder: (_, fg, _) => Text(
                l10n.createAndAddBtn,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _metaRow(String label, String value, WindChimeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.0),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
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
