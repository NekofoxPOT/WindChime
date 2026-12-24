import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:windchime/core/l10n/windchime_l10n.dart';
import 'package:windchime/core/platform/platform_bridge.dart';
import 'package:windchime/core/platform/windchime_haptics.dart';
import 'package:windchime/core/state/navigation_state.dart';
import 'package:windchime/core/state/windchime_state.dart';
import 'package:windchime/src/rust/api/commands/library.dart' as rust_lib;
import 'package:windchime/src/rust/api/dto.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_glass_theme.dart';
import 'package:windchime/ui/fluid_ui/theme/windchime_motion.dart';
import 'package:windchime/ui/fluid_ui/widgets/glass_container.dart';
import 'package:windchime/ui/fluid_ui/widgets/tactile_glass_button.dart';
import 'package:windchime/ui/fluid_ui/widgets/windchime_icons.dart';

/// Card-scoped Liquid Glass overlay for creating a new internal playlist or
/// importing an `.m3u` / `.m3u8` file as an independent internal playlist (W34 #7).
class WindChimeCreatePlaylistOverlay extends ConsumerStatefulWidget {
  const WindChimeCreatePlaylistOverlay({
    super.key,
    required this.visible,
    required this.onClose,
    this.onCreatedOrImported,
  });

  final bool visible;
  final VoidCallback onClose;
  final VoidCallback? onCreatedOrImported;

  @override
  ConsumerState<WindChimeCreatePlaylistOverlay> createState() =>
      _WindChimeCreatePlaylistOverlayState();
}

class _WindChimeCreatePlaylistOverlayState
    extends ConsumerState<WindChimeCreatePlaylistOverlay> {
  final TextEditingController _nameCtrl = TextEditingController();
  bool _busy = false;

  @override
  void didUpdateWidget(covariant WindChimeCreatePlaylistOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _nameCtrl.clear();
      _busy = false;
    }
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleCreate(WindChimeL10n l10n) async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    if (_busy) return;
    WindChimeHaptics.tap();
    setState(() => _busy = true);
    try {
      final created = await rust_lib.createPlaylist(name: name);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.playlistCreatedToast(created.name));
      widget.onCreatedOrImported?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleImport(WindChimeL10n l10n) async {
    if (_busy) return;
    WindChimeHaptics.tap();
    setState(() => _busy = true);
    try {
      final stagedPath = await WindChimePlatformBridge.instance
          .pickDocumentWithSaf();
      if (stagedPath == null || stagedPath.isEmpty) {
        return;
      }
      final customName = _nameCtrl.text.trim();
      final report = await rust_lib.importM3UAsInternalPlaylist(
        filePath: stagedPath,
        customName: customName.isNotEmpty ? customName : null,
      );
      if (!mounted) return;
      ref
          .read(toastProvider.notifier)
          .show(l10n.playlistImportedToast(report.name, report.matchedTracks));
      widget.onCreatedOrImported?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.visible) return const SizedBox.shrink();
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onClose,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: Container(
              color: Colors.black.withValues(alpha: 0.04),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: GestureDetector(
                onTap: () {},
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 290, minWidth: 248),
                  child: WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(20),
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          l10n.createPlaylistTitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: glass.foregroundStrongColor,
                          ),
                        ),
                        const SizedBox(height: 14),
                        Container(
                          height: 40,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(20),
                            color: glass.activeChipSurfaceColor,
                          ),
                          alignment: Alignment.center,
                          child: TextField(
                            key: const ValueKey<String>('create_playlist_input'),
                            controller: _nameCtrl,
                            style: TextStyle(
                              fontSize: 13.5,
                              color: glass.foregroundStrongColor,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: l10n.playlistNameHint,
                              hintStyle: TextStyle(
                                fontSize: 13,
                                color: glass.foregroundMutedColor,
                              ),
                            ),
                            onSubmitted: (_) => unawaited(_handleCreate(l10n)),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: WindChimeTactileButton(
                                useGlassContainer: true,
                                width: double.infinity,
                                height: 38,
                                minTouchSize: 38,
                                borderRadius: BorderRadius.circular(19),
                                onTap: widget.onClose,
                                builder: (_, fg, _) => Text(
                                  l10n.cancel,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: WindChimeTactileButton(
                                key: const ValueKey<String>(
                                  'confirm_create_playlist_button',
                                ),
                                useGlassContainer: true,
                                width: double.infinity,
                                height: 38,
                                minTouchSize: 38,
                                isActive: true,
                                borderRadius: BorderRadius.circular(19),
                                onTap: () => unawaited(_handleCreate(l10n)),
                                builder: (_, fg, _) => Text(
                                  l10n.createBtn,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w700,
                                    color: fg,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Container(height: 1, color: glass.dividerColor),
                        ),
                        WindChimeTactileButton(
                          key: const ValueKey<String>('import_playlist_button'),
                          useGlassContainer: true,
                          width: double.infinity,
                          height: 40,
                          minTouchSize: 40,
                          borderRadius: BorderRadius.circular(20),
                          onTap: () => unawaited(_handleImport(l10n)),
                          builder: (_, fg, _) => Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.file_open_rounded, size: 16, color: fg),
                              const SizedBox(width: 6),
                              Text(
                                l10n.importPlaylistBtn,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: fg,
                                ),
                              ),
                            ],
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
    );
  }
}

/// Card-scoped Liquid Glass options overlay for an **internal** playlist (W34 #7):
/// Export (`.m3u8` via SAF), Rename (inline), and Delete (with confirmation).
class WindChimePlaylistDetailOverlay extends ConsumerStatefulWidget {
  const WindChimePlaylistDetailOverlay({
    super.key,
    required this.playlist,
    required this.onClose,
    this.onMutated,
  });

  final PlaylistSummaryDto? playlist;
  final VoidCallback onClose;
  final VoidCallback? onMutated;

  @override
  ConsumerState<WindChimePlaylistDetailOverlay> createState() =>
      _WindChimePlaylistDetailOverlayState();
}

class _WindChimePlaylistDetailOverlayState
    extends ConsumerState<WindChimePlaylistDetailOverlay> {
  final TextEditingController _renameCtrl = TextEditingController();
  bool _renaming = false;

  @override
  void didUpdateWidget(covariant WindChimePlaylistDetailOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.playlist?.id != oldWidget.playlist?.id) {
      _renaming = false;
      _renameCtrl.text = widget.playlist?.name ?? '';
    }
  }

  @override
  void dispose() {
    _renameCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleExport(
    PlaylistSummaryDto pl,
    WindChimeL10n l10n,
  ) async {
    WindChimeHaptics.tap();
    try {
      final tmpDir = await getTemporaryDirectory();
      final safeName = pl.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final tmpPath =
          '${tmpDir.path}/export_${pl.id}_${DateTime.now().millisecondsSinceEpoch}.m3u8';
      final count = await rust_lib.exportPlaylistM3U8(
        playlistId: pl.id,
        destPath: tmpPath,
      );
      if (count == 0) {
        if (mounted) {
          ref.read(toastProvider.notifier).show(l10n.playlistExportEmptyToast);
        }
        return;
      }
      final saved = await WindChimePlatformBridge.instance.saveDocumentWithSaf(
        suggestedName: '$safeName.m3u8',
        mimeType: 'audio/x-mpegurl',
        sourceFilePath: tmpPath,
      );
      if (saved && mounted) {
        ref.read(toastProvider.notifier).show(l10n.playlistExportedToast);
        widget.onClose();
      }
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  Future<void> _handleRenameSubmit(
    PlaylistSummaryDto pl,
    WindChimeL10n l10n,
  ) async {
    final nextName = _renameCtrl.text.trim();
    if (nextName.isEmpty) {
      ref.read(toastProvider.notifier).show(l10n.playlistNameEmptyToast);
      return;
    }
    WindChimeHaptics.tap();
    try {
      await rust_lib.renamePlaylist(playlistId: pl.id, newName: nextName);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.playlistRenamedToast);
      widget.onMutated?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  void _handleDelete(PlaylistSummaryDto pl, WindChimeL10n l10n) {
    WindChimeHaptics.heavy();
    ref.read(shellNavigationProvider.notifier).openConfirmDialog(
      ConfirmDialogPayload(
        title: l10n.confirmDeletePlaylistTitle,
        message: l10n.confirmDeletePlaylistMessage(pl.name),
        confirmLabel: l10n.deletePlaylistBtn,
        isDestructive: true,
        onConfirm: () {
          unawaited(_executeDelete(pl.id, l10n));
        },
      ),
    );
  }

  Future<void> _executeDelete(int playlistId, WindChimeL10n l10n) async {
    try {
      await rust_lib.deletePlaylist(playlistId: playlistId);
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.playlistDeletedToast);
      widget.onMutated?.call();
      widget.onClose();
    } catch (e) {
      if (!mounted) return;
      ref.read(toastProvider.notifier).show(l10n.formatError(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pl = widget.playlist;
    if (pl == null) return const SizedBox.shrink();
    final glass = WindChimeGlassTheme.of(context);
    final l10n = ref.watch(windChimeL10nProvider);

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onClose,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: Container(
              color: Colors.black.withValues(alpha: 0.04),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: GestureDetector(
                onTap: () {},
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 286, minWidth: 244),
                  child: WindChimeGlassContainer(
                    borderRadius: BorderRadius.circular(20),
                    padding: const EdgeInsets.fromLTRB(18, 20, 18, 18),
                    child: _renaming
                        ? _buildRenameBody(pl, glass, l10n)
                        : _buildMenuBody(pl, glass, l10n),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMenuBody(
    PlaylistSummaryDto pl,
    WindChimeGlassTheme glass,
    WindChimeL10n l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          pl.name,
          textAlign: TextAlign.center,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 15.5,
            fontWeight: FontWeight.w700,
            color: glass.foregroundStrongColor,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.trackCountLabel(pl.trackCount),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, color: glass.foregroundMutedColor),
        ),
        const SizedBox(height: 16),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_export'),
          icon: Icons.file_upload_outlined,
          label: l10n.exportPlaylistBtn,
          glass: glass,
          onTap: () => unawaited(_handleExport(pl, l10n)),
        ),
        const SizedBox(height: 10),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_rename'),
          icon: Icons.edit_outlined,
          label: l10n.renamePlaylistBtn,
          glass: glass,
          onTap: () {
            WindChimeHaptics.tap();
            setState(() {
              _renameCtrl.text = pl.name;
              _renaming = true;
            });
          },
        ),
        const SizedBox(height: 10),
        _detailActionBtn(
          key: const ValueKey<String>('playlist_action_delete'),
          icon: Icons.delete_outline_rounded,
          label: l10n.deletePlaylistBtn,
          glass: glass,
          destructive: true,
          onTap: () => _handleDelete(pl, l10n),
        ),
      ],
    );
  }

  Widget _buildRenameBody(
    PlaylistSummaryDto pl,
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
              pressedScale: WindChimeMotion.scaleButtonPress,
              onTap: () => setState(() => _renaming = false),
              builder: (_, fg, _) => WindChimeIcon(
                WindChimeIconData.chevronBack,
                size: 16,
                color: fg,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                l10n.renamePlaylistBtn,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: glass.foregroundStrongColor,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: glass.activeChipSurfaceColor,
          ),
          alignment: Alignment.center,
          child: TextField(
            controller: _renameCtrl,
            style: TextStyle(
              fontSize: 13.5,
              color: glass.foregroundStrongColor,
            ),
            decoration: InputDecoration(
              isDense: true,
              border: InputBorder.none,
              hintText: l10n.playlistNameHint,
              hintStyle: TextStyle(
                fontSize: 13,
                color: glass.foregroundMutedColor,
              ),
            ),
            onSubmitted: (_) => unawaited(_handleRenameSubmit(pl, l10n)),
          ),
        ),
        const SizedBox(height: 12),
        WindChimeTactileButton(
          useGlassContainer: true,
          width: double.infinity,
          height: 38,
          minTouchSize: 38,
          isActive: true,
          borderRadius: BorderRadius.circular(19),
          onTap: () => unawaited(_handleRenameSubmit(pl, l10n)),
          builder: (_, fg, _) => Text(
            l10n.saveBtn,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
        ),
      ],
    );
  }

  Widget _detailActionBtn({
    required Key key,
    required IconData icon,
    required String label,
    required WindChimeGlassTheme glass,
    required VoidCallback onTap,
    bool destructive = false,
  }) {
    final color = destructive
        ? const Color(0xFFE05263)
        : glass.foregroundStrongColor;
    return WindChimeTactileButton(
      key: key,
      useGlassContainer: true,
      width: double.infinity,
      height: 40,
      minTouchSize: 40,
      borderRadius: BorderRadius.circular(20),
      pressedScale: 0.95,
      onTap: onTap,
      builder: (_, fg, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: destructive
              ? const Color(0xFFE05263).withValues(alpha: 0.12)
              : Colors.transparent,
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: destructive ? color : fg),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: destructive ? color : fg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
